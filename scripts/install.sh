#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="Codex PowerTools.app"
destination="$HOME/Applications/$app"
if [[ -e "$destination" ]]; then
    echo "Already installed. Quit ChatGPT and move the old PowerTools app aside before installing." >&2
    exit 1
fi
if [[ ! -x /Applications/ChatGPT.app/Contents/Resources/node || ! -x /Applications/ChatGPT.app/Contents/MacOS/ChatGPT ]]; then
    echo "A compatible ChatGPT app is required in /Applications." >&2
    exit 1
fi
codesign --verify --strict ".build/$app"
mkdir -p "$HOME/Applications"
ditto ".build/$app" "$destination"
codesign --verify --strict "$destination"
echo "Installed $destination"
