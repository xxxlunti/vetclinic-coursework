-- =====================================================================
--  Файл 06_queries.sql — типові запити до бази даних
-- =====================================================================
SET search_path TO vet, public;

-- Q1. Усі тварини власника за номером телефону
SELECT p.pet_id, p.name, s.name AS species, b.name AS breed,
       vet.fn_pet_age(p.birth_date) AS age
  FROM vet.pets p
  JOIN vet.owners o  USING (owner_id)
  JOIN vet.species s USING (species_id)
  LEFT JOIN vet.breeds b USING (breed_id)
 WHERE o.phone = '+380671000001';

-- Q2. Розклад конкретного лікаря на завтра
SELECT time_from, time_to, room_number, patient, owner, phone, reason
  FROM vet.v_schedule
 WHERE doctor LIKE 'Коваленко%' AND visit_date = current_date + 1
 ORDER BY time_from;

-- Q3. Кількість пацієнтів за видами тварин (з часткою у відсотках)
SELECT s.name AS species,
       count(p.pet_id) AS pets,
       round(100.0 * count(p.pet_id) / sum(count(p.pet_id)) OVER (), 1) AS percent
  FROM vet.species s
  LEFT JOIN vet.pets p USING (species_id)
 GROUP BY s.name
 ORDER BY pets DESC;

-- Q4. ТОП-10 найпоширеніших діагнозів за останні 12 місяців
SELECT mr.diagnosis, count(*) AS cases
  FROM vet.medical_records mr
  JOIN vet.appointments a USING (appointment_id)
 WHERE a.starts_at >= current_date - interval '12 months'
 GROUP BY mr.diagnosis
 ORDER BY cases DESC
 LIMIT 10;

-- Q5. Виручка по місяцях за останній рік з наростаючим підсумком (віконні функції)
SELECT to_char(month, 'YYYY-MM')              AS month,
       sum(revenue)                           AS revenue,
       sum(sum(revenue)) OVER (ORDER BY month) AS running_total,
       round(100.0 * (sum(revenue) - lag(sum(revenue)) OVER (ORDER BY month))
             / NULLIF(lag(sum(revenue)) OVER (ORDER BY month), 0), 1) AS growth_pct
  FROM vet.mv_monthly_revenue
 WHERE month >= date_trunc('month', current_date) - interval '11 months'
 GROUP BY month
 ORDER BY month;

-- Q6. Рейтинг лікарів за виручкою за поточний рік
SELECT v.last_name || ' ' || v.first_name AS doctor,
       sp.name AS specialization,
       count(*) AS visits,
       sum(vet.fn_appointment_total(a.appointment_id)) AS revenue,
       rank() OVER (ORDER BY sum(vet.fn_appointment_total(a.appointment_id)) DESC) AS place
  FROM vet.appointments a
  JOIN vet.veterinarians v USING (vet_id)
  JOIN vet.specializations sp USING (specialization_id)
 WHERE a.status = 'завершено'
   AND a.starts_at >= date_trunc('year', current_date)
 GROUP BY v.vet_id, sp.name;

-- Q7. Найпопулярніші послуги та їх частка у виручці
SELECT sv.name, sv.category,
       sum(aps.quantity)                     AS times,
       sum(aps.quantity * aps.unit_price)    AS revenue,
       round(100.0 * sum(aps.quantity * aps.unit_price)
             / sum(sum(aps.quantity * aps.unit_price)) OVER (), 2) AS share_pct
  FROM vet.appointment_services aps
  JOIN vet.services sv USING (service_id)
 GROUP BY sv.service_id
 ORDER BY revenue DESC
 LIMIT 10;

-- Q8. Клієнти, що не відвідували клініку понад 6 місяців (для розсилки)
SELECT o.owner_id, o.last_name || ' ' || o.first_name AS owner, o.phone, o.email,
       max(a.starts_at)::date AS last_visit
  FROM vet.owners o
  JOIN vet.pets p USING (owner_id)
  JOIN vet.appointments a USING (pet_id)
 WHERE a.status = 'завершено'
 GROUP BY o.owner_id
HAVING max(a.starts_at) < current_date - interval '6 months'
 ORDER BY last_visit;

-- Q9. Динаміка ваги тварини між візитами (LAG)
SELECT a.starts_at::date AS visit, mr.weight_kg,
       mr.weight_kg - lag(mr.weight_kg) OVER (ORDER BY a.starts_at) AS delta_kg
  FROM vet.appointments a
  JOIN vet.medical_records mr USING (appointment_id)
 WHERE a.pet_id = 1
 ORDER BY a.starts_at;

-- Q10. Частка неявок і скасувань по днях тижня
SELECT to_char(starts_at AT TIME ZONE 'Europe/Kyiv', 'ID-Dy') AS weekday,
       count(*) AS total,
       count(*) FILTER (WHERE status = 'неявка')    AS no_show,
       count(*) FILTER (WHERE status = 'скасовано') AS cancelled,
       round(100.0 * count(*) FILTER (WHERE status IN ('неявка','скасовано')) / count(*), 1) AS lost_pct
  FROM vet.appointments
 WHERE starts_at < now()
 GROUP BY 1
 ORDER BY 1;

-- Q11. Середній чек за способом оплати
SELECT method, count(*) AS payments, round(avg(amount), 2) AS avg_check, sum(amount) AS total
  FROM vet.payments
 GROUP BY method
 ORDER BY total DESC;

-- Q12. Повнотекстовий пошук у медичних записах (використовує GIN-індекс)
SELECT a.starts_at::date, p.name, mr.diagnosis
  FROM vet.medical_records mr
  JOIN vet.appointments a USING (appointment_id)
  JOIN vet.pets p USING (pet_id)
 WHERE to_tsvector('simple', mr.diagnosis || ' ' || coalesce(mr.anamnesis,''))
       @@ to_tsquery('simple', 'дерматит | отит')
 ORDER BY a.starts_at DESC
 LIMIT 10;

-- Q13. Тварини, які жодного разу не вакцинувались (NOT EXISTS)
SELECT p.pet_id, p.name, s.name AS species, o.phone
  FROM vet.pets p
  JOIN vet.species s USING (species_id)
  JOIN vet.owners o USING (owner_id)
 WHERE p.species_id IN (1, 2)
   AND p.death_date IS NULL
   AND NOT EXISTS (SELECT 1 FROM vet.vaccinations v WHERE v.pet_id = p.pet_id);

-- Q14. Витрата препаратів за останні 30 днів і прогноз, на скільки днів вистачить залишку
WITH used AS (
    SELECT pr.medication_id, sum(pr.quantity) AS qty_30d
      FROM vet.prescriptions pr
      JOIN vet.appointments a USING (appointment_id)
     WHERE a.starts_at >= current_date - 30
     GROUP BY pr.medication_id
)
SELECT m.name, m.unit, m.stock_qty, coalesce(u.qty_30d, 0) AS used_30d,
       CASE WHEN u.qty_30d > 0 THEN floor(m.stock_qty / (u.qty_30d / 30)) END AS days_left
  FROM vet.medications m
  LEFT JOIN used u USING (medication_id)
 ORDER BY days_left NULLS LAST;

-- Q15. Найлояльніші клієнти: кількість візитів та сума витрат (CTE + DENSE_RANK)
WITH spend AS (
    SELECT p.owner_id, count(*) AS visits, sum(b.charged) AS spent
      FROM vet.v_appointment_balance b
      JOIN vet.pets p USING (pet_id)
     GROUP BY p.owner_id
)
SELECT dense_rank() OVER (ORDER BY spent DESC) AS place,
       o.last_name || ' ' || o.first_name AS owner, s.visits, s.spent
  FROM spend s JOIN vet.owners o USING (owner_id)
 ORDER BY place
 LIMIT 10;

-- Q16. Зведена таблиця (crosstab вручну): кількість прийомів лікарів по кварталах
SELECT v.last_name AS doctor,
       count(*) FILTER (WHERE extract(quarter FROM a.starts_at) = 1) AS q1,
       count(*) FILTER (WHERE extract(quarter FROM a.starts_at) = 2) AS q2,
       count(*) FILTER (WHERE extract(quarter FROM a.starts_at) = 3) AS q3,
       count(*) FILTER (WHERE extract(quarter FROM a.starts_at) = 4) AS q4
  FROM vet.appointments a
  JOIN vet.veterinarians v USING (vet_id)
 WHERE a.status = 'завершено'
   AND a.starts_at >= date_trunc('year', current_date)
 GROUP BY v.last_name
 ORDER BY v.last_name;

-- Q17. Вільні слоти терапевта Коваленко на завтра
SELECT to_char(slot_start AT TIME ZONE 'Europe/Kyiv', 'HH24:MI') AS from_,
       to_char(slot_end   AT TIME ZONE 'Europe/Kyiv', 'HH24:MI') AS to_
  FROM vet.fn_vet_free_slots(1, current_date + 1);

-- Q18. Повна історія хвороби пацієнта
SELECT * FROM vet.fn_pet_history(1) LIMIT 10;

-- Q19. Останні зміни у журналі аудиту (JSONB: які поля змінились)
SELECT changed_at, changed_by, table_name, operation, row_pk,
       (SELECT jsonb_object_agg(k, new_data -> k)
          FROM jsonb_object_keys(new_data) k
         WHERE new_data -> k IS DISTINCT FROM old_data -> k) AS changed_fields
  FROM vet.audit_log
 ORDER BY audit_id DESC
 LIMIT 10;

-- Q20. План виконання запиту (перевірка використання індексу)
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF)
SELECT * FROM vet.appointments
 WHERE pet_id = 1
 ORDER BY starts_at DESC
 LIMIT 5;
