$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = $env:GITHUB_WORKSPACE
$release = (Invoke-RestMethod https://windows.php.net/downloads/releases/releases.json).'8.5'
$version = ($release.version -split '-', 2)[0]
if ($version -notmatch '^8\.5\.\d+$') { throw 'PHP 8.5 release is missing' }
$phpDir = Join-Path $env:RUNNER_TEMP 'php-runtime'
$zip = Join-Path $env:RUNNER_TEMP 'php.zip'
Invoke-WebRequest "https://windows.php.net/downloads/releases/php-$($release.version)-nts-Win32-vs17-x64.zip" -OutFile $zip
Expand-Archive $zip $phpDir
$env:Path = "$phpDir;$env:Path"
$php = Join-Path $phpDir 'php.exe'
& $php -v
$msi = Join-Path $env:RUNNER_TEMP 'msodbcsql.msi'
if (-not (Get-OdbcDriver -Platform '64-bit' | Where-Object Name -eq 'ODBC Driver 18 for SQL Server')) {
    Invoke-WebRequest 'https://go.microsoft.com/fwlink/?linkid=2345415' -OutFile $msi
    $install = Start-Process msiexec.exe -Wait -PassThru -ArgumentList @(
        '/i', ('"{0}"' -f $msi), '/quiet', '/norestart', 'IACCEPTMSODBCSQLLICENSETERMS=YES', 'ADDLOCAL=ALL'
    )
    if ($install.ExitCode -notin 0,3010) { throw "ODBC install failed ($($install.ExitCode))" }
}
Get-OdbcDriver -Name 'ODBC Driver 18 for SQL Server' -Platform '64-bit'
python test/tools/test_retry_failed_tests.py
python test/tools/test_phpt_output.py
$instance = 'msphpsql_cursor'
$env:MSSQL_SERVER = "(localdb)\$instance"
$env:MSSQL_DRIVER_NAME = 'ODBC Driver 18 for SQL Server'
Push-Location buildscripts
foreach ($driver in 'pdo_sqlsrv') {
    python -u builddrivers.py "--PHPVER=$version" "--DRIVER=$driver" --ARCH=x64 --THREAD=nts "--SOURCE=$root\source" --TESTING --NO_RENAME
    Copy-Item "php_$driver.dll" "$phpDir\ext\"
    Copy-Item *.pdb "$phpDir\ext\"
    $runner = "php-sdk\phpdev\vs17\x64\php-$version-src\run-tests.php"
    Copy-Item $runner "$root\test\functional\$driver\"
}
Pop-Location
Copy-Item "$phpDir\php.ini-development" "$phpDir\php.ini"
Add-Content "$phpDir\php.ini" @("extension_dir=$phpDir\ext", 'extension=php_pdo_sqlsrv.dll', 'variables_order=EGPCS', 'zend.exception_ignore_args=1')
& $php --ri pdo_sqlsrv
# Use an explicit test instance rather than automatic instance creation.
sqllocaldb versions
sqllocaldb create $instance
for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
        sqllocaldb start $instance
        sqlcmd -S $env:MSSQL_SERVER -E -C -b -l 5 -Q 'SELECT @@VERSION;'
        break
    } catch {
        if ($attempt -eq 3) {
            $instanceLog = Join-Path $env:LOCALAPPDATA "Microsoft/Microsoft SQL Server Local DB/Instances/$instance/error.log"
            if (Test-Path $instanceLog) { Get-Content $instanceLog -Tail 40 }
            throw
        }
        Start-Sleep -Seconds 5
    }
}
# Inspect literal values on the unmodified patch after the full regression
# failed its first, cursor-first control under Windows.
& $php "$env:RUNNER_TEMP/preflight-control/windows-cursor-diagnostic.php"
