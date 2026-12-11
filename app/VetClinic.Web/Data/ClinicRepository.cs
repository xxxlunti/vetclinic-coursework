using Dapper;
using Npgsql;
using VetClinic.Web.Models;

namespace VetClinic.Web.Data;

/// <summary>
/// Шар доступу до даних. Уся бізнес-логіка (перевірки, списання зі складу,
/// аудит) реалізована в БД тригерами та процедурами; застосунок лише
/// викликає представлення, функції та процедури PostgreSQL.
/// </summary>
public class ClinicRepository
{
    private readonly DbSession _db;

    public ClinicRepository(DbSession db) => _db = db;

    /// <summary>З'єднання з правами ролі поточного користувача (див. DbSession).</summary>
    private NpgsqlConnection Open() => _db.Open();

    // ===================== Головна панель =====================
    public async Task<Dashboard> GetDashboardAsync()
    {
        await using var c = Open();
        var d = await c.QuerySingleAsync<Dashboard>(@"
            SELECT (SELECT count(*) FROM vet.v_schedule WHERE visit_date = current_date) AS today_appointments,
                   (SELECT count(*) FROM vet.pets WHERE death_date IS NULL)              AS patients,
                   (SELECT count(*) FROM vet.owners)                                     AS owners,
                   (SELECT coalesce(sum(amount),0) FROM vet.payments
                     WHERE paid_at >= date_trunc('month', now()))                        AS month_revenue,
                   (SELECT coalesce(sum(total_debt),0) FROM vet.v_debtors)               AS total_debt");
        d.Today = (await c.QueryAsync<ScheduleRow>(
            "SELECT * FROM vet.v_schedule WHERE visit_date = current_date ORDER BY time_from")).ToList();
        d.VaccinationsDue = (await c.QueryAsync<VaccinationDue>(
            "SELECT * FROM vet.v_vaccinations_due ORDER BY next_due_on LIMIT 8")).ToList();
        d.LowStock = (await c.QueryAsync<LowStock>("SELECT * FROM vet.v_low_stock")).ToList();
        return d;
    }

    // ===================== Власники =====================
    public async Task<IEnumerable<OwnerListItem>> SearchOwnersAsync(string? q)
    {
        await using var c = Open();
        if (string.IsNullOrWhiteSpace(q))
            return await c.QueryAsync<OwnerListItem>(@"
                SELECT o.owner_id, concat_ws(' ', o.last_name, o.first_name, o.middle_name) AS full_name,
                       o.phone, string_agg(p.name, ', ' ORDER BY p.name) AS pets
                  FROM vet.owners o LEFT JOIN vet.pets p USING (owner_id)
                 GROUP BY o.owner_id ORDER BY o.last_name, o.first_name LIMIT 200");
        return await c.QueryAsync<OwnerListItem>("SELECT * FROM vet.fn_search_owner(@q)", new { q });
    }

    public async Task<OwnerForm?> GetOwnerAsync(int id)
    {
        await using var c = Open();
        return await c.QuerySingleOrDefaultAsync<OwnerForm>(
            "SELECT owner_id, last_name, first_name, middle_name, phone, email, address FROM vet.owners WHERE owner_id = @id",
            new { id });
    }

    public async Task<int> SaveOwnerAsync(OwnerForm f)
    {
        await using var c = Open();
        if (f.OwnerId is null)
            return await c.ExecuteScalarAsync<int>(@"
                INSERT INTO vet.owners (last_name, first_name, middle_name, phone, email, address)
                VALUES (@LastName, @FirstName, @MiddleName, @Phone, NULLIF(@Email,''), @Address)
                RETURNING owner_id", f);
        await c.ExecuteAsync(@"
            UPDATE vet.owners SET last_name=@LastName, first_name=@FirstName, middle_name=@MiddleName,
                   phone=@Phone, email=NULLIF(@Email,''), address=@Address
             WHERE owner_id=@OwnerId", f);
        return f.OwnerId.Value;
    }

    // ===================== Пацієнти =====================
    public async Task<IEnumerable<PetCard>> GetPetsAsync(string? q, int? ownerId = null)
    {
        await using var c = Open();
        return await c.QueryAsync<PetCard>(@"
            SELECT * FROM vet.v_pet_card
             WHERE (@q::text IS NULL OR pet_name ILIKE '%'||@q||'%' OR owner_name ILIKE '%'||@q||'%'
                    OR owner_phone LIKE '%'||@q||'%' OR chip_number = @q)
               AND (@ownerId::int IS NULL OR owner_id = @ownerId)
             ORDER BY is_deceased, pet_name LIMIT 300",
            new { q = string.IsNullOrWhiteSpace(q) ? null : q.Trim(), ownerId });
    }

    public async Task<PetCard?> GetPetCardAsync(int id)
    {
        await using var c = Open();
        return await c.QuerySingleOrDefaultAsync<PetCard>("SELECT * FROM vet.v_pet_card WHERE pet_id = @id", new { id });
    }

    public async Task<PetForm?> GetPetAsync(int id)
    {
        await using var c = Open();
        return await c.QuerySingleOrDefaultAsync<PetForm>(@"
            SELECT pet_id, owner_id, species_id, breed_id, name, sex::text AS sex, birth_date, color,
                   chip_number, is_sterilized FROM vet.pets WHERE pet_id = @id", new { id });
    }

    public async Task<int> SavePetAsync(PetForm f)
    {
        await using var c = Open();
        var p = new
        {
            f.PetId, f.OwnerId, SpeciesId = (short)f.SpeciesId, f.BreedId, f.Name, f.Sex,
            BirthDate = f.BirthDate?.Date, f.Color,
            ChipNumber = string.IsNullOrWhiteSpace(f.ChipNumber) ? null : f.ChipNumber, f.IsSterilized
        };
        if (f.PetId is null)
            return await c.ExecuteScalarAsync<int>(@"
                INSERT INTO vet.pets (owner_id, species_id, breed_id, name, sex, birth_date, color, chip_number, is_sterilized)
                VALUES (@OwnerId, @SpeciesId, @BreedId, @Name, @Sex::vet.sex_t, @BirthDate, @Color, @ChipNumber, @IsSterilized)
                RETURNING pet_id", p);
        await c.ExecuteAsync(@"
            UPDATE vet.pets SET owner_id=@OwnerId, species_id=@SpeciesId, breed_id=@BreedId, name=@Name,
                   sex=@Sex::vet.sex_t, birth_date=@BirthDate, color=@Color, chip_number=@ChipNumber,
                   is_sterilized=@IsSterilized
             WHERE pet_id=@PetId", p);
        return f.PetId.Value;
    }

    public async Task<IEnumerable<HistoryRow>> GetPetHistoryAsync(int petId)
    {
        await using var c = Open();
        return await c.QueryAsync<HistoryRow>(@"
            SELECT a.appointment_id,
                   a.starts_at AT TIME ZONE 'Europe/Kyiv' AS visit_date,
                   v.last_name || ' ' || left(v.first_name,1) || '.' AS doctor,
                   a.reason, mr.diagnosis, mr.treatment, mr.weight_kg,
                   vet.fn_appointment_total(a.appointment_id) AS total,
                   vet.fn_appointment_paid(a.appointment_id)  AS paid
              FROM vet.appointments a
              JOIN vet.veterinarians v USING (vet_id)
              LEFT JOIN vet.medical_records mr USING (appointment_id)
             WHERE a.pet_id = @petId AND a.status = 'завершено'
             ORDER BY a.starts_at DESC", new { petId });
    }

    public async Task<IEnumerable<VaccinationRow>> GetPetVaccinationsAsync(int petId)
    {
        await using var c = Open();
        return await c.QueryAsync<VaccinationRow>(@"
            SELECT m.name AS vaccine, vc.vaccinated_on, vc.next_due_on, vc.batch_number,
                   v.last_name || ' ' || left(v.first_name,1) || '.' AS doctor
              FROM vet.vaccinations vc
              JOIN vet.medications m USING (medication_id)
              JOIN vet.veterinarians v USING (vet_id)
             WHERE vc.pet_id = @petId ORDER BY vc.vaccinated_on DESC", new { petId });
    }

    // ===================== Довідники =====================
    public async Task<IEnumerable<LookupItem>> LookupAsync(string what)
    {
        await using var c = Open();
        var sql = what switch
        {
            "species"  => "SELECT species_id AS id, name FROM vet.species ORDER BY species_id",
            "breeds"   => "SELECT breed_id AS id, s.name || ': ' || b.name AS name FROM vet.breeds b JOIN vet.species s USING (species_id) ORDER BY species_id, b.name",
            "owners"   => "SELECT owner_id AS id, last_name || ' ' || first_name || ' (' || phone || ')' AS name FROM vet.owners ORDER BY last_name, first_name",
            "vets"     => "SELECT vet_id AS id, last_name || ' ' || first_name || ' — ' || s.name AS name FROM vet.veterinarians JOIN vet.specializations s USING (specialization_id) WHERE is_active ORDER BY last_name",
            "rooms"    => "SELECT room_id AS id, room_number || ' — ' || name AS name FROM vet.rooms ORDER BY room_number",
            "pets"     => "SELECT p.pet_id AS id, p.name || ' (' || s.name || ', ' || o.last_name || ' ' || o.first_name || ')' AS name FROM vet.pets p JOIN vet.species s USING (species_id) JOIN vet.owners o USING (owner_id) WHERE p.death_date IS NULL ORDER BY p.name",
            "services" => "SELECT service_id AS id, category || ': ' || name || ' — ' || price || ' грн' AS name FROM vet.services WHERE is_active ORDER BY category, name",
            _ => throw new ArgumentException(what)
        };
        return await c.QueryAsync<LookupItem>(sql);
    }

    // ===================== Розклад і прийоми =====================
    public async Task<IEnumerable<ScheduleRow>> GetScheduleAsync(DateTime? day, int? vetId)
    {
        await using var c = Open();
        return await c.QueryAsync<ScheduleRow>(@"
            SELECT s.* FROM vet.v_schedule s
              JOIN vet.appointments a USING (appointment_id)
             WHERE (@day::date IS NULL OR s.visit_date = @day::date)
               AND (@vetId::int IS NULL OR a.vet_id = @vetId)
             ORDER BY s.visit_date, s.time_from", new { day = day?.Date, vetId });
    }

    /// <summary>Вільні слоти з урахуванням графіка лікаря і зайнятості кабінету.</summary>
    public async Task<IEnumerable<Slot>> GetFreeSlotsAsync(int vetId, DateTime day, short? roomId)
    {
        await using var c = Open();
        return await c.QueryAsync<Slot>(@"
            SELECT slot_start, to_char(slot_start AT TIME ZONE 'Europe/Kyiv', 'HH24:MI') AS label
              FROM vet.fn_vet_free_slots(@vetId, @day::date, 30, @roomId::smallint)",
            new { vetId, day = day.Date, roomId });
    }

    /// <summary>Виклик збереженої процедури vet.sp_book_appointment з INOUT-параметром.</summary>
    public async Task<int> BookAsync(BookingForm f)
    {
        await using var c = Open();
        await using var cmd = new NpgsqlCommand(
            "CALL vet.sp_book_appointment($1, $2, $3, $4, $5, $6, NULL)", c);
        cmd.Parameters.AddWithValue(f.PetId);
        cmd.Parameters.AddWithValue(f.VetId);
        cmd.Parameters.AddWithValue(f.RoomId);
        cmd.Parameters.AddWithValue(DateTime.SpecifyKind(f.SlotStart!.Value, DateTimeKind.Utc));
        cmd.Parameters.AddWithValue(f.Duration);
        cmd.Parameters.AddWithValue(f.Reason);
        var id = await cmd.ExecuteScalarAsync();          // CALL повертає рядок з INOUT-параметрами
        return Convert.ToInt32(id);
    }

    public async Task CancelAsync(int id, string? note)
    {
        await using var c = Open();
        await c.ExecuteAsync("CALL vet.sp_cancel_appointment(@id, @note)", new { id, note });
    }

    public async Task<CompleteForm?> GetCompleteFormAsync(int id)
    {
        await using var c = Open();
        return await c.QuerySingleOrDefaultAsync<CompleteForm>(@"
            SELECT appointment_id, patient, reason FROM vet.v_schedule WHERE appointment_id = @id", new { id });
    }

    public async Task CompleteAsync(CompleteForm f)
    {
        await using var c = Open();
        await c.ExecuteAsync(@"
            CALL vet.sp_complete_appointment(@AppointmentId, @Diagnosis, @ServiceIds,
                 @WeightKg, @TemperatureC, @Anamnesis, @Treatment, @Recommendations)",
            new
            {
                f.AppointmentId, f.Diagnosis, ServiceIds = f.ServiceIds.ToArray(),
                f.WeightKg, f.TemperatureC, f.Anamnesis, f.Treatment, f.Recommendations
            });
    }

    public async Task<int> MarkNoShowsAsync()
    {
        await using var c = Open();
        return await c.ExecuteScalarAsync<int>("CALL vet.sp_mark_no_shows(0)");
    }

    // ===================== Фінанси =====================
    public async Task<IEnumerable<Debtor>> GetDebtorsAsync()
    {
        await using var c = Open();
        return await c.QueryAsync<Debtor>("SELECT * FROM vet.v_debtors");
    }

    public async Task<IEnumerable<UnpaidAppointment>> GetUnpaidAsync(int ownerId)
    {
        await using var c = Open();
        return await c.QueryAsync<UnpaidAppointment>(@"
            SELECT b.appointment_id, b.starts_at AT TIME ZONE 'Europe/Kyiv' AS visit_date, p.name AS pet_name,
                   b.charged, b.paid, b.debt
              FROM vet.v_appointment_balance b JOIN vet.pets p USING (pet_id)
             WHERE b.owner_id = @ownerId AND b.debt > 0 ORDER BY b.starts_at", new { ownerId });
    }

    public async Task PayAsync(PaymentForm f)
    {
        await using var c = Open();
        await c.ExecuteAsync(@"
            INSERT INTO vet.payments (appointment_id, amount, method)
            VALUES (@AppointmentId, @Amount, @Method::vet.payment_method_t)", f);
    }

    // ===================== Звіти =====================
    public async Task<IEnumerable<MonthRevenue>> GetMonthlyRevenueAsync()
    {
        await using var c = Open();
        return await c.QueryAsync<MonthRevenue>(@"
            SELECT month, sum(revenue) AS revenue, max(visits) AS visits
              FROM vet.mv_monthly_revenue
             WHERE month >= date_trunc('month', current_date) - interval '11 months'
             GROUP BY month ORDER BY month");
    }

    public async Task<IEnumerable<CategoryRevenue>> GetCategoryRevenueAsync()
    {
        await using var c = Open();
        return await c.QueryAsync<CategoryRevenue>(@"
            SELECT category, sum(revenue) AS revenue FROM vet.mv_monthly_revenue
             WHERE month >= date_trunc('year', current_date)
             GROUP BY category ORDER BY revenue DESC");
    }

    public async Task<IEnumerable<VetLoad>> GetVetLoadAsync()
    {
        await using var c = Open();
        return await c.QueryAsync<VetLoad>("SELECT * FROM vet.v_vet_load_month ORDER BY completed DESC");
    }

    public async Task RefreshRevenueAsync()
    {
        await using var c = Open();
        await c.ExecuteAsync("CALL vet.sp_refresh_reports()");
    }
}
