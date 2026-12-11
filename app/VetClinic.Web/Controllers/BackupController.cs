using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

[Authorize(Roles = AppRoles.Admin)]
public class BackupController : BaseController
{
    private readonly BackupService _svc;
    public BackupController(BackupService svc) => _svc = svc;

    public async Task<IActionResult> Index()
    {
        ViewBag.Dumps = _svc.ListDumps();
        ViewBag.DumpDir = _svc.DumpDirectory;
        return View(await _svc.GetStatusAsync());
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Dump()
    {
        var (ok, msg) = await _svc.RunDumpAsync();
        if (ok) Success(msg); else Error(msg);
        return RedirectToAction(nameof(Index));
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> RestorePoint(string name)
    {
        if (string.IsNullOrWhiteSpace(name)) name = $"rp_{DateTime.Now:yyyyMMdd_HHmmss}";
        await TryDb(async () =>
        {
            var lsn = await _svc.CreateRestorePointAsync(name.Trim());
            Success($"Точку відновлення «{name}» створено (LSN {lsn}). Для відновлення: recovery_target_name = '{name}'");
        });
        return RedirectToAction(nameof(Index));
    }
}
