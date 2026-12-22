#!/bin/sh
# Swift tests, one run at a time across all worktrees: a second run waits its
# turn. Arguments go to `swift test` (e.g. --filter TimerBarTests).
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
lock=/tmp/cherry-tests.lock
lockf -k -s -t 0 "$lock" true || echo "Другой прогон тестов идёт, жду очереди…" >&2
exec lockf -k "$lock" swift test --package-path swift "$@"
