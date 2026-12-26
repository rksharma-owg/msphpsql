#!/usr/bin/env bash
set -euo pipefail
git worktree add --detach "$RUNNER_TEMP/baseline" "$BASE"
for version in 80400 80500 80600; do
  for label in baseline patch; do
    tree="$GITHUB_WORKSPACE"
    if [[ "$label" == baseline ]]; then tree="$RUNNER_TEMP/baseline"; fi
    status=0
    (
      cd "$tree"
      php_version="$version"
      # Read the actual upstream command and its flags for this source revision.
      sed -n '/^[[:space:]]*cppcheck \\$/,/source\/pdo_sqlsrv$/p' .github/workflows/cpp-lint.yml |
        PHP_VERSION_ID="$version" php_version="$php_version" bash -e
    ) 2>"$RUNNER_TEMP/$label-$version.txt" || status=$?
    printf '%s PHP_VERSION_ID=%s Cppcheck exit=%s\n' "$label" "$version" "$status"
    cat "$RUNNER_TEMP/$label-$version.txt"
    echo "$status" > "$RUNNER_TEMP/$label-$version.exit"
  done
  diff -u "$RUNNER_TEMP/baseline-$version.txt" "$RUNNER_TEMP/patch-$version.txt"
done
for version in 80400 80500 80600; do
  test "$(cat "$RUNNER_TEMP/patch-$version.exit")" = 0
done
