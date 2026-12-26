#!/usr/bin/env bash
set -euo pipefail
root="$GITHUB_WORKSPACE"
export MSSQL_USER=sa MSSQL_DRIVER_NAME='ODBC Driver 18 for SQL Server'
export MSSQL_PASSWORD="LocalAa9$(openssl rand -hex 18)"
echo "::add-mask::$MSSQL_PASSWORD"
export MSSQL_SA_PASSWORD="$MSSQL_PASSWORD" SQLCMDPASSWORD="$MSSQL_PASSWORD"
export MSSQL_SERVER=127.0.0.1
coverage=()
if [[ "$RUNNER_OS" == Linux ]]; then
  python3 test/tools/test_linux_php_bootstrap.py
  sudo add-apt-repository ppa:ondrej/php -y
  if ! dpkg -s packages-microsoft-prod >/dev/null 2>&1; then
    curl -fsSLo "$RUNNER_TEMP/msprod.deb" "https://packages.microsoft.com/config/ubuntu/$(lsb_release -rs)/packages-microsoft-prod.deb"
    sudo dpkg -i "$RUNNER_TEMP/msprod.deb"
  fi
  sudo apt-get -o Acquire::Retries=3 update
  sudo ACCEPT_EULA=Y apt-get install -y php8.5-cli php8.5-dev php8.5-xml php8.5-intl unixodbc-dev msodbcsql18 mssql-tools18 locales
  for tool in php phpize php-config; do
    sudo update-alternatives --set "$tool" "/usr/bin/${tool}8.5"
  done
  export PATH="/opt/mssql-tools18/bin:$PATH"
  sudo sed -i -E 's/^# (en_US|de_DE|fr_FR|zh_CN)([. @].*)/\1\2/' /etc/locale.gen
  sudo locale-gen
  coverage=(LDFLAGS=-lgcov 'CXXFLAGS=-O0 --coverage')
  image=mcr.microsoft.com/mssql/server:2025-latest
else
  python3 test/tools/test_macos_ci_setup.py
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1
  brew install unixodbc openssl@3
  tools_dir="$RUNNER_TEMP/mac-tools"
  mkdir -p "$tools_dir/bin"
  fetch_checked() {
    curl -fsSL --retry 3 -o "$3" "$1"
    printf '%s  %s\n' "$2" "$3" | shasum -a 256 -c -
  }
  fetch_checked https://download.docker.com/mac/static/stable/x86_64/docker-29.10.2.tgz 9c6e016313cca6e838e902a8506e3da2aed0ebcbe0f1d40ca483e65e5523a14d "$tools_dir/docker.tgz"
  tar -xzf "$tools_dir/docker.tgz" -C "$tools_dir"
  install -m 0755 "$tools_dir/docker/docker" "$tools_dir/bin/docker"
  fetch_checked https://github.com/lima-vm/lima/releases/download/v2.3.1/lima-2.3.1-Darwin-x86_64.tar.gz 56a2c9f6a78267d333ebd48da3e254898dc5dce81eb16757e8908404de909baf "$tools_dir/lima.tar.gz"
  tar -xzf "$tools_dir/lima.tar.gz" -C "$tools_dir"
  fetch_checked https://github.com/abiosoft/colima/releases/download/v0.10.3/colima-Darwin-x86_64 3082737fe8a98afda11cba7d9a20b6e56fe80c6153464beda04bec630758770b "$tools_dir/colima"
  install -m 0755 "$tools_dir/colima" "$tools_dir/bin/colima"
  export PATH="$tools_dir/bin:$PATH"
  docker --version
  limactl --version
  colima version
  if brew help trust >/dev/null 2>&1; then brew trust --tap microsoft/mssql-release; fi
  brew tap microsoft/mssql-release https://github.com/Microsoft/homebrew-mssql-release
  HOMEBREW_ACCEPT_EULA=Y brew install --ignore-dependencies --without-registration microsoft/mssql-release/msodbcsql18
  HOMEBREW_ACCEPT_EULA=Y brew install --ignore-dependencies microsoft/mssql-release/mssql-tools18
  odbcinst -i -d -f "$(brew --prefix msodbcsql18)/odbcinst.ini"
  openssl_link="$(brew --prefix)/opt/openssl"
  if [[ ! -e "$openssl_link" || -L "$openssl_link" ]]; then
    ln -sfn "$(brew --prefix openssl@3)" "$openssl_link"
  fi
  export PATH="$(brew --prefix mssql-tools18)/bin:$PATH"
  export DOCKER_CONTEXT=colima
  image=mcr.microsoft.com/mssql/server:2022-latest
fi
python3 test/tools/test_retry_failed_tests.py
python3 test/tools/test_phpt_output.py
php -v
test "$(php -r 'echo PHP_VERSION;')" = "$(php-config --version)"
test "$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')" = 8.5
odbcinst -q -d -n "$MSSQL_DRIVER_NAME"
(
  cd source
  bash packagize.sh
)
for driver in sqlsrv pdo_sqlsrv; do
  (
    cd "$root/source/$driver"
    phpize
    if [[ "$driver" == sqlsrv ]]; then option=--enable-sqlsrv; else option=--with-pdo_sqlsrv; fi
    ./configure "$option" ${coverage[@]+"${coverage[@]}"}
    make -j4
    cp run-tests.php "$root/test/functional/$driver/"
  )
done
# Install the extensions through the scan directory so child PHP processes
# started by PHPTs receive the same modules as the PHP test runner.
ini_dir="$RUNNER_TEMP/phpt-ini"
mkdir -p "$ini_dir"
export PHP_INI_SCAN_DIR=":${ini_dir}"
printf '%s\n'   "extension=$root/source/sqlsrv/modules/sqlsrv.so"   "extension=$root/source/pdo_sqlsrv/modules/pdo_sqlsrv.so"   variables_order=EGPCS zend.exception_ignore_args=1 > "$ini_dir/99-msphpsql.ini"
php --ri sqlsrv
php --ri pdo_sqlsrv
if [[ "$RUNNER_OS" == macOS ]]; then
  colima start --cpu 2 --memory 4
fi
docker run -d --rm --name sqlserver -e ACCEPT_EULA=Y -e MSSQL_SA_PASSWORD -p 127.0.0.1:1433:1433 "$image"
for attempt in {1..60}; do
  if sqlcmd -S "$MSSQL_SERVER" -U "$MSSQL_USER" -No -C -b -l 5 -Q 'SELECT @@VERSION'; then break; fi
  if [[ "$attempt" == 60 ]]; then docker logs sqlserver; exit 1; fi
  sleep 5
done
docker inspect --format '{{.Image}}' sqlserver
export TEST_PHP_SQL_SERVER="$MSSQL_SERVER" TEST_PHP_SQL_UID="$MSSQL_USER" TEST_PHP_SQL_PWD="$MSSQL_PASSWORD"
export TZ=Asia/Shanghai LC_ALL=en_US.UTF-8
for driver in sqlsrv pdo_sqlsrv; do
  python3 test/functional/setup/setup_dbs.py -dbname "${driver}_testdb"
  sqlcmd -S "$MSSQL_SERVER" -U "$MSSQL_USER" -No -C -b -d "${driver}_testdb"     -Q "IF NOT EXISTS (SELECT 1 FROM dbo.cd_info) THROW 50000, 'Test fixture missing', 1;"
done
# Older SQLSRV helpers read the literals even with MSSQL_* variables present.
# Populate both local test configs as the upstream Azure job does.
python3 - <<'PYCODE'
import os
from pathlib import Path
for driver in ("sqlsrv", "pdo_sqlsrv"):
    path = Path("test/functional") / driver / "MsSetup.inc"
    content = path.read_text()
    for target, value in {
        "TARGET_SERVER": os.environ["MSSQL_SERVER"],
        "TARGET_USERNAME": os.environ["MSSQL_USER"],
        "TARGET_PASSWORD": os.environ["MSSQL_PASSWORD"],
        "TARGET_DATABASE": f"{driver}_testdb",
    }.items():
        content = content.replace(f"'{target}'", f"'{value}'")
    path.write_text(content)
PYCODE
if [[ "$RUNNER_OS" == Linux ]]; then
  python3 test/tools/test_access_token_lifetime.py
  python3 test/tools/test_akv_credentials.py --sanitize
  python3 test/tools/test_akv_credentials.py --coverage --build-dir "$PWD/source/.akv-credentials"
  bash test/tools/test_pdo_password_cleanup.sh
fi
export MSSQL_DATABASE_NAME=pdo_sqlsrv_testdb
(
  cd test/functional/pdo_sqlsrv
  REPORT_EXIT_STATUS=1 php run-tests.php -P --no-color --show-diff     pdo_prepare_cursor_option_order.phpt pdo_prepare_static_cursor_option_order.phpt pdo_prepare_invalid_cursor_option_order.phpt pdo_prepare_invalid_cursor.phpt pdo_prepare_invalid_scrollable_cursor.phpt | tr '\r' '\n' | tee ../cursor-regression.log
  for cursor_test in pdo_prepare_cursor_option_order.phpt pdo_prepare_static_cursor_option_order.phpt pdo_prepare_invalid_cursor_option_order.phpt pdo_prepare_invalid_cursor.phpt pdo_prepare_invalid_scrollable_cursor.phpt; do
    grep -F "[$cursor_test]" ../cursor-regression.log | grep -E '^PASS '
  done
)
suite_errors=0
for driver in sqlsrv pdo_sqlsrv; do
  export MSSQL_DATABASE_NAME="${driver}_testdb"
  (
    cd "$root/test/functional/$driver"
    # Inspect the completed PHPT summary and retry remaining failures before setting the result.
    (set +o pipefail; php run-tests.php -P *.phpt --no-color --show-diff --set-timeout 600 2>&1 | tee "../$driver.log") || exit 1
    python3 "$root/test/tools/retry_failed_tests.py" --log "../$driver.log" --       php run-tests.php -P --no-color --show-diff --set-timeout 600 || exit 1
    if find . -name '*.diff' -print -quit | grep -q .; then exit 1; fi
  ) || suite_errors=1
done
if [[ "$RUNNER_OS" == Linux ]]; then
  python3 -m venv "$RUNNER_TEMP/coverage-venv"
  "$RUNNER_TEMP/coverage-venv/bin/pip" install gcovr
  (
    cd source
    "$RUNNER_TEMP/coverage-venv/bin/gcovr" --root . --filter 'sqlsrv/' --filter 'pdo_sqlsrv/' --filter 'shared/'       --exclude '.*test/.*' --exclude '.*localization.*' --exclude '.*globalization.*' --cobertura -o "$root/coverage.xml"
  )
  test -s coverage.xml
fi
exit "$suite_errors"
