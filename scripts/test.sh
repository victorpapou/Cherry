#!/bin/sh
# Swift tests, one run at a time across all worktrees: a second run waits its
# turn. Arguments go to `swift test` (e.g. --filter UndoMenuTests).
set -eu
cd "$(dirname "$0")/.."
# Tests guard the owner's data only: views,
# layout and animation are checked by eye. Nothing here may reach the screen,
# the keyboard or the clipboard (owner 2026-12-23).
banned='orderFront|orderWindow|showWindow|toggleFullScreen|sendEvent|CGEvent|\.post\(tap|performClick|popUp\(|\.activate\(\)|activate\(ignoring|Pasteboard\.general'
if grep -rnE "$banned" swift/Tests/CherryUITests --exclude=QuietWindowsTests.swift >&2; then
    echo "Тесты не запущены: эти строки трогают экран, клавиатуру или буфер обмена." >&2
    exit 1
fi
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
lock=/tmp/cherry-tests.lock
lockf -k -s -t 0 "$lock" true || echo "Другой прогон тестов идёт, жду очереди…" >&2
exec lockf -k "$lock" swift test --package-path swift "$@"
