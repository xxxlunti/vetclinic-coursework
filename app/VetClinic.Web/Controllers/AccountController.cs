using System.Security.Claims;
using Dapper;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using VetClinic.Web.Data;
using VetClinic.Web.Models;

namespace VetClinic.Web.Controllers;

[AllowAnonymous]
public class AccountController : BaseController
{
    private readonly DbSession _db;
    public AccountController(DbSession db) => _db = db;

    [HttpGet]
    public IActionResult Login(string? returnUrl) => View(new LoginForm { ReturnUrl = returnUrl });

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Login(LoginForm f)
    {
        if (!ModelState.IsValid) return View(f);

        // Пароль перевіряє PostgreSQL (bcrypt у vet.fn_app_login); застосунок хешів не бачить
        await using var c = _db.OpenAnonymous();
        var u = await c.QuerySingleOrDefaultAsync<AppUser>(
            "SELECT * FROM vet.fn_app_login(@Login, @Password)", new { f.Login, f.Password });
        if (u == null)
        {
            ModelState.AddModelError(string.Empty, "Неправильний логін або пароль");
            return View(f);
        }

        var claims = new List<Claim>
        {
            new(ClaimTypes.Name, u.Login),
            new(ClaimTypes.GivenName, u.FullName),
            new(ClaimTypes.Role, u.AppRole),
        };
        if (u.VetId.HasValue) claims.Add(new Claim("vet_id", u.VetId.Value.ToString()));
        await HttpContext.SignInAsync(CookieAuthenticationDefaults.AuthenticationScheme,
            new ClaimsPrincipal(new ClaimsIdentity(claims, CookieAuthenticationDefaults.AuthenticationScheme)));

        return Url.IsLocalUrl(f.ReturnUrl) ? Redirect(f.ReturnUrl!) : RedirectToAction("Index", "Home");
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Logout()
    {
        await HttpContext.SignOutAsync(CookieAuthenticationDefaults.AuthenticationScheme);
        return RedirectToAction(nameof(Login));
    }

    public IActionResult Denied() => View();
}
