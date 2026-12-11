using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

public class AppointmentsController : BaseController
{
    private readonly ClinicRepository _repo;
    public AppointmentsController(ClinicRepository repo) => _repo = repo;

    // Розклад
    public async Task<IActionResult> Index(DateTime? day, int? vetId)
    {
        ViewBag.Day = day;
        ViewBag.Vets = new SelectList(await _repo.LookupAsync("vets"), "Id", "Name", vetId);
        return View(await _repo.GetScheduleAsync(day, vetId));
    }

    // Запис на прийом: крок 1 — пацієнт, лікар, дата; крок 2 — вибір вільного слота
    [HttpGet, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Book(BookingForm? f, int? petId)
    {
        f ??= new BookingForm();
        if (petId.HasValue) f.PetId = petId.Value;
        ModelState.Clear();
        await FillLookups(f);
        return View(f);
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Book(BookingForm f)
    {
        if (f.SlotStart == null) ModelState.AddModelError(nameof(f.SlotStart), "Оберіть вільний час");
        if (ModelState.IsValid)
        {
            int id = 0;
            if (await TryDb(async () => id = await _repo.BookAsync(f)))
            {
                Success($"Пацієнта записано, № запису {id}");
                return RedirectToAction(nameof(Index), new { day = f.Day.ToString("yyyy-MM-dd") });
            }
        }
        await FillLookups(f);
        return View(f);
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Cancel(int id, string? note)
    {
        await TryDb(() => _repo.CancelAsync(id, note), $"Прийом № {id} скасовано");
        return RedirectToAction(nameof(Index));
    }

    [Authorize(Roles = AppRoles.Doctor + "," + AppRoles.Admin)]
    public async Task<IActionResult> Complete(int id)
    {
        var f = await _repo.GetCompleteFormAsync(id);
        if (f == null) return NotFound();
        ViewBag.Services = await _repo.LookupAsync("services");
        return View(f);
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Doctor + "," + AppRoles.Admin)]
    public async Task<IActionResult> Complete(CompleteForm f)
    {
        if (ModelState.IsValid &&
            await TryDb(() => _repo.CompleteAsync(f), $"Прийом № {f.AppointmentId} завершено"))
            return RedirectToAction(nameof(Index));
        ViewBag.Services = await _repo.LookupAsync("services");
        return View(f);
    }

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> MarkNoShows()
    {
        int n = 0;
        await TryDb(async () => n = await _repo.MarkNoShowsAsync());
        Success($"Позначено неявок: {n}");
        return RedirectToAction(nameof(Index));
    }

    private async Task FillLookups(BookingForm f)
    {
        ViewBag.Pets  = new SelectList(await _repo.LookupAsync("pets"), "Id", "Name", f.PetId);
        ViewBag.Vets  = new SelectList(await _repo.LookupAsync("vets"), "Id", "Name", f.VetId);
        ViewBag.Rooms = new SelectList(await _repo.LookupAsync("rooms"), "Id", "Name", f.RoomId);
        ViewBag.Slots = f.VetId > 0 ? await _repo.GetFreeSlotsAsync(f.VetId, f.Day, f.RoomId > 0 ? f.RoomId : null)
                                    : Enumerable.Empty<Slot>();
    }
}
