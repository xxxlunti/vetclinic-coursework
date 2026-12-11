using System.ComponentModel.DataAnnotations;

namespace VetClinic.Web.Models;

// ---------- Рядки представлень (read-моделі) ----------

public class PetCard
{
    public int PetId { get; set; }
    public string PetName { get; set; } = "";
    public string Species { get; set; } = "";
    public string? Breed { get; set; }
    public string Sex { get; set; } = "";
    public string Age { get; set; } = "";
    public string? Color { get; set; }
    public string? ChipNumber { get; set; }
    public bool IsSterilized { get; set; }
    public bool IsDeceased { get; set; }
    public int OwnerId { get; set; }
    public string OwnerName { get; set; } = "";
    public string OwnerPhone { get; set; } = "";
    public DateTime? LastVisitAt { get; set; }
    public string? LastDiagnosis { get; set; }
    public long VisitsTotal { get; set; }
}

public class ScheduleRow
{
    public int AppointmentId { get; set; }
    public DateTime VisitDate { get; set; }
    public string TimeFrom { get; set; } = "";
    public string TimeTo { get; set; } = "";
    public string RoomNumber { get; set; } = "";
    public string Doctor { get; set; } = "";
    public string Specialization { get; set; } = "";
    public string Patient { get; set; } = "";
    public string Owner { get; set; } = "";
    public string Phone { get; set; } = "";
    public string Reason { get; set; } = "";
    public string Status { get; set; } = "";
}

public class HistoryRow
{
    public int AppointmentId { get; set; }
    public DateTime VisitDate { get; set; }
    public string Doctor { get; set; } = "";
    public string Reason { get; set; } = "";
    public string? Diagnosis { get; set; }
    public string? Treatment { get; set; }
    public decimal? WeightKg { get; set; }
    public decimal Total { get; set; }
    public decimal Paid { get; set; }
}

public class VaccinationRow
{
    public string Vaccine { get; set; } = "";
    public DateTime VaccinatedOn { get; set; }
    public DateTime? NextDueOn { get; set; }
    public string BatchNumber { get; set; } = "";
    public string Doctor { get; set; } = "";
}

public class VaccinationDue
{
    public int PetId { get; set; }
    public string PetName { get; set; } = "";
    public string Vaccine { get; set; } = "";
    public DateTime NextDueOn { get; set; }
    public int DaysLeft { get; set; }
    public string State { get; set; } = "";
    public string Owner { get; set; } = "";
    public string Phone { get; set; } = "";
}

public class Debtor
{
    public int OwnerId { get; set; }
    public string OwnerName { get; set; } = "";
    public string Phone { get; set; } = "";
    public long UnpaidVisits { get; set; }
    public decimal TotalDebt { get; set; }
    public DateTime OldestUnpaid { get; set; }
}

public class UnpaidAppointment
{
    public int AppointmentId { get; set; }
    public DateTime VisitDate { get; set; }
    public string PetName { get; set; } = "";
    public decimal Charged { get; set; }
    public decimal Paid { get; set; }
    public decimal Debt { get; set; }
}

public class VetLoad
{
    public string Doctor { get; set; } = "";
    public string Specialization { get; set; } = "";
    public long Completed { get; set; }
    public long Planned { get; set; }
    public long Lost { get; set; }
    public decimal? HoursWorked { get; set; }
}

public class MonthRevenue
{
    public DateTime Month { get; set; }
    public decimal Revenue { get; set; }
    public long Visits { get; set; }
}

public class CategoryRevenue
{
    public string Category { get; set; } = "";
    public decimal Revenue { get; set; }
}

public class LowStock
{
    public string Name { get; set; } = "";
    public string Form { get; set; } = "";
    public string Unit { get; set; } = "";
    public decimal StockQty { get; set; }
    public decimal MinStockQty { get; set; }
}

public class OwnerListItem
{
    public int OwnerId { get; set; }
    public string FullName { get; set; } = "";
    public string Phone { get; set; } = "";
    public string? Pets { get; set; }
}

public class LookupItem
{
    public int Id { get; set; }
    public string Name { get; set; } = "";
}

public class Slot
{
    public DateTime SlotStart { get; set; }   // UTC
    public string Label { get; set; } = "";
}

public class Dashboard
{
    public long TodayAppointments { get; set; }
    public long Patients { get; set; }
    public long Owners { get; set; }
    public decimal MonthRevenue { get; set; }
    public decimal TotalDebt { get; set; }
    public List<ScheduleRow> Today { get; set; } = new();
    public List<VaccinationDue> VaccinationsDue { get; set; } = new();
    public List<LowStock> LowStock { get; set; } = new();
}

public class ArchiverStatus
{
    public long ArchivedCount { get; set; }
    public string? LastArchivedWal { get; set; }
    public DateTime? LastArchivedTime { get; set; }
    public long FailedCount { get; set; }
    public string? LastFailedWal { get; set; }
    public string WalLevel { get; set; } = "";
    public string ArchiveMode { get; set; } = "";
    public string CurrentLsn { get; set; } = "";
    public string DatabaseSize { get; set; } = "";
}

public class BackupFile
{
    public string Name { get; set; } = "";
    public long SizeBytes { get; set; }
    public DateTime Created { get; set; }
}

// ---------- Форми (write-моделі з валідацією) ----------

public class OwnerForm
{
    public int? OwnerId { get; set; }

    [Required(ErrorMessage = "Вкажіть прізвище"), StringLength(50)]
    [Display(Name = "Прізвище")] public string LastName { get; set; } = "";

    [Required(ErrorMessage = "Вкажіть ім'я"), StringLength(50)]
    [Display(Name = "Ім'я")] public string FirstName { get; set; } = "";

    [StringLength(50)]
    [Display(Name = "По батькові")] public string? MiddleName { get; set; }

    [Required(ErrorMessage = "Вкажіть телефон")]
    [RegularExpression(@"^\+380\d{9}$", ErrorMessage = "Формат: +380XXXXXXXXX")]
    [Display(Name = "Телефон")] public string Phone { get; set; } = "+380";

    [EmailAddress(ErrorMessage = "Некоректна адреса")]
    [Display(Name = "E-mail")] public string? Email { get; set; }

    [StringLength(200)]
    [Display(Name = "Адреса")] public string? Address { get; set; }
}

public class PetForm
{
    public int? PetId { get; set; }

    [Required] [Display(Name = "Власник")] public int OwnerId { get; set; }
    [Required(ErrorMessage = "Оберіть вид")] [Display(Name = "Вид")] public int SpeciesId { get; set; }
    [Display(Name = "Порода")] public int? BreedId { get; set; }

    [Required(ErrorMessage = "Вкажіть кличку"), StringLength(50)]
    [Display(Name = "Кличка")] public string Name { get; set; } = "";

    [Display(Name = "Стать")] public string Sex { get; set; } = "невідомо";
    [DataType(DataType.Date)] [Display(Name = "Дата народження")] public DateTime? BirthDate { get; set; }
    [StringLength(50)] [Display(Name = "Окрас")] public string? Color { get; set; }

    [RegularExpression(@"^\d{15}$", ErrorMessage = "Номер чипа — 15 цифр")]
    [Display(Name = "Мікрочип")] public string? ChipNumber { get; set; }

    [Display(Name = "Стерилізовано")] public bool IsSterilized { get; set; }
}

public class BookingForm
{
    [Required(ErrorMessage = "Оберіть пацієнта")] [Display(Name = "Пацієнт")] public int PetId { get; set; }
    [Required(ErrorMessage = "Оберіть лікаря")] [Display(Name = "Лікар")] public int VetId { get; set; }
    [Required] [Display(Name = "Кабінет")] public short RoomId { get; set; }
    [Required] [DataType(DataType.Date)] [Display(Name = "Дата")] public DateTime Day { get; set; } = DateTime.Today.AddDays(1);
    [Display(Name = "Час")] public DateTime? SlotStart { get; set; }
    [Range(10, 240)] [Display(Name = "Тривалість, хв")] public int Duration { get; set; } = 30;
    [Required(ErrorMessage = "Вкажіть причину звернення"), StringLength(300)]
    [Display(Name = "Причина звернення")] public string Reason { get; set; } = "";
}

public class CompleteForm
{
    public int AppointmentId { get; set; }
    public string? Patient { get; set; }
    public string? Reason { get; set; }

    [Required(ErrorMessage = "Вкажіть діагноз"), StringLength(300)]
    [Display(Name = "Діагноз")] public string Diagnosis { get; set; } = "";
    [Display(Name = "Анамнез")] public string? Anamnesis { get; set; }
    [Display(Name = "Лікування")] public string? Treatment { get; set; }
    [Display(Name = "Рекомендації")] public string? Recommendations { get; set; }
    [Range(0.01, 1500)] [Display(Name = "Вага, кг")] public decimal? WeightKg { get; set; }
    [Range(30, 45)] [Display(Name = "Температура, °C")] public decimal? TemperatureC { get; set; }
    [Display(Name = "Надані послуги")] public List<int> ServiceIds { get; set; } = new();
}

public class PaymentForm
{
    public int AppointmentId { get; set; }
    [Range(0.01, 1_000_000, ErrorMessage = "Сума має бути більшою за 0")]
    public decimal Amount { get; set; }
    public string Method { get; set; } = "картка";
}

// ===================== Вхід у застосунок =====================
public class LoginForm
{
    [Required(ErrorMessage = "Вкажіть логін")] [Display(Name = "Логін")] public string Login { get; set; } = "";
    [Required(ErrorMessage = "Вкажіть пароль")] [DataType(DataType.Password)] [Display(Name = "Пароль")]
    public string Password { get; set; } = "";
    public string? ReturnUrl { get; set; }
}

public class AppUser
{
    public int UserId { get; set; }
    public string Login { get; set; } = "";
    public string FullName { get; set; } = "";
    public string AppRole { get; set; } = "";
    public int? VetId { get; set; }
}

/// <summary>Назви ролей застосунку для атрибутів [Authorize(Roles = ...)].</summary>
public static class AppRoles
{
    public const string Registrar = "registrar";
    public const string Doctor = "doctor";
    public const string Admin = "admin";

    public static string Title(string? role) => role switch
    {
        Registrar => "реєстратор",
        Doctor => "лікар",
        Admin => "адміністратор",
        _ => "—"
    };
}
