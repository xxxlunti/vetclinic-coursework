-- =====================================================================
--  Файл 08_trgm_benchmark.sql — заміри пошуку власника (ILIKE '%…%')
--  до і після триграмних індексів pg_trgm.
--
--  На навчальних ~150 власниках будь-який пошук займає частки мілісекунди,
--  тому для показового заміру скрипт тимчасово додає 200 000 власників і
--  ~200 000 тварин, вимірює запит без індексів і з індексами, а наприкінці
--  робить ROLLBACK — база лишається як була.
--
--  Запуск:  psql -d vetclinic -f 08_trgm_benchmark.sql > trgm_benchmark_out.txt
-- =====================================================================
\set ON_ERROR_STOP 1
SET search_path TO vet, public;
\timing off
BEGIN;

-- Генерація даних без тригерів аудиту (лише для заміру)
SET LOCAL session_replication_role = replica;
SELECT setseed(0.5);
INSERT INTO vet.owners (last_name, first_name, phone)
SELECT initcap(
         (ARRAY['ко','ва','лен','бой','ше','вчу','тка','мель','ник','гру','щук','пет','ре','ри','си','до','ро','жу'])[1 + floor(random()*18)::int] ||
         (ARRAY['ко','ва','лен','бой','ше','вчу','тка','мель','ник','гру','щук','пет','ре','ри','си','до','ро','жу'])[1 + floor(random()*18)::int] ||
         (ARRAY['енко','ук','як','ський','чук','ич','ов','ець'])[1 + floor(random()*8)::int]),
       (ARRAY['Олена','Іван','Марія','Петро','Ольга','Андрій','Ірина','Сергій'])[1 + floor(random()*8)::int],
       '+38099' || lpad(g::text, 7, '0')
  FROM generate_series(1, 200000) g;
INSERT INTO vet.pets (owner_id, species_id, name)
SELECT o.owner_id, 2,
       (ARRAY['Мурчик','Барсик','Сімба','Лея','Пушок','Тайсон','Рижик','Кузя','Ґудзик','Зефір'])[1 + floor(random()*10)::int]
       || CASE WHEN random() < 0.3 THEN ' ' || (ARRAY['Перший','Малий','Старший'])[1 + floor(random()*3)::int] ELSE '' END
  FROM vet.owners o, generate_series(1, 1 + (random() < 0.3)::int)
 WHERE o.phone LIKE '+38099%';
SET LOCAL session_replication_role = origin;

SELECT (SELECT count(*) FROM vet.owners) AS owners, (SELECT count(*) FROM vet.pets) AS pets;

-- ---------------------------------------------------------------------
--  1. ДО: триграмних індексів немає
-- ---------------------------------------------------------------------
DROP INDEX vet.ix_owners_last_trgm, vet.ix_owners_first_trgm, vet.ix_owners_phone_trgm, vet.ix_pets_name_trgm;
ANALYZE vet.owners, vet.pets;

\echo '===== ДО (без pg_trgm): пошук «грущук» ====='
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON)
WITH hits AS (
    SELECT owner_id FROM vet.owners WHERE last_name  ILIKE '%грущук%'
    UNION SELECT owner_id FROM vet.owners WHERE first_name ILIKE '%грущук%'
    UNION SELECT owner_id FROM vet.owners WHERE phone      LIKE  '%грущук%'
    UNION SELECT owner_id FROM vet.pets   WHERE name       ILIKE '%грущук%')
SELECT count(*) FROM hits;

\echo '===== ДО (без pg_trgm): пошук за фрагментом телефону «0123» ====='
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON)
SELECT count(*) FROM vet.owners WHERE phone LIKE '%0123%';

-- ---------------------------------------------------------------------
--  2. ПІСЛЯ: GIN-індекси gin_trgm_ops (як у 01_schema.sql)
-- ---------------------------------------------------------------------
\timing on
CREATE INDEX ix_owners_last_trgm  ON vet.owners USING gin (last_name  gin_trgm_ops);
CREATE INDEX ix_owners_first_trgm ON vet.owners USING gin (first_name gin_trgm_ops);
CREATE INDEX ix_owners_phone_trgm ON vet.owners USING gin (phone gin_trgm_ops);
CREATE INDEX ix_pets_name_trgm    ON vet.pets   USING gin (name gin_trgm_ops);
\timing off
ANALYZE vet.owners, vet.pets;

\echo '===== ПІСЛЯ (pg_trgm): пошук «грущук» ====='
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON)
WITH hits AS (
    SELECT owner_id FROM vet.owners WHERE last_name  ILIKE '%грущук%'
    UNION SELECT owner_id FROM vet.owners WHERE first_name ILIKE '%грущук%'
    UNION SELECT owner_id FROM vet.owners WHERE phone      LIKE  '%грущук%'
    UNION SELECT owner_id FROM vet.pets   WHERE name       ILIKE '%грущук%')
SELECT count(*) FROM hits;

\echo '===== ПІСЛЯ (pg_trgm): пошук за фрагментом телефону «0123» ====='
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON)
SELECT count(*) FROM vet.owners WHERE phone LIKE '%0123%';

\echo '===== Розмір індексів ====='
SELECT indexrelid::regclass AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
  FROM pg_index WHERE indexrelid::regclass::text LIKE '%trgm%';

ROLLBACK;
