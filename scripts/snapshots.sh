#!/bin/bash
# Regenerates the README screenshots in docs/images from the app's real views.
#
#   ./scripts/snapshots.sh
#   ./scripts/snapshots.sh --site [outdir]    # website shots, default build/site-shots
#   ./scripts/snapshots.sh --connect-ai <outdir> [en|pt]   # every state of Connect AI, for review
#
# Everything the screenshots show is made up here: a throwaway meetings folder
# and argument-domain preferences, which override your own settings for this
# one run without changing them. Your real meetings are never read.
set -euo pipefail
cd "$(dirname "$0")/.."

SITE=0
OUT="docs/images"
if [[ "${1:-}" == "--site" ]]; then
  SITE=1
  OUT="${2:-build/site-shots}"
fi
REVIEW=0
LANGUAGE=en
if [[ "${1:-}" == "--connect-ai" ]]; then
  REVIEW=1
  OUT="${2:?usage: snapshots.sh --connect-ai <outdir> [en|pt]}"
  LANGUAGE="${3:-en}"
fi
LOCALE=en_US
[[ "$LANGUAGE" == pt ]] && LOCALE=pt_PT

FIXTURES=$(mktemp -d)
trap 'rm -rf "$FIXTURES"' EXIT

ATA_FIXTURE_SUPPORT="$FIXTURES/support" python3 -I scripts/lib/make-fixtures.py "$FIXTURES"

echo "Building…"
# The binary only finds its .lproj tables inside a bundle, so run it from one.
./scripts/build-app.sh >/dev/null

if [[ "$SITE" == 1 ]]; then
  rm -rf "$OUT"
fi
mkdir -p "$OUT"
# Rendered into a temp folder and copied over afterwards: the app launched by
# `open` is its own privacy identity, and writing straight into a repo under
# ~/Documents would stop it at a folder-access prompt.
RENDER="$FIXTURES/render"
mkdir -p "$RENDER"
LOG="$FIXTURES/snapshots.log"

# Launched through `open` so the app gets a normal GUI session the way a user's
# launch would. -n forces a fresh instance even if Ata is already running in
# your menu bar; -W waits for it to finish.
# Watchdog: if anything stops the renderer (a permission prompt, a hang), kill
# it after two minutes instead of waiting forever.
( sleep 120; pkill -f "Ata.app/Contents/MacOS/Ata --snapshots" ) &
WATCHDOG=$!
ARGS=(--snapshots "$RENDER")
if [[ "$SITE" == 1 ]]; then
  ARGS+=(--site)
fi
if [[ "$REVIEW" == 1 ]]; then
  ARGS+=(--connect-ai)
fi
# ATA_SNAPSHOT_IGNORED_APPS='{"com.example.radio" = "Radio";}' shows the ignored
# apps in Settings → Recording. Empty by default, so your own list never shows.
IGNORED_APPS="${ATA_SNAPSHOT_IGNORED_APPS:-}"
[[ -n "$IGNORED_APPS" ]] || IGNORED_APPS="{}"
open -n -W build/Ata.app \
  --env ATA_MEETINGS_DIR="$FIXTURES" \
  --env ATA_SUPPORT_DIR="$FIXTURES/support" \
  --stdout "$LOG" --stderr "$LOG" \
  --args "${ARGS[@]}" \
  -AppleLanguages "($LANGUAGE)" -AppleLocale "$LOCALE" \
  -myName Alex -language auto -engine local -dockIcon NO -menuBarIcon YES \
  -summarize YES -keepAudio YES -compressAudio YES -audioRetentionDays 90 \
  -ignoredMeetingApps "$IGNORED_APPS" -categoryFilter "" -autoDetect YES -autoStart NO -autoStop YES -autoUpdate YES -onboarded YES -recogniseVoices YES \
  -agentAccess YES
kill "$WATCHDOG" 2>/dev/null || true
cat "$LOG"
ls "$RENDER"/*.png >/dev/null 2>&1 || { echo "no screenshots were rendered" >&2; exit 1; }
cp "$RENDER"/*.png "$OUT"/

if [[ "$SITE" == 1 ]]; then
  python3 scripts/site_images.py "$OUT"
else
  echo "Optimising…"
  for png in "$OUT"/*.png; do
    # sips re-encodes in place; it is on every Mac and keeps the files small enough for git.
    sips -s format png "$png" --out "$png" >/dev/null
  done
fi
ls -lh "$OUT"
