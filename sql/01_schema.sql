-- =====================================================================
--  Курсова робота з дисципліни «Бази даних»
--  Тема: «Облік пацієнтів і прийомів ветеринарної клініки»
--  Виконав: Чернадчук Владислав, група 4КІ1
--  Файл 01_schema.sql — створення бази даних, схеми, типів і таблиць
--  СКБД: PostgreSQL 16
-- =====================================================================

-- Створення БД виконується окремо від підключення до неї:
--   CREATE DATABASE vetclinic ENCODING 'UTF8' TEMPLATE template0;
--   \c vetclinic

CREATE EXTENSION IF NOT EXISTS btree_gist;   -- для обмеження EXCLUDE (перетин прийомів)
CREATE EXTENSION IF NOT EXISTS pg_trgm;      -- триграмні індекси для пошуку ILIKE '%...%'
CREATE EXTENSION IF NOT EXISTS pgcrypto;     -- crypt()/gen_salt() для паролів користувачів застосунку

DROP SCHEMA IF EXISTS vet CASCADE;
CREATE SCHEMA vet;
COMMENT ON SCHEMA vet IS 'Облік пацієнтів і прийомів ветеринарної клініки';

SET search_path TO vet, public;

-- ---------------------------------------------------------------------
--  Перелічувані типи
-- ---------------------------------------------------------------------
CREATE TYPE vet.sex_t AS ENUM ('самець', 'самка', 'невідомо');
COMMENT ON TYPE vet.sex_t IS 'Стать тварини';

CREATE TYPE vet.appointment_status_t AS ENUM
    ('заплановано', 'триває', 'завершено', 'скасовано', 'неявка');
COMMENT ON TYPE vet.appointment_status_t IS 'Стан прийому';

CREATE TYPE vet.payment_method_t AS ENUM ('готівка', 'картка', 'безготівковий');
COMMENT ON TYPE vet.payment_method_t IS 'Спосіб оплати';

-- ---------------------------------------------------------------------
--  Домени (повторно використовувані обмеження)
-- ---------------------------------------------------------------------
CREATE DOMAIN vet.phone_t AS varchar(13)
    CHECK (VALUE ~ '^\+380\d{9}$');
COMMENT ON DOMAIN vet.phone_t IS 'Номер телефону у форматі +380XXXXXXXXX';

CREATE DOMAIN vet.email_t AS varchar(100)
    CHECK (VALUE ~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$');
COMMENT ON DOMAIN vet.email_t IS 'Адреса електронної пошти';

CREATE DOMAIN vet.money_t AS numeric(10,2)
    CHECK (VALUE >= 0);
COMMENT ON DOMAIN vet.money_t IS 'Грошова сума в гривнях, невід''ємна';

-- ---------------------------------------------------------------------
--  Довідники
-- ---------------------------------------------------------------------
CREATE TABLE vet.species (
    species_id   smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name         varchar(50) NOT NULL UNIQUE
);
COMMENT ON TABLE  vet.species IS 'Види тварин (собака, кіт, папуга...)';

CREATE TABLE vet.breeds (
    breed_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    species_id   smallint NOT NULL REFERENCES vet.species ON DELETE RESTRICT,
    name         varchar(80) NOT NULL,
    CONSTRAINT uq_breed_per_species UNIQUE (species_id, name),
    -- потрібен як ціль складеного зовнішнього ключа pets (breed_id, species_id)
    CONSTRAINT uq_breed_species UNIQUE (breed_id, species_id)
);
COMMENT ON TABLE vet.breeds IS 'Породи в межах виду';

CREATE TABLE vet.specializations (
    specialization_id smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name              varchar(80) NOT NULL UNIQUE
);
COMMENT ON TABLE vet.specializations IS 'Спеціалізації лікарів (терапевт, хірург...)';

CREATE TABLE vet.rooms (
    room_id      smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_number  varchar(10) NOT NULL UNIQUE,
    name         varchar(80) NOT NULL
);
COMMENT ON TABLE vet.rooms IS 'Кабінети клініки';

CREATE TABLE vet.services (
    service_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name         varchar(120) NOT NULL UNIQUE,
    category     varchar(50)  NOT NULL,
    price        vet.money_t  NOT NULL,
    duration_min smallint     NOT NULL DEFAULT 30 CHECK (duration_min BETWEEN 5 AND 480),
    is_active    boolean      NOT NULL DEFAULT true
);
COMMENT ON TABLE vet.services IS 'Прайс-лист послуг клініки';

CREATE TABLE vet.medications (
    medication_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          varchar(120) NOT NULL,
    form          varchar(40)  NOT NULL,          -- таблетки, ін'єкція, краплі...
    unit          varchar(15)  NOT NULL,          -- шт, мл, г
    price         vet.money_t  NOT NULL,
    stock_qty     numeric(10,2) NOT NULL DEFAULT 0 CHECK (stock_qty >= 0),
    min_stock_qty numeric(10,2) NOT NULL DEFAULT 0 CHECK (min_stock_qty >= 0),
    is_vaccine    boolean      NOT NULL DEFAULT false,
    revaccination_days smallint CHECK (revaccination_days > 0),
    CONSTRAINT uq_medication UNIQUE (name, form),
    CONSTRAINT ck_vaccine_period CHECK (is_vaccine OR revaccination_days IS NULL)
);
COMMENT ON TABLE vet.medications IS 'Препарати та вакцини (склад клініки)';
COMMENT ON COLUMN vet.medications.min_stock_qty IS 'Мінімальний залишок, нижче якого препарат треба дозамовити';
COMMENT ON COLUMN vet.medications.revaccination_days IS 'Інтервал ревакцинації, днів (лише для вакцин)';

CREATE TABLE vet.stock_receipts (
    receipt_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    medication_id  integer NOT NULL REFERENCES vet.medications ON DELETE RESTRICT,
    quantity       numeric(10,2) NOT NULL CHECK (quantity > 0),
    unit_cost      vet.money_t   NOT NULL,
    supplier       varchar(100)  NOT NULL,
    invoice_number varchar(30)   NOT NULL,
    received_on    date          NOT NULL DEFAULT current_date
);
COMMENT ON TABLE vet.stock_receipts IS 'Надходження препаратів на склад (прихідні накладні)';

-- ---------------------------------------------------------------------
--  Основні сутності
-- ---------------------------------------------------------------------
CREATE TABLE vet.owners (
    owner_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    last_name    varchar(50) NOT NULL,
    first_name   varchar(50) NOT NULL,
    middle_name  varchar(50),
    phone        vet.phone_t NOT NULL UNIQUE,
    email        vet.email_t UNIQUE,
    address      varchar(200),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE vet.owners IS 'Власники тварин (клієнти клініки)';

CREATE TABLE vet.veterinarians (
    vet_id            integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    last_name         varchar(50) NOT NULL,
    first_name        varchar(50) NOT NULL,
    middle_name       varchar(50),
    specialization_id smallint NOT NULL REFERENCES vet.specializations ON DELETE RESTRICT,
    phone             vet.phone_t NOT NULL UNIQUE,
    email             vet.email_t UNIQUE,
    license_number    varchar(20) NOT NULL UNIQUE,
    hire_date         date NOT NULL DEFAULT current_date,
    is_active         boolean NOT NULL DEFAULT true
);
COMMENT ON TABLE vet.veterinarians IS 'Лікарі ветеринарної медицини';

CREATE TABLE vet.vet_schedules (
    vet_id     integer  NOT NULL REFERENCES vet.veterinarians ON DELETE CASCADE,
    isodow     smallint NOT NULL CHECK (isodow BETWEEN 1 AND 7),   -- 1 = понеділок … 7 = неділя
    work_from  time     NOT NULL,
    work_to    time     NOT NULL,
    PRIMARY KEY (vet_id, isodow),
    CONSTRAINT ck_schedule_time CHECK (work_to > work_from)
);
COMMENT ON TABLE vet.vet_schedules IS 'Графік роботи лікарів (за днями тижня); замість зашитих у код 08:00–20:00';

CREATE TABLE vet.pets (
    pet_id        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    owner_id      integer  NOT NULL REFERENCES vet.owners ON DELETE RESTRICT,
    species_id    smallint NOT NULL REFERENCES vet.species ON DELETE RESTRICT,
    breed_id      integer,
    name          varchar(50) NOT NULL,
    sex           vet.sex_t NOT NULL DEFAULT 'невідомо',
    birth_date    date CHECK (birth_date <= current_date),
    color         varchar(50),
    chip_number   char(15) UNIQUE CHECK (chip_number ~ '^\d{15}$'),
    is_sterilized boolean NOT NULL DEFAULT false,
    death_date    date,
    notes         text,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT ck_pet_dates CHECK (death_date IS NULL OR birth_date IS NULL OR death_date >= birth_date),
    -- Порода має належати тому ж виду, що й тварина (складений FK).
    -- При видаленні породи обнуляється лише breed_id, вид залишається (PostgreSQL 15+).
    CONSTRAINT fk_pet_breed_species FOREIGN KEY (breed_id, species_id)
        REFERENCES vet.breeds (breed_id, species_id) ON DELETE SET NULL (breed_id)
);
COMMENT ON TABLE  vet.pets IS 'Пацієнти клініки (тварини)';
COMMENT ON COLUMN vet.pets.chip_number IS 'Номер мікрочипа ISO 11784 (15 цифр)';

CREATE TABLE vet.appointments (
    appointment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pet_id         integer  NOT NULL REFERENCES vet.pets ON DELETE RESTRICT,
    vet_id         integer  NOT NULL REFERENCES vet.veterinarians ON DELETE RESTRICT,
    room_id        smallint NOT NULL REFERENCES vet.rooms ON DELETE RESTRICT,
    starts_at      timestamptz NOT NULL,
    ends_at        timestamptz NOT NULL,
    status         vet.appointment_status_t NOT NULL DEFAULT 'заплановано',
    reason         varchar(300) NOT NULL,
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT ck_appt_time CHECK (ends_at > starts_at),
    -- ціль складеного FK із vaccinations: вакцинація узгоджена з прийомом
    CONSTRAINT uq_appt_pet_vet UNIQUE (appointment_id, pet_id, vet_id),
    -- Один лікар не може мати два активні прийоми, що перетинаються в часі
    CONSTRAINT ex_vet_overlap EXCLUDE USING gist (
        vet_id WITH =, tstzrange(starts_at, ends_at) WITH &&
    ) WHERE (status IN ('заплановано', 'триває', 'завершено')),
    -- Один кабінет не може бути зайнятий двома прийомами одночасно
    CONSTRAINT ex_room_overlap EXCLUDE USING gist (
        room_id WITH =, tstzrange(starts_at, ends_at) WITH &&
    ) WHERE (status IN ('заплановано', 'триває', 'завершено'))
);
COMMENT ON TABLE vet.appointments IS 'Записи на прийом (розклад)';

CREATE TABLE vet.medical_records (
    appointment_id integer PRIMARY KEY REFERENCES vet.appointments ON DELETE CASCADE,
    weight_kg      numeric(6,2) CHECK (weight_kg > 0 AND weight_kg < 1500),
    temperature_c  numeric(4,1) CHECK (temperature_c BETWEEN 30 AND 45),
    anamnesis      text,
    diagnosis      varchar(300) NOT NULL,
    treatment      text,
    recommendations text,
    created_at     timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE vet.medical_records IS 'Медичний запис (результат прийому), 1:1 до прийому';

CREATE TABLE vet.appointment_services (
    appointment_id integer NOT NULL REFERENCES vet.appointments ON DELETE CASCADE,
    service_id     integer NOT NULL REFERENCES vet.services ON DELETE RESTRICT,
    quantity       smallint NOT NULL DEFAULT 1 CHECK (quantity > 0),
    unit_price     vet.money_t NOT NULL,         -- ціна на момент надання
    PRIMARY KEY (appointment_id, service_id)
);
COMMENT ON TABLE vet.appointment_services IS 'Послуги, надані під час прийому (зв''язок M:N)';

CREATE TABLE vet.prescriptions (
    prescription_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    appointment_id  integer NOT NULL REFERENCES vet.appointments ON DELETE CASCADE,
    medication_id   integer NOT NULL REFERENCES vet.medications ON DELETE RESTRICT,
    dosage          varchar(60)  NOT NULL,       -- «0,5 таб.», «2 мл»
    frequency       varchar(60)  NOT NULL,       -- «2 рази на день»
    duration_days   smallint     NOT NULL CHECK (duration_days > 0),
    quantity        numeric(8,2) NOT NULL CHECK (quantity > 0),  -- видано зі складу
    unit_price      vet.money_t  NOT NULL
);
COMMENT ON TABLE vet.prescriptions IS 'Призначення препаратів під час прийому';

CREATE TABLE vet.vaccinations (
    vaccination_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pet_id         integer NOT NULL REFERENCES vet.pets ON DELETE RESTRICT,
    medication_id  integer NOT NULL REFERENCES vet.medications ON DELETE RESTRICT,
    vet_id         integer NOT NULL REFERENCES vet.veterinarians ON DELETE RESTRICT,
    appointment_id integer,
    vaccinated_on  date NOT NULL DEFAULT current_date,
    batch_number   varchar(30) NOT NULL,
    next_due_on    date,
    CONSTRAINT ck_vacc_due CHECK (next_due_on IS NULL OR next_due_on > vaccinated_on),
    -- Якщо вакцинацію зроблено на прийомі, тварина й лікар мають збігатися з прийомом.
    -- MATCH SIMPLE: при appointment_id IS NULL (щеплення зроблене деінде) перевірки немає.
    CONSTRAINT fk_vacc_appointment FOREIGN KEY (appointment_id, pet_id, vet_id)
        REFERENCES vet.appointments (appointment_id, pet_id, vet_id) ON DELETE SET NULL (appointment_id)
);
COMMENT ON TABLE vet.vaccinations IS 'Журнал вакцинацій';

CREATE TABLE vet.payments (
    payment_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    appointment_id integer NOT NULL REFERENCES vet.appointments ON DELETE RESTRICT,
    amount         vet.money_t NOT NULL CHECK (amount > 0),
    method         vet.payment_method_t NOT NULL,
    paid_at        timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE vet.payments IS 'Оплати за прийоми';

-- ---------------------------------------------------------------------
--  Журнал аудиту (заповнюється тригерами)
-- ---------------------------------------------------------------------
CREATE TABLE vet.audit_log (
    audit_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name  text        NOT NULL,
    operation   char(1)     NOT NULL CHECK (operation IN ('I','U','D')),
    row_pk      text        NOT NULL,
    old_data    jsonb,
    new_data    jsonb,
    changed_by  text        NOT NULL,   -- заповнює vet.fn_current_actor(): користувач застосунку або логін БД
    changed_at  timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE vet.audit_log IS 'Журнал змін критичних таблиць';

-- ---------------------------------------------------------------------
--  Користувачі веб-застосунку (вхід за логіном і паролем)
--  Пароль зберігається лише як bcrypt-хеш (pgcrypto: crypt + gen_salt('bf')).
--  app_role визначає, у яку групову роль БД застосунок перемикається (SET ROLE).
-- ---------------------------------------------------------------------
CREATE TABLE vet.app_users (
    user_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    login         varchar(40)  NOT NULL UNIQUE CHECK (login ~ '^[a-z0-9_.]{3,40}$'),
    password_hash text         NOT NULL,
    full_name     varchar(120) NOT NULL,
    app_role      varchar(20)  NOT NULL CHECK (app_role IN ('registrar', 'doctor', 'admin')),
    vet_id        integer REFERENCES vet.veterinarians ON DELETE RESTRICT,
    is_active     boolean      NOT NULL DEFAULT true,
    last_login_at timestamptz,
    CONSTRAINT ck_doctor_has_vet CHECK (app_role <> 'doctor' OR vet_id IS NOT NULL)
);
COMMENT ON TABLE vet.app_users IS 'Облікові записи веб-застосунку; хеші паролів недоступні ролям застосунку';

-- ---------------------------------------------------------------------
--  Індекси для типових запитів
-- ---------------------------------------------------------------------
CREATE INDEX ix_pets_owner          ON vet.pets (owner_id);
CREATE INDEX ix_pets_name_lower     ON vet.pets (lower(name));
CREATE INDEX ix_owners_last_name    ON vet.owners (lower(last_name), lower(first_name));
CREATE INDEX ix_appt_pet            ON vet.appointments (pet_id, starts_at DESC);
CREATE INDEX ix_appt_starts         ON vet.appointments (starts_at);
CREATE INDEX ix_appt_status_active  ON vet.appointments (starts_at)
                                    WHERE status = 'заплановано';
CREATE INDEX ix_presc_appt          ON vet.prescriptions (appointment_id);
CREATE INDEX ix_vacc_pet            ON vet.vaccinations (pet_id, vaccinated_on DESC);
CREATE INDEX ix_vacc_due            ON vet.vaccinations (next_due_on);
CREATE INDEX ix_payments_appt       ON vet.payments (appointment_id);
CREATE INDEX ix_audit_table_time    ON vet.audit_log (table_name, changed_at DESC);

-- Індекси на зовнішні ключі, яких бракувало (прискорюють JOIN і перевірки
-- ON DELETE RESTRICT у батьківських таблицях; перевіряє тест T-FK у 07_tests.sql)
CREATE INDEX ix_pets_species        ON vet.pets (species_id);
CREATE INDEX ix_pets_breed          ON vet.pets (breed_id, species_id);
CREATE INDEX ix_vets_spec           ON vet.veterinarians (specialization_id);
CREATE INDEX ix_receipts_med        ON vet.stock_receipts (medication_id, received_on DESC);
CREATE INDEX ix_appt_vet            ON vet.appointments (vet_id, starts_at);
CREATE INDEX ix_appt_room           ON vet.appointments (room_id, starts_at);
CREATE INDEX ix_apps_service        ON vet.appointment_services (service_id);
CREATE INDEX ix_presc_med           ON vet.prescriptions (medication_id);
CREATE INDEX ix_vacc_med            ON vet.vaccinations (medication_id);
CREATE INDEX ix_vacc_vet            ON vet.vaccinations (vet_id);
CREATE INDEX ix_vacc_appt           ON vet.vaccinations (appointment_id, pet_id, vet_id);
CREATE INDEX ix_app_users_vet       ON vet.app_users (vet_id);

-- Триграмні індекси (pg_trgm) для пошуку за фрагментом: ILIKE '%текст%'
-- (заміри до/після — у sql/08_trgm_benchmark.sql та docs/trgm_benchmark_out.txt)
CREATE INDEX ix_owners_last_trgm    ON vet.owners USING gin (last_name  gin_trgm_ops);
CREATE INDEX ix_owners_first_trgm   ON vet.owners USING gin (first_name gin_trgm_ops);
CREATE INDEX ix_owners_phone_trgm   ON vet.owners USING gin (phone gin_trgm_ops);
CREATE INDEX ix_pets_name_trgm      ON vet.pets   USING gin (name gin_trgm_ops);
CREATE INDEX ix_mr_diagnosis_fts    ON vet.medical_records
       USING gin (to_tsvector('simple', diagnosis || ' ' || coalesce(anamnesis,'')));
