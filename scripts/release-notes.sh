#!/usr/bin/env bash
# The text of a build's GitHub release: RELEASE_NOTES.md, what changed since the last released build, and how
# to install it. Usage: release-notes.sh <commit>
set -euo pipefail
cd "$(dirname "$0")/.."
commit=${1:-HEAD}
cat RELEASE_NOTES.md
if last=$(git describe --tags --match 'build-*' --abbrev=0 "$commit" 2>/dev/null); then
  printf '\n## Changes since %s\n\n' "$last"
  git log --reverse --format='- %s' "$last..$commit"
fi
cat <<'TEXT'

## Installing

The `.ipa` below isn't signed: sign it with your own Apple account using SideStore, AltStore or similar.
With a free account it stops opening after 7 days, until it's signed again. It needs iOS 26.
TEXT
