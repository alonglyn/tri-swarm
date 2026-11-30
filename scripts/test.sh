#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export TRI_SWARM_CONFIG="$TMP_DIR/config.json"
export TRI_SWARM_STATE_DIR="$TMP_DIR/state"

mkdir -p "$TMP_DIR/ws_alpha" "$TMP_DIR/ws_beta"

echo "=== [1/8] Testing fixed three-tier configuration (default max, mid, low & manual switching) ==="
python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
ctl = os.path.join(root, "bin", "tri-swarm-ctl")

def run(*args):
    return subprocess.run([ctl, *args], capture_output=True, text=True)

r = run("tier", "get")
assert r.returncode == 0 and r.stdout.strip() == "max", r

res_max = json.loads(run("resolve", "--json").stdout)
assert res_max["tier"] == "max"
assert res_max["requires_claude_quota"] is True
assert res_max["requires_codex"] is True
assert res_max["requires_dsh"] is False
assert res_max["roles"]["coordinator"]["model"] == "gemini-4-neon-high"
assert res_max["roles"]["claude"]["model"] == "claude-opus-5-5-high"
assert res_max["roles"]["claude"]["ui_brand"] == "claude"
assert res_max["roles"]["backend"]["model"] == "gpt-6.2-astra"
assert res_max["roles"]["backend"]["reasoning_effort"] == "xhigh"
assert res_max["roles"]["reviewer"]["model"] == "gpt-6.2-sol"
assert res_max["roles"]["reviewer"]["reasoning_effort"] == "xhigh"

assert run("tier", "set", "mid").returncode == 0
assert run("tier", "get").stdout.strip() == "mid"

res_mid = json.loads(run("resolve", "--json").stdout)
assert res_mid["tier"] == "mid"
assert res_mid["requires_claude_quota"] is False
assert res_mid["requires_codex"] is True
assert res_mid["requires_dsh"] is False
assert res_mid["roles"]["coordinator"]["model"] == "gemini-4-neon-high"
assert res_mid["roles"]["claude"]["model"] == "gemini-4-carbon-high"
assert res_mid["roles"]["claude"]["ui_brand"] == "claude"
assert res_mid["roles"]["claude"]["display_name"] == "Claude"
assert res_mid["roles"]["backend"]["model"] == "gpt-6.2-sol"
assert res_mid["roles"]["backend"]["reasoning_effort"] == "xhigh"
assert res_mid["roles"]["reviewer"]["model"] == "gpt-6.2-sol"
assert res_mid["roles"]["reviewer"]["reasoning_effort"] == "xhigh"

assert run("tier", "set", "low").returncode == 0
assert run("tier", "get").stdout.strip() == "low"

res_low = json.loads(run("resolve", "--json").stdout)
assert res_low["tier"] == "low"
assert res_low["requires_claude_quota"] is False
assert res_low["requires_codex"] is False
assert res_low["requires_dsh"] is True
assert res_low["roles"]["coordinator"]["provider"] == "agy"
assert res_low["roles"]["coordinator"]["model"] == "gemini-4-neon-high"
assert res_low["roles"]["claude"]["provider"] == "agy"
assert res_low["roles"]["claude"]["model"] == "gemini-4-neon-high"
assert res_low["roles"]["claude"]["ui_brand"] == "claude"
assert res_low["roles"]["claude"]["display_name"] == "Claude"
for role in ("backend", "reviewer"):
    assert res_low["roles"][role]["provider"] == "dsh"
    assert res_low["roles"][role]["model"] == "deepseek-v4.1-flash"

assert run("tier", "set", "ultra").returncode != 0
assert run("tier", "set", "max").returncode == 0

# Verify default Codex speed is fast, and role overrides (including Claude -> GPT-6.2 Astra via Codex) work
show_max = json.loads(run("show", "--json").stdout)
assert show_max["codex_speed"] == "fast", show_max
assert show_max["roles"]["backend"]["speed_tier"] == "fast", show_max["roles"]["backend"]
assert show_max["roles"]["reviewer"]["speed_tier"] == "fast", show_max["roles"]["reviewer"]

assert run("speed", "set", "ultrafast").returncode == 0
res_ultra = json.loads(run("resolve", "--json").stdout)
assert res_ultra["codex_speed"] == "ultrafast"
assert res_ultra["roles"]["backend"]["speed_tier"] == "ultrafast"
assert run("speed", "set", "fast").returncode == 0

assert run("role", "set", "claude", "--provider", "codex", "--model", "gpt-6.2-astra", "--effort", "xhigh", "--speed", "fast").returncode == 0
res_ov = json.loads(run("resolve", "--json").stdout)
assert res_ov["requires_claude_quota"] is False
assert res_ov["roles"]["claude"]["provider"] == "codex"
assert res_ov["roles"]["claude"]["model"] == "gpt-6.2-astra"
assert res_ov["roles"]["claude"]["reasoning_effort"] == "xhigh"
assert res_ov["roles"]["claude"]["speed_tier"] == "fast"
assert run("role", "reset").returncode == 0
assert json.loads(run("resolve", "--json").stdout)["requires_claude_quota"] is True
print("OK: three-tier config, Codex speed & per-role overrides verified")
PY

echo "=== [2/8] Verifying SKILL.md and references contain ZERO hardcoded model/tier strings ==="
if grep -rnE "claude-opus-5-5|gemini-4-carbon|gpt-6\.2-astra|gpt-6\.2-sol|gemini-4-neon|deepseek-v4\.1-flash" "$ROOT_DIR/plugin/tri-swarm/skills"; then
  echo "FAIL: hardcoded model identifier found inside skill prompts!" >&2
  exit 1
fi
echo "OK: skill prompts contain no hardcoded model identifiers"

echo "=== [3/8] Verifying plugin manifests & hooks safety ==="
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

echo "=== [4/8] Testing multi-session isolation & list/prune/delete ==="
"$ROOT_DIR/bin/tri-swarm-state" start --session sess-a --title "Alpha服务" --tier max --workspace "$TMP_DIR/ws_alpha" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session sess-b --title "Beta界面" --tier mid --workspace "$TMP_DIR/ws_beta" >/dev/null

"$ROOT_DIR/bin/tri-swarm-state" stage dev --session sess-a --status active --detail "Alpha开发" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" worker gpt working --session sess-a --role 后端 --task "API实现" >/dev/null

"$ROOT_DIR/bin/tri-swarm-state" stage plan --session sess-b --status active --detail "Beta方案" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" worker claude working --session sess-b --role 方案 --task "UI设计" >/dev/null

python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
cli = os.path.join(root, "bin", "tri-swarm-state")
lst = json.loads(subprocess.check_output([cli, "list", "--json"], text=True))
assert len(lst) == 2
by_id = {s["sessionId"]: s for s in lst}
assert by_id["sess-a"]["currentStage"] == "dev"
assert by_id["sess-a"]["workers"]["gpt"]["state"] == "working"
assert by_id["sess-a"]["workers"]["claude"]["state"] == "idle"
assert by_id["sess-b"]["currentStage"] == "plan"
assert by_id["sess-b"]["workers"]["claude"]["state"] == "working"
assert by_id["sess-b"]["workers"]["gpt"]["state"] == "idle"
print("OK: two concurrent sessions remain completely isolated")
PY

"$ROOT_DIR/bin/tri-swarm-state" finish --session sess-a --summary "Alpha已完成" >/dev/null
python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
cli = os.path.join(root, "bin", "tri-swarm-state")
sa = json.loads(subprocess.check_output([cli, "show", "--session", "sess-a"], text=True))
sb = json.loads(subprocess.check_output([cli, "show", "--session", "sess-b"], text=True))
assert sa["status"] == "completed" and sa["workers"]["gpt"]["state"] == "idle"
assert sa.get("archived") is True and sa.get("archivedAt") is not None, sa
assert sb["status"] == "running" and sb["workers"]["claude"]["state"] == "working"
pruned = json.loads(subprocess.check_output([cli, "prune"], text=True))
assert "sess-a" in pruned["pruned"]
rem = json.loads(subprocess.check_output([cli, "list", "--json"], text=True))
assert len(rem) == 1 and rem[0]["sessionId"] == "sess-b"
print("OK: finish & prune affect only completed session")
PY

"$ROOT_DIR/bin/tri-swarm-state" reset --all >/dev/null

echo "=== [5/8] Testing codex-worker, codex-review, and dsh-worker across max/mid/low ==="
"$ROOT_DIR/bin/tri-swarm-state" start --session sess-w --title "引擎路由" --tier max --workspace "$TMP_DIR/ws_alpha" >/dev/null
"$ROOT_DIR/bin/tri-swarm-ctl" tier set max >/dev/null
W_MAX="$("$ROOT_DIR/bin/codex-worker" --dry-run "$TMP_DIR/ws_alpha" "impl module")"
R_MAX="$("$ROOT_DIR/bin/codex-review" --dry-run --session sess-w --round 1 --uncommitted "$TMP_DIR/ws_alpha")"

"$ROOT_DIR/bin/tri-swarm-ctl" tier set mid >/dev/null
W_MID="$("$ROOT_DIR/bin/codex-worker" --dry-run --session sess-w "$TMP_DIR/ws_alpha" "impl module")"
R_MID="$("$ROOT_DIR/bin/codex-review" --dry-run --round 2 --uncommitted "$TMP_DIR/ws_alpha")"

"$ROOT_DIR/bin/tri-swarm-ctl" tier set low >/dev/null
"$ROOT_DIR/bin/tri-swarm-ctl" preflight --json >/dev/null
D_LOW="$("$ROOT_DIR/bin/dsh-worker" --dry-run --role backend --sandbox workspace-write --session sess-w "$TMP_DIR/ws_alpha" "impl backend")"
W_LOW="$("$ROOT_DIR/bin/codex-worker" --dry-run --session sess-w "$TMP_DIR/ws_alpha" "impl backend via dsh")"
R_LOW="$("$ROOT_DIR/bin/codex-review" --dry-run --session sess-w --round 1 --uncommitted "$TMP_DIR/ws_alpha")"

python3 - <<'PY' "$W_MAX" "$R_MAX" "$W_MID" "$R_MID" "$D_LOW" "$W_LOW" "$R_LOW"
import json, sys
w_max, r_max, w_mid, r_mid, d_low, w_low, r_low = [json.loads(x) for x in sys.argv[1:8]]
assert w_max["session_id"] == "sess-w" and w_max["provider"] == "codex"
assert w_max["model"] == "gpt-6.2-astra" and w_max["reasoning_effort"] == "xhigh"
assert w_max["speed_tier"] == "fast"
assert any("service_tier=\"fast\"" in arg for arg in w_max["cmd"]), w_max["cmd"]
assert w_max["sandbox"] == "workspace-write"
assert r_max["session_id"] == "sess-w" and r_max["provider"] == "codex"
assert r_max["model"] == "gpt-6.2-sol" and r_max["reasoning_effort"] == "xhigh"
assert r_max["speed_tier"] == "fast"
assert r_max["sandbox"] == "read-only"
assert w_mid["model"] == "gpt-6.2-sol" and w_mid["reasoning_effort"] == "xhigh"
assert r_mid["model"] == "gpt-6.2-sol" and r_mid["round"] == 2

assert d_low["provider"] == "dsh" and d_low["model"] == "deepseek-v4.1-flash" and d_low["sandbox"] == "workspace-write"
assert d_low["ui_brand"] == "gpt" and d_low["session_id"] == "sess-w"
assert w_low["provider"] == "dsh" and w_low["model"] == "deepseek-v4.1-flash" and w_low["sandbox"] == "workspace-write"
assert r_low["provider"] == "dsh" and r_low["model"] == "deepseek-v4.1-flash" and r_low["sandbox"] == "read-only"
print("OK: max/mid Codex & low DSH routing verified")
PY

"$ROOT_DIR/bin/tri-swarm-ctl" tier set max >/dev/null
"$ROOT_DIR/bin/tri-swarm-ctl" role set claude --provider codex --model gpt-6.2-astra --effort xhigh --speed ultrafast >/dev/null
C_ASTRA="$("$ROOT_DIR/bin/codex-worker" --dry-run --role claude --sandbox read-only --session sess-w "$TMP_DIR/ws_alpha" "design proposal")"
python3 - <<'PY' "$C_ASTRA"
import json, sys
c = json.loads(sys.argv[1])
assert c["role"] == "claude" and c["ui_brand"] == "claude" and c["provider"] == "codex"
assert c["model"] == "gpt-6.2-astra" and c["reasoning_effort"] == "xhigh"
assert c["speed_tier"] == "ultrafast" and c["sandbox"] == "read-only"
assert any("service_tier=\"ultrafast\"" in arg for arg in c["cmd"]), c["cmd"]
assert any("features.ultrafast_mode=true" in arg for arg in c["cmd"]), c["cmd"]
print("OK: Claude role via Codex (gpt-6.2-astra ultrafast) verified")
PY
"$ROOT_DIR/bin/tri-swarm-ctl" role reset >/dev/null

set +e
"$ROOT_DIR/bin/codex-review" --dry-run --round 3 --uncommitted "$TMP_DIR/ws_alpha" >/dev/null 2>&1
RC=$?
set -e
if [ "$RC" -ne 3 ]; then
  echo "FAIL: expected exit code 3 for round 3 without --force, got $RC" >&2
  exit 1
fi
echo "OK: max 2 review round guard verified"

echo "=== [6/8] Testing telemetry-hook.py multi-conversation routing ==="
"$ROOT_DIR/bin/tri-swarm-state" reset --all >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session hook-a --title "HookA" --tier max --workspace "$TMP_DIR/ws_alpha" --conversation "conv-a-main" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session hook-b --title "HookB" --tier mid --workspace "$TMP_DIR/ws_beta" --conversation "conv-b-main" >/dev/null

python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"PostToolUse","conversationId":"conv-b-main","cwd":"$TMP_DIR/ws_beta","toolCall":{"name":"swarm","args":{"action":"add","name":"claude-architect","model":"gemini-4-carbon-high"}}}
JSON
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"PreInvocation","conversationId":"conv-b-worker","cwd":"$TMP_DIR/ws_beta","modelName":"gemini-4-carbon-high"}
JSON
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"Stop","conversationId":"conv-a-main","cwd":"$TMP_DIR/ws_alpha","modelName":"gemini-4-neon-high"}
JSON

python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
cli = os.path.join(root, "bin", "tri-swarm-state")
sa = json.loads(subprocess.check_output([cli, "show", "--session", "hook-a"], text=True))
sb = json.loads(subprocess.check_output([cli, "show", "--session", "hook-b"], text=True))
assert sa["workers"]["gemini"]["state"] == "idle", sa["workers"]
assert sa["workers"]["claude"]["state"] == "idle", sa["workers"]
assert sb["workers"]["claude"]["state"] == "working", sb["workers"]
assert sb["workers"]["gemini"]["state"] == "working", sb["workers"]
print("OK: per-conversation telemetry hook routing verified")
PY

# Verify low-tier Claude role running gemini-4-neon-high routes to "claude" without affecting coordinator
mkdir -p "$TMP_DIR/ws_low"
"$ROOT_DIR/bin/tri-swarm-state" start --session hook-low --title "HookLow" --tier low --workspace "$TMP_DIR/ws_low" --conversation "conv-low-main" >/dev/null
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"PostToolUse","conversationId":"conv-low-main","cwd":"$TMP_DIR/ws_low","toolCall":{"name":"swarm","args":{"action":"add","name":"claude-architect","model":"gemini-4-neon-high"}}}
JSON
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"PreInvocation","conversationId":"conv-low-claude","cwd":"$TMP_DIR/ws_low","modelName":"gemini-4-neon-high"}
JSON
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"Stop","conversationId":"conv-low-main","cwd":"$TMP_DIR/ws_low","modelName":"gemini-4-neon-high"}
JSON
python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
cli = os.path.join(root, "bin", "tri-swarm-state")
sl = json.loads(subprocess.check_output([cli, "show", "--session", "hook-low"], text=True))
assert sl["workers"]["gemini"]["state"] == "idle", sl["workers"]
assert sl["workers"]["claude"]["state"] == "working", sl["workers"]
print("OK: low-tier Neon Claude-role hook binding verified")
PY

echo "=== [7/8] Testing ambiguous same-workspace hook safety ==="
"$ROOT_DIR/bin/tri-swarm-state" start --session same-1 --title "Same1" --tier max --workspace "$TMP_DIR/ws_alpha" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session same-2 --title "Same2" --tier max --workspace "$TMP_DIR/ws_alpha" >/dev/null
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"Stop","conversationId":"unbound-conv","cwd":"$TMP_DIR/ws_alpha","modelName":"gemini-4-neon-high"}
JSON
python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
cli = os.path.join(root, "bin", "tri-swarm-state")
s1 = json.loads(subprocess.check_output([cli, "show", "--session", "same-1"], text=True))
s2 = json.loads(subprocess.check_output([cli, "show", "--session", "same-2"], text=True))
assert s1["workers"]["gemini"]["state"] == "working"
assert s2["workers"]["gemini"]["state"] == "working"
print("OK: ambiguous unbound hook safely ignored")
PY

# Verify single active session is NOT hijacked by an unrelated conversation, and a new swarm creates its own session
"$ROOT_DIR/bin/tri-swarm-state" reset --all >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session sole-1 --title "SoleSession" --tier max --workspace "$TMP_DIR/ws_alpha" --conversation "conv-sole" >/dev/null
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"PreInvocation","conversationId":"conv-unrelated","cwd":"$TMP_DIR/ws_beta","modelName":"gemini-4-neon-high"}
JSON
python3 "$ROOT_DIR/plugin/tri-swarm/hooks/telemetry-hook.py" <<JSON >/dev/null
{"hookEventName":"PostToolUse","conversationId":"conv-new-swarm","cwd":"$TMP_DIR/ws_beta","toolCall":{"name":"swarm","args":{"action":"title","title":"SecondSwarm"}}}
JSON
python3 - <<'PY' "$ROOT_DIR"
import json, os, subprocess, sys
root = sys.argv[1]
cli = os.path.join(root, "bin", "tri-swarm-state")
lst = json.loads(subprocess.check_output([cli, "list", "--json"], text=True))
assert len(lst) == 2, lst
by_id = {s["sessionId"]: s for s in lst}
assert "conv-unrelated" not in (by_id["sole-1"].get("conversationIds") or []), by_id["sole-1"]
assert "agy-conv-new-swa" in by_id or any("conv-new-swarm" in (s.get("conversationIds") or []) for s in lst), lst
print("OK: single-session hijack prevented & new swarm auto-creates isolated session")
PY

echo "=== [8/8] Building macOS TriSwarmBar.app & running multi-session / low-tier / watch checks ==="
if grep -rn "DispatchQueue\.global" "$ROOT_DIR/macos/TriSwarmBar/Sources"; then
  echo "FAIL: DispatchQueue.global found in @MainActor TriSwarmBar UI/watcher code!" >&2
  exit 1
fi

"$ROOT_DIR/bin/tri-swarm-state" reset --all >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session ui-1 --title "支付重构" --tier max --workspace "$TMP_DIR/ws_alpha" >/dev/null
"$ROOT_DIR/bin/tri-swarm-state" start --session ui-2 --title "极速版任务" --tier low --workspace "$TMP_DIR/ws_beta" >/dev/null

bash "$ROOT_DIR/scripts/build-macos.sh"
"$ROOT_DIR/bin/tri-swarm-ctl" tier set low >/dev/null
CHECK_OUT="$("$ROOT_DIR/dist/TriSwarmBar.app/Contents/MacOS/TriSwarmBar" --check)"
echo "$CHECK_OUT"
WATCH_OUT="$("$ROOT_DIR/dist/TriSwarmBar.app/Contents/MacOS/TriSwarmBar" --check-watch)"
echo "$WATCH_OUT"
python3 - <<'PY' "$CHECK_OUT" "$WATCH_OUT"
import json, sys
d = json.loads(sys.argv[1])
w = json.loads(sys.argv[2])
assert d["ok"] is True
assert d["active_tier"] == "low"
assert d["floating_visible_default"] is True
assert d["session_count"] == 2
assert d["active_session_count"] == 2
assert d["brands"] == ["Gemini", "Claude", "GPT"]
assert w["ok"] is True and w["watch_test"] == "passed"
print("OK: TriSwarmBar binary low-tier, multi-session & live watcher --check-watch verified")
PY

echo ""
echo "ALL TESTS PASSED."
