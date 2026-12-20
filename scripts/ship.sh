#!/bin/sh
# A release in one command, from the working branch:
#
#   scripts/ship.sh 0.2.6 "Что нового"
#
# Pushes the working branch, brings main to the same commit, then runs the
# whole release (make_app + dmg + zip + appcast + GitHub release). The tag
# lands on main, so main must hold the released code — that is the point of
# the second push. `RELEASE_NOTES` is the third way to pass the notes:
#   RELEASE_NOTES="…" scripts/ship.sh 0.2.6
#
# The tree must be clean: the tag has to match the binary byte for byte.
# An override for emergencies: SHIP_ALLOW_DIRTY=1.
set -e
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  echo "usage: scripts/ship.sh <version> [notes]   e.g. scripts/ship.sh 0.2.6 \"Что нового\"" >&2
  exit 1
fi
NOTES="${1:-}"
if [ $# -gt 1 ]; then
  NOTES="$2"
else
  NOTES="${RELEASE_NOTES:-Cherry $VERSION}"
fi

# Before any push: a dirty tree must not reach main and then fail.
if [ -z "$(git status --porcelain)" ]; then
  echo "==> tree is clean, the tag will match the binary"
elif [ "${SHIP_ALLOW_DIRTY:-0}" = "1" ]; then
  echo "!! SHIP_ALLOW_DIRTY=1: dirty tree, the tag will NOT match the binary"
else
  echo "error: the tree is dirty; commit or stash first (or SHIP_ALLOW_DIRTY=1)" >&2
  git status --short >&2
  exit 1
fi

BRANCH="$(git branch --show-current)"
if [ "$BRANCH" = "main" ]; then
  echo "==> already on main, no alignment needed"
else
  echo "==> push $BRANCH"
  git push origin "$BRANCH"
  echo "==> main catches up with $BRANCH"
  git push origin "$BRANCH:main"
fi

echo "==> release $VERSION"
GH_TOKEN="${GH_TOKEN:-$(gh auth token 2>/dev/null)}" \
RELEASE_NOTES="$NOTES" \
  scripts/release.sh "$VERSION"
