using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

public class PetsController : BaseController
{
    private readonly ClinicRepository _repo;
    public PetsController(ClinicRepository repo) => _repo = repo;

    public async Task<IActionResult> Index(string? q)
    {
        ViewBag.Q = q;
        return View(await _repo.GetPetsAsync(q));
    }

    public async Task<IActionResult> Details(int id)
    {
        var card = await _repo.GetPetCardAsync(id);
        if (card == null) return NotFound();
        ViewBag.History = await _repo.GetPetHistoryAsync(id);
        ViewBag.Vaccinations = await _repo.GetPetVaccinationsAsync(id);
        return View(card);
    }

    [Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Create(int? ownerId)
    {
        await FillLookups();
        return View("Edit", new PetForm { OwnerId = ownerId ?? 0 });
    }

    [Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Edit(int id)
    {
        var p = await _repo.GetPetAsync(id);
        if (p == null) return NotFound();
        await FillLookups();
        return View(p);
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Save(PetForm f)
    {
        if (ModelState.IsValid)
        {
            int id = 0;
            if (await TryDb(async () => id = await _repo.SavePetAsync(f), "Дані пацієнта збережено"))
                return RedirectToAction(nameof(Details), new { id });
        }
        await FillLookups();
        return View("Edit", f);
    }

    private async Task FillLookups()
    {
        ViewBag.Owners  = new SelectList(await _repo.LookupAsync("owners"), "Id", "Name");
        ViewBag.Species = new SelectList(await _repo.LookupAsync("species"), "Id", "Name");
        ViewBag.Breeds  = new SelectList(await _repo.LookupAsync("breeds"), "Id", "Name");
    }
}
