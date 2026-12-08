-- =====================================================================
--  Файл 04_roles.sql — ролі та права доступу (розмежування повноважень)
--  Виконується суперкористувачем. Паролі — навчальні, змініть їх!
-- =====================================================================

-- Групові ролі (без права входу)
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_readonly')  THEN CREATE ROLE vet_readonly  NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_registrar') THEN CREATE ROLE vet_registrar NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_doctor')    THEN CREATE ROLE vet_doctor    NOLOGIN; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_admin')     THEN CREATE ROLE vet_admin     NOLOGIN; END IF;
    -- Користувачі (з правом входу)
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'reception')     THEN CREATE ROLE reception  LOGIN PASSWORD 'Reception#2026'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'dr_kovalenko')  THEN CREATE ROLE dr_kovalenko LOGIN PASSWORD 'Doctor#2026'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'clinic_admin')  THEN CREATE ROLE clinic_admin LOGIN PASSWORD 'Admin#2026'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vet_app')       THEN CREATE ROLE vet_app     LOGIN PASSWORD 'VetApp#2026'; END IF;
    -- Окрема роль для резервного копіювання: читання всіх даних + реплікація (pg_basebackup)
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'backup_user')   THEN CREATE ROLE backup_user LOGIN REPLICATION PASSWORD 'Backup#2026'; END IF;
END $$;

REVOKE ALL ON SCHEMA vet FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- 1. Лише читання (аналітик, керівник)
GRANT USAGE  ON SCHEMA vet TO vet_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA vet TO vet_readonly;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA vet TO vet_readonly;
REVOKE SELECT ON vet.audit_log FROM vet_readonly;

-- 2. Реєстратура: клієнти, тварини, запис на прийом, оплата
GRANT vet_readonly TO vet_registrar;
GRANT INSERT, UPDATE ON vet.owners, vet.pets TO vet_registrar;
GRANT INSERT, UPDATE (status, starts_at, ends_at, room_id, vet_id, reason) ON vet.appointments TO vet_registrar;
GRANT INSERT ON vet.appointments TO vet_registrar;
GRANT INSERT ON vet.payments TO vet_registrar;
GRANT EXECUTE ON PROCEDURE vet.sp_book_appointment(integer, integer, smallint, timestamptz, integer, varchar, integer),
                           vet.sp_cancel_appointment(integer, text) TO vet_registrar;

-- 3. Лікар: медичні записи, послуги, призначення, вакцинації
GRANT vet_readonly TO vet_doctor;
GRANT UPDATE (status) ON vet.appointments TO vet_doctor;
GRANT INSERT, UPDATE ON vet.medical_records, vet.appointment_services, vet.prescriptions, vet.vaccinations TO vet_doctor;
GRANT UPDATE (stock_qty) ON vet.medications TO vet_doctor;   -- списання через тригер
GRANT EXECUTE ON PROCEDURE vet.sp_complete_appointment(integer, varchar, integer[], numeric, numeric, text, text, text) TO vet_doctor;

-- 4. Адміністратор: повний доступ до даних схеми (але не суперкористувач)
GRANT USAGE ON SCHEMA vet TO vet_admin;
GRANT ALL ON ALL TABLES    IN SCHEMA vet TO vet_admin;
GRANT ALL ON ALL SEQUENCES IN SCHEMA vet TO vet_admin;
GRANT EXECUTE ON ALL FUNCTIONS  IN SCHEMA vet TO vet_admin;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA vet TO vet_admin;   -- включно з sp_refresh_reports

GRANT USAGE ON ALL SEQUENCES IN SCHEMA vet TO vet_registrar, vet_doctor;

-- Нові об'єкти отримуватимуть права автоматично
ALTER DEFAULT PRIVILEGES IN SCHEMA vet GRANT SELECT ON TABLES TO vet_readonly;
ALTER DEFAULT PRIVILEGES IN SCHEMA vet GRANT ALL    ON TABLES TO vet_admin;

-- Призначення користувачам
GRANT vet_registrar TO reception;
GRANT vet_doctor    TO dr_kovalenko;
GRANT vet_admin     TO clinic_admin;
GRANT vet_admin     TO vet_app;            -- обліковий запис веб-застосунку
GRANT pg_read_all_data TO backup_user;     -- PostgreSQL 14+: читання всіх таблиць для pg_dump

ALTER ROLE reception    SET search_path = vet, public;
ALTER ROLE dr_kovalenko SET search_path = vet, public;
ALTER ROLE clinic_admin SET search_path = vet, public;
ALTER ROLE vet_app      SET search_path = vet, public;

-- Веб-застосунок: перегляд стану архівації та створення точок відновлення
GRANT pg_monitor TO vet_app;
GRANT EXECUTE ON FUNCTION pg_create_restore_point(text) TO vet_app;
GRANT EXECUTE ON FUNCTION pg_switch_wal() TO vet_app;
