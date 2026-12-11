#!/usr/bin/env bash
# =====================================================================
#  Створення бази даних vetclinic з нуля (Linux / macOS)
#  Запуск: ./install.sh      (змінні PGHOST, PGPORT, PGUSER — за потреби)
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")"
export PGUSER="${PGUSER:-postgres}" PGCLIENTENCODING=UTF8

echo "== Створення бази vetclinic"
psql -d postgres -v ON_ERROR_STOP=1 -q \
     -c "DROP DATABASE IF EXISTS vetclinic WITH (FORCE)" \
     -c "CREATE DATABASE vetclinic ENCODING 'UTF8' TEMPLATE template0"

for f in 01_schema.sql 02_functions_triggers.sql 03_views.sql 04_roles.sql 05_seed_data.sql; do
    echo "== $f"
    psql -d vetclinic -v ON_ERROR_STOP=1 -q -1 -f "$f" || { echo "ПІДСУМОК: ПОМИЛКА у $f, установку зупинено"; exit 1; }
done

echo
echo "== Автоматичні тести (07_tests.sql)"
if psql -d vetclinic -v ON_ERROR_STOP=1 -q -f 07_tests.sql; then
    echo "ПІДСУМОК: базу даних vetclinic створено, усі тести пройдено."
else
    echo "ПІДСУМОК: ТЕСТИ НЕ ПРОЙДЕНО (див. рядки [FAIL] вище)."
    exit 2
fi
