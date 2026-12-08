-- =====================================================================
--  Файл 07_tests.sql — перевірка обмежень цілісності, тригерів і процедур
--  Кожен тест виконується в блоці з перехопленням помилки і виводить
--  результат через RAISE NOTICE. Тести не змінюють дані (ROLLBACK).
-- =====================================================================
SET search_path TO vet, public;
SET client_min_messages = notice;

BEGIN;

CREATE OR REPLACE FUNCTION pg_temp.expect_error(p_name text, p_sql text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    RAISE NOTICE '[FAIL] %: помилки не було', p_name;
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE '[ OK ] %: % (%)', p_name, SQLERRM, SQLSTATE;
END;
$$;

-- T1. Домен телефону
SELECT pg_temp.expect_error('Некоректний телефон',
  $q$INSERT INTO vet.owners (last_name, first_name, phone) VALUES ('Тест','Тест','0671234567')$q$);

-- T2. Унікальність телефону
SELECT pg_temp.expect_error('Дублікат телефону',
  $q$INSERT INTO vet.owners (last_name, first_name, phone) VALUES ('Тест','Тест','+380671000001')$q$);

-- T3. Дата народження в майбутньому
SELECT pg_temp.expect_error('Дата народження в майбутньому',
  $q$INSERT INTO vet.pets (owner_id, species_id, name, birth_date) VALUES (1, 1, 'Тест', current_date + 1)$q$);

-- T4. Видалення власника, що має тварин (ON DELETE RESTRICT)
SELECT pg_temp.expect_error('Видалення власника з тваринами',
  $q$DELETE FROM vet.owners WHERE owner_id = 1$q$);

-- T5. Перетин прийомів у лікаря (EXCLUDE USING gist)
SELECT pg_temp.expect_error('Подвійний запис до лікаря',
  $q$INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
     SELECT 2, vet_id, room_id, starts_at + interval '10 min', ends_at + interval '10 min', 'тест'
       FROM vet.appointments WHERE status = 'заплановано' LIMIT 1$q$);

-- T6. Прийом поза робочим часом
SELECT pg_temp.expect_error('Прийом о 22:00',
  $q$INSERT INTO vet.appointments (pet_id, vet_id, room_id, starts_at, ends_at, reason)
     VALUES (1, 1, 1, (current_date + 3 + time '22:00') AT TIME ZONE 'Europe/Kyiv',
                      (current_date + 3 + time '22:30') AT TIME ZONE 'Europe/Kyiv', 'тест')$q$);

-- T7. Запис померлої тварини
SELECT pg_temp.expect_error('Запис померлої тварини',
  $q$CALL vet.sp_book_appointment(30, 1, 1::smallint,
       (current_date + 5 + time '08:00') AT TIME ZONE 'Europe/Kyiv', 30, 'тест')$q$);

-- T8. Запис у минулому через процедуру
SELECT pg_temp.expect_error('Запис у минулому',
  $q$CALL vet.sp_book_appointment(1, 1, 1::smallint, now() - interval '1 day', 30, 'тест')$q$);

-- T9. Зміна завершеного прийому
SELECT pg_temp.expect_error('Зміна завершеного прийому',
  $q$UPDATE vet.appointments SET status = 'скасовано'
      WHERE appointment_id = (SELECT min(appointment_id) FROM vet.appointments WHERE status = 'завершено')$q$);

-- T10. Переплата
SELECT pg_temp.expect_error('Переплата',
  $q$INSERT INTO vet.payments (appointment_id, amount, method)
     SELECT appointment_id, 100000, 'готівка' FROM vet.appointments WHERE status = 'завершено' LIMIT 1$q$);

-- T11. Вакцинація не-вакциною
SELECT pg_temp.expect_error('Вакцинація антибіотиком',
  $q$INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, batch_number) VALUES (1, 5, 1, 'X1')$q$);

-- T12. Нестача препарату на складі
SELECT pg_temp.expect_error('Нестача на складі',
  $q$INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
     SELECT appointment_id, 8, '1', '1', 1, 99999 FROM vet.appointments WHERE status = 'завершено' LIMIT 1$q$);

-- T13. Медичний запис для запланованого прийому
SELECT pg_temp.expect_error('Медзапис до початку прийому',
  $q$INSERT INTO vet.medical_records (appointment_id, diagnosis)
     SELECT appointment_id, 'тест' FROM vet.appointments WHERE status = 'заплановано' LIMIT 1$q$);

-- ---------------------------------------------------------------------
--  Позитивний сценарій: повний цикл прийому
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_id    integer;
    v_stock numeric;
    v_total numeric;
    v_slot  timestamptz;
BEGIN
    SELECT slot_start INTO v_slot FROM vet.fn_vet_free_slots(1, current_date + 7) LIMIT 1;
    CALL vet.sp_book_appointment(1, 1, 1::smallint, v_slot, 30, 'Тестовий запис', v_id);

    -- переводимо час прийому «на зараз», щоб його можна було завершити
    UPDATE vet.appointments SET status = 'триває' WHERE appointment_id = v_id;

    CALL vet.sp_complete_appointment(v_id, 'Клінічно здоровий', ARRAY[1, 7],
                                     p_weight_kg => 31.5, p_temperature_c => 38.6);

    SELECT stock_qty INTO v_stock FROM vet.medications WHERE medication_id = 5;
    INSERT INTO vet.prescriptions (appointment_id, medication_id, dosage, frequency, duration_days, quantity)
    VALUES (v_id, 5, '1 таб.', '2 рази на день', 5, 10);
    RAISE NOTICE '[ OK ] Списання зі складу: було %, стало %', v_stock,
        (SELECT stock_qty FROM vet.medications WHERE medication_id = 5);

    v_total := vet.fn_appointment_total(v_id);
    INSERT INTO vet.payments (appointment_id, amount, method) VALUES (v_id, v_total, 'картка');
    RAISE NOTICE '[ OK ] Прийом № % завершено, сума % грн, сплачено % грн',
        v_id, v_total, vet.fn_appointment_paid(v_id);

    INSERT INTO vet.vaccinations (pet_id, medication_id, vet_id, appointment_id, batch_number)
    VALUES (1, 2, 1, v_id, 'TEST01');
    RAISE NOTICE '[ OK ] Дата ревакцинації обчислена тригером: %',
        (SELECT next_due_on FROM vet.vaccinations WHERE batch_number = 'TEST01');

    RAISE NOTICE '[ OK ] Записів у журналі аудиту по прийому: %',
        (SELECT count(*) FROM vet.audit_log WHERE table_name = 'appointments' AND row_pk = v_id::text);
END;
$$;

ROLLBACK;
