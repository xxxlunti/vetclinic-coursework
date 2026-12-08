#!/bin/bash
# Демонстрація відновлення на момент часу (PITR)
export TZ=Europe/Kyiv PGHOST=/tmp/pg PGPORT=5433
BIN=/usr/lib/postgresql/16/bin
BASE=/tmp/demo/basebackup; RESTORE=/tmp/demo/data_restored
pkill -f "$RESTORE" 2>/dev/null; rm -rf $BASE $RESTORE
q(){ psql -d vetclinic -Atc "$1"; }
echo "### 1. Перевірка налаштувань архівації WAL"
psql -d vetclinic -c "SELECT name, setting FROM pg_settings WHERE name IN ('wal_level','archive_mode','archive_command','archive_timeout') ORDER BY name"
echo "### 2. Базова резервна копія (pg_basebackup)"
echo "\$ pg_basebackup -U backup_user -D $BASE -Ft -z -Xstream -P -l \"base_\$(date +%F)\""
pg_basebackup -U backup_user -D $BASE -Ft -z -Xstream -P -l "base_$(date +%F)" 2>&1 | tail -1
ls -lh $BASE | awk 'NR>1{print "   "$5"\t"$9}'
echo
echo "### 3. Звичайна робота клініки після бекапу"
q "INSERT INTO vet.owners(last_name,first_name,phone) VALUES ('Новий','Клієнт','+380990000001') RETURNING 'додано власника id=' || owner_id"
q "SELECT 'платежів: ' || count(*) || ', сума: ' || sum(amount) FROM vet.payments"
q "SELECT pg_create_restore_point('before_maintenance') AS restore_point_lsn" | sed 's/^/точка відновлення before_maintenance, LSN: /'
sleep 2
T_GOOD=$(q "SELECT to_char(clock_timestamp(),'YYYY-MM-DD HH24:MI:SS.US TZH')")
echo "Момент часу, до якого будемо відновлювати: $T_GOOD"
sleep 2
echo
echo "### 4. АВАРІЯ: помилковий DELETE без WHERE та видалення таблиці"
echo "\$ DELETE FROM vet.payments;  DROP TABLE vet.stock_receipts;"
q "DELETE FROM vet.payments" ; q "DROP TABLE vet.stock_receipts"
q "SELECT 'платежів після аварії: ' || count(*) FROM vet.payments"
q "SELECT pg_switch_wal()" > /dev/null      # закрити поточний WAL-сегмент, щоб він потрапив до архіву
sleep 3
echo "Файлів WAL в архіві: $(ls /tmp/pg/wal_archive | wc -l)"
echo
echo "### 5. Відновлення: розпаковуємо базову копію в новий каталог"
mkdir -p $RESTORE && chmod 700 $RESTORE
tar -xzf $BASE/base.tar.gz -C $RESTORE
tar -xzf $BASE/pg_wal.tar.gz -C $RESTORE/pg_wal
cat >> $RESTORE/postgresql.auto.conf <<CONF
port = 5434
archive_mode = off
restore_command = 'cp /tmp/pg/wal_archive/%f %p'
recovery_target_time = '$T_GOOD'
recovery_target_action = 'promote'
CONF
touch $RESTORE/recovery.signal
echo "postgresql.auto.conf (додані параметри):"; tail -5 $RESTORE/postgresql.auto.conf | sed 's/^/   /'
echo "створено файл recovery.signal"
echo
echo "### 6. Запуск відновленого екземпляра (порт 5434)"
$BIN/pg_ctl -D $RESTORE -l /tmp/demo/restored.log -w start >/dev/null
sleep 2
grep -E "starting point-in-time|restored log file|recovery stopping|archive recovery complete|ready to accept" /tmp/demo/restored.log | sed -E 's/^[0-9-]+ [0-9:.]+ [A-Z+0-9]+ \[[0-9]+\] //' | sed 's/^/   /'
echo
echo "### 7. Перевірка результату"
psql -p 5434 -d vetclinic -Atc "SELECT 'платежів: ' || count(*) || ', сума: ' || sum(amount) FROM vet.payments"
psql -p 5434 -d vetclinic -Atc "SELECT 'таблиця stock_receipts: ' || count(*) || ' рядків' FROM vet.stock_receipts"
psql -p 5434 -d vetclinic -Atc "SELECT 'клієнт, доданий після бекапу: ' || last_name || ' ' || first_name FROM vet.owners WHERE phone='+380990000001'"
psql -p 5434 -d vetclinic -Atc "SELECT 'pg_is_in_recovery = ' || pg_is_in_recovery()"
$BIN/pg_ctl -D $RESTORE -w stop >/dev/null
