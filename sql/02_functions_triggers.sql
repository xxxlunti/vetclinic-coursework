-- =====================================================================
--  Файл 02_functions_triggers.sql — функції, збережені процедури, тригери
--
--  Правило безпеки: кожна функція/процедура з SECURITY DEFINER має
--  SET search_path = pg_catalog, pg_temp, а всі об'єкти в ній
--  кваліфіковані схемою (vet.…, public.crypt). Тоді користувач не може
--  підмінити таблицю чи функцію власним об'єктом через search_path.
--  Перевіряє тест T-SEC у 07_tests.sql.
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

-- 1.4 Вільні слоти лікаря на дату.
--     Робочий час береться з графіка лікаря (vet.vet_schedules), а не з коду.
--     Слот зайнятий, якщо перетинається з прийомом лікаря АБО (якщо задано
--     p_room_id) з прийомом у цьому кабінеті. Враховуються ті самі стани,
--     що й в обмеженнях EXCLUDE: заплановано, триває, завершено.
CREATE OR REPLACE FUNCTION vet.fn_vet_free_slots(
    p_vet_id   integer,
    p_day      date,
    p_slot_min integer  DEFAULT 30,
    p_room_id  smallint DEFAULT NULL,
    p_after    timestamptz DEFAULT now())     -- слоти, що починаються пізніше цього моменту
RETURNS TABLE (slot_start timestamptz, slot_end timestamptz)
LANGUAGE sql STABLE
AS $$
    WITH work AS (
        SELECT (p_day + ws.work_from) AT TIME ZONE 'Europe/Kyiv' AS w_from,
               (p_day + ws.work_to)   AT TIME ZONE 'Europe/Kyiv' AS w_to
          FROM vet.vet_schedules ws
          JOIN vet.veterinarians v USING (vet_id)
         WHERE ws.vet_id = p_vet_id
           AND v.is_active
           AND ws.isodow = extract(isodow FROM p_day)
    ),
    slots AS (
        SELECT gs AS s, gs + make_interval(mins => p_slot_min) AS e
          FROM work,
               generate_series(work.w_from,
                               work.w_to - make_interval(mins => p_slot_min),
                               make_interval(mins => p_slot_min)) AS gs
    )
    SELECT s, e
      FROM slots
     WHERE s > p_after
       AND NOT EXISTS (
            SELECT 1 FROM vet.appointments a
             WHERE (a.vet_id = p_vet_id OR a.room_id = p_room_id)
               AND a.status IN ('заплановано', 'триває', 'завершено')
               AND tstzrange(a.starts_at, a.ends_at) && tstzrange(slots.s, slots.e))
     ORDER BY s;
$$;
COMMENT ON FUNCTION vet.fn_vet_free_slots(integer, date, integer, smallint, timestamptz)
    IS 'Вільні слоти лікаря на дату з урахуванням графіка, кабінету і всіх активних/завершених прийомів';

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

-- 1.6 Пошук власника за фрагментом ПІБ, телефону або клички тварини.
--     Кожна умова — окремий підзапит по одній таблиці, щоб планувальник
--     міг використати триграмні GIN-індекси (pg_trgm) замість Seq Scan.
CREATE OR REPLACE FUNCTION vet.fn_search_owner(p_text text)
RETURNS TABLE (owner_id integer, full_name text, phone varchar, pets text)
LANGUAGE sql STABLE
AS $$
    WITH hits AS (
        SELECT o.owner_id FROM vet.owners o WHERE o.last_name  ILIKE '%' || p_text || '%'
        UNION
        SELECT o.owner_id FROM vet.owners o WHERE o.first_name ILIKE '%' || p_text || '%'
        UNION
        SELECT o.owner_id FROM vet.owners o WHERE o.phone      LIKE  '%' || p_text || '%'
        UNION
        SELECT p.owner_id FROM vet.pets   p WHERE p.name       ILIKE '%' || p_text || '%'
    )
    SELECT o.owner_id,
           concat_ws(' ', o.last_name, o.first_name, o.middle_name),
           o.phone,
           (SELECT string_agg(p.name, ', ' ORDER BY p.name) FROM vet.pets p WHERE p.owner_id = o.owner_id)
      FROM hits h
      JOIN vet.owners o USING (owner_id)
     ORDER BY 2;
$$;

-- 1.7 Хто виконує зміну — для журналу аудиту.
--     Якщо підключився обліковий запис веб-застосунку (vet_app), реальний
--     користувач передається застосунком у параметрі сеансу vet.app_user
--     (див. DbSession.cs). Іншим логінам цей параметр не довіряємо, щоб
--     його не можна було підробити з psql.
CREATE OR REPLACE FUNCTION vet.fn_current_actor()
RETURNS text
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
AS $$
    SELECT CASE
        WHEN session_user = 'vet_app'
             AND nullif(current_setting('vet.app_user', true), '') IS NOT NULL
        THEN current_setting('vet.app_user', true) || ' (через vet_app)'
        ELSE session_user::text
    END;
$$;
COMMENT ON FUNCTION vet.fn_current_actor() IS 'Реальний автор зміни: користувач застосунку або логін БД';

-- 1.8 Рух складу: єдина точка зміни stock_qty.
--     Викликається лише з тригерів (SECURITY DEFINER); EXECUTE для PUBLIC
--     відкликано в 04_roles.sql, а прямого права UPDATE (stock_qty) не має ніхто,
--     тому залишок змінюється лише через надходження і призначення.
CREATE OR REPLACE FUNCTION vet.fn_stock_move(p_medication_id integer, p_delta numeric, p_what text)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_new numeric;
    v_old numeric;
BEGIN
    IF p_delta = 0 THEN
        RETURN NULL;
    END IF;
    UPDATE vet.medications
       SET stock_qty = stock_qty + p_delta
     WHERE medication_id = p_medication_id
       AND stock_qty + p_delta >= 0
    RETURNING stock_qty INTO v_new;
    IF NOT FOUND THEN
        SELECT stock_qty INTO v_old FROM vet.medications WHERE medication_id = p_medication_id;
        RAISE EXCEPTION 'Недостатньо препарату № % на складі (%): є %, потрібно %',
            p_medication_id, p_what, v_old, -p_delta
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN v_new;
END;
$$;

-- =====================================================================
--  2. ЗБЕРЕЖЕНІ ПРОЦЕДУРИ (бізнес-операції в транзакції)
--     Зміна стану прийому можлива ЛИШЕ через ці процедури: прямого права
--     UPDATE (status) у реєстратора й лікаря немає (04_roles.sql).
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
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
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

-- 2.2 Початок прийому: заплановано → триває (після цього лікар додає
--     послуги, призначення, вакцинації)
CREATE OR REPLACE PROCEDURE vet.sp_start_appointment(p_appointment_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    UPDATE vet.appointments SET status = 'триває'
     WHERE appointment_id = p_appointment_id AND status = 'заплановано';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Розпочати можна лише запланований прийом (№ %)', p_appointment_id
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
END;
$$;

-- 2.3 Завершення прийому: медичний запис + перелік наданих послуг.
--     Порядок: заплановано → триває → (медзапис, послуги) → завершено.
--     Послуги додаються, поки прийом «триває»; після «завершено» склад
--     прийому заморожено тригером trg_appointment_child_rules.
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
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_appt vet.appointments%ROWTYPE;
BEGIN
    SELECT * INTO v_appt
      FROM vet.appointments WHERE appointment_id = p_appointment_id
       FOR UPDATE;                                  -- блокування рядка від паралельних змін

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Прийом № % не знайдено', p_appointment_id
            USING ERRCODE = 'no_data_found';
    END IF;
    IF v_appt.status NOT IN ('заплановано', 'триває') THEN
        RAISE EXCEPTION 'Прийом № % має стан «%» і не може бути завершений', p_appointment_id, v_appt.status
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    IF v_appt.starts_at > now() THEN
        RAISE EXCEPTION 'Прийом № % ще не розпочався (початок %), завершити його неможливо',
            p_appointment_id, to_char(v_appt.starts_at AT TIME ZONE 'Europe/Kyiv', 'DD.MM.YYYY HH24:MI')
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;

    IF v_appt.status = 'заплановано' THEN
        UPDATE vet.appointments SET status = 'триває' WHERE appointment_id = p_appointment_id;
    END IF;

    INSERT INTO vet.medical_records
           (appointment_id, weight_kg, temperature_c, anamnesis, diagnosis, treatment, recommendations)
    VALUES (p_appointment_id, p_weight_kg, p_temperature_c, p_anamnesis, p_diagnosis, p_treatment, p_recommendations)
    ON CONFLICT (appointment_id) DO UPDATE                -- лікар міг почати запис раніше
       SET weight_kg = EXCLUDED.weight_kg, temperature_c = EXCLUDED.temperature_c,
           anamnesis = EXCLUDED.anamnesis, diagnosis = EXCLUDED.diagnosis,
           treatment = EXCLUDED.treatment, recommendations = EXCLUDED.recommendations;

    INSERT INTO vet.appointment_services (appointment_id, service_id)
    SELECT DISTINCT p_appointment_id, s FROM unnest(p_service_ids) s
    ON CONFLICT DO NOTHING;

    UPDATE vet.appointments SET status = 'завершено' WHERE appointment_id = p_appointment_id;
END;
$$;

-- 2.4 Скасування прийому
CREATE OR REPLACE PROCEDURE vet.sp_cancel_appointment(p_appointment_id integer, p_note text DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    UPDATE vet.appointments
       SET status = 'скасовано',
           reason = left(reason || coalesce(' [скасовано: ' || p_note || ']', ''), 300)
     WHERE appointment_id = p_appointment_id
       AND status = 'заплановано';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Скасувати можна лише запланований прийом (№ %)', p_appointment_id
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
END;
$$;

-- 2.5 Позначити неявки: усі заплановані прийоми, час яких минув
CREATE OR REPLACE PROCEDURE vet.sp_mark_no_shows(INOUT p_count integer DEFAULT 0)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    UPDATE vet.appointments
       SET status = 'неявка'
     WHERE status = 'заплановано' AND ends_at < now();
    GET DIAGNOSTICS p_count = ROW_COUNT;
END;
$$;

-- 2.6 Вхід у веб-застосунок: перевірка пароля (bcrypt).
--     Ролі застосунку не мають доступу до таблиці app_users (хешів паролів),
--     лише EXECUTE на цю функцію.
CREATE OR REPLACE FUNCTION vet.fn_app_login(p_login text, p_password text)
RETURNS TABLE (user_id integer, login varchar, full_name varchar, app_role varchar, vet_id integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    RETURN QUERY
    UPDATE vet.app_users u
       SET last_login_at = now()
     WHERE u.login = lower(p_login)
       AND u.is_active
       AND u.password_hash = public.crypt(p_password, u.password_hash)
    RETURNING u.user_id, u.login, u.full_name, u.app_role, u.vet_id;
END;
$$;
COMMENT ON FUNCTION vet.fn_app_login(text, text) IS 'Перевірка логіна/пароля користувача застосунку';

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

-- 3.2 Універсальний аудит змін (стара/нова версія рядка у JSONB).
--     SECURITY DEFINER — щоб писати в audit_log, на який у користувачів
--     немає права INSERT; SET search_path — захист від підміни об'єктів.
--     TG_ARGV[0] — назва стовпця первинного ключа
CREATE OR REPLACE FUNCTION vet.trg_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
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
            v_old, v_new, vet.fn_current_actor());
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
CREATE OR REPLACE TRIGGER t_receipts_audit AFTER UPDATE OR DELETE ON vet.stock_receipts
    FOR EACH ROW EXECUTE FUNCTION vet.trg_audit('receipt_id');

-- 3.3 Бізнес-правила прийому: допустимі переходи стану, фінальний стан
--     незмінний, робочий час — за графіком лікаря (vet.vet_schedules).
--
--     Граф станів:   заплановано → триває → завершено
--                    заплановано → скасовано | неявка
--     «завершено» можна встановити лише за наявності медичного запису і
--     лише після часу початку — тобто фактично тільки процедурою
--     sp_complete_appointment.
CREATE OR REPLACE FUNCTION vet.trg_appointment_rules()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_day  date := (NEW.starts_at AT TIME ZONE 'Europe/Kyiv')::date;
    v_from time;
    v_to   time;
BEGIN
    IF TG_OP = 'INSERT' AND NEW.status <> 'заплановано' THEN
        RAISE EXCEPTION 'Новий прийом створюється лише зі станом «заплановано» (отримано «%»)', NEW.status
            USING ERRCODE = 'check_violation';
    END IF;

    IF TG_OP = 'UPDATE' THEN
        -- а) прийом у кінцевому стані не змінюється взагалі (крім службового updated_at)
        IF OLD.status IN ('завершено', 'скасовано', 'неявка') THEN
            IF (to_jsonb(NEW) - 'updated_at') IS DISTINCT FROM (to_jsonb(OLD) - 'updated_at') THEN
                RAISE EXCEPTION 'Прийом № % уже має кінцевий стан «%», зміни заборонено',
                    OLD.appointment_id, OLD.status
                    USING ERRCODE = 'object_not_in_prerequisite_state';
            END IF;
            RETURN NEW;
        END IF;

        -- б) допустимі переходи стану
        IF NEW.status IS DISTINCT FROM OLD.status THEN
            IF NOT ((OLD.status = 'заплановано' AND NEW.status IN ('триває', 'скасовано', 'неявка'))
                 OR (OLD.status = 'триває'      AND NEW.status = 'завершено')) THEN
                RAISE EXCEPTION 'Недопустимий перехід стану прийому № %: «%» → «%»',
                    OLD.appointment_id, OLD.status, NEW.status
                    USING ERRCODE = 'object_not_in_prerequisite_state';
            END IF;
            IF NEW.status IN ('триває', 'завершено', 'неявка') AND NEW.starts_at > now() THEN
                RAISE EXCEPTION 'Прийом № % ще не розпочався (початок %), стан «%» неможливий',
                    OLD.appointment_id,
                    to_char(NEW.starts_at AT TIME ZONE 'Europe/Kyiv', 'DD.MM.YYYY HH24:MI'), NEW.status
                    USING ERRCODE = 'object_not_in_prerequisite_state';
            END IF;
            IF NEW.status = 'завершено' AND NOT EXISTS
               (SELECT 1 FROM vet.medical_records WHERE appointment_id = NEW.appointment_id) THEN
                RAISE EXCEPTION 'Прийом № % не можна завершити без медичного запису — використовуйте vet.sp_complete_appointment',
                    OLD.appointment_id
                    USING ERRCODE = 'object_not_in_prerequisite_state';
            END IF;
        END IF;

        -- в) прийом, що вже триває, не переносять і не передають іншому лікарю/пацієнту
        IF OLD.status = 'триває'
           AND (NEW.starts_at, NEW.ends_at, NEW.vet_id, NEW.pet_id, NEW.room_id)
               IS DISTINCT FROM (OLD.starts_at, OLD.ends_at, OLD.vet_id, OLD.pet_id, OLD.room_id) THEN
            RAISE EXCEPTION 'Прийом № % уже триває: змінювати час, лікаря, пацієнта чи кабінет не можна',
                OLD.appointment_id
                USING ERRCODE = 'object_not_in_prerequisite_state';
        END IF;
    END IF;

    -- г) перевірки при створенні запису або перенесенні часу / зміні лікаря чи пацієнта
    IF TG_OP = 'INSERT'
       OR (NEW.starts_at, NEW.ends_at, NEW.vet_id, NEW.pet_id)
          IS DISTINCT FROM (OLD.starts_at, OLD.ends_at, OLD.vet_id, OLD.pet_id) THEN

        IF NOT (SELECT is_active FROM vet.veterinarians WHERE vet_id = NEW.vet_id) THEN
            RAISE EXCEPTION 'Лікар № % не працює в клініці', NEW.vet_id;
        END IF;

        SELECT work_from, work_to INTO v_from, v_to
          FROM vet.vet_schedules
         WHERE vet_id = NEW.vet_id AND isodow = extract(isodow FROM v_day);
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Лікар № % не працює в цей день (%) за графіком', NEW.vet_id, to_char(v_day, 'DD.MM.YYYY')
                USING ERRCODE = 'check_violation';
        END IF;
        IF (NEW.starts_at AT TIME ZONE 'Europe/Kyiv')::time < v_from
           OR NEW.ends_at > (v_day + v_to) AT TIME ZONE 'Europe/Kyiv' THEN
            RAISE EXCEPTION 'Прийом має бути в межах графіка лікаря на цей день: %–%',
                to_char(v_from, 'HH24:MI'), to_char(v_to, 'HH24:MI')
                USING ERRCODE = 'check_violation';
        END IF;

        IF EXISTS (SELECT 1 FROM vet.pets
                    WHERE pet_id = NEW.pet_id
                      AND death_date <= v_day) THEN
            RAISE EXCEPTION 'Тварина № % позначена як померла, запис неможливий', NEW.pet_id;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_appt_rules BEFORE INSERT OR UPDATE ON vet.appointments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_rules();

-- 3.3а Завершений прийом не можна видалити (на нього посилаються оплати,
--      медзапис, послуги — історія має зберігатися)
CREATE OR REPLACE FUNCTION vet.trg_appointment_no_delete()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.status IN ('завершено', 'триває') THEN
        RAISE EXCEPTION 'Прийом № % має стан «%» і не може бути видалений', OLD.appointment_id, OLD.status
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
    RETURN OLD;
END;
$$;

CREATE OR REPLACE TRIGGER t_appt_no_delete BEFORE DELETE ON vet.appointments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_no_delete();

-- 3.4 Склад прийому (медзапис, послуги, призначення, вакцинації в межах
--     прийому) змінюється ЛИШЕ поки прийом «триває». До завершеного,
--     оплаченого, скасованого прийому нічого додати чи змінити не можна.
--     FOR SHARE: якщо паралельно йде завершення прийому (FOR UPDATE у
--     sp_complete_appointment), зміна дочекається його і побачить новий стан.
--     SECURITY DEFINER потрібен, бо FOR SHARE вимагає права UPDATE на
--     appointments, якого в лікаря немає.
CREATE OR REPLACE FUNCTION vet.trg_appointment_child_rules()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_ids    integer[];
    v_id     integer;
    v_status vet.appointment_status_t;
BEGIN
    v_ids := CASE TG_OP
                 WHEN 'INSERT' THEN ARRAY[NEW.appointment_id]
                 WHEN 'DELETE' THEN ARRAY[OLD.appointment_id]
                 ELSE ARRAY[OLD.appointment_id, NEW.appointment_id] END;
    FOREACH v_id IN ARRAY v_ids LOOP
        CONTINUE WHEN v_id IS NULL;                   -- вакцинація поза прийомом
        SELECT status INTO v_status
          FROM vet.appointments WHERE appointment_id = v_id
           FOR SHARE;
        CONTINUE WHEN NOT FOUND;                      -- прийом видаляється каскадно
        IF v_status <> 'триває' THEN
            RAISE EXCEPTION 'Прийом № % має стан «%»: змінювати % можна лише під час прийому (стан «триває»)',
                v_id, v_status, TG_TABLE_NAME
                USING ERRCODE = 'object_not_in_prerequisite_state';
        END IF;
    END LOOP;
    RETURN coalesce(NEW, OLD);
END;
$$;

-- назви з префіксом t_a_… — тригери BEFORE виконуються в алфавітному порядку,
-- тож перевірка стану спрацьовує раніше за списання зі складу
CREATE OR REPLACE TRIGGER t_a_mr_state BEFORE INSERT ON vet.medical_records
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_child_rules();
CREATE OR REPLACE TRIGGER t_a_apps_state BEFORE INSERT OR UPDATE OR DELETE ON vet.appointment_services
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_child_rules();
CREATE OR REPLACE TRIGGER t_a_presc_state BEFORE INSERT OR UPDATE OR DELETE ON vet.prescriptions
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_child_rules();
CREATE OR REPLACE TRIGGER t_a_vacc_state BEFORE INSERT OR UPDATE OR DELETE ON vet.vaccinations
    FOR EACH ROW EXECUTE FUNCTION vet.trg_appointment_child_rules();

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

-- 3.6 Призначення препарату: ціна + рух складу на INSERT, UPDATE і DELETE.
--     UPDATE: повертаємо стару кількість старого препарату і списуємо нову
--     кількість нового (препарат теж міг змінитися).
CREATE OR REPLACE FUNCTION vet.trg_prescription_stock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM vet.fn_stock_move(OLD.medication_id, OLD.quantity, 'повернення з призначення');
        RETURN OLD;
    END IF;

    IF NEW.unit_price IS NULL THEN
        SELECT price INTO NEW.unit_price FROM vet.medications WHERE medication_id = NEW.medication_id;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF (NEW.medication_id, NEW.quantity) IS NOT DISTINCT FROM (OLD.medication_id, OLD.quantity) THEN
            RETURN NEW;
        END IF;
        PERFORM vet.fn_stock_move(OLD.medication_id, OLD.quantity, 'зміна призначення');
    END IF;
    PERFORM vet.fn_stock_move(NEW.medication_id, -NEW.quantity, 'призначення');
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_presc_stock BEFORE INSERT OR UPDATE ON vet.prescriptions
    FOR EACH ROW EXECUTE FUNCTION vet.trg_prescription_stock();
CREATE OR REPLACE TRIGGER t_presc_stock_del AFTER DELETE ON vet.prescriptions
    FOR EACH ROW EXECUTE FUNCTION vet.trg_prescription_stock();

-- 3.6а Надходження на склад: INSERT додає, UPDATE коригує, DELETE віднімає
--      (не можна видалити накладну, якщо препарат уже витрачено — залишок
--      став би від'ємним)
CREATE OR REPLACE FUNCTION vet.trg_stock_receipt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        PERFORM vet.fn_stock_move(OLD.medication_id, -OLD.quantity, 'сторнування надходження');
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        PERFORM vet.fn_stock_move(NEW.medication_id, NEW.quantity, 'надходження');
    END IF;
    RETURN coalesce(NEW, OLD);
END;
$$;

CREATE OR REPLACE TRIGGER t_receipt_stock AFTER INSERT OR UPDATE OR DELETE ON vet.stock_receipts
    FOR EACH ROW EXECUTE FUNCTION vet.trg_stock_receipt();

-- 3.7 Вакцинація: препарат — вакцина; дата ревакцинації; облік дози.
--     Склад рухають лише надходження та призначення (єдине джерело руху).
--     • Вакцинація на прийомі: дата = дата прийому, а доза вакцини має бути
--       оформлена призначенням цього прийому (воно списує дозу зі складу і
--       потрапляє в рахунок). Тварину й лікаря звіряє складений FK.
--     • Вакцинація без прийому (appointment_id IS NULL) — запис про щеплення,
--       зроблене деінде (за ветпаспортом), склад не змінює.
--     Раніше доза списувалась двічі (призначенням і вакцинацією), а видалення
--     вакцинації залишок не повертало — тепер обидві проблеми усунено.
CREATE OR REPLACE FUNCTION vet.trg_vaccination_rules()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    v_med  vet.medications%ROWTYPE;
    v_day  date;
BEGIN
    SELECT * INTO v_med FROM vet.medications WHERE medication_id = NEW.medication_id;
    IF NOT v_med.is_vaccine THEN
        RAISE EXCEPTION 'Препарат «%» не є вакциною', v_med.name
            USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.appointment_id IS NOT NULL THEN
        SELECT (starts_at AT TIME ZONE 'Europe/Kyiv')::date INTO v_day
          FROM vet.appointments WHERE appointment_id = NEW.appointment_id;
        IF NEW.vaccinated_on <> v_day THEN
            RAISE EXCEPTION 'Дата вакцинації (%) не збігається з датою прийому № % (%)',
                NEW.vaccinated_on, NEW.appointment_id, v_day
                USING ERRCODE = 'check_violation';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM vet.prescriptions
                        WHERE appointment_id = NEW.appointment_id
                          AND medication_id  = NEW.medication_id) THEN
            RAISE EXCEPTION 'Вакцину «%» не оформлено призначенням у прийомі № % (доза не списана зі складу)',
                v_med.name, NEW.appointment_id
                USING ERRCODE = 'check_violation';
        END IF;
    END IF;

    IF TG_OP = 'INSERT' AND NEW.next_due_on IS NULL AND v_med.revaccination_days IS NOT NULL THEN
        NEW.next_due_on := NEW.vaccinated_on + v_med.revaccination_days;
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_vacc_rules BEFORE INSERT OR UPDATE ON vet.vaccinations
    FOR EACH ROW EXECUTE FUNCTION vet.trg_vaccination_rules();

-- 3.7а Не можна видалити призначення вакцини, якщо за ним уже записана вакцинація
CREATE OR REPLACE FUNCTION vet.trg_prescription_vaccine_guard()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (TG_OP = 'DELETE' OR NEW.medication_id <> OLD.medication_id)
       AND EXISTS (SELECT 1 FROM vet.vaccinations
                    WHERE appointment_id = OLD.appointment_id
                      AND medication_id  = OLD.medication_id)
       AND NOT EXISTS (SELECT 1 FROM vet.prescriptions
                        WHERE appointment_id = OLD.appointment_id
                          AND medication_id  = OLD.medication_id
                          AND prescription_id <> OLD.prescription_id) THEN
        RAISE EXCEPTION 'Спочатку видаліть вакцинацію, оформлену за цим призначенням'
            USING ERRCODE = 'foreign_key_violation';
    END IF;
    RETURN coalesce(NEW, OLD);
END;
$$;

CREATE OR REPLACE TRIGGER t_b_presc_vacc_guard BEFORE UPDATE OR DELETE ON vet.prescriptions
    FOR EACH ROW EXECUTE FUNCTION vet.trg_prescription_vaccine_guard();

-- 3.8 Оплата: не можна платити за незавершений прийом і переплачувати.
--     FOR UPDATE серіалізує дві одночасні оплати одного прийому: друга
--     чекає на COMMIT першої і бачить уже внесену суму.
CREATE OR REPLACE FUNCTION vet.trg_payment_rules()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_total  numeric;
    v_paid   numeric;
    v_status vet.appointment_status_t;
BEGIN
    SELECT status INTO v_status FROM vet.appointments
     WHERE appointment_id = NEW.appointment_id FOR UPDATE;
    IF v_status <> 'завершено' THEN
        RAISE EXCEPTION 'Оплата можлива лише за завершений прийом (стан: %)', v_status
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;

    v_total := vet.fn_appointment_total(NEW.appointment_id);
    SELECT coalesce(sum(amount), 0) INTO v_paid FROM vet.payments
     WHERE appointment_id = NEW.appointment_id
       AND payment_id IS DISTINCT FROM NEW.payment_id;

    IF v_paid + NEW.amount > v_total THEN
        RAISE EXCEPTION 'Переплата: до сплати % грн, уже сплачено % грн, внесок % грн',
            v_total, v_paid, NEW.amount
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE TRIGGER t_payment_rules BEFORE INSERT OR UPDATE ON vet.payments
    FOR EACH ROW EXECUTE FUNCTION vet.trg_payment_rules();
