# =====================================================================
#  Спільні налаштування скриптів резервного копіювання (Windows)
#  Курсова робота «Облік пацієнтів і прийомів ветеринарної клініки»
# =====================================================================
$PgVersion   = "16"
$PgBin       = "C:\Program Files\PostgreSQL\$PgVersion\bin"
$PgData      = "C:\Program Files\PostgreSQL\$PgVersion\data"
$PgService   = "postgresql-x64-$PgVersion"
$PgHost      = "localhost"
$PgPort      = 5432
$DbName      = "vetclinic"
$BackupUser  = "backup_user"          # пароль зберігається у %APPDATA%\postgresql\pgpass.conf

$BackupRoot  = "D:\pg_backup"
$DumpDir     = Join-Path $BackupRoot "dumps"       # логічні копії pg_dump
$BaseDir     = Join-Path $BackupRoot "base"        # фізичні копії pg_basebackup
$WalArchive  = Join-Path $BackupRoot "wal_archive" # архів WAL (archive_command)
$LogDir      = Join-Path $BackupRoot "logs"

$KeepDumpsDays = 14   # скільки днів зберігати щоденні дампи
$KeepBaseCount = 2    # скільки останніх базових копій зберігати

foreach ($d in $DumpDir, $BaseDir, $WalArchive, $LogDir) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
}

function Write-Log([string]$Message, [string]$File) {
    $line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message
    Write-Host $line
    Add-Content -Path $File -Value $line -Encoding UTF8
}
