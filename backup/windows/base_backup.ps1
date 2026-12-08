# =====================================================================
#  Щотижнева фізична (базова) копія кластера для PITR (pg_basebackup)
#  Потребує: wal_level=replica, archive_mode=on, роль з атрибутом REPLICATION
# =====================================================================
. "$PSScriptRoot\config.ps1"
$ErrorActionPreference = "Continue"   # помилки зовнішніх програм перевіряємо через $LASTEXITCODE
$stamp  = Get-Date -Format "yyyyMMdd_HHmm"
$target = Join-Path $BaseDir "base_$stamp"
$log    = Join-Path $LogDir "basebackup_$stamp.log"

try {
    Write-Log "Початок базового резервного копіювання у $target" $log
    & "$PgBin\pg_basebackup.exe" -h $PgHost -p $PgPort -U $BackupUser --no-password `
        -D $target -Ft -z -Xstream --checkpoint=fast -P -l "base_$stamp" 2>&1 |
        ForEach-Object { Write-Log $_ $log }
    if ($LASTEXITCODE -ne 0) { throw "pg_basebackup завершився з кодом $LASTEXITCODE" }

    # Перевірка копії за маніфестом (PostgreSQL 13+)
    & "$PgBin\pg_verifybackup.exe" -n $target 2>&1 | ForEach-Object { Write-Log $_ $log }
    if ($LASTEXITCODE -ne 0) { throw "pg_verifybackup виявив помилки" }

    # Ротація: залишаємо $KeepBaseCount останніх копій
    $old = Get-ChildItem $BaseDir -Directory | Sort-Object Name -Descending | Select-Object -Skip $KeepBaseCount
    foreach ($o in $old) { Remove-Item $o.FullName -Recurse -Force; Write-Log "Видалено стару копію $($o.Name)" $log }

    # Очищення архіву WAL: файли, старші за початок найстарішої збереженої копії, більше не потрібні
    $oldest = Get-ChildItem $BaseDir -Directory | Sort-Object Name | Select-Object -First 1
    $label  = Get-ChildItem $WalArchive -Filter "*.backup" |
              Where-Object { $_.LastWriteTime -ge $oldest.CreationTime } |
              Sort-Object Name | Select-Object -First 1
    if ($label) {
        & "$PgBin\pg_archivecleanup.exe" $WalArchive $label.Name
        Write-Log "Архів WAL очищено до $($label.Name)" $log
    }
    Write-Log "Базову копію створено успішно" $log
    exit 0
}
catch { Write-Log "ПОМИЛКА: $_" $log; exit 1 }
