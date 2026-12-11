using System.Security.Claims;
using Dapper;
using Npgsql;

namespace VetClinic.Web.Data;

/// <summary>
/// Відкриває з'єднання з правами користувача, що увійшов у застосунок.
///
/// Обліковий запис БД vet_app має атрибут NOINHERIT: сам по собі він не має
/// прав на дані. Після входу кожне з'єднання виконує
///   SET ROLE vet_registrar | vet_doctor | vet_admin   — права посади користувача;
///   set_config('vet.app_user', логін)                 — реальний автор змін для аудиту.
/// Під час повернення з'єднання в пул Npgsql виконує DISCARD ALL, тому роль і
/// параметр не «перетікають» до наступного запиту іншого користувача.
/// </summary>
public class DbSession
{
    private readonly NpgsqlDataSource _db;
    private readonly IHttpContextAccessor _http;

    // Відповідність ролі застосунку груповій ролі PostgreSQL (білий список:
    // ім'я ролі не можна передати параметром, тому підставляємо лише відомі значення)
    private static readonly Dictionary<string, string> DbRoles = new()
    {
        ["registrar"] = "vet_registrar",
        ["doctor"]    = "vet_doctor",
        ["admin"]     = "vet_admin",
    };

    public DbSession(NpgsqlDataSource db, IHttpContextAccessor http)
    {
        _db = db;
        _http = http;
    }

    public string ConnectionString => _db.ConnectionString;

    /// <summary>З'єднання без ролі користувача — лише для функції входу vet.fn_app_login.</summary>
    public NpgsqlConnection OpenAnonymous() => _db.OpenConnection();

    public NpgsqlConnection Open()
    {
        var user = _http.HttpContext?.User;
        var appRole = user?.FindFirstValue(ClaimTypes.Role);
        var login = user?.Identity?.Name;
        if (appRole == null || login == null || !DbRoles.TryGetValue(appRole, out var dbRole))
            throw new UnauthorizedAccessException("Користувач не увійшов у систему");

        var c = _db.OpenConnection();
        c.Execute($"SET ROLE {dbRole}; SELECT set_config('vet.app_user', @login, false)", new { login });
        return c;
    }
}
