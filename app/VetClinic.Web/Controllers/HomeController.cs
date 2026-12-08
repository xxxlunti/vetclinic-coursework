using System.Diagnostics;
using Microsoft.AspNetCore.Mvc;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

public class HomeController : BaseController
{
    private readonly ClinicRepository _repo;
    public HomeController(ClinicRepository repo) => _repo = repo;

    public async Task<IActionResult> Index() => View(await _repo.GetDashboardAsync());

    [ResponseCache(Duration = 0, Location = ResponseCacheLocation.None, NoStore = true)]
    public IActionResult Error() =>
        View(new ErrorViewModel { RequestId = Activity.Current?.Id ?? HttpContext.TraceIdentifier });
}
