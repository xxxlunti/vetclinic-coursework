@echo off
rem =====================================================================
rem  Створення бази даних vetclinic з нуля (Windows)
rem  Запуск: install.bat   (потрібен пароль користувача postgres)
rem =====================================================================
chcp 65001 > nul
set PGCLIENTENCODING=UTF8
set PSQL="C:\Program Files\PostgreSQL\16\bin\psql.exe"
set PGUSER=postgres
cd /d %~dp0

%PSQL% -d postgres -c "DROP DATABASE IF EXISTS vetclinic WITH (FORCE)" -c "CREATE DATABASE vetclinic ENCODING 'UTF8' TEMPLATE template0" || goto :error
for %%f in (01_schema.sql 02_functions_triggers.sql 03_views.sql 04_roles.sql 05_seed_data.sql) do (
    echo == %%f
    %PSQL% -d vetclinic -v ON_ERROR_STOP=1 -q -1 -f %%f || goto :error
)
echo.
echo == Автоматичні тести
%PSQL% -d vetclinic -q -f 07_tests.sql
echo.
echo Базу даних vetclinic створено успішно.
pause
exit /b 0
:error
echo ПОМИЛКА під час виконання скрипту.
pause
exit /b 1
