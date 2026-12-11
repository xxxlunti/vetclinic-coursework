using System.Diagnostics;
using Dapper;
using Npgsql;
using VetClinic.Web.Models;

namespace VetClinic.Web.Data;

/// <summary>
/// Операції резервного копіювання з веб-інтерфейсу:
/// стан архівації WAL, створення точки відновлення, запуск pg_dump.
/// </summary>
public class BackupService
{
    private readonly DbSession _db;
    private readonly IConfiguration _cfg;

    public BackupService(DbSession db, IConfiguration cfg)
    {
        _db = db;
        _cfg = cfg;
    }

    public string DumpDirectory => _cfg["Backup:DumpDirectory"] ?? Path.Combine(AppContext.BaseDirectory, "dumps");

    public async Task<ArchiverStatus> GetStatusAsync()
    {
        await using var c = _db.Open();
        return await c.QuerySingleAsync<ArchiverStatus>(@"
            SELECT a.archived_count, a.last_archived_wal,
                   a.last_archived_time AT TIME ZONE 'Europe/Kyiv' AS last_archived_time,
                   a.failed_count, a.last_failed_wal,
                   current_setting('wal_level')    AS wal_level,
                   current_setting('archive_mode') AS archive_mode,
                   pg_current_wal_lsn()::text      AS current_lsn,
                   pg_size_pretty(pg_database_size(current_database())) AS database_size
              FROM pg_stat_archiver a");
    }

    /// <summary>
    /// Іменована точка відновлення — ціль для recovery_target_name.
    /// Викликається обгортка vet.fn_create_restore_point (SECURITY DEFINER, власник
    /// vet_backup_ops): у самого застосунку немає прав на pg_create_restore_point
    /// і pg_switch_wal, а виконати обгортку може лише роль vet_admin.
    /// </summary>
    public async Task<string> CreateRestorePointAsync(string name)
    {
        await using var c = _db.Open();
        var lsn = await c.ExecuteScalarAsync<string>("SELECT vet.fn_create_restore_point(@name)", new { name });
        return lsn ?? "";
    }

    public IEnumerable<BackupFile> ListDumps()
    {
        if (!Directory.Exists(DumpDirectory)) return Enumerable.Empty<BackupFile>();
        return new DirectoryInfo(DumpDirectory).GetFiles("*.dump")
            .OrderByDescending(f => f.CreationTime)
            .Select(f => new BackupFile { Name = f.Name, SizeBytes = f.Length, Created = f.CreationTime });
    }

    /// <summary>Запуск pg_dump -Fc як зовнішнього процесу. Пароль береться з pgpass.conf.</summary>
    public async Task<(bool ok, string message)> RunDumpAsync()
    {
        Directory.CreateDirectory(DumpDirectory);
        var csb = new NpgsqlConnectionStringBuilder(_db.ConnectionString);
        var file = Path.Combine(DumpDirectory, $"{csb.Database}_{DateTime.Now:yyyyMMdd_HHmmss}.dump");
        var exe = Path.Combine(_cfg["Backup:PgBinPath"] ?? "", OperatingSystem.IsWindows() ? "pg_dump.exe" : "pg_dump");

        var psi = new ProcessStartInfo(exe)
        {
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true
        };
        foreach (var a in new[] { "-h", csb.Host!, "-p", csb.Port.ToString(), "-U", _cfg["Backup:DumpUser"] ?? csb.Username!,
                                  "-d", csb.Database!, "-Fc", "-Z", "6", "--no-password", "-f", file })
            psi.ArgumentList.Add(a);

        try
        {
            var sw = Stopwatch.StartNew();
            using var p = Process.Start(psi)!;
            var err = await p.StandardError.ReadToEndAsync();
            await p.WaitForExitAsync();
            if (p.ExitCode != 0)
                return (false, $"pg_dump завершився з кодом {p.ExitCode}: {err}");
            var size = new FileInfo(file).Length / 1024.0;
            return (true, $"Створено {Path.GetFileName(file)} ({size:F0} КБ) за {sw.Elapsed.TotalSeconds:F1} с");
        }
        catch (Exception ex)
        {
            return (false, $"Не вдалося запустити pg_dump ({exe}): {ex.Message}");
        }
    }
}
