using Microsoft.AspNetCore.Mvc;
using Npgsql;

namespace VetClinic.Web.Controllers;

public abstract class BaseController : Controller
{
    // Зрозумілі повідомлення для CHECK-обмежень, оголошених у 01_schema.sql
    private static readonly Dictionary<string, string> CheckMessages = new()
    {
        ["pets_birth_date_check"]   = "Дата народження не може бути в майбутньому.",
        ["ck_pet_dates"]            = "Дата смерті не може передувати даті народження.",
        ["pets_chip_number_check"]  = "Номер мікрочипа має складатися з 15 цифр.",
        ["phone_t_check"]           = "Телефон має бути у форматі +380XXXXXXXXX.",
        ["email_t_check"]           = "Некоректна адреса електронної пошти.",
        ["ck_appt_time"]            = "Час завершення прийому має бути пізніше за початок.",
        ["medical_records_temperature_c_check"] = "Температура має бути в межах 30–45 °C.",
        ["medical_records_weight_kg_check"]     = "Некоректна вага тварини.",
    };

    protected void Success(string msg) => TempData["Success"] = msg;
    protected void Error(string msg) => TempData["Error"] = msg;

    /// <summary>
    /// Виконує дію з БД; повідомлення з тригерів/процедур PostgreSQL (RAISE EXCEPTION)
    /// та порушення обмежень показуються користувачу зрозумілим текстом.
    /// </summary>
    protected async Task<bool> TryDb(Func<Task> action, string? okMessage = null)
    {
        try
        {
            await action();
            if (okMessage != null) Success(okMessage);
            return true;
        }
        catch (PostgresException ex)
        {
            var text = ex.SqlState switch
            {
                PostgresErrorCodes.UniqueViolation     => $"Запис з таким значенням уже існує ({ex.ConstraintName}).",
                PostgresErrorCodes.ForeignKeyViolation => "Операцію заборонено: існують пов'язані записи.",
                PostgresErrorCodes.CheckViolation      => ex.ConstraintName != null && CheckMessages.TryGetValue(ex.ConstraintName, out var m) ? m
                                                    : ex.MessageText.Contains("violates") ? $"Порушено обмеження {ex.ConstraintName}." : ex.MessageText,
                PostgresErrorCodes.InsufficientPrivilege => "Недостатньо прав для цієї дії у вашої ролі (PostgreSQL відмовив у доступі).",
                PostgresErrorCodes.ExclusionViolation  => ex.MessageText.StartsWith("Лікар") ? ex.MessageText : "Лікар або кабінет уже зайняті в цей час.",
                _ => ex.MessageText
            };
            Error(text);
            ModelState.AddModelError(string.Empty, text);
            return false;
        }
    }
}
