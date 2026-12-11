-- =====================================================================
--  Файл 03_views.sql — представлення (views) та матеріалізоване представлення
-- =====================================================================
SET search_path TO vet, public;

-- 1. Картка пацієнта: тварина + власник + вік + остання відвідина
CREATE OR REPLACE VIEW vet.v_pet_card AS
SELECT p.pet_id,
       p.name                                         AS pet_name,
       s.name                                         AS species,
       b.name                                         AS breed,
       p.sex,
       vet.fn_pet_age(p.birth_date, coalesce(p.death_date, current_date)) AS age,
       p.color,
       p.chip_number,
       p.is_sterilized,
       p.death_date IS NOT NULL                       AS is_deceased,
       o.owner_id,
       concat_ws(' ', o.last_name, o.first_name, o.middle_name) AS owner_name,
       o.phone                                        AS owner_phone,
       last_visit.starts_at                           AS last_visit_at,
       last_visit.diagnosis                           AS last_diagnosis,
       (SELECT count(*) FROM vet.appointments a
         WHERE a.pet_id = p.pet_id AND a.status = 'завершено') AS visits_total
  FROM vet.pets p
  JOIN vet.owners  o USING (owner_id)
  JOIN vet.species s USING (species_id)
  LEFT JOIN vet.breeds b USING (breed_id)
  LEFT JOIN LATERAL (
        SELECT a.starts_at, mr.diagnosis
          FROM vet.appointments a
          LEFT JOIN vet.medical_records mr USING (appointment_id)
         WHERE a.pet_id = p.pet_id AND a.status = 'завершено'
         ORDER BY a.starts_at DESC
         LIMIT 1) last_visit ON true;
COMMENT ON VIEW vet.v_pet_card IS 'Картка пацієнта з даними власника та останнім візитом';

-- 2. Розклад прийомів (майбутні та сьогоднішні)
CREATE OR REPLACE VIEW vet.v_schedule AS
SELECT a.appointment_id,
       (a.starts_at AT TIME ZONE 'Europe/Kyiv')::date               AS visit_date,
       to_char(a.starts_at AT TIME ZONE 'Europe/Kyiv', 'HH24:MI')   AS time_from,
       to_char(a.ends_at   AT TIME ZONE 'Europe/Kyiv', 'HH24:MI')   AS time_to,
       r.room_number,
       v.last_name || ' ' || left(v.first_name,1) || '.' || left(coalesce(v.middle_name,''),1) || '.' AS doctor,
       sp.name                                                      AS specialization,
       p.name || ' (' || s.name || ')'                              AS patient,
       o.last_name || ' ' || o.first_name                           AS owner,
       o.phone,
       a.reason,
       a.status
  FROM vet.appointments a
  JOIN vet.veterinarians  v  USING (vet_id)
  JOIN vet.specializations sp USING (specialization_id)
  JOIN vet.rooms   r USING (room_id)
  JOIN vet.pets    p USING (pet_id)
  JOIN vet.species s ON s.species_id = p.species_id
  JOIN vet.owners  o ON o.owner_id   = p.owner_id
 WHERE a.starts_at >= date_trunc('day', now() AT TIME ZONE 'Europe/Kyiv') AT TIME ZONE 'Europe/Kyiv'
   AND a.status IN ('заплановано', 'триває');
COMMENT ON VIEW vet.v_schedule IS 'Актуальний розклад прийомів';

-- 3. Нагадування про вакцинацію: остання вакцинація кожним препаратом,
--    строк ревакцинації якої минув або настає протягом 30 днів
CREATE OR REPLACE VIEW vet.v_vaccinations_due AS
WITH last_vacc AS (
    SELECT DISTINCT ON (vc.pet_id, vc.medication_id)
           vc.pet_id, vc.medication_id, vc.vaccinated_on, vc.next_due_on
      FROM vet.vaccinations vc
     ORDER BY vc.pet_id, vc.medication_id, vc.vaccinated_on DESC
)
SELECT p.pet_id,
       p.name                     AS pet_name,
       m.name                     AS vaccine,
       lv.vaccinated_on,
       lv.next_due_on,
       lv.next_due_on - current_date AS days_left,
       CASE WHEN lv.next_due_on < current_date THEN 'прострочено' ELSE 'скоро' END AS state,
       o.last_name || ' ' || o.first_name AS owner,
       o.phone,
       o.email
  FROM last_vacc lv
  JOIN vet.pets p        USING (pet_id)
  JOIN vet.owners o      USING (owner_id)
  JOIN vet.medications m USING (medication_id)
 WHERE p.death_date IS NULL
   AND lv.next_due_on <= current_date + 30;
COMMENT ON VIEW vet.v_vaccinations_due IS 'Кому потрібна ревакцинація (для обдзвону клієнтів)';

-- 4. Фінансовий стан прийомів: нараховано / сплачено / борг
CREATE OR REPLACE VIEW vet.v_appointment_balance AS
SELECT a.appointment_id,
       a.starts_at,
       a.pet_id,
       p.owner_id,
       round(coalesce(sv.total, 0) + coalesce(pr.total, 0), 2)  AS charged,
       round(coalesce(pm.total, 0), 2)                          AS paid,
       round(coalesce(sv.total, 0) + coalesce(pr.total, 0) - coalesce(pm.total, 0), 2) AS debt
  FROM vet.appointments a
  JOIN vet.pets p USING (pet_id)
  LEFT JOIN (SELECT appointment_id, sum(quantity * unit_price) total
               FROM vet.appointment_services GROUP BY 1) sv USING (appointment_id)
  LEFT JOIN (SELECT appointment_id, sum(quantity * unit_price) total
               FROM vet.prescriptions GROUP BY 1) pr USING (appointment_id)
  LEFT JOIN (SELECT appointment_id, sum(amount) total
               FROM vet.payments GROUP BY 1) pm USING (appointment_id)
 WHERE a.status = 'завершено';

-- 5. Боржники
CREATE OR REPLACE VIEW vet.v_debtors AS
SELECT o.owner_id,
       concat_ws(' ', o.last_name, o.first_name, o.middle_name) AS owner_name,
       o.phone,
       count(*)                 AS unpaid_visits,
       sum(b.debt)              AS total_debt,
       min(b.starts_at)::date   AS oldest_unpaid
  FROM vet.v_appointment_balance b
  JOIN vet.owners o USING (owner_id)
 WHERE b.debt > 0
 GROUP BY o.owner_id
 ORDER BY total_debt DESC;
COMMENT ON VIEW vet.v_debtors IS 'Клієнти з неоплаченими прийомами';

-- 6. Навантаження лікарів за поточний місяць
CREATE OR REPLACE VIEW vet.v_vet_load_month AS
SELECT v.vet_id,
       v.last_name || ' ' || v.first_name AS doctor,
       sp.name                            AS specialization,
       count(*) FILTER (WHERE a.status = 'завершено')   AS completed,
       count(*) FILTER (WHERE a.status = 'заплановано') AS planned,
       count(*) FILTER (WHERE a.status IN ('скасовано','неявка')) AS lost,
       round(sum(extract(epoch FROM a.ends_at - a.starts_at) / 3600)
             FILTER (WHERE a.status = 'завершено'), 1)  AS hours_worked
  FROM vet.veterinarians v
  JOIN vet.specializations sp USING (specialization_id)
  LEFT JOIN vet.appointments a
         ON a.vet_id = v.vet_id
        AND a.starts_at >= date_trunc('month', current_date)
        AND a.starts_at <  date_trunc('month', current_date) + interval '1 month'
 WHERE v.is_active
 GROUP BY v.vet_id, sp.name;

-- 7. Препарати, які треба дозамовити
CREATE OR REPLACE VIEW vet.v_low_stock AS
SELECT medication_id, name, form, unit, stock_qty, min_stock_qty,
       round(stock_qty / NULLIF(min_stock_qty, 0), 2) AS stock_ratio
  FROM vet.medications
 WHERE stock_qty < min_stock_qty * 1.5
 ORDER BY stock_ratio;

-- 8. Матеріалізоване представлення: виручка по місяцях і категоріях послуг
DROP MATERIALIZED VIEW IF EXISTS vet.mv_monthly_revenue;
CREATE MATERIALIZED VIEW vet.mv_monthly_revenue AS
SELECT date_trunc('month', a.starts_at)::date AS month,
       sv.category,
       count(DISTINCT a.appointment_id)       AS visits,
       round(sum(aps.quantity * aps.unit_price), 2) AS revenue
  FROM vet.appointments a
  JOIN vet.appointment_services aps USING (appointment_id)
  JOIN vet.services sv USING (service_id)
 WHERE a.status = 'завершено'
 GROUP BY 1, 2
UNION ALL
SELECT date_trunc('month', a.starts_at)::date, 'Препарати',
       count(DISTINCT a.appointment_id),
       round(sum(pr.quantity * pr.unit_price), 2)
  FROM vet.appointments a
  JOIN vet.prescriptions pr USING (appointment_id)
 WHERE a.status = 'завершено'
 GROUP BY 1
WITH DATA;

CREATE UNIQUE INDEX ux_mv_monthly_revenue ON vet.mv_monthly_revenue (month, category);
COMMENT ON MATERIALIZED VIEW vet.mv_monthly_revenue IS
    'Виручка по місяцях; оновлення: REFRESH MATERIALIZED VIEW CONCURRENTLY vet.mv_monthly_revenue';

-- Оновлення звітів від імені власника представлення (SECURITY DEFINER),
-- щоб користувачі з роллю vet_admin могли оновлювати дані без прав власника
CREATE OR REPLACE PROCEDURE vet.sp_refresh_reports()
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
    REFRESH MATERIALIZED VIEW CONCURRENTLY vet.mv_monthly_revenue;
$$;
REVOKE ALL ON PROCEDURE vet.sp_refresh_reports() FROM PUBLIC;
