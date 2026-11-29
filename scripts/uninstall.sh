#!/usr/bin/env bash
set -euo pipefail

PURGE=0
if [ "${1:-}" = "--purge" ]; then
  PURGE=1
fi

rm -f "$HOME/.gemini/config/plugins/tri-swarm"
for cmd in tri-swarm-ctl tri-swarm-state codex-worker codex-review dsh-worker; do
  rm -f "$HOME/.local/bin/$cmd"
done

if pgrep -x TriSwarmBar >/dev/null 2>&1; then
  pkill -x TriSwarmBar || true
fi
rm -rf "$HOME/Applications/TriSwarmBar.app"

if [ "$PURGE" -eq 1 ]; then
  rm -rf "$HOME/.config/tri-swarm" "$HOME/.tri-swarm"
  echo "[uninstall] Removed symlinks, TriSwarmBar.app, config, and runtime state."
else
  echo "[uninstall] Removed symlinks and TriSwarmBar.app (kept ~/.config/tri-swarm and ~/.tri-swarm)."
fi
