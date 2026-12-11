using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

public class OwnersController : BaseController
{
    private readonly ClinicRepository _repo;
    public OwnersController(ClinicRepository repo) => _repo = repo;

    public async Task<IActionResult> Index(string? q)
    {
        ViewBag.Q = q;
        return View(await _repo.SearchOwnersAsync(q));
    }

    public async Task<IActionResult> Details(int id)
    {
        var o = await _repo.GetOwnerAsync(id);
        if (o == null) return NotFound();
        ViewBag.Pets = await _repo.GetPetsAsync(null, id);
        ViewBag.Unpaid = await _repo.GetUnpaidAsync(id);
        return View(o);
    }

    [Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public IActionResult Create() => View("Edit", new OwnerForm());

    [Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Edit(int id)
    {
        var o = await _repo.GetOwnerAsync(id);
        return o == null ? NotFound() : View(o);
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Save(OwnerForm f)
    {
        if (!ModelState.IsValid) return View("Edit", f);
        int id = 0;
        if (await TryDb(async () => id = await _repo.SaveOwnerAsync(f), "Дані власника збережено"))
            return RedirectToAction(nameof(Details), new { id });
        return View("Edit", f);
    }
}
