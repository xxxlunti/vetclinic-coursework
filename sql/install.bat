@echo off
rem =====================================================================
rem  Створення бази даних vetclinic з нуля (Windows)
rem  Запуск: install.bat   (потрібен пароль користувача postgres)
rem  Кожен скрипт виконується з ON_ERROR_STOP=1 в одній транзакції (-1):
rem  при першій же помилці установка зупиняється з кодом 1.
rem =====================================================================
chcp 65001 > nul
setlocal
set PGCLIENTENCODING=UTF8
if not defined PSQL set PSQL="D:\PostgreSQL\16\bin\psql.exe"
set PGUSER=postgres
cd /d %~dp0

echo == Створення бази vetclinic
%PSQL% -d postgres -v ON_ERROR_STOP=1 -q -c "DROP DATABASE IF EXISTS vetclinic WITH (FORCE)" -c "CREATE DATABASE vetclinic ENCODING 'UTF8' TEMPLATE template0" || goto :error

for %%f in (01_schema.sql 02_functions_triggers.sql 03_views.sql 04_roles.sql 05_seed_data.sql) do (
    echo == %%f
    %PSQL% -d vetclinic -v ON_ERROR_STOP=1 -q -1 -f %%f || goto :error
)

echo.
echo == Автоматичні тести (07_tests.sql)
%PSQL% -d vetclinic -v ON_ERROR_STOP=1 -q -f 07_tests.sql
if errorlevel 1 goto :tests_failed

echo.
echo =====================================================================
echo  ПІДСУМОК: базу даних vetclinic створено, усі тести пройдено.
echo  Вхід у веб-застосунок: admin / Admin#2026, reception / Reception#2026,
echo                         dr.kovalenko / Doctor#2026
echo =====================================================================
pause
exit /b 0

:tests_failed
echo.
echo =====================================================================
echo  ПІДСУМОК: базу створено, але ТЕСТИ НЕ ПРОЙДЕНО (див. рядки [FAIL] вище).
echo =====================================================================
pause
exit /b 2

:error
echo.
echo =====================================================================
echo  ПІДСУМОК: ПОМИЛКА під час створення бази (див. повідомлення вище).
echo  Установку зупинено, наступні скрипти не виконувались.
echo =====================================================================
pause
exit /b 1
