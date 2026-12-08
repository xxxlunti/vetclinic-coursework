-- =====================================================================
--  Файл 02_functions_triggers.sql — функції, збережені процедури, тригери
-- =====================================================================
SET search_path TO vet, public;

-- =====================================================================
--  1. ДОПОМІЖНІ ФУНКЦІЇ
-- =====================================================================

-- 1.1 Вік тварини у зручному для людини вигляді: «3 р. 4 міс.»
CREATE OR REPLACE FUNCTION vet.fn_pet_age(p_birth date, p_on date DEFAULT current_date)
RETURNS text
LANGUAGE sql IMMUTABLE
AS $$
    SELECT CASE
        WHEN p_birth IS NULL THEN 'невідомо'
        ELSE concat_ws(' ',
                 NULLIF(extract(year  FROM age(p_on, p_birth))::int, 0) || ' р.',
                 NULLIF(extract(month FROM age(p_on, p_birth))::int, 0) || ' міс.',
                 CASE WHEN age(p_on, p_birth) < interval '1 month'
                      THEN extract(day FROM age(p_on, p_birth))::int || ' дн.' END)
    END;
$$;
COMMENT ON FUNCTION vet.fn_pet_age(date, date) IS 'Вік тварини текстом';

-- 1.2 Загальна вартість прийому (послуги + препарати)
CREATE OR REPLACE FUNCTION vet.fn_appointment_total(p_appointment_id integer)
RETURNS numeric
LANGUAGE sql STABLE
AS $$
    SELECT round(
           coalesce((SELECT sum(quantity * unit_price)
                       FROM vet.appointment_services
                      WHERE appointment_id = p_appointment_id), 0)
         + coalesce((SELECT sum(quantity * unit_price)
                       FROM vet.prescriptions
                      WHERE appointment_id = p_appointment_id), 0), 2);
$$;
COMMENT ON FUNCTION vet.fn_appointment_total(integer) IS 'Сума до сплати за прийом';

-- 1.3 Скільки вже сплачено за прийом
CREATE OR REPLACE FUNCTION vet.fn_appointment_paid(p_appointment_id integer)
RETURNS numeric
LANGUAGE sql STABLE
AS $$
    SELECT coalesce(sum(amount), 0) FROM vet.payments WHERE appointment_id = p_appointment_id;
$$;

-- 1.4 Вільні слоти лікаря на певну дату (робочий день 08:00–20:00)
CREATE OR REPLACE FUNCTION vet.fn_vet_free_slots(
    p_vet_id   integer,
    p_day      date,
    p_slot_min integer DEFAULT 30)
RETURNS TABLE (slot_start timestamptz, slot_end timestamptz)
LANGUAGE sql STABLE
AS $$
    WITH slots AS (
        SELECT gs AS s, gs + make_interval(mins => p_slot_min) AS e
          FROM generate_series(
                 (p_day + time '08:00') AT TIME ZONE 'Europe/Kyiv',
                 (p_day + time '20:00') AT TIME ZONE 'Europe/Kyiv' - make_interval(mins => p_slot_min),
                 make_interval(mins => p_slot_min)) AS gs
    )
    SELECT s, e
      FROM slots
     WHERE s > now()
       AND NOT EXISTS (
            SELECT 1 FROM vet.appointments a
             WHERE a.vet_id = p_vet_id
               AND a.status IN ('заплановано', 'триває')
               AND tstzrange(a.starts_at, a.ends_at) && tstzrange(slots.s, slots.e))
     ORDER BY s;
$$;
COMMENT ON FUNCTION vet.fn_vet_free_slots(integer, date, integer) IS 'Вільні часові слоти лікаря на дату';

-- 1.5 Медична історія тварини (табличне значення)
CREATE OR REPLACE FUNCTION vet.fn_pet_history(p_pet_id integer)
RETURNS TABLE (
    visit_date  timestamptz,
    doctor      text,
    reason      varchar,
    diagnosis   varchar,
    treatment   text,
    weight_kg   numeric,
    total_uah   numeric)
LANGUAGE sql STABLE
AS $$
    SELECT a.starts_at,
           v.last_name || ' ' || left(v.first_name, 1) || '.',
           a.reason,
           mr.diagnosis,
           mr.treatment,
           mr.weight_kg,
           vet.fn_appointment_total(a.appointment_id)
      FROM vet.appointments a
      JOIN vet.veterinarians v USING (vet_id)
      LEFT JOIN vet.medical_records mr USING (appointment_id)
     WHERE a.pet_id = p_pet_id
       AND a.status = 'завершено'
     ORDER BY a.starts_at DESC;
$$;

-- 1.6 Пошук власника за фрагментом ПІБ, телефону або клички тварини
CREATE OR REPLACE FUNCTION vet.fn_search_owner(p_text text)
RETURNS TABLE (owner_id integer, full_name text, phone varchar, pets text)
LANGUAGE sql STABLE
AS $$
    SELECT o.owner_id,
           concat_ws(' ', o.last_name, o.first_name, o.middle_name),
           o.phone,
           string_agg(p.name, ', ' ORDER BY p.name)
      FROM vet.owners o
      LEFT JOIN vet.pets p ON p.owner_id = o.owner_id
     WHERE o.last_name ILIKE '%' || p_text || '%'
        OR o.first_name ILIKE '%' || p_text || '%'
        OR o.phone LIKE '%' || p_text || '%'
        OR p.name ILIKE '%' || p_text || '%'
     GROUP BY o.owner_id
     ORDER BY 2;
$$;

-- =====================================================================
--  2. ЗБЕРЕЖЕНІ ПРОЦЕДУРИ (бізнес-операції в транзакції)
-- =====================================================================

-- 2.1 Запис тварини на прийом
CREATE OR REPLACE PROCEDURE vet.sp_book_appointment(
    p_pet_id       integer,
    p_vet_id       integer,
    p_room_id      smallint,
    p_starts_at    timestamptz,
    p_duration_min integer,
    p_reason       varchar,
    INOUT p_appointment_id integer DEFAULT NULL)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_starts_at < now() THEN
        RAISE EXCEPTION 'Неможливо записати на прийом у минулому (%).', p_starts_at
            USING ERRCODE = 'check_violation';
    END IF;

    INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
    VALUES (p_pet_id, p_vet_id, p_room_id, p_starts_at,
            p_starts_at + make_interval(mins => p_duration_min), p_reason)
    RETURNING appointment_id INTO p_appointment_id;

    RAISE NOTICE 'Створено запис № % на %', p_appointment_id,
        to_char(p_starts_at AT TIME ZONE 'Europe/Kyiv', 'DD.MM.YYYY HH24:MI');
EXCEPTION
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Лікар або кабінет уже зайняті в цей час.'
            USING ERRCODE = 'exclusion_violation',
                  HINT = 'Скористайтеся функцією vet.fn_vet_free_slots() для пошуку вільного часу.';
END;
$$;

-- 2.2 Завершення прийому: медичний запис + перелік наданих послуг
CREATE OR REPLACE PROCEDURE vet.sp_complete_appointment(
    p_appointment_id  integer,
    p_diagnosis       varchar,
    p_service_ids     integer[],
    p_weight_kg       numeric DEFAULT NULL,
    p_temperature_c   numeric DEFAULT NULL,
    p_anamnesis       text    DEFAULT NULL,
    p_treatment       text    DEFAULT NULL,
    p_recommendations text    DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status vet.appointment_status_t;
BEGIN
    SELECT status INTO v_status
      FROM vet.appointments WHERE appointment_id = p_appointment_id
       FOR UPDATE;                                  -- блокування рядка від паралельних змін

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Прийом № % не знайдено', p_appointment_id;
    END IF;
    IF v_status NOT IN ('заплановано', 'триває') THEN
        RAISE EXCEPTION 'Прийом № % має стан «%» і не може бути завершений', p_appointment_id, v_status;
    END IF;

    UPDATE vet.appointments SET status = 'завершено' WHERE appointment_id = p_appointment_id;

    INSERT INTO vet.medical_records
           (appointment_id, weight_kg, temperature_c, anamnesis, diagnosis, treatment, recommendations)
    VALUES (p_appointment_id, p_weight_kg, p_temperature_c, p_anamnesis, p_diagnosis, p_treatment, p_recommendations);

    INSERT INTO vet.appointment_services (appointment_id, service_id)
    SELECT p_appointment_id, unnest(p_service_ids);
END;
$$;

-- 2.3 Скасування прийому
CREATE OR REPLACE PROCEDURE vet.sp_cancel_appointment(p_appointment_id integer, p_note text DEFAULT NULL)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE vet.appointments
       SET status = 'скасовано',
           reason = left(reason || coalesce(' [скасовано: ' || p_note || ']', ''), 300)
     WHERE appointment_id = p_appointment_id
       AND status = 'заплановано';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Скасувати можна лише запланований прийом (№ %)', p_appointment_id;
    END IF;
END;
$$;

-- 2.4 Позначити неявки: усі заплановані прийоми, час яких минув
CREATE OR REPLACE PROCEDURE vet.sp_mark_no_shows(INOUT p_count integer DEFAULT 0)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE vet.appointments
       SET status = 'неявка'
     WHERE status = 'заплановано' AND ends_at < now();
    GET DIAGNOSTICS p_count = ROW_COUNT;
END;
$$;

-- =====================================================================
--  3. ТРИГЕРНІ ФУНКЦІЇ ТА ТРИГЕРИ
-- =====================================================================

-- 3.1 Автоматичне оновлення поля updated_at
CREATE OR REPLACE FUNCTION vet.trg_set_updated_at()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_owners_updated  BEFORE UPDATE ON vet.owners
    FOR EACH ROW EXECUTE FUNCTION vet.trg_set_updated_at();
CREATE OR REPLACE TRIGGER t_pets_updated    BEFORE UPDATE ON vet.pets
    FOR EACH ROW EXECUTE FUNCTION vet.trg_set_updated_at();
CREATE OR REPLACE TRIGGER t_appt_updated    BEFORE UPDATE ON vet.appointments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_set_updated_at();

-- 3.2 Універсальний аудит змін (стара/нова версія рядка у JSONB)
--     TG_ARGV[0] — назва стовпця первинного ключа
CREATE OR REPLACE FUNCTION vet.trg_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
    v_old jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
    v_new jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
BEGIN
    IF TG_OP = 'UPDATE' AND v_old = v_new THEN
        RETURN NEW;                                  -- нічого не змінилось
    END IF;
    INSERT INTO vet.audit_log (table_name, operation, row_pk, old_data, new_data, changed_by)
    VALUES (TG_TABLE_NAME, left(TG_OP, 1),
            coalesce(v_new, v_old) ->> TG_ARGV[0],
            v_old, v_new, session_user);
    RETURN coalesce(NEW, OLD);
END;
$$;

CREATE OR REPLACE TRIGGER t_owners_audit AFTER INSERT OR UPDATE OR DELETE ON vet.owners
    FOR EACH ROW EXECUTE FUNCTION vet.trg_audit('owner_id');
CREATE OR REPLACE TRIGGER t_pets_audit AFTER INSERT OR UPDATE OR DELETE ON vet.pets
    FOR EACH ROW EXECUTE FUNCTION vet.trg_audit('pet_id');
CREATE OR REPLACE TRIGGER t_appt_audit AFTER UPDATE OR DELETE ON vet.appointments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_audit('appointment_id');
CREATE OR REPLACE TRIGGER t_payments_audit AFTER INSERT OR UPDATE OR DELETE ON vet.payments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_audit('payment_id');
CREATE OR REPLACE TRIGGER t_mr_audit AFTER UPDATE OR DELETE ON vet.medical_records
    FOR EACH ROW EXECUTE FUNCTION vet.trg_audit('appointment_id');

-- 3.3 Бізнес-правила прийому
CREATE OR REPLACE FUNCTION vet.trg_appointment_rules()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_local_start time := (NEW.starts_at AT TIME ZONE 'Europe/Kyiv')::time;
    v_local_end   time := (NEW.ends_at   AT TIME ZONE 'Europe/Kyiv')::time;
BEGIN
    -- а) не можна змінювати прийом, що вже в кінцевому стані
    IF TG_OP = 'UPDATE' AND OLD.status IN ('завершено', 'скасовано', 'неявка')
       AND (NEW.status, NEW.starts_at, NEW.vet_id, NEW.pet_id)
           IS DISTINCT FROM (OLD.status, OLD.starts_at, OLD.vet_id, OLD.pet_id) THEN
        RAISE EXCEPTION 'Прийом № % уже має кінцевий стан «%», зміни заборонено',
            OLD.appointment_id, OLD.status;
    END IF;

    -- б) перевірки при створенні запису або перенесенні часу
    IF TG_OP = 'INSERT' OR NEW.starts_at <> OLD.starts_at OR NEW.vet_id <> OLD.vet_id THEN
        IF v_local_start < time '08:00' OR v_local_end > time '20:00'
           OR (NEW.ends_at AT TIME ZONE 'Europe/Kyiv')::date
              <> (NEW.starts_at AT TIME ZONE 'Europe/Kyiv')::date THEN
            RAISE EXCEPTION 'Прийом має бути в межах робочого часу клініки 08:00–20:00';
        END IF;

        IF EXISTS (SELECT 1 FROM vet.pets
                    WHERE pet_id = NEW.pet_id
                      AND death_date <= (NEW.starts_at AT TIME ZONE 'Europe/Kyiv')::date) THEN
            RAISE EXCEPTION 'Тварина № % позначена як померла, запис неможливий', NEW.pet_id;
        END IF;

        IF NOT (SELECT is_active FROM vet.veterinarians WHERE vet_id = NEW.vet_id) THEN
            RAISE EXCEPTION 'Лікар № % не працює в клініці', NEW.vet_id;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_appt_rules BEFORE INSERT OR UPDATE ON vet.appointments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_rules();

-- 3.4 Медичний запис можна створити лише для прийому, що триває або завершений
CREATE OR REPLACE FUNCTION vet.trg_medical_record_rules()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (SELECT status FROM vet.appointments WHERE appointment_id = NEW.appointment_id)
       NOT IN ('триває', 'завершено') THEN
        RAISE EXCEPTION 'Медичний запис можна внести лише для прийому, що триває або завершений';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_mr_rules BEFORE INSERT ON vet.medical_records
    FOR EACH ROW EXECUTE FUNCTION vet.trg_medical_record_rules();

-- 3.5 Послуга: підставити поточну ціну з прайсу, якщо не вказана
CREATE OR REPLACE FUNCTION vet.trg_service_price()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.unit_price IS NULL THEN
        SELECT price INTO NEW.unit_price FROM vet.services WHERE service_id = NEW.service_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_apps_price BEFORE INSERT ON vet.appointment_services
    FOR EACH ROW EXECUTE FUNCTION vet.trg_service_price();

-- 3.6 Призначення препарату: ціна + списання зі складу (і повернення при видаленні)
CREATE OR REPLACE FUNCTION vet.trg_prescription_stock()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_stock numeric;
BEGIN
    IF TG_OP = 'DELETE' THEN
        UPDATE vet.medications SET stock_qty = stock_qty + OLD.quantity
         WHERE medication_id = OLD.medication_id;
        RETURN OLD;
    END IF;

    SELECT stock_qty, coalesce(NEW.unit_price, price)
      INTO v_stock, NEW.unit_price
      FROM vet.medications WHERE medication_id = NEW.medication_id
       FOR UPDATE;

    IF v_stock < NEW.quantity THEN
        RAISE EXCEPTION 'Недостатньо препарату № % на складі: є %, потрібно %',
            NEW.medication_id, v_stock, NEW.quantity;
    END IF;

    UPDATE vet.medications SET stock_qty = stock_qty - NEW.quantity
     WHERE medication_id = NEW.medication_id;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_presc_stock_ins BEFORE INSERT ON vet.prescriptions
    FOR EACH ROW EXECUTE FUNCTION vet.trg_prescription_stock();
CREATE OR REPLACE TRIGGER t_presc_stock_del AFTER DELETE ON vet.prescriptions
    FOR EACH ROW EXECUTE FUNCTION vet.trg_prescription_stock();

-- 3.6а Надходження на склад збільшує залишок
CREATE OR REPLACE FUNCTION vet.trg_stock_receipt()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE vet.medications SET stock_qty = stock_qty + NEW.quantity
     WHERE medication_id = NEW.medication_id;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_receipt_stock AFTER INSERT ON vet.stock_receipts
    FOR EACH ROW EXECUTE FUNCTION vet.trg_stock_receipt();

-- 3.7 Вакцинація: перевірка, що препарат — вакцина; дата ревакцинації; списання дози
CREATE OR REPLACE FUNCTION vet.trg_vaccination_rules()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_med vet.medications%ROWTYPE;
BEGIN
    SELECT * INTO v_med FROM vet.medications WHERE medication_id = NEW.medication_id FOR UPDATE;
    IF NOT v_med.is_vaccine THEN
        RAISE EXCEPTION 'Препарат «%» не є вакциною', v_med.name;
    END IF;
    IF v_med.stock_qty < 1 THEN
        RAISE EXCEPTION 'Вакцина «%» закінчилась на складі', v_med.name;
    END IF;
    IF NEW.next_due_on IS NULL AND v_med.revaccination_days IS NOT NULL THEN
        NEW.next_due_on := NEW.vaccinated_on + v_med.revaccination_days;
    END IF;
    UPDATE vet.medications SET stock_qty = stock_qty - 1 WHERE medication_id = NEW.medication_id;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_vacc_rules BEFORE INSERT ON vet.vaccinations
    FOR EACH ROW EXECUTE FUNCTION vet.trg_vaccination_rules();

-- 3.8 Оплата: не можна платити за скасований прийом і переплачувати
CREATE OR REPLACE FUNCTION vet.trg_payment_rules()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_total  numeric;
    v_paid   numeric;
    v_status vet.appointment_status_t;
BEGIN
    SELECT status INTO v_status FROM vet.appointments
     WHERE appointment_id = NEW.appointment_id FOR UPDATE;
    IF v_status <> 'завершено' THEN
        RAISE EXCEPTION 'Оплата можлива лише за завершений прийом (стан: %)', v_status;
    END IF;

    v_total := vet.fn_appointment_total(NEW.appointment_id);
    SELECT coalesce(sum(amount), 0) INTO v_paid FROM vet.payments
     WHERE appointment_id = NEW.appointment_id
       AND payment_id IS DISTINCT FROM NEW.payment_id;

    IF v_paid + NEW.amount > v_total THEN
        RAISE EXCEPTION 'Переплата: до сплати % грн, уже сплачено % грн, внесок % грн',
            v_total, v_paid, NEW.amount;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_payment_rules BEFORE INSERT OR UPDATE ON vet.payments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_payment_rules();
