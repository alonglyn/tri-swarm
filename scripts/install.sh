#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGY_PLUGIN_DIR="$HOME/.gemini/config/plugins"
LOCAL_BIN_DIR="$HOME/.local/bin"
CONFIG_DIR="$HOME/.config/tri-swarm"
CONFIG_FILE="$CONFIG_DIR/config.json"
APP_TARGET="$HOME/Applications/TriSwarmBar.app"

echo "[install] Installing TriSwarm AGY plugin..."
mkdir -p "$AGY_PLUGIN_DIR"
ln -sfn "$ROOT_DIR/plugin/tri-swarm" "$AGY_PLUGIN_DIR/tri-swarm"

echo "[install] Linking CLI commands to $LOCAL_BIN_DIR..."
mkdir -p "$LOCAL_BIN_DIR"
for cmd in tri-swarm-ctl tri-swarm-state codex-worker codex-review dsh-worker; do
  chmod +x "$ROOT_DIR/bin/$cmd"
  ln -sfn "$ROOT_DIR/bin/$cmd" "$LOCAL_BIN_DIR/$cmd"
done

if [ ! -f "$CONFIG_FILE" ]; then
  echo "[install] Initializing default Max tier config at $CONFIG_FILE..."
  mkdir -p "$CONFIG_DIR"
  cat > "$CONFIG_FILE" <<'JSON'
{
  "active_tier": "max",
  "codex_bin": "",
  "dsh_bin": "",
  "dsh_provider": "",
  "codex_speed": "fast",
  "role_overrides": {},
  "refresh_interval_seconds": 5
}
JSON
else
  echo "[install] Preserving existing config at $CONFIG_FILE"
fi

if [ ! -d "$ROOT_DIR/dist/TriSwarmBar.app" ]; then
  bash "$ROOT_DIR/scripts/build-macos.sh"
fi

echo "[install] Installing TriSwarmBar.app to $APP_TARGET..."
mkdir -p "$HOME/Applications"
rm -rf "$APP_TARGET"
cp -R "$ROOT_DIR/dist/TriSwarmBar.app" "$APP_TARGET"

echo "[install] Preflight check:"
"$LOCAL_BIN_DIR/tri-swarm-ctl" preflight || true

cat <<EOF

安装完成：
1. AGY 插件已链接到: $AGY_PLUGIN_DIR/tri-swarm
2. CLI 工具已链接到: $LOCAL_BIN_DIR/{tri-swarm-ctl,tri-swarm-state,codex-worker,codex-review,dsh-worker}
   （请确保 $LOCAL_BIN_DIR 已加入 PATH）
3. 顶栏应用已安装到: $APP_TARGET

启动顶栏插件与精简悬浮窗：
  open "$APP_TARGET"

如需开机自启，可在「系统设置 -> 通用 -> 登录项」中添加 TriSwarmBar.app。
EOF
