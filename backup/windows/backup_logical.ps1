# =====================================================================
#  Щоденне логічне резервне копіювання БД vetclinic (pg_dump)
#  Запуск: powershell -ExecutionPolicy Bypass -File backup_logical.ps1
# =====================================================================
. "$PSScriptRoot\config.ps1"
$ErrorActionPreference = "Continue"   # помилки зовнішніх програм перевіряємо через $LASTEXITCODE
$stamp = Get-Date -Format "yyyyMMdd_HHmm"
$log   = Join-Path $LogDir "logical_$stamp.log"
$dump  = Join-Path $DumpDir "${DbName}_$stamp.dump"
$glob  = Join-Path $DumpDir "globals_$stamp.sql"

try {
    Write-Log "Початок резервного копіювання БД $DbName" $log

    # 1. Дамп бази у форматі custom (стиснений, придатний для pg_restore -j)
    & "$PgBin\pg_dump.exe" -h $PgHost -p $PgPort -U $BackupUser -d $DbName `
        -Fc -Z 6 --no-password -f $dump 2>&1 | ForEach-Object { Write-Log $_ $log }
    if ($LASTEXITCODE -ne 0) { throw "pg_dump завершився з кодом $LASTEXITCODE" }

    # 2. Глобальні об'єкти кластера: ролі, табличні простори
    & "$PgBin\pg_dumpall.exe" -h $PgHost -p $PgPort -U postgres --globals-only `
        --no-password -f $glob 2>&1 | ForEach-Object { Write-Log $_ $log }
    if ($LASTEXITCODE -ne 0) { throw "pg_dumpall завершився з кодом $LASTEXITCODE" }

    # 3. Перевірка цілісності архіву: pg_restore повинен прочитати його зміст
    $toc = & "$PgBin\pg_restore.exe" -l $dump
    if ($LASTEXITCODE -ne 0 -or $toc.Count -lt 10) { throw "Архів пошкоджено або порожній" }
    $sizeMb = [math]::Round((Get-Item $dump).Length / 1MB, 2)
    Write-Log "Створено $dump ($sizeMb МБ, об'єктів у змісті: $($toc.Count))" $log

    # 4. Контрольна сума для виявлення пошкодження файлу під час зберігання
    (Get-FileHash $dump -Algorithm SHA256).Hash | Set-Content "$dump.sha256"

    # 5. Ротація: видалення копій, старших за $KeepDumpsDays днів
    Get-ChildItem $DumpDir -File |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$KeepDumpsDays) } |
        ForEach-Object { Remove-Item $_.FullName; Write-Log "Видалено застарілу копію $($_.Name)" $log }

    Write-Log "Резервне копіювання завершено успішно" $log
    exit 0
}
catch {
    Write-Log "ПОМИЛКА: $_" $log
    exit 1
}
