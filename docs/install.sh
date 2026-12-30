#!/bin/bash
# Installs Gauge: downloads the latest release into ~/Applications, points Claude Code's status line
# at the script inside the app, and opens it. Run it again to update.
#
#   curl -fsSL https://claudiaribeiro.github.io/gauge/install.sh | bash
set -euo pipefail

repo="claudiaribeiro/gauge"
app="$HOME/Applications/Gauge.app"
statusline="$app/Contents/Resources/statusline.sh"
settings="$HOME/.claude/settings.json"

say() { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "Gauge is a macOS app."
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || fail "Gauge needs macOS 14 (Sonoma) or later."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

say "Downloading Gauge…"
curl -fL --progress-bar -o "$tmp/Gauge.zip" "https://github.com/$repo/releases/latest/download/Gauge.zip" \
  || fail "couldn't download the latest release."
ditto -x -k "$tmp/Gauge.zip" "$tmp"
[ -d "$tmp/Gauge.app" ] || fail "the download didn't contain Gauge.app."

pkill -x Gauge 2>/dev/null && sleep 1 || true
mkdir -p "$HOME/Applications"
rm -rf "$app"
ditto "$tmp/Gauge.app" "$app"
say "Installed $app"

# Claude Code's status line feeds Gauge its Claude usage. Set it up when that's safe to do automatically.
statusline_done=false
if ! command -v jq >/dev/null; then
  echo "jq isn't installed (brew install jq), so the Claude status line isn't set up yet."
elif [ ! -f "$settings" ]; then
  mkdir -p "$(dirname "$settings")"
  jq -n --arg cmd "$statusline" '{statusLine: {type: "command", command: $cmd}}' > "$settings"
  statusline_done=true
elif current=$(jq -r '.statusLine.command // ""' "$settings" 2>/dev/null); then
  if [ -z "$current" ] || [[ "$current" == *gauge*statusline.sh ]] || [[ "$current" == *Gauge.app*statusline.sh ]]; then
    cp "$settings" "$settings.bak"
    jq --arg cmd "$statusline" '.statusLine = {type: "command", command: $cmd}' "$settings.bak" > "$settings"
    statusline_done=true
  else
    echo
    echo "You already have a Claude Code status line ($current)."
    echo "To send Gauge your Claude usage too, add this line to that script, after it reads its input into \$input:"
    echo
    echo "  echo \"\$input\" | \"$statusline\" >/dev/null"
  fi
else
  echo "Couldn't read $settings, so the Claude status line isn't set up yet."
fi
if $statusline_done; then
  say "Claude Code's status line now feeds Gauge (in $settings)"
fi

open "$app"
echo
say "Gauge is in your menu bar. Turn on Open at login in its panel to keep it running."
echo "Claude usage shows up the next time you use Claude Code; Codex usage after your next Codex message."
