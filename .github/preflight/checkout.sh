#!/usr/bin/env bash
set -euo pipefail
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
cp -r .github/preflight "$RUNNER_TEMP/preflight-control"
git switch --detach "$1"
test "$(git rev-parse HEAD)" = "$1"
test "$(git merge-base "$BASE" "$PATCH")" = "$BASE"
git merge-base --is-ancestor "$BASE" "$PATCH"
printf 'Source %s, upstream base %s, workflow %s\n' "$(git rev-parse HEAD)" "$BASE" "$GITHUB_SHA"
