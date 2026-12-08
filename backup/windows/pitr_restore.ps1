# =====================================================================
#  Відновлення кластера на момент часу (Point-In-Time Recovery)
#  УВАГА: зупиняє службу PostgreSQL. Поточний каталог даних не видаляється,
#  а перейменовується на data_broken_<час> — його можна дослідити пізніше.
#
#  Приклади:
#    .\pitr_restore.ps1 -TargetTime "2026-12-02 14:35:00+02"
#    .\pitr_restore.ps1 -TargetName "before_maintenance"
#    .\pitr_restore.ps1                       # до кінця архіву WAL (останній стан)
#  Запускати від імені адміністратора.
# =====================================================================
param(
    [string]$TargetTime = "",
    [string]$TargetName = "",
    [string]$BaseBackup = ""          # за замовчуванням — найновіша копія
)
. "$PSScriptRoot\config.ps1"
$ErrorActionPreference = "Stop"
$log = Join-Path $LogDir ("pitr_{0:yyyyMMdd_HHmm}.log" -f (Get-Date))

if (-not $BaseBackup) {
    $BaseBackup = (Get-ChildItem $BaseDir -Directory | Sort-Object Name -Descending | Select-Object -First 1).FullName
}
Write-Log "Базова копія: $BaseBackup" $log

# 1. Зупинка служби
Write-Log "Зупинка служби $PgService" $log
Stop-Service $PgService

# 2. Збереження пошкодженого каталогу даних
$broken = "$PgData`_broken_{0:yyyyMMdd_HHmm}" -f (Get-Date)
Rename-Item $PgData $broken
Write-Log "Поточні дані перенесено у $broken" $log

# 3. Розпакування базової копії (tar.exe є у Windows 10/11)
New-Item -ItemType Directory $PgData | Out-Null
tar -xzf (Join-Path $BaseBackup "base.tar.gz") -C $PgData
tar -xzf (Join-Path $BaseBackup "pg_wal.tar.gz") -C (Join-Path $PgData "pg_wal")

# 4. Конфігурація файлів (pg_hba.conf, postgresql.conf) беремо з поточного кластера
Copy-Item (Join-Path $broken "postgresql.conf") $PgData -Force
Copy-Item (Join-Path $broken "pg_hba.conf")     $PgData -Force

# 5. Параметри відновлення
$archive = $WalArchive -replace '\\', '\\\\'
$conf = @("restore_command = 'copy `"$archive\\%f`" `"%p`"'",
          "recovery_target_action = 'promote'")
if ($TargetTime) { $conf += "recovery_target_time = '$TargetTime'" }
if ($TargetName) { $conf += "recovery_target_name = '$TargetName'" }
Add-Content (Join-Path $PgData "postgresql.auto.conf") $conf -Encoding ASCII
New-Item (Join-Path $PgData "recovery.signal") -ItemType File | Out-Null
Write-Log ("Параметри відновлення: " + ($conf -join "; ")) $log

# 6. Права доступу для облікового запису служби
icacls $PgData /grant "NT AUTHORITY\NetworkService:(OI)(CI)F" /T /Q | Out-Null

# 7. Запуск: сервер відтворить WAL до цільової точки і перейде в звичайний режим
Start-Service $PgService
Write-Log "Служба запущена. Хід відновлення дивіться у $PgData\log" $log
Start-Sleep -Seconds 10
& "$PgBin\psql.exe" -h $PgHost -p $PgPort -U postgres -d $DbName -c "SELECT pg_is_in_recovery(), now()"
