-- =====================================================================
--  Файл 04_roles.sql — ролі та права доступу (принцип мінімальних прав)
--  Виконується суперкористувачем. Паролі — навчальні, змініть їх!
--
--  Схема:
--    vet_readonly  ← vet_registrar, vet_doctor     (групові ролі, NOLOGIN)
--    vet_admin                                      (груповa роль, NOLOGIN)
--    reception, dr_kovalenko, clinic_admin          (люди, що працюють через psql/pgAdmin)
--    vet_app  — обліковий запис веб-застосунку: LOGIN NOINHERIT.
--               Сам по собі не має прав на дані: лише викликає функцію входу.
--               Після входу користувача застосунок виконує SET ROLE у групову
--               роль цього користувача (vet_registrar / vet_doctor / vet_admin),
--               тож кожен запит виконується з правами конкретної посади.
--    vet_backup_ops — власник обгорток для точок відновлення (NOLOGIN).
--    backup_user    — pg_dump / pg_basebackup.
-- =====================================================================

-- Групові ролі (без права входу)
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_readonly')   THEN CREATE ROLE vet_readonly   NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_registrar')  THEN CREATE ROLE vet_registrar  NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_doctor')     THEN CREATE ROLE vet_doctor     NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_admin')      THEN CREATE ROLE vet_admin      NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_backup_ops') THEN CREATE ROLE vet_backup_ops NOLOGIN; END IF;
    -- Користувачі (з правом входу)
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'reception')     THEN CREATE ROLE reception  LOGIN PASSWORD 'Reception#2026'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'dr_kovalenko')  THEN CREATE ROLE dr_kovalenko LOGIN PASSWORD 'Doctor#2026'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'clinic_admin')  THEN CREATE ROLE clinic_admin LOGIN PASSWORD 'Admin#2026'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_app')       THEN CREATE ROLE vet_app     LOGIN PASSWORD 'VetApp#2026'; END IF;
    -- Окрема роль для резервного копіювання: читання всіх даних + реплікація (pg_basebackup)
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'backup_user')   THEN CREATE ROLE backup_user LOGIN REPLICATION PASSWORD 'Backup#2026'; END IF;
END $$;

-- Прибираємо права, видані попередньою версією скрипту (повторний запуск на
-- вже існуючому кластері): vet_app більше не є членом vet_admin і pg_monitor
REVOKE vet_admin, vet_registrar, vet_doctor FROM vet_app;
REVOKE pg_monitor FROM vet_app;
REVOKE EXECUTE ON FUNCTION pg_create_restore_point(text) FROM vet_app;
REVOKE EXECUTE ON FUNCTION pg_switch_wal() FROM vet_app;

REVOKE ALL ON SCHEMA vet FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- Службові функції не повинні бути доступні напряму нікому
REVOKE EXECUTE ON FUNCTION vet.fn_stock_move(integer, numeric, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION vet.fn_app_login(text, text) FROM PUBLIC;
-- Процедури зі SECURITY DEFINER — лише тим ролям, яким вони потрібні
REVOKE EXECUTE ON PROCEDURE
    vet.sp_book_appointment(integer, integer, smallint, timestamptz, integer, varchar, integer),
    vet.sp_start_appointment(integer),
    vet.sp_complete_appointment(integer, varchar, integer[], numeric, numeric, text, text, text),
    vet.sp_cancel_appointment(integer, text),
    vet.sp_mark_no_shows(integer)
  FROM PUBLIC;

-- 1. Лише читання (аналітик, керівник). Звичайні (не DEFINER) функції —
--    fn_pet_age, fn_appointment_total, fn_vet_free_slots … — доступні через PUBLIC.
GRANT USAGE  ON SCHEMA vet TO vet_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA vet TO vet_readonly;
REVOKE SELECT ON vet.audit_log, vet.app_users FROM vet_readonly;

-- 2. Реєстратура: клієнти, тварини, запис на прийом (лише процедурою), оплата.
--    Права UPDATE (status) НЕМАЄ: скасування і неявки — процедурами.
GRANT vet_readonly TO vet_registrar;
GRANT INSERT, UPDATE ON vet.owners, vet.pets TO vet_registrar;
GRANT UPDATE (starts_at, ends_at, room_id, vet_id, reason) ON vet.appointments TO vet_registrar;   -- перенесення
GRANT INSERT ON vet.payments TO vet_registrar;
GRANT EXECUTE ON PROCEDURE
    vet.sp_book_appointment(integer, integer, smallint, timestamptz, integer, varchar, integer),
    vet.sp_cancel_appointment(integer, text),
    vet.sp_mark_no_shows(integer)
  TO vet_registrar;

-- 3. Лікар: медичні записи, послуги, призначення, вакцинації (тригери
--    дозволяють зміни лише поки прийом «триває»). Права на stock_qty НЕМАЄ:
--    залишок рухають тригери призначень і надходжень.
GRANT vet_readonly TO vet_doctor;
GRANT INSERT, UPDATE         ON vet.medical_records TO vet_doctor;
GRANT INSERT, UPDATE, DELETE ON vet.appointment_services, vet.prescriptions, vet.vaccinations TO vet_doctor;
GRANT EXECUTE ON PROCEDURE
    vet.sp_start_appointment(integer),
    vet.sp_complete_appointment(integer, varchar, integer[], numeric, numeric, text, text, text)
  TO vet_doctor;

-- 4. Адміністратор клініки: дані схеми, але не суперкористувач.
--    Без TRUNCATE (обходить тригери) і TRIGGER; журнал аудиту — лише читання;
--    stock_qty — не змінюється напряму навіть адміністратором.
GRANT USAGE ON SCHEMA vet TO vet_admin;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA vet TO vet_admin;
REVOKE INSERT, UPDATE, DELETE ON vet.audit_log, vet.app_users FROM vet_admin;
REVOKE SELECT ON vet.app_users FROM vet_admin;
REVOKE INSERT, UPDATE ON vet.medications FROM vet_admin;
GRANT INSERT (name, form, unit, price, min_stock_qty, is_vaccine, revaccination_days),
      UPDATE (name, form, unit, price, min_stock_qty, is_vaccine, revaccination_days)
   ON vet.medications TO vet_admin;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA vet TO vet_admin;
GRANT EXECUTE ON PROCEDURE
    vet.sp_book_appointment(integer, integer, smallint, timestamptz, integer, varchar, integer),
    vet.sp_start_appointment(integer),
    vet.sp_complete_appointment(integer, varchar, integer[], numeric, numeric, text, text, text),
    vet.sp_cancel_appointment(integer, text),
    vet.sp_mark_no_shows(integer),
    vet.sp_refresh_reports()
  TO vet_admin;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA vet TO vet_registrar, vet_doctor;

-- Нові таблиці отримуватимуть права автоматично
ALTER DEFAULT PRIVILEGES IN SCHEMA vet GRANT SELECT ON TABLES TO vet_readonly;
ALTER DEFAULT PRIVILEGES IN SCHEMA vet GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO vet_admin;

-- 5. Точки відновлення для сторінки «Резервні копії»: замість членства
--    застосунку в pg_monitor і прав на pg_switch_wal — вузька обгортка,
--    яку виконує окрема роль vet_backup_ops, а викликати може лише vet_admin.
GRANT EXECUTE ON FUNCTION pg_create_restore_point(text) TO vet_backup_ops;
GRANT EXECUTE ON FUNCTION pg_switch_wal() TO vet_backup_ops;

CREATE OR REPLACE FUNCTION vet.fn_create_restore_point(p_name text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_lsn pg_lsn;
BEGIN
    IF p_name !~ '^[A-Za-z0-9_.-]{1,60}$' THEN
        RAISE EXCEPTION 'Назва точки відновлення: латиниця, цифри, _ . - (до 60 символів)'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    v_lsn := pg_create_restore_point(p_name);
    PERFORM pg_switch_wal();          -- закриваємо сегмент, щоб точка одразу потрапила в архів
    RETURN v_lsn::text;
END;
$$;
ALTER FUNCTION vet.fn_create_restore_point(text) OWNER TO vet_backup_ops;
REVOKE EXECUTE ON FUNCTION vet.fn_create_restore_point(text) FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION vet.fn_create_restore_point(text) TO vet_admin;

-- Призначення людям
GRANT vet_registrar TO reception;
GRANT vet_doctor    TO dr_kovalenko;
GRANT vet_admin     TO clinic_admin;
GRANT pg_read_all_data TO backup_user;     -- PostgreSQL 14+: читання всіх таблиць для pg_dump

-- 6. Обліковий запис веб-застосунку.
--    NOINHERIT: членство в групових ролях не дає прав автоматично, лише
--    можливість SET ROLE після входу користувача. Без входу застосунок може
--    тільки викликати vet.fn_app_login.
ALTER ROLE vet_app NOINHERIT;
GRANT USAGE ON SCHEMA vet TO vet_app;
GRANT EXECUTE ON FUNCTION vet.fn_app_login(text, text) TO vet_app;
GRANT vet_registrar, vet_doctor, vet_admin TO vet_app;

ALTER ROLE reception    SET search_path = vet, public;
ALTER ROLE dr_kovalenko SET search_path = vet, public;
ALTER ROLE clinic_admin SET search_path = vet, public;
ALTER ROLE vet_app      SET search_path = vet, public;
