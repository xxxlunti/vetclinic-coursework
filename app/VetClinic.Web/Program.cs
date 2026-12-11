using System.Text.Encodings.Web;
using Microsoft.AspNetCore.Authentication.Cookies;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc.Authorization;
using System.Text.Unicode;
using Microsoft.Extensions.WebEncoders;
using Npgsql;
using VetClinic.Web.Data;

// Dapper: стовпці snake_case → властивості PascalCase (pet_name → PetName).
// Встановлюється до першого запиту, бо Dapper кешує відображення типів.
Dapper.DefaultTypeMap.MatchNamesWithUnderscores = true;

// Українська культура (назви днів, формат дат), але з крапкою як десятковим роздільником,
// щоб однаково працювало введення сум і ваги у браузері на будь-якій ОС
var culture = (System.Globalization.CultureInfo)System.Globalization.CultureInfo.GetCultureInfo("uk-UA").Clone();
culture.NumberFormat.NumberDecimalSeparator = ".";
System.Globalization.CultureInfo.DefaultThreadCurrentCulture = culture;
System.Globalization.CultureInfo.DefaultThreadCurrentUICulture = culture;

var builder = WebApplication.CreateBuilder(args);

// Пул з'єднань з PostgreSQL (NpgsqlDataSource — рекомендований спосіб у Npgsql 7+)
var connString = builder.Configuration.GetConnectionString("VetClinic")
    ?? throw new InvalidOperationException("Не задано рядок підключення 'VetClinic' в appsettings.json");
builder.Services.AddSingleton(NpgsqlDataSource.Create(connString));
builder.Services.AddHttpContextAccessor();
builder.Services.AddScoped<DbSession>();          // з'єднання з роллю користувача (SET ROLE)
builder.Services.AddScoped<ClinicRepository>();
builder.Services.AddScoped<BackupService>();

// Вхід за логіном і паролем (cookie). Без входу доступна лише сторінка /Account/Login.
builder.Services.AddAuthentication(CookieAuthenticationDefaults.AuthenticationScheme)
    .AddCookie(o =>
    {
        o.LoginPath = "/Account/Login";
        o.AccessDeniedPath = "/Account/Denied";
        o.ExpireTimeSpan = TimeSpan.FromHours(8);
        o.SlidingExpiration = true;
        o.Cookie.HttpOnly = true;
        o.Cookie.SameSite = SameSiteMode.Strict;
    });
builder.Services.AddControllersWithViews(o =>
    o.Filters.Add(new AuthorizeFilter(new AuthorizationPolicyBuilder().RequireAuthenticatedUser().Build())));
// Кирилиця в HTML без перетворення на &#x...; сутності
builder.Services.Configure<WebEncoderOptions>(o => o.TextEncoderSettings = new TextEncoderSettings(UnicodeRanges.All));

var app = builder.Build();

if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Home/Error");
}
app.UseStaticFiles();
app.UseRouting();
app.UseAuthentication();
app.UseAuthorization();

app.MapControllerRoute(
    name: "default",
    pattern: "{controller=Home}/{action=Index}/{id?}");

app.Run();
