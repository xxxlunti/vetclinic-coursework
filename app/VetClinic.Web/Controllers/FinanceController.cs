using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

public class FinanceController : BaseController
{
    private readonly ClinicRepository _repo;
    public FinanceController(ClinicRepository repo) => _repo = repo;

    public async Task<IActionResult> Index() => View(await _repo.GetDebtorsAsync());

    [HttpPost, ValidateAntiForgeryToken, Authorize(Roles = AppRoles.Registrar + "," + AppRoles.Admin)]
    public async Task<IActionResult> Pay(PaymentForm f, int ownerId)
    {
        if (ModelState.IsValid)
            await TryDb(() => _repo.PayAsync(f), $"Оплату {f.Amount:F2} грн за прийом № {f.AppointmentId} зараховано");
        else
            Error("Некоректна сума оплати");
        return RedirectToAction("Details", "Owners", new { id = ownerId });
    }
}
