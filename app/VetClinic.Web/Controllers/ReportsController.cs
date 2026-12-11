using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

public class ReportsController : BaseController
{
    private readonly ClinicRepository _repo;
    public ReportsController(ClinicRepository repo) => _repo = repo;

    public async Task<IActionResult> Index()
    {
        ViewBag.Months = await _repo.GetMonthlyRevenueAsync();
        ViewBag.Categories = await _repo.GetCategoryRevenueAsync();
        ViewBag.VetLoad = await _repo.GetVetLoadAsync();
        return View();
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Admin)]
    public async Task<IActionResult> Refresh()
    {
        await TryDb(() => _repo.RefreshRevenueAsync(), "Матеріалізоване представлення оновлено");
        return RedirectToAction(nameof(Index));
    }
}
