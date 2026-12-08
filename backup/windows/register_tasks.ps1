# =====================================================================
#  Реєстрація завдань у Планувальнику завдань Windows
#  Запускати від імені адміністратора.
# =====================================================================
$dir = $PSScriptRoot
$ps  = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File"

# Щоденний логічний дамп о 23:00
schtasks /Create /F /TN "VetClinic\DailyDump" /SC DAILY /ST 23:00 `
    /RU SYSTEM /TR "$ps `"$dir\backup_logical.ps1`""

# Щотижнева базова копія для PITR — неділя 02:00
schtasks /Create /F /TN "VetClinic\WeeklyBaseBackup" /SC WEEKLY /D SUN /ST 02:00 `
    /RU SYSTEM /TR "$ps `"$dir\base_backup.ps1`""

schtasks /Query /TN "VetClinic\" /FO LIST
