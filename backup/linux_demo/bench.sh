#!/bin/bash
export TZ=Europe/Kyiv PGHOST=/tmp/pg PGPORT=5433
B=/tmp/demo/bench; rm -rf $B; mkdir -p $B; cd $B
dropdb --if-exists benchdb; createdb benchdb
pgbench -i -s 40 -q benchdb >/dev/null 2>&1
echo "Розмір БД: $(psql -d benchdb -Atc "select pg_size_pretty(pg_database_size('benchdb'))")"
t(){ local s=$(date +%s.%N); "$@" >/dev/null 2>&1; printf '%.1f' $(echo "$(date +%s.%N) - $s" | bc); }
row(){ printf '%-34s | %8s с | %8s\n' "$1" "$2" "$3"; }
row "Операція" "Час" "Розмір"
row "pg_dump -Fp (plain SQL)"        $(t pg_dump -d benchdb -Fp -f p.sql) $(du -sh p.sql|cut -f1)
row "pg_dump -Fc (custom, gzip 6)"   $(t pg_dump -d benchdb -Fc -f c.dump) $(du -sh c.dump|cut -f1)
row "pg_dump -Fc -Z 0 (без стиснення)" $(t pg_dump -d benchdb -Fc -Z 0 -f c0.dump) $(du -sh c0.dump|cut -f1)
row "pg_dump -Fc -Z zstd:3"          $(t pg_dump -d benchdb -Fc -Z zstd:3 -f cz.dump) $(du -sh cz.dump|cut -f1)
row "pg_dump -Fd -j 1"               $(t pg_dump -d benchdb -Fd -j 1 -f d1) $(du -sh d1|cut -f1)
row "pg_dump -Fd -j 4"               $(t pg_dump -d benchdb -Fd -j 4 -f d4) $(du -sh d4|cut -f1)
row "pg_dump -Ft (tar)"              $(t pg_dump -d benchdb -Ft -f t.tar) $(du -sh t.tar|cut -f1)
row "pg_basebackup -Ft -z (fast ckpt)"         $(t pg_basebackup -D bb -Ft -z -Xstream --checkpoint=fast) $(du -sh bb|cut -f1)
for j in 1 4; do dropdb --if-exists r$j; createdb r$j; done
row "psql < plain SQL"               $(t psql -d r1 -q -f p.sql) "-"
dropdb r1; createdb r1
row "pg_restore -Fc -j 1"            $(t pg_restore -d r1 -j 1 c.dump) "-"
row "pg_restore -Fd -j 4"            $(t pg_restore -d r4 -j 4 d4) "-"
dropdb r1; dropdb r4; dropdb benchdb
