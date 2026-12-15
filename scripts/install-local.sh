#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
RELEASE=1 scripts/build.sh
osascript -e 'tell application id "com.wquguru.cicada" to quit' 2>/dev/null || true
for _ in 1 2 3 4 5; do pgrep -f "/Applications/Cicada.app/Contents/MacOS" >/dev/null || break; sleep 1; done
[[ -d /Applications/Cicada.app ]] && trash /Applications/Cicada.app
ditto build/Cicada.app /Applications/Cicada.app
open /Applications/Cicada.app
echo "Installed /Applications/Cicada.app ($(git rev-parse --short HEAD)$([[ -n "$(git status --porcelain --untracked-files=no)" ]] && echo '+dirty'))"
