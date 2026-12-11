#!/bin/bash
# Sets up Notch Island hooks. Shows every change as a diff and asks before writing.
#
# Changes (each one optional, you confirm them separately):
#   ~/.claude/settings.json  + hooks: Notification, Stop, StopFailure, PermissionRequest
#                            + statusLine (your existing one keeps running, chained)
# Backups: <file>.notch-island-backup-<timestamp>
#
#   hooks/install.sh             interactive
#   hooks/install.sh --dry-run   only show the diffs
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DRY=0; [[ "${1:-}" == "--dry-run" ]] && DRY=1

ROOT="$HOME/.notch-island"
HOOK="$ROOT/bin/notch-hook"
SETTINGS="$HOME/.claude/settings.json"
STAMP="$(date +%Y%m%d-%H%M%S)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

confirm() {
  [[ $DRY == 1 ]] && { echo "(dry run: nothing written)"; return 1; }
  read -r -p "$1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]
}

[[ $DRY == 1 ]] || mkdir -p "$ROOT"/{bin,events,responses,usage}
if [[ ! -x "$HOOK" ]]; then
  echo "! $HOOK not found yet. Launch Notch Island once (it creates this link), then re-run."
  echo "  Continuing: the settings will point at that path."
fi

# --- Claude Code settings.json ---------------------------------------------------
echo "== $SETTINGS"
[[ -f "$SETTINGS" ]] || echo "{}" > "$TMP/empty.json"
SRC="$SETTINGS"; [[ -f "$SETTINGS" ]] || SRC="$TMP/empty.json"
/usr/bin/python3 "$HERE/merge_settings.py" add "$SRC" "$TMP/settings.json" "$HOOK" "$TMP/chain"
if diff -q "$SRC" "$TMP/settings.json" >/dev/null; then
  echo "Already set up."
else
  diff -u --label "settings.json (current)" --label "settings.json (new)" "$SRC" "$TMP/settings.json" || true
  [[ -f "$TMP/chain" ]] && echo "Your current statusLine will be kept and run by notch-hook: $(cat "$TMP/chain")"
  if confirm "Apply these changes to $SETTINGS?"; then
    [[ -f "$SETTINGS" ]] && cp "$SETTINGS" "$SETTINGS.notch-island-backup-$STAMP"
    mkdir -p "$(dirname "$SETTINGS")"
    cp "$TMP/settings.json" "$SETTINGS"
    [[ -f "$TMP/chain" ]] && cp "$TMP/chain" "$ROOT/statusline-chain"
    echo "Written. Backup: $SETTINGS.notch-island-backup-$STAMP"
  fi
fi

if [[ -f "${ZDOTDIR:-$HOME}/.zshrc" ]] && grep -q "notch-island.zsh" "${ZDOTDIR:-$HOME}/.zshrc"; then
  echo
  echo "Your .zshrc still loads the old shell-command hook, which the island ignores."
  echo "hooks/uninstall.sh removes that line (answer N for settings.json to keep the Claude hooks)."
fi

echo
echo "Done. Restart running Claude Code sessions so they pick up the hooks."
