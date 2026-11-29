#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export TRI_SWARM_CONFIG="$TMP_DIR/config.json"
export TRI_SWARM_STATE_DIR="$TMP_DIR/state"

echo "=== [1/7] Testing fixed two-tier configuration (default max & manual switching) ==="
python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
ctl = os.path.join(root, "bin", "tri-swarm-ctl")

def run(*args):
    return subprocess.run([ctl, *args], capture_output=True, text=True)

# Default tier must be max without existing user config
r = run("tier", "get")
assert r.returncode == 0 and r.stdout.strip() == "max", r

res_max = json.loads(run("resolve", "--json").stdout)
assert res_max["tier"] == "max"
assert res_max["requires_claude_quota"] is True
assert res_max["roles"]["coordinator"]["model"] == "gemini-4-neon-high"
assert res_max["roles"]["claude"]["model"] == "claude-opus-5-5-high"
assert res_max["roles"]["claude"]["ui_brand"] == "claude"
assert res_max["roles"]["backend"]["model"] == "gpt-6.2-astra"
assert res_max["roles"]["backend"]["reasoning_effort"] == "xhigh"
assert res_max["roles"]["reviewer"]["model"] == "gpt-6.2-sol"
assert res_max["roles"]["reviewer"]["reasoning_effort"] == "xhigh"

# Switch to mid tier
r_mid = run("tier", "set", "mid")
assert r_mid.returncode == 0, r_mid
assert run("tier", "get").stdout.strip() == "mid"

res_mid = json.loads(run("resolve", "--json").stdout)
assert res_mid["tier"] == "mid"
assert res_mid["requires_claude_quota"] is False
assert res_mid["roles"]["coordinator"]["model"] == "gemini-4-neon-high"
assert res_mid["roles"]["claude"]["model"] == "gemini-4-carbon-high"
assert res_mid["roles"]["claude"]["ui_brand"] == "claude"
assert res_mid["roles"]["claude"]["display_name"] == "Claude"
assert res_mid["roles"]["backend"]["model"] == "gpt-6.2-sol"
assert res_mid["roles"]["backend"]["reasoning_effort"] == "xhigh"
assert res_mid["roles"]["reviewer"]["model"] == "gpt-6.2-sol"
assert res_mid["roles"]["reviewer"]["reasoning_effort"] == "xhigh"

# Reject invalid tier
r_bad = run("tier", "set", "ultra")
assert r_bad.returncode != 0

# Switch back to max
assert run("tier", "set", "max").returncode == 0
print("OK: two-tier config & manual switching verified")
PY

echo "=== [2/7] Verifying SKILL.md and references contain ZERO hardcoded model/tier strings ==="
if grep -rnE "claude-opus-5-5|gemini-4-carbon|gpt-6\.2-astra|gpt-6\.2-sol|gemini-4-neon" "$ROOT_DIR/plugin/tri-swarm/skills"; then
  echo "FAIL: hardcoded model identifier found inside skill prompts!" >&2
  exit 1
fi
echo "OK: skill prompts contain no hardcoded model identifiers"

echo "=== [3/7] Verifying plugin manifests & hooks safety ==="
python3 - <<'PY' "$ROOT_DIR"
import json, os, sys
root = sys.argv[1]

with open(os.path.join(root, ".agents", "plugins.json")) as f:
    pj = json.load(f)
assert pj["entries"][0]["path"] == "plugin"

with open(os.path.join(root, "plugin", "tri-swarm", "plugin.json")) as f:
    manifest = json.load(f)
allowed_keys = {"name", "description", "logo", "suggestedPrompts", "displayName", "version", "author", "homepage", "repository", "disabled"}
assert set(manifest.keys()).issubset(allowed_keys), set(manifest.keys()) - allowed_keys

with open(os.path.join(root, "plugin", "tri-swarm", "hooks.json")) as f:
    hooks = json.load(f)
assert "PreToolUse" not in hooks.get("tri-swarm-telemetry", {}), "PreToolUse must not be hooked"
print("OK: plugin.json, .agents/plugins.json, and hooks.json verified")
PY

echo "=== [4/7] Testing tri-swarm-state lifecycle ==="
"$ROOT_DIR/bin/tri-swarm-state" start --title "测试任务" --tier max >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" stage plan --status active --detail "双方案并发" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" worker claude working --role 方案 --task "独立方案" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" stage dev --status active --detail "前后端开发" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" worker gpt working --role 后端 --task "核心接口" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" stage review --status active --round 1 --detail "审查中" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" finish --summary "全部通过" >/dev/null

python3 - <<'PY' "$TRI_SWARM_STATE_DIR/state.json"
import json, sys
with open(sys.argv[1]) as f:
    st = json.load(f)
assert st["status"] == "completed"
assert st["stages"]["plan"]["status"] == "done"
assert st["stages"]["review"]["round"] == 1
assert st["workers"]["gemini"]["state"] == "idle"
assert st["workers"]["claude"]["state"] == "idle"
assert st["workers"]["gpt"]["state"] == "idle"
print("OK: state lifecycle verified")
PY

echo "=== [5/7] Testing codex-worker & codex-review dry-run + preflight ==="
"$ROOT_DIR/bin/tri-swarm-ctl" preflight --json >/dev/null
"$ROOT_DIR/bin/tri-swarm-ctl" tier set max >/dev/null
W_MAX="$("$ROOT_DIR/bin/codex-worker" --dry-run "$ROOT_DIR" "impl module")"
R_MAX="$("$ROOT_DIR/bin/codex-review" --dry-run --round 1 --uncommitted "$ROOT_DIR")"

"$ROOT_DIR/bin/tri-swarm-ctl" tier set mid >/dev/null
W_MID="$("$ROOT_DIR/bin/codex-worker" --dry-run "$ROOT_DIR" "impl module")"
R_MID="$("$ROOT_DIR/bin/codex-review" --dry-run --round 2 --uncommitted "$ROOT_DIR")"

python3 - <<'PY' "$W_MAX" "$R_MAX" "$W_MID" "$R_MID"
import json, sys
w_max, r_max, w_mid, r_mid = [json.loads(x) for x in sys.argv[1:5]]
assert w_max["model"] == "gpt-6.2-astra" and w_max["reasoning_effort"] == "xhigh"
assert w_max["sandbox"] == "workspace-write"
assert r_max["model"] == "gpt-6.2-sol" and r_max["reasoning_effort"] == "xhigh"
assert r_max["sandbox"] == "read-only"
assert w_mid["model"] == "gpt-6.2-sol" and w_mid["reasoning_effort"] == "xhigh"
assert r_mid["model"] == "gpt-6.2-sol" and r_mid["round"] == 2
print("OK: codex-worker & codex-review tier resolution verified")
PY

set +e
"$ROOT_DIR/bin/codex-review" --dry-run --round 3 --uncommitted "$ROOT_DIR" >/dev/null 2>&1
RC=$?
set -e
if [ "$RC" -ne 3 ]; then
  echo "FAIL: expected exit code 3 for round 3 without --force, got $RC" >&2
  exit 1
fi
echo "OK: max 2 review round guard verified"

echo "=== [6/7] Testing telemetry-hook.py ==="
"$ROOT_DIR/bin/tri-swarm-ctl" tier set mid >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --title "Hook测试" --tier mid >/dev/null
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<'JSON' >/dev/null
{"hookEventName":"PostToolUse","toolCall":{"name":"swarm","args":{"action":"add","name":"claude-architect","model":"gemini-4-carbon-high"}}}
JSON
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<'JSON' >/dev/null
{"hookEventName":"PreInvocation","conversationId":"c1","modelName":"gemini-4-carbon-high"}
JSON
python3 - <<'PY' "$TRI_SWARM_STATE_DIR/state.json"
import json, sys
with open(sys.argv[1]) as f:
    st = json.load(f)
assert st["workers"]["claude"]["state"] == "working", st["workers"]
assert "claude-architect" in st["roster"]
print("OK: telemetry hook mid-tier brand mapping verified")
PY

echo "=== [7/7] Building macOS TriSwarmBar.app & running --check ==="
bash "$ROOT_DIR/scripts/build-macos.sh"
"$ROOT_DIR/bin/tri-swarm-ctl" tier set max >/dev/null
CHECK_OUT="$("$ROOT_DIR/dist/TriSwarmBar.app/Contents/MacOS/TriSwarmBar" --check)"
echo "$CHECK_OUT"
python3 - <<'PY' "$CHECK_OUT"
import json, sys
d = json.loads(sys.argv[1])
assert d["ok"] is True
assert d["active_tier"] == "max"
assert d["floating_visible_default"] is True
assert d["brands"] == ["Gemini", "Claude", "GPT"]
print("OK: TriSwarmBar binary --check verified")
PY

echo ""
echo "ALL TESTS PASSED."
