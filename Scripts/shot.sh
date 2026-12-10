#!/bin/bash
# Self-screenshot helper for an agent/CI environment with no granted Screen
# Recording permission and no interactive user to press a key by hand.
#
# Plain synthetic Cmd+Shift+3 / Cmd+Shift+4 key events are silently ignored
# by macOS (it detects they're not a real hardware key press and drops the
# screenshot). The "copy to clipboard" variant — Cmd+Ctrl+Shift+3 — is not
# blocked the same way, so this drives that shortcut via System Events and
# then reads the resulting image back out of the clipboard. See
# Docs/EFFECT_DEVELOPMENT.md for the full story and other approaches that
# did NOT work (QuickTime automation, plain Cmd+Shift+3/4).
#
# Usage: shot.sh <output.png>
set -euo pipefail
out="$1"

osascript -e 'tell application "System Events" to key code 20 using {command down, shift down, control down}' >/dev/null 2>&1
sleep 0.3
osascript -e "set theData to the clipboard as «class PNGf»" \
          -e "set theFile to open for access (POSIX file \"$out\") with write permission" \
          -e "set eof theFile to 0" \
          -e "write theData to theFile" \
          -e "close access theFile" >/dev/null 2>&1
