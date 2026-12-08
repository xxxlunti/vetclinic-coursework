#!/bin/bash
# Демонстрація логічного резервного копіювання (виконується від postgres)
export TZ=Europe/Kyiv PGHOST=/tmp/pg PGPORT=5433
t(){ local s=$(date +%s.%N); "$@"; local rc=$?; printf '   час виконання: %.2f с\n' $(echo "$(date +%s.%N) - $s" | bc); return $rc; }
B=/tmp/demo/backups; rm -rf $B; mkdir -p $B; cd $B
echo '$ pg_dump --version'; pg_dump --version
TS=$(date +%Y%m%d_%H%M)
echo; echo "### 1. Чотири формати pg_dump"
echo "\$ pg_dump -d vetclinic -Fp -f vetclinic_$TS.sql"
t pg_dump -d vetclinic -Fp -f vetclinic_$TS.sql
echo "\$ pg_dump -d vetclinic -Fc -Z 6 -f vetclinic_$TS.dump"
t pg_dump -d vetclinic -Fc -Z 6 -f vetclinic_$TS.dump
echo "\$ pg_dump -d vetclinic -Fd -j 4 -f vetclinic_${TS}_dir"
t pg_dump -d vetclinic -Fd -j 4 -f vetclinic_${TS}_dir
echo "\$ pg_dump -d vetclinic -Ft -f vetclinic_$TS.tar"
t pg_dump -d vetclinic -Ft -f vetclinic_$TS.tar
echo "\$ pg_dumpall --globals-only -f globals_$TS.sql"
pg_dumpall --globals-only -f globals_$TS.sql
echo; echo '$ du -sh *'; du -sh * | sort -k2
echo; echo "### 2. Зміст архіву (pg_restore -l), перші рядки"
echo "\$ pg_restore -l vetclinic_$TS.dump | head -25"
pg_restore -l vetclinic_$TS.dump | head -25
echo; echo "### 3. Повне відновлення у нову БД"
echo '$ createdb -T template0 vetclinic_restored'
createdb -T template0 vetclinic_restored
echo "\$ pg_restore -d vetclinic_restored -j 4 --exit-on-error vetclinic_$TS.dump"
t pg_restore -d vetclinic_restored -j 4 --exit-on-error vetclinic_$TS.dump
echo; echo "### 4. Перевірка: порівняння кількості рядків у вихідній і відновленій БД"
Q="SELECT 'owners' t, count(*) FROM vet.owners UNION ALL SELECT 'pets', count(*) FROM vet.pets UNION ALL SELECT 'appointments', count(*) FROM vet.appointments UNION ALL SELECT 'payments', count(*) FROM vet.payments UNION ALL SELECT 'sum(payments)', sum(amount) FROM vet.payments"
psql -d vetclinic -Atc "$Q" > /tmp/demo/a.txt
psql -d vetclinic_restored -Atc "$Q" > /tmp/demo/b.txt
paste -d'|' /tmp/demo/a.txt /tmp/demo/b.txt | awk -F'|' '{printf "   %-15s вихідна=%-12s відновлена=%-12s %s\n",$1,$2,$4,($2==$4?"OK":"РОЗБІЖНІСТЬ")}'
echo; echo "### 5. Вибіркове відновлення однієї таблиці після помилкового видалення"
echo "\$ psql -d vetclinic_restored -c 'TRUNCATE vet.payments'   -- імітація помилки оператора"
psql -d vetclinic_restored -qc "TRUNCATE vet.payments"
psql -d vetclinic_restored -Atc "SELECT 'payments після TRUNCATE: ' || count(*) FROM vet.payments"
echo "\$ pg_restore -d vetclinic_restored --data-only -t payments --disable-triggers vetclinic_$TS.dump"
pg_restore -d vetclinic_restored --data-only -t payments --disable-triggers vetclinic_$TS.dump
psql -d vetclinic_restored -Atc "SELECT 'payments після відновлення: ' || count(*) FROM vet.payments"
echo; echo "### 6. Відновлення з plain SQL через psql"
dropdb --if-exists vetclinic_sql; createdb -T template0 vetclinic_sql
echo "\$ psql -d vetclinic_sql -v ON_ERROR_STOP=1 -q -o /dev/null -f vetclinic_$TS.sql"
t psql -d vetclinic_sql -v ON_ERROR_STOP=1 -q -o /dev/null -f vetclinic_$TS.sql
psql -d vetclinic_sql -Atc "SELECT 'appointments: ' || count(*) FROM vet.appointments"
dropdb vetclinic_restored; dropdb vetclinic_sql
