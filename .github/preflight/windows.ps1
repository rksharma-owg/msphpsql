$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = $env:GITHUB_WORKSPACE
$moduleRoot = Join-Path $env:RUNNER_TEMP 'php-release-pester'
Save-Module -Name Pester -RequiredVersion 4.10.1 -Repository PSGallery -Path $moduleRoot -Force
Import-Module (Join-Path $moduleRoot 'Pester/4.10.1/Pester.psd1') -Force
$result = Invoke-Pester -Script .\buildscripts\php_release.Tests.ps1 -PassThru
if ($result.TotalCount -lt 7 -or $result.PassedCount -ne $result.TotalCount -or $result.SkippedCount -ne 0) {
    throw 'PHP release-selection tests failed or did not run'
}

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
foreach ($driver in 'sqlsrv','pdo_sqlsrv') {
    python -u builddrivers.py "--PHPVER=$version" "--DRIVER=$driver" --ARCH=x64 --THREAD=nts "--SOURCE=$root\source" --TESTING --NO_RENAME
    Copy-Item "php_$driver.dll" "$phpDir\ext\"
    Copy-Item *.pdb "$phpDir\ext\"
    $runner = "php-sdk\phpdev\vs17\x64\php-$version-src\run-tests.php"
    Copy-Item $runner "$root\test\functional\$driver\"
}
Pop-Location
Copy-Item "$phpDir\php.ini-development" "$phpDir\php.ini"
Add-Content "$phpDir\php.ini" @("extension_dir=$phpDir\ext", 'extension=php_sqlsrv.dll', 'extension=php_pdo_sqlsrv.dll', 'variables_order=EGPCS', 'zend.exception_ignore_args=1')
& $php --ri sqlsrv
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
# LocalDB supports Windows integrated authentication on this runner.
# Load the same SQL and BCP fixtures as the upstream setup helper.
Push-Location test/functional/setup
$bcpOptions = @()
if ((bcp -v | Out-String) -match 'Version:\s*(\d+)' -and [int]$Matches[1] -ge 18) {
    $bcpOptions = @('-Yo', '-u')
}
foreach ($driver in 'sqlsrv','pdo_sqlsrv') {
    $db = "${driver}_testdb"
    (Get-Content create_db.sql -Raw).Replace('TEST_DB', $db) |
        sqlcmd -S $env:MSSQL_SERVER -E -C -b -d master
    foreach ($fixture in 'test_types.sql','168256.sql','cd_info.sql','tracks.sql') {
        sqlcmd -S $env:MSSQL_SERVER -E -C -b -I -d $db -i $fixture
    }
    foreach ($pair in @(@('cd_info','cd_info'),@('tracks','tracks'),@('test_streamable_types','test_streamable_types'),@('159137','xml'),@('168256','168256'))) {
        bcp "$db..$($pair[0])" in "$($pair[1]).dat" -f "$($pair[1]).fmt" -q -T -S $env:MSSQL_SERVER @bcpOptions
    }
    sqlcmd -S $env:MSSQL_SERVER -E -C -b -d $db -Q "IF NOT EXISTS (SELECT 1 FROM dbo.cd_info) THROW 50000, 'Test fixture missing', 1;"
}
Pop-Location
# Windows drops empty variables when the PHPT runner starts a child process.
# Store the empty credential fields in the disposable test config instead.
$server = $env:MSSQL_SERVER
foreach ($driver in 'sqlsrv','pdo_sqlsrv') {
    $setup = Join-Path "$root/test/functional/$driver" 'MsSetup.inc'
    $content = (Get-Content $setup -Raw).Replace("'TARGET_SERVER'", "'$server'").
        Replace("'TARGET_DATABASE'", "'${driver}_testdb'").
        Replace("'TARGET_USERNAME'", "''").Replace("'TARGET_PASSWORD'", "''")
    Set-Content -Path $setup -Value $content
}
[Environment]::SetEnvironmentVariable('MSSQL_SERVER', $null, 'Process')
[Environment]::SetEnvironmentVariable('MSSQL_USER', $null, 'Process')
[Environment]::SetEnvironmentVariable('MSSQL_PASSWORD', $null, 'Process')
$env:MSSQL_DATABASE_NAME = 'pdo_sqlsrv_testdb'

# The cursor regression is a contribution test, so run a temporary copy against
# the baseline and require the original exception before running the upstream suites.
$regression = 'pdo_prepare_cursor_option_order.phpt'
$regressionPath = "test/functional/pdo_sqlsrv/$regression"
git show "$($env:PATCH):$regressionPath" | Set-Content $regressionPath
Push-Location test/functional/pdo_sqlsrv
$env:REPORT_EXIT_STATUS = '1'
$PSNativeCommandUseErrorActionPreference = $false
& $php run-tests.php -P --no-color --show-diff $regression | Tee-Object ../cursor-baseline-regression.log
$baselineExit = $LASTEXITCODE
$PSNativeCommandUseErrorActionPreference = $true
if ($baselineExit -ne 1 -or -not (Select-String 'SQLSTATE\[IMSSP\].*PDO::SQLSRV_ATTR_CURSOR_SCROLL_TYPE' ../cursor-baseline-regression.log)) {
    throw 'Baseline did not fail with the cursor-order exception'
}
Remove-Item $regression
Remove-Item Env:REPORT_EXIT_STATUS
Pop-Location
choco install opencppcoverage -y
$coverage = 'C:\Program Files\OpenCppCoverage\OpenCppCoverage.exe'
$failed = @()
foreach ($driver in 'sqlsrv','pdo_sqlsrv') {
    $env:MSSQL_DATABASE_NAME = "${driver}_testdb"
    Push-Location "test/functional/$driver"
    $PSNativeCommandUseErrorActionPreference = $false
    & $coverage --sources "$root\buildscripts" --modules "php_$driver.dll" --cover_children --export_type "cobertura:$root\coverage-$driver.xml" -- $php run-tests.php -P *.phpt --no-color --show-diff | Tee-Object "../$driver.log"
    $coverageExit = $LASTEXITCODE
    $PSNativeCommandUseErrorActionPreference = $true
    if ($coverageExit -ne 0 -and $coverageExit -ne 1) { throw "OpenCppCoverage failed ($coverageExit)" }
    if (-not (Test-Path "$root\coverage-$driver.xml")) { throw 'Coverage profile missing' }
    python "$root\test\tools\retry_failed_tests.py" --log "../$driver.log" -- $php run-tests.php -P --no-color --show-diff
    if (Get-ChildItem *.diff) { $failed += $driver }
    Pop-Location
}
if ($failed) { throw "PHPT failures in $($failed -join ', ')" }
