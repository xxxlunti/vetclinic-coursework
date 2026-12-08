# =====================================================================
#  Відновлення БД з логічної копії (pg_restore)
#  Приклади:
#    .\restore_logical.ps1 -DumpFile D:\pg_backup\dumps\vetclinic_20261202_2300.dump
#    .\restore_logical.ps1 -DumpFile ... -Target vetclinic_test          # у тестову БД
#    .\restore_logical.ps1 -DumpFile ... -Target vetclinic -Table payments # лише дані однієї таблиці
# =====================================================================
param(
    [Parameter(Mandatory = $true)] [string]$DumpFile,
    [string]$Target = "vetclinic_restored",
    [string]$Table  = "",
    [int]$Jobs = 4
)
. "$PSScriptRoot\config.ps1"
$ErrorActionPreference = "Continue"   # помилки зовнішніх програм перевіряємо через $LASTEXITCODE
$log = Join-Path $LogDir ("restore_{0:yyyyMMdd_HHmm}.log" -f (Get-Date))

# Перевірка контрольної суми, якщо вона є
if (Test-Path "$DumpFile.sha256") {
    $expected = (Get-Content "$DumpFile.sha256").Trim()
    $actual   = (Get-FileHash $DumpFile -Algorithm SHA256).Hash
    if ($expected -ne $actual) { Write-Log "Контрольна сума не збігається!" $log; exit 1 }
    Write-Log "Контрольна сума SHA-256 збігається" $log
}

if ($Table) {
    # Вибіркове відновлення даних однієї таблиці (таблиця має існувати і бути порожньою)
    Write-Log "Відновлення даних таблиці vet.$Table у БД $Target" $log
    & "$PgBin\pg_restore.exe" -h $PgHost -p $PgPort -U postgres -d $Target `
        --data-only --disable-triggers -n vet -t $Table $DumpFile
}
else {
    Write-Log "Створення БД $Target і повне відновлення ($Jobs потоки)" $log
    & "$PgBin\createdb.exe" -h $PgHost -p $PgPort -U postgres -T template0 -E UTF8 $Target
    & "$PgBin\pg_restore.exe" -h $PgHost -p $PgPort -U postgres -d $Target `
        -j $Jobs --exit-on-error $DumpFile
}
if ($LASTEXITCODE -ne 0) { Write-Log "ПОМИЛКА відновлення, код $LASTEXITCODE" $log; exit 1 }

# Контроль: кількість рядків в основних таблицях
& "$PgBin\psql.exe" -h $PgHost -p $PgPort -U postgres -d $Target -c `
  "SELECT relname AS table, n_live_tup AS rows FROM pg_stat_user_tables WHERE schemaname='vet' ORDER BY 1"
Write-Log "Відновлення завершено" $log
