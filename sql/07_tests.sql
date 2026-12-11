-- =====================================================================
--  Файл 07_tests.sql — автоматичні тести обмежень, тригерів, процедур і прав
--
--  • Негативні тести перевіряють не лише факт помилки, а й її SQLSTATE
--    (і за потреби текст), тож «не та» помилка теж є провалом.
--  • Позитивні тести перевіряють результат (залишки, суми, стани, аудит)
--    через pg_temp.check(умова), а не просто друкують [ OK ].
--  • Наприкінці — підсумок «Пройдено N з M». Якщо є хоча б один провал,
--    скрипт завершується помилкою (psql -v ON_ERROR_STOP=1 поверне код 3),
--    тому install.bat/install.sh зупиняються.
--  • Усе виконується в одній транзакції і відкочується (ROLLBACK) — дані не змінюються.
--
--  Запуск:  psql -d vetclinic -v ON_ERROR_STOP=1 -q -f 07_tests.sql
-- =====================================================================
\set ON_ERROR_STOP 1
SET search_path TO vet, public;
SET client_min_messages = notice;
-- результати SELECT pg_temp.expect_error(...) порожні: звіт іде через NOTICE
\pset tuples_only on
\pset format unaligned

BEGIN;

CREATE TEMP TABLE test_results (n serial, name text, ok boolean, details text);
CREATE TEMP TABLE ctx (key text PRIMARY KEY, val text);

-- Запис результату тесту
CREATE FUNCTION pg_temp.check(p_name text, p_ok boolean, p_details text DEFAULT '')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO test_results (name, ok, details) VALUES (p_name, coalesce(p_ok, false), p_details);
    RAISE NOTICE '% %', CASE WHEN coalesce(p_ok, false) THEN '[ OK ]' ELSE '[FAIL]' END,
        p_name || CASE WHEN p_details <> '' THEN ': ' || p_details ELSE '' END;
END;
$$;

-- Очікувана помилка: p_sql має впасти саме з p_state (і текстом, що містить p_like).
-- p_role — від імені якої ролі виконати (NULL — поточний користувач).
-- Зміни, зроблені p_sql, відкочуються (вкладена транзакція блоку EXCEPTION).
CREATE FUNCTION pg_temp.expect_error(p_name text, p_sql text, p_state text,
                                     p_like text DEFAULT NULL, p_role text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_ok boolean;
    v_msg text;
BEGIN
    BEGIN
        IF p_role IS NOT NULL THEN
            EXECUTE format('SET LOCAL ROLE %I', p_role);
        END IF;
        EXECUTE p_sql;
        RESET ROLE;
        v_ok := false; v_msg := 'помилки не було';
    EXCEPTION WHEN OTHERS THEN
        v_ok  := SQLSTATE = p_state AND (p_like IS NULL OR SQLERRM ILIKE '%' || p_like || '%');
        v_msg := format('%s (%s%s)', SQLERRM, SQLSTATE,
                        CASE WHEN v_ok THEN '' ELSE ', очікувався ' || p_state END);
    END;
    RESET ROLE;
    PERFORM pg_temp.check(p_name, v_ok, v_msg);
END;
$$;

-- ---------------------------------------------------------------------
--  Підготовка: тестовий прийом, що вже почався (останній будній день,
--  19:00–19:30 — поза годинами згенерованих прийомів), і майбутній слот
-- ---------------------------------------------------------------------
INSERT INTO ctx
SELECT 'past_day', max(d)::date::text
  FROM generate_series(current_date - 7, current_date - 1, interval '1 day') d
 WHERE extract(isodow FROM d) BETWEEN 1 AND 5;
INSERT INTO ctx VALUES ('next_monday', (current_date + 8 - extract(isodow FROM current_date)::int)::text);

WITH a AS (
    INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
    SELECT 1, 1, 1, (val::date + time '19:00') AT TIME ZONE 'Europe/Kyiv',
                    (val::date + time '19:30') AT TIME ZONE 'Europe/Kyiv', 'Тестовий прийом'
      FROM ctx WHERE key = 'past_day'
    RETURNING appointment_id)
INSERT INTO ctx SELECT 'appt', appointment_id::text FROM a;

INSERT INTO ctx SELECT 'done_appt', min(a.appointment_id)::text
  FROM vet.appointments a WHERE a.status = 'завершено'
   AND EXISTS (SELECT 1 FROM vet.payments p WHERE p.appointment_id = a.appointment_id);
INSERT INTO ctx SELECT 'cancelled_appt', min(appointment_id)::text FROM vet.appointments WHERE status = 'скасовано';

-- =====================================================================
--  А. Обмеження цілісності схеми
-- =====================================================================
SELECT pg_temp.expect_error('T01 Некоректний телефон (домен phone_t)',
  $q$INSERT INTO vet.owners (last_name, first_name, phone) VALUES ('Тест','Тест','0671234567')$q$, '23514');

SELECT pg_temp.expect_error('T02 Дублікат телефону (UNIQUE)',
  $q$INSERT INTO vet.owners (last_name, first_name, phone) VALUES ('Тест','Тест','+380671000001')$q$, '23505');

SELECT pg_temp.expect_error('T03 Дата народження в майбутньому (CHECK)',
  $q$INSERT INTO vet.pets (owner_id, species_id, name, birth_date) VALUES (1, 1, 'Тест', current_date + 1)$q$, '23514');

SELECT pg_temp.expect_error('T04 Видалення власника з тваринами (ON DELETE RESTRICT)',
  $q$DELETE FROM vet.owners WHERE owner_id = 1$q$, '23503');

SELECT pg_temp.expect_error('T05 Подвійний запис до лікаря (EXCLUDE USING gist)',
  $q$INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
     SELECT 2, vet_id, room_id, starts_at + interval '10 min', ends_at + interval '10 min', 'тест'
       FROM vet.appointments WHERE status = 'заплановано' ORDER BY appointment_id LIMIT 1$q$, '23P01');

SELECT pg_temp.expect_error('T06 Порода іншого виду (складений FK breed_id, species_id)',
  $q$UPDATE vet.pets SET breed_id = (SELECT breed_id FROM vet.breeds WHERE species_id = 2 LIMIT 1)
      WHERE pet_id = 1 AND species_id = 1$q$, '23503', 'fk_pet_breed_species');

SELECT pg_temp.expect_error('T07 Зміна виду без зміни породи (складений FK)',
  $q$UPDATE vet.pets SET species_id = 2 WHERE pet_id = 1$q$, '23503', 'fk_pet_breed_species');

-- =====================================================================
--  Б. Запис на прийом, графік лікаря, переходи станів
-- =====================================================================
SELECT pg_temp.expect_error('T08 Прийом о 22:00 (поза графіком лікаря)',
  format($q$INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
     VALUES (1, 1, 1, (%L::date + time '22:00') AT TIME ZONE 'Europe/Kyiv',
                      (%L::date + time '22:30') AT TIME ZONE 'Europe/Kyiv', 'тест')$q$,
         (SELECT val FROM ctx WHERE key = 'next_monday'), (SELECT val FROM ctx WHERE key = 'next_monday')),
  '23514', 'графіка');

SELECT pg_temp.expect_error('T09 Прийом у неділю (немає графіка)',
  format($q$INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
     VALUES (1, 1, 1, (%L::date - 1 + time '10:00') AT TIME ZONE 'Europe/Kyiv',
                      (%L::date - 1 + time '10:30') AT TIME ZONE 'Europe/Kyiv', 'тест')$q$,
         (SELECT val FROM ctx WHERE key = 'next_monday'), (SELECT val FROM ctx WHERE key = 'next_monday')),
  '23514', 'не працює');

SELECT pg_temp.expect_error('T10 Запис померлої тварини',
  format($q$CALL vet.sp_book_appointment(30, 1, 1::smallint,
       (%L::date + time '10:00') AT TIME ZONE 'Europe/Kyiv', 30, 'тест')$q$,
         (SELECT val FROM ctx WHERE key = 'next_monday')),
  'P0001', 'померла');

SELECT pg_temp.expect_error('T11 Запис у минулому через процедуру',
  $q$CALL vet.sp_book_appointment(1, 1, 1::smallint, now() - interval '1 day', 30, 'тест')$q$, '23514');

SELECT pg_temp.expect_error('T12 Новий прийом одразу зі станом «завершено»',
  format($q$INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason, status)
     VALUES (1, 1, 1, (%L::date + time '19:30') AT TIME ZONE 'Europe/Kyiv',
                      (%L::date + time '20:00') AT TIME ZONE 'Europe/Kyiv', 'тест', 'завершено')$q$,
         (SELECT val FROM ctx WHERE key = 'past_day'), (SELECT val FROM ctx WHERE key = 'past_day')),
  '23514');

SELECT pg_temp.expect_error('T13 Зміна будь-якого поля завершеного прийому (reason)',
  format($q$UPDATE vet.appointments SET reason = 'змінено' WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'done_appt')), '55000', 'кінцевий стан');

SELECT pg_temp.expect_error('T14 Повернення скасованого прийому в «заплановано»',
  format($q$UPDATE vet.appointments SET status = 'заплановано' WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'cancelled_appt')), '55000');

SELECT pg_temp.expect_error('T15 Видалення завершеного прийому',
  format($q$DELETE FROM vet.appointments WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'done_appt')), '55000');

-- Майбутній запис через процедуру + спроба завершити його заздалегідь
DO $$
DECLARE
    v_slot timestamptz;
    v_id   integer;
BEGIN
    SELECT slot_start INTO v_slot
      FROM vet.fn_vet_free_slots(1, (SELECT val::date FROM ctx WHERE key = 'next_monday'), 30, 1::smallint) LIMIT 1;
    CALL vet.sp_book_appointment(1, 1, 1::smallint, v_slot, 30, 'Тестовий майбутній запис', v_id);
    INSERT INTO ctx VALUES ('future_appt', v_id::text);
    PERFORM pg_temp.check('T16 Запис на вільний слот через процедуру',
        (SELECT status = 'заплановано' AND room_id = 1 FROM vet.appointments WHERE appointment_id = v_id),
        format('№ %s на %s', v_id, to_char(v_slot AT TIME ZONE 'Europe/Kyiv', 'DD.MM HH24:MI')));
END $$;

SELECT pg_temp.expect_error('T17 Завершення прийому, що ще не настав (sp_complete_appointment)',
  format($q$CALL vet.sp_complete_appointment(%s, 'тест', ARRAY[1])$q$,
         (SELECT val FROM ctx WHERE key = 'future_appt')), '55000', 'ще не розпочався');

SELECT pg_temp.expect_error('T18 Реєстратор ставить «завершено» напряму (немає права)',
  format($q$UPDATE vet.appointments SET status = 'завершено' WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '42501', NULL, 'reception');

SELECT pg_temp.expect_error('T19 Лікар ставить «завершено» напряму (немає права)',
  format($q$UPDATE vet.appointments SET status = 'завершено' WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '42501', NULL, 'dr_kovalenko');

SELECT pg_temp.expect_error('T20 Адміністратор: «заплановано» → «завершено» в обхід процедури',
  format($q$UPDATE vet.appointments SET status = 'завершено' WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000', NULL, 'clinic_admin');

SELECT pg_temp.expect_error('T21 Медзапис до початку прийому',
  format($q$INSERT INTO vet.medical_records (appointment_id, diagnosis) VALUES (%s, 'тест')$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000');

-- =====================================================================
--  В. Склад: усі шляхи зміни залишку
-- =====================================================================
DO $$
DECLARE v_appt int := (SELECT val::int FROM ctx WHERE key = 'appt');
BEGIN
    CALL vet.sp_start_appointment(v_appt);
END $$;

SELECT pg_temp.expect_error('T22 Адміністратор: «триває» → «завершено» без медзапису',
  format($q$UPDATE vet.appointments SET status = 'завершено' WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000', 'медичного запису', 'clinic_admin');

SELECT pg_temp.expect_error('T23 Нестача препарату на складі',
  format($q$INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
     VALUES (%s, 8, '1', '1', 1, 99999)$q$, (SELECT val FROM ctx WHERE key = 'appt')), '23514', 'Недостатньо');

SELECT pg_temp.expect_error('T24 Лікар змінює stock_qty напряму (немає права)',
  $q$UPDATE vet.medications SET stock_qty = 100000 WHERE medication_id = 8$q$, '42501', NULL, 'dr_kovalenko');

SELECT pg_temp.expect_error('T25 Адміністратор змінює stock_qty напряму (немає права)',
  $q$UPDATE vet.medications SET stock_qty = 100000 WHERE medication_id = 8$q$, '42501', NULL, 'clinic_admin');

SELECT pg_temp.expect_error('T26 Виклик службової vet.fn_stock_move напряму',
  $q$SELECT vet.fn_stock_move(8, 1000, 'обхід')$q$, '42501', NULL, 'clinic_admin');

DO $$
DECLARE
    v_appt int := (SELECT val::int FROM ctx WHERE key = 'appt');
    s5 numeric := (SELECT stock_qty FROM vet.medications WHERE medication_id = 5);
    s6 numeric := (SELECT stock_qty FROM vet.medications WHERE medication_id = 6);
    s2 numeric := (SELECT stock_qty FROM vet.medications WHERE medication_id = 2);
    v_presc int;
    v_rcpt  int;
    v_med   int;
    q       numeric;
BEGIN
    -- призначення: INSERT
    INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
    VALUES (v_appt, 5, '1 таб.', '2 рази на день', 5, 10) RETURNING prescription_id INTO v_presc;
    q := (SELECT stock_qty FROM vet.medications WHERE medication_id = 5);
    PERFORM pg_temp.check('T27 Призначення списує зі складу', q = s5 - 10, format('%s → %s', s5, q));

    -- UPDATE кількості
    UPDATE vet.prescriptions SET quantity = 4 WHERE prescription_id = v_presc;
    q := (SELECT stock_qty FROM vet.medications WHERE medication_id = 5);
    PERFORM pg_temp.check('T28 Зміна кількості в призначенні перераховує залишок', q = s5 - 4, format('очікувалось %s, є %s', s5 - 4, q));

    -- UPDATE препарату
    UPDATE vet.prescriptions SET medication_id = 6 WHERE prescription_id = v_presc;
    PERFORM pg_temp.check('T29 Заміна препарату в призначенні: старий повернено, новий списано',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 5) = s5
        AND (SELECT stock_qty FROM vet.medications WHERE medication_id = 6) = s6 - 4);

    -- DELETE
    DELETE FROM vet.prescriptions WHERE prescription_id = v_presc;
    PERFORM pg_temp.check('T30 Видалення призначення повертає препарат',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 6) = s6);

    -- Надходження: INSERT / UPDATE / DELETE
    INSERT INTO vet.stock_receipts (medication_id, quantity, unit_cost, supplier, invoice_number)
    VALUES (5, 50, 20, 'Тест', 'T-1') RETURNING receipt_id INTO v_rcpt;
    PERFORM pg_temp.check('T31 Надходження збільшує залишок',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 5) = s5 + 50);
    UPDATE vet.stock_receipts SET quantity = 30 WHERE receipt_id = v_rcpt;
    PERFORM pg_temp.check('T32 Виправлення кількості в накладній перераховує залишок',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 5) = s5 + 30);
    DELETE FROM vet.stock_receipts WHERE receipt_id = v_rcpt;
    PERFORM pg_temp.check('T33 Видалення накладної віднімає надходження',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 5) = s5);

    -- Не можна видалити накладну, якщо товар уже витрачено
    INSERT INTO vet.medications (name, form, unit, price) VALUES ('Тест-препарат', 'таблетки', 'шт', 10)
    RETURNING medication_id INTO v_med;
    INSERT INTO vet.stock_receipts (medication_id, quantity, unit_cost, supplier, invoice_number)
    VALUES (v_med, 10, 5, 'Тест', 'T-2') RETURNING receipt_id INTO v_rcpt;
    INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
    VALUES (v_appt, v_med, '1', '1', 1, 8);
    INSERT INTO ctx VALUES ('rcpt', v_rcpt::text);

    -- Вакцина: доза списується один раз (призначенням), вакцинація склад не рухає
    INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
    VALUES (v_appt, 2, '1 доза', 'одноразово', 1, 1);
    INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, appointment_id, vaccinated_on, batch_number)
    SELECT 1, 2, 1, v_appt, val::date, 'TEST01' FROM ctx WHERE key = 'past_day';
    PERFORM pg_temp.check('T34 Вакцинація на прийомі: доза списана рівно один раз',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 2) = s2 - 1);
    PERFORM pg_temp.check('T35 Дата ревакцинації обчислена тригером (+365 днів)',
        (SELECT next_due_on - vaccinated_on FROM vet.vaccinations WHERE batch_number = 'TEST01') = 365);
    DELETE FROM vet.vaccinations WHERE batch_number = 'TEST01';
    PERFORM pg_temp.check('T36 Видалення вакцинації не спотворює залишок (доза лишається в призначенні)',
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 2) = s2 - 1);
    INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, appointment_id, vaccinated_on, batch_number)
    SELECT 1, 2, 1, v_appt, val::date, 'TEST01' FROM ctx WHERE key = 'past_day';
END $$;

SELECT pg_temp.expect_error('T37 Видалення накладної, товар з якої вже витрачено',
  format($q$DELETE FROM vet.stock_receipts WHERE receipt_id = %s$q$, (SELECT val FROM ctx WHERE key = 'rcpt')),
  '23514', 'Недостатньо');

SELECT pg_temp.expect_error('T38 Вакцинація іншої тварини в межах прийому (складений FK)',
  format($q$INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
            VALUES (%1$s, 1, '1 доза', 'одноразово', 1, 1);
            INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, appointment_id, vaccinated_on, batch_number)
            VALUES (2, 1, 1, %1$s, %2$L, 'X2')$q$,
         (SELECT val FROM ctx WHERE key = 'appt'), (SELECT val FROM ctx WHERE key = 'past_day')),
  '23503', 'fk_vacc_appointment');

SELECT pg_temp.expect_error('T39 Вакцинація іншим лікарем, ніж у прийомі (складений FK)',
  format($q$INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, appointment_id, vaccinated_on, batch_number)
            VALUES (1, 2, 3, %s, %L, 'X3')$q$,
         (SELECT val FROM ctx WHERE key = 'appt'), (SELECT val FROM ctx WHERE key = 'past_day')),
  '23503', 'fk_vacc_appointment');

SELECT pg_temp.expect_error('T40 Вакцинація без призначення вакцини в прийомі',
  format($q$INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, appointment_id, vaccinated_on, batch_number)
            VALUES (1, 3, 1, %s, %L, 'X4')$q$,
         (SELECT val FROM ctx WHERE key = 'appt'), (SELECT val FROM ctx WHERE key = 'past_day')),
  '23514', 'не оформлено');

SELECT pg_temp.expect_error('T41 Вакцинація антибіотиком',
  $q$INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, batch_number) VALUES (1, 5, 1, 'X1')$q$,
  '23514', 'не є вакциною');

-- =====================================================================
--  Г. Завершення, фінальний стан, оплата
-- =====================================================================
DO $$
DECLARE
    v_appt  int := (SELECT val::int FROM ctx WHERE key = 'appt');
    v_total numeric;
BEGIN
    CALL vet.sp_complete_appointment(v_appt, 'Клінічно здоровий', ARRAY[1, 7],
                                     p_weight_kg => 31.5, p_temperature_c => 38.6);
    PERFORM pg_temp.check('T42 sp_complete_appointment: стан «завершено», медзапис і 2 послуги',
        (SELECT status FROM vet.appointments WHERE appointment_id = v_appt) = 'завершено'
        AND EXISTS (SELECT 1 FROM vet.medical_records WHERE appointment_id = v_appt AND diagnosis = 'Клінічно здоровий')
        AND (SELECT count(*) FROM vet.appointment_services WHERE appointment_id = v_appt) = 2);

    -- 450 (огляд) + 380 (аналіз крові) + 8×10 (тест-препарат) + 180 (вакцина) = 1090
    v_total := vet.fn_appointment_total(v_appt);
    PERFORM pg_temp.check('T43 Сума прийому = послуги + препарати за зафіксованими цінами',
        v_total = 1090, format('%s грн', v_total));

    INSERT INTO vet.payments (appointment_id, amount, method) VALUES (v_appt, 600, 'картка');
    INSERT INTO vet.payments (appointment_id, amount, method) VALUES (v_appt, v_total - 600, 'готівка');
    PERFORM pg_temp.check('T44 Дві оплати закривають борг повністю',
        vet.fn_appointment_paid(v_appt) = v_total
        AND (SELECT debt FROM vet.v_appointment_balance WHERE appointment_id = v_appt) = 0);
END $$;

SELECT pg_temp.expect_error('T45 Переплата',
  format($q$INSERT INTO vet.payments (appointment_id, amount, method) VALUES (%s, 1, 'готівка')$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '23514', 'Переплата');

SELECT pg_temp.expect_error('T46 Послуга до завершеного (оплаченого) прийому',
  format($q$INSERT INTO vet.appointment_services (appointment_id, service_id) VALUES (%s, 2)$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000', 'триває');

SELECT pg_temp.expect_error('T47 Призначення до завершеного (оплаченого) прийому',
  format($q$INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
            VALUES (%s, 5, '1', '1', 1, 1)$q$, (SELECT val FROM ctx WHERE key = 'appt')), '55000', 'триває');

SELECT pg_temp.expect_error('T48 Зміна кількості призначення в завершеному прийомі',
  format($q$UPDATE vet.prescriptions SET quantity = 1 WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000');

SELECT pg_temp.expect_error('T49 Видалення послуги із завершеного прийому',
  format($q$DELETE FROM vet.appointment_services WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000');

SELECT pg_temp.expect_error('T50 Видалення вакцинації із завершеного прийому',
  format($q$DELETE FROM vet.vaccinations WHERE appointment_id = %s$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000');

SELECT pg_temp.expect_error('T51 Повторне завершення прийому',
  format($q$CALL vet.sp_complete_appointment(%s, 'ще раз', ARRAY[2])$q$,
         (SELECT val FROM ctx WHERE key = 'appt')), '55000');

-- =====================================================================
--  Д. Вільні слоти: графік, кабінет, завершені прийоми
-- =====================================================================
DO $$
DECLARE
    v_day   date := (SELECT val::date FROM ctx WHERE key = 'next_monday');
    v_bad   int;
    v_cnt   int;
BEGIN
    -- жоден слот лікаря 1 у кабінеті 4 не перетинається з прийомами лікаря 1 або кабінету 4
    SELECT count(*) INTO v_bad
      FROM vet.fn_vet_free_slots(1, v_day, 30, 4::smallint) s
      JOIN vet.appointments a
        ON (a.vet_id = 1 OR a.room_id = 4)
       AND a.status IN ('заплановано', 'триває', 'завершено')
       AND tstzrange(a.starts_at, a.ends_at) && tstzrange(s.slot_start, s.slot_end);
    PERFORM pg_temp.check('T52 fn_vet_free_slots враховує зайнятість кабінету', v_bad = 0);

    -- слоти в межах графіка лікаря (Пн 08:00–20:00)
    SELECT count(*) INTO v_bad
      FROM vet.fn_vet_free_slots(1, v_day) s
     WHERE (s.slot_start AT TIME ZONE 'Europe/Kyiv')::time < time '08:00'
        OR (s.slot_end   AT TIME ZONE 'Europe/Kyiv')::time > time '20:00';
    PERFORM pg_temp.check('T53 fn_vet_free_slots у межах графіка vet_schedules', v_bad = 0);

    SELECT count(*) INTO v_cnt FROM vet.fn_vet_free_slots(1, v_day - 1);   -- неділя
    PERFORM pg_temp.check('T54 У вихідний (неділя) вільних слотів немає', v_cnt = 0);

    -- завершений прийом теж займає час: тестовий прийом минулого будня (19:00–19:30)
    -- уже завершено; шукаємо слоти того дня, починаючи з 00:00 (параметр p_after)
    SELECT count(*) INTO v_cnt
      FROM vet.fn_vet_free_slots(1, (SELECT val::date FROM ctx WHERE key = 'past_day'), 30, NULL,
                                 (SELECT val::date FROM ctx WHERE key = 'past_day')::timestamptz) s
     WHERE (s.slot_start AT TIME ZONE 'Europe/Kyiv')::time = time '19:00';
    PERFORM pg_temp.check('T55 fn_vet_free_slots не пропонує час завершеного прийому', v_cnt = 0);
END $$;

-- =====================================================================
--  Е. Аудит: реальний користувач у changed_by
-- =====================================================================
-- Імітуємо веб-застосунок: вхід як vet_app, SET ROLE у роль користувача,
-- передача логіна через vet.app_user (так робить DbSession.cs)
SET LOCAL SESSION AUTHORIZATION vet_app;
SET LOCAL ROLE vet_registrar;
DO $$ BEGIN PERFORM set_config('vet.app_user', 'reception', true); END $$;
UPDATE vet.owners SET address = address || ' (тест аудиту)' WHERE owner_id = 1;
RESET ROLE;
RESET SESSION AUTHORIZATION;

DO $$
BEGIN
    PERFORM pg_temp.check('T56 Аудит: зміна із застосунку записана на користувача «reception (через vet_app)»',
        (SELECT changed_by FROM vet.audit_log WHERE table_name = 'owners' AND row_pk = '1'
          ORDER BY audit_id DESC LIMIT 1) = 'reception (через vet_app)',
        (SELECT changed_by FROM vet.audit_log WHERE table_name = 'owners' AND row_pk = '1'
          ORDER BY audit_id DESC LIMIT 1));

    -- з psql параметр vet.app_user не довіряється: підробити автора не можна
    PERFORM set_config('vet.app_user', 'хтось_інший', true);
    UPDATE vet.owners SET address = address || '!' WHERE owner_id = 1;
    PERFORM pg_temp.check('T57 Аудит: підробка vet.app_user поза застосунком ігнорується',
        (SELECT changed_by FROM vet.audit_log WHERE table_name = 'owners' AND row_pk = '1'
          ORDER BY audit_id DESC LIMIT 1) = session_user::text);

    PERFORM pg_temp.check('T58 Аудит фіксує зміни стану тестового прийому',
        (SELECT count(*) FROM vet.audit_log WHERE table_name = 'appointments'
            AND row_pk = (SELECT val FROM ctx WHERE key = 'appt')) = 2);   -- триває, завершено
END $$;

-- =====================================================================
--  Є. Безпека: права, SECURITY DEFINER, вхід у застосунок
-- =====================================================================
SELECT pg_temp.expect_error('T59 vet_app без входу користувача не читає дані',
  $q$SELECT count(*) FROM vet.owners$q$, '42501', NULL, 'vet_app');

DO $$
DECLARE
    v_list text;
BEGIN
    SELECT string_agg(p.oid::regprocedure::text, ', ') INTO v_list
      FROM pg_proc p
     WHERE p.pronamespace = 'vet'::regnamespace
       AND p.prosecdef
       AND NOT EXISTS (SELECT 1 FROM unnest(p.proconfig) c WHERE c LIKE 'search_path=%');
    PERFORM pg_temp.check('T60 Усі SECURITY DEFINER у схемі vet мають SET search_path',
        v_list IS NULL, coalesce('без search_path: ' || v_list, ''));

    PERFORM pg_temp.check('T61 vet_app не успадковує права vet_admin і не має pg_monitor',
        NOT pg_has_role('vet_app', 'vet_admin', 'USAGE')
        AND NOT pg_has_role('vet_app', 'pg_monitor', 'MEMBER')
        AND NOT has_function_privilege('vet_app', 'pg_switch_wal()', 'EXECUTE'));

    PERFORM pg_temp.check('T62 Ніхто з ролей клініки не має UPDATE (stock_qty)',
        NOT has_column_privilege('vet_doctor',    'vet.medications', 'stock_qty', 'UPDATE')
        AND NOT has_column_privilege('vet_registrar', 'vet.medications', 'stock_qty', 'UPDATE')
        AND NOT has_column_privilege('vet_admin',     'vet.medications', 'stock_qty', 'UPDATE'));

    PERFORM pg_temp.check('T63 Реєстратор і лікар не мають UPDATE (status) прийому',
        NOT has_column_privilege('vet_registrar', 'vet.appointments', 'status', 'UPDATE')
        AND NOT has_column_privilege('vet_doctor', 'vet.appointments', 'status', 'UPDATE'));

    PERFORM pg_temp.check('T64 Хеші паролів (app_users) недоступні ролям застосунку',
        NOT has_table_privilege('vet_admin', 'vet.app_users', 'SELECT')
        AND NOT has_table_privilege('vet_readonly', 'vet.app_users', 'SELECT'));

    PERFORM pg_temp.check('T65 Вхід: правильний пароль приймається',
        (SELECT app_role FROM vet.fn_app_login('dr.kovalenko', 'Doctor#2026')) = 'doctor');
    PERFORM pg_temp.check('T66 Вхід: неправильний пароль відхиляється',
        NOT EXISTS (SELECT 1 FROM vet.fn_app_login('dr.kovalenko', 'wrong')));
END $$;

-- =====================================================================
--  Ж. Індекси на всі зовнішні ключі
-- =====================================================================
DO $$
DECLARE
    v_list text;
BEGIN
    SELECT string_agg(c.conrelid::regclass || '(' || c.conname || ')', ', ') INTO v_list
      FROM pg_constraint c
     WHERE c.contype = 'f'
       AND c.connamespace = 'vet'::regnamespace
       AND NOT EXISTS (
            SELECT 1 FROM pg_index i
             WHERE i.indrelid = c.conrelid
               AND (i.indkey::int2[])[0:array_length(c.conkey, 1) - 1] @> c.conkey
               AND (i.indkey::int2[])[0:array_length(c.conkey, 1) - 1] <@ c.conkey);
    PERFORM pg_temp.check('T67 Кожен зовнішній ключ має індекс', v_list IS NULL,
        coalesce('без індексу: ' || v_list, ''));
END $$;

-- =====================================================================
--  Підсумок
-- =====================================================================
\pset tuples_only off
\pset format aligned
\echo
SELECT format('Пройдено %s з %s тестів', count(*) FILTER (WHERE ok), count(*)) AS "Підсумок",
       coalesce(string_agg(name, '; ') FILTER (WHERE NOT ok), '—') AS "Провалені"
  FROM test_results;

DO $$
DECLARE
    v_failed int := (SELECT count(*) FROM test_results WHERE NOT ok);
BEGIN
    IF v_failed > 0 THEN
        RAISE EXCEPTION 'ТЕСТИ НЕ ПРОЙДЕНО: % провалів', v_failed;
    END IF;
END $$;

ROLLBACK;
