#!/usr/bin/env python3
"""Shared configuration, discovery, per-session locking, and state utilities for TriSwarm."""

from __future__ import annotations

import fcntl
import json
import os
import re
import shutil
import tempfile
import time
import uuid
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Dict, Iterator, List, Optional

STAGE_ORDER = ("intake", "plan", "design", "dev", "review", "verify")
VALID_TIERS = ("max", "mid", "low")
VALID_BRANDS = ("gemini", "claude", "gpt")
VALID_ROLES = ("coordinator", "claude", "backend", "reviewer")
VALID_PROVIDERS = ("agy", "codex", "dsh")
VALID_CODEX_SPEEDS = ("default", "fast", "ultrafast")
VALID_EFFORTS = ("low", "medium", "high", "xhigh", "max", "ultra")
VALID_WORKER_STATES = ("idle", "working", "waiting")
VALID_STAGE_STATES = ("pending", "active", "done", "blocked")
ACTIVE_STATUSES = ("running", "waiting_approval", "blocked")
MAX_EVENTS = 40

DEFAULT_CODEX_CANDIDATES = (
    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
    "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
)
DEFAULT_DSH_CANDIDATES = (
    "/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh",
)


def repo_root() -> Path:
    """Resolve the repository root even when scripts are symlinked elsewhere."""
    return Path(os.path.realpath(__file__)).resolve().parent.parent


def tiers_file_path() -> Path:
    """Return the path to the fixed three-tier configuration JSON."""
    env_path = os.environ.get("TRI_SWARM_TIERS_FILE")
    if env_path:
        return Path(env_path).expanduser().resolve()
    return repo_root() / "config" / "tiers.json"


def user_config_path() -> Path:
    """Return the user-level tier/binary configuration path."""
    env_path = os.environ.get("TRI_SWARM_CONFIG")
    if env_path:
        return Path(env_path).expanduser()
    return Path.home() / ".config" / "tri-swarm" / "config.json"


def state_dir_path() -> Path:
    """Return the runtime state root directory."""
    env_dir = os.environ.get("TRI_SWARM_STATE_DIR")
    if env_dir:
        return Path(env_dir).expanduser()
    return Path.home() / ".tri-swarm"


def legacy_state_file_path() -> Path:
    """Return legacy single-session state.json path."""
    return state_dir_path() / "state.json"


def sessions_dir_path() -> Path:
    """Return the per-session JSON directory (~/.tri-swarm/sessions)."""
    return state_dir_path() / "sessions"


def sanitize_session_id(session_id: str) -> str:
    """Sanitize a session ID into a safe single filename stem."""
    cleaned = re.sub(r"[^A-Za-z0-9._-]", "_", (session_id or "").strip())
    return cleaned or new_session_id()


def session_file_path(session_id: str) -> Path:
    """Return the JSON path for a specific session."""
    return sessions_dir_path() / f"{sanitize_session_id(session_id)}.json"


def session_lock_path(session_id: str) -> Path:
    """Return the lockfile path for a specific session."""
    return sessions_dir_path() / f"{sanitize_session_id(session_id)}.lock"


def normalize_workspace(path: Optional[str]) -> str:
    """Normalize a workspace path for reliable matching across symlinks/trailing slashes."""
    if not path:
        return ""
    try:
        return os.path.realpath(os.path.expanduser(path))
    except Exception:
        return os.path.abspath(os.path.expanduser(path))


def atomic_write_json(path: Path, data: Any) -> None:
    """Atomically write JSON to ``path`` via temporary file and os.replace."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, path)
    except Exception:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
        raise


def load_tiers_registry() -> Dict[str, Any]:
    """Load the fixed tier registry from config/tiers.json."""
    path = tiers_file_path()
    with open(path, "r", encoding="utf-8") as handle:
        return json.load(handle)


def _sanitize_role_overrides(raw: Any) -> Dict[str, Dict[str, str]]:
    if not isinstance(raw, dict):
        return {}
    cleaned: Dict[str, Dict[str, str]] = {}
    for role, spec in raw.items():
        if role not in VALID_ROLES or not isinstance(spec, dict):
            continue
        entry: Dict[str, str] = {}
        prov = str(spec.get("provider") or "").strip().lower()
        if prov in VALID_PROVIDERS:
            entry["provider"] = prov
        model = str(spec.get("model") or "").strip()
        if model:
            entry["model"] = model
        effort = str(spec.get("reasoning_effort") or "").strip().lower()
        if effort in VALID_EFFORTS:
            entry["reasoning_effort"] = effort
        speed = str(spec.get("speed_tier") or "").strip().lower()
        if speed in VALID_CODEX_SPEEDS:
            entry["speed_tier"] = speed
        if entry:
            cleaned[role] = entry
    return cleaned


def load_user_config() -> Dict[str, Any]:
    """Load user configuration, defaulting to max tier and fast Codex speed when absent."""
    registry = load_tiers_registry()
    default_tier = registry.get("default_tier", "max")
    default_speed = registry.get("default_codex_speed", "fast")
    if default_speed not in VALID_CODEX_SPEEDS:
        default_speed = "fast"
    cfg_path = user_config_path()
    empty: Dict[str, Any] = {
        "active_tier": default_tier,
        "codex_bin": "",
        "dsh_bin": "",
        "dsh_provider": "",
        "codex_speed": default_speed,
        "role_overrides": {},
    }
    if not cfg_path.exists():
        return empty
    try:
        with open(cfg_path, "r", encoding="utf-8") as handle:
            raw = json.load(handle)
        if not isinstance(raw, dict):
            return empty
    except Exception:
        return empty

    tier = raw.get("active_tier", default_tier)
    if tier not in VALID_TIERS:
        tier = default_tier
    codex_speed = str(raw.get("codex_speed") or default_speed).strip().lower()
    if codex_speed not in VALID_CODEX_SPEEDS:
        codex_speed = default_speed
    return {
        "active_tier": tier,
        "codex_bin": str(raw.get("codex_bin") or ""),
        "dsh_bin": str(raw.get("dsh_bin") or ""),
        "dsh_provider": str(raw.get("dsh_provider") or ""),
        "codex_speed": codex_speed,
        "role_overrides": _sanitize_role_overrides(raw.get("role_overrides")),
        "refresh_interval_seconds": raw.get("refresh_interval_seconds", 5),
    }


def save_user_config(
    active_tier: str,
    codex_bin: Optional[str] = None,
    codex_speed: Optional[str] = None,
    role_overrides: Optional[Dict[str, Dict[str, str]]] = None,
) -> Dict[str, Any]:
    """Validate and atomically persist the user tier and role override configuration."""
    if active_tier not in VALID_TIERS:
        raise ValueError(f"Invalid tier '{active_tier}'. Must be one of: {', '.join(VALID_TIERS)}")
    current = load_user_config()
    eff_speed = current["codex_speed"] if codex_speed is None else codex_speed.strip().lower()
    if eff_speed not in VALID_CODEX_SPEEDS:
        raise ValueError(f"Invalid codex_speed '{eff_speed}'. Must be one of: {', '.join(VALID_CODEX_SPEEDS)}")
    eff_overrides = (
        current["role_overrides"]
        if role_overrides is None
        else _sanitize_role_overrides(role_overrides)
    )
    new_cfg = {
        "active_tier": active_tier,
        "codex_bin": current["codex_bin"] if codex_bin is None else codex_bin,
        "dsh_bin": current.get("dsh_bin", ""),
        "dsh_provider": current.get("dsh_provider", ""),
        "codex_speed": eff_speed,
        "role_overrides": eff_overrides,
        "refresh_interval_seconds": current.get("refresh_interval_seconds", 5),
    }
    atomic_write_json(user_config_path(), new_cfg)
    return new_cfg


def set_codex_speed(speed: str) -> Dict[str, Any]:
    """Update the global Codex speed tier and sync per-role speed overrides."""
    current = load_user_config()
    overrides = dict(current.get("role_overrides") or {})
    for role_name in list(overrides.keys()):
        entry = dict(overrides[role_name])
        entry.pop("speed_tier", None)
        if entry:
            overrides[role_name] = entry
        else:
            overrides.pop(role_name, None)
    return save_user_config(current["active_tier"], codex_speed=speed, role_overrides=overrides)


def set_role_override(
    role: str,
    provider: Optional[str] = None,
    model: Optional[str] = None,
    reasoning_effort: Optional[str] = None,
    speed_tier: Optional[str] = None,
) -> Dict[str, Any]:
    """Persist per-role provider/model/effort/speed override on top of the active tier."""
    if role not in VALID_ROLES:
        raise ValueError(f"Invalid role '{role}'. Must be one of: {', '.join(VALID_ROLES)}")
    current = load_user_config()
    overrides = dict(current.get("role_overrides") or {})
    entry = dict(overrides.get(role) or {})
    if provider is not None:
        p = provider.strip().lower()
        if p not in VALID_PROVIDERS:
            raise ValueError(f"Invalid provider '{p}'. Must be one of: {', '.join(VALID_PROVIDERS)}")
        entry["provider"] = p
    if model is not None:
        m = model.strip()
        if not m:
            raise ValueError("Model cannot be empty")
        entry["model"] = m
    if reasoning_effort is not None:
        e = reasoning_effort.strip().lower()
        if e not in VALID_EFFORTS:
            raise ValueError(f"Invalid reasoning_effort '{e}'. Must be one of: {', '.join(VALID_EFFORTS)}")
        entry["reasoning_effort"] = e
    if speed_tier is not None:
        s = speed_tier.strip().lower()
        if s not in VALID_CODEX_SPEEDS:
            raise ValueError(f"Invalid speed_tier '{s}'. Must be one of: {', '.join(VALID_CODEX_SPEEDS)}")
        entry["speed_tier"] = s
    overrides[role] = entry
    return save_user_config(current["active_tier"], role_overrides=overrides)


def clear_role_overrides(role: Optional[str] = None) -> Dict[str, Any]:
    """Clear overrides for a single role or all roles."""
    current = load_user_config()
    if role is None:
        return save_user_config(current["active_tier"], role_overrides={})
    if role not in VALID_ROLES:
        raise ValueError(f"Invalid role '{role}'. Must be one of: {', '.join(VALID_ROLES)}")
    overrides = dict(current.get("role_overrides") or {})
    overrides.pop(role, None)
    return save_user_config(current["active_tier"], role_overrides=overrides)


def _format_role_display(role_name: str, spec: Dict[str, Any]) -> str:
    model = spec.get("model", "")
    provider = spec.get("provider", "")
    effort = spec.get("reasoning_effort", "")
    speed = spec.get("speed_tier", "")
    if provider == "codex":
        speed_label = {"default": "Std", "fast": "Fast", "ultrafast": "Ultra"}.get(speed, speed)
        parts = [p for p in (effort, speed_label) if p]
        return f"{model} ({' · '.join(parts)})" if parts else model
    if role_name == "claude" and provider == "agy" and "claude" not in model.lower():
        return "Claude"
    if effort:
        return f"{model} ({effort})"
    return model


def resolve_tier_config(tier: Optional[str] = None) -> Dict[str, Any]:
    """Resolve full tier metadata and role mappings (with user overrides and Codex speed)."""
    import copy

    registry = load_tiers_registry()
    user_cfg = load_user_config()
    active_tier = tier or user_cfg["active_tier"]
    if active_tier not in registry.get("tiers", {}):
        raise ValueError(f"Unknown tier: {active_tier}")

    tier_spec = copy.deepcopy(registry["tiers"][active_tier])
    tier_spec["tier"] = active_tier
    global_speed = user_cfg.get("codex_speed", "fast")
    overrides = user_cfg.get("role_overrides") or {}
    roles = tier_spec.get("roles", {})

    for role_name, spec in roles.items():
        ov = overrides.get(role_name) if tier is None else None
        changed = False
        if isinstance(ov, dict):
            for key in ("provider", "model", "reasoning_effort", "speed_tier"):
                if key in ov and ov[key]:
                    spec[key] = ov[key]
                    changed = True

        if spec.get("provider") == "codex":
            spec.setdefault("reasoning_effort", "xhigh")
            if not (isinstance(ov, dict) and ov.get("speed_tier")):
                spec["speed_tier"] = global_speed
                changed = True
        else:
            spec.pop("speed_tier", None)

        if changed:
            spec["display_name"] = _format_role_display(role_name, spec)

    claude_spec = roles.get("claude", {})
    tier_spec["requires_claude_quota"] = (
        claude_spec.get("provider") == "agy"
        and "claude" in str(claude_spec.get("model", "")).lower()
    )
    tier_spec["requires_codex"] = any(
        spec.get("provider") == "codex" for spec in roles.values()
    )
    tier_spec["requires_dsh"] = any(
        spec.get("provider") == "dsh" for spec in roles.values()
    )
    tier_spec["codex_speed"] = global_speed
    tier_spec["role_overrides"] = overrides if tier is None else {}
    return tier_spec


def build_codex_exec_cmd(
    codex_bin: str,
    model: str,
    effort: str,
    speed_tier: str,
    sandbox_mode: str,
    workdir: Path,
    last_msg_path: Path,
    prompt: str,
    resume_session: Optional[str] = None,
) -> List[str]:
    """Build a Codex CLI command with explicit reasoning effort and service speed tier."""
    effort_cfg = f'model_reasoning_effort="{effort}"'
    eff_speed = speed_tier if speed_tier in VALID_CODEX_SPEEDS else "fast"
    speed_flags: List[str] = ["-c", f'service_tier="{eff_speed}"']
    if eff_speed == "fast":
        speed_flags.extend(["-c", "features.fast_mode=true"])
    elif eff_speed == "ultrafast":
        speed_flags.extend(["-c", "features.ultrafast_mode=true"])

    if resume_session:
        return [
            codex_bin,
            "exec",
            "resume",
            "-m",
            model,
            "-c",
            effort_cfg,
            *speed_flags,
            "-o",
            str(last_msg_path),
            resume_session,
            prompt,
        ]
    return [
        codex_bin,
        "exec",
        "-m",
        model,
        "-c",
        effort_cfg,
        *speed_flags,
        "-s",
        sandbox_mode,
        "-C",
        str(workdir),
        "-o",
        str(last_msg_path),
        prompt,
    ]


def _discover_binary(env_var: str, cfg_key: str, cmd_name: str, defaults: tuple[str, ...]) -> Optional[str]:
    candidates = []
    env_bin = os.environ.get(env_var, "").strip()
    if env_bin:
        candidates.append(env_bin)

    cfg_bin = load_user_config().get(cfg_key, "").strip()
    if cfg_bin:
        candidates.append(cfg_bin)

    which_bin = shutil.which(cmd_name)
    if which_bin:
        candidates.append(which_bin)

    candidates.extend(defaults)

    for candidate in candidates:
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def discover_codex_binary() -> Optional[str]:
    """Locate an executable Codex CLI binary using priority lookup."""
    return _discover_binary("TRI_SWARM_CODEX_BIN", "codex_bin", "codex", DEFAULT_CODEX_CANDIDATES)


def discover_dsh_binary() -> Optional[str]:
    """Locate an executable DSH (DeepSeek Harness) CLI binary using priority lookup."""
    return _discover_binary("TRI_SWARM_DSH_BIN", "dsh_bin", "dsh", DEFAULT_DSH_CANDIDATES)


def resolve_dsh_provider() -> str:
    """Resolve the DSH LLM provider name (defaults to deepseek-official)."""
    env_prov = os.environ.get("TRI_SWARM_DSH_PROVIDER", "").strip()
    if env_prov:
        return env_prov
    cfg_prov = load_user_config().get("dsh_provider", "").strip()
    if cfg_prov:
        return cfg_prov
    return "deepseek-official"


def codex_auth_exists() -> bool:
    """Check whether Codex CLI authentication credentials exist locally."""
    codex_home = Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex")))
    return (codex_home / "auth.json").is_file()


def dsh_auth_exists() -> bool:
    """Check whether DSH credentials or DEEPSEEK_API_KEY exist locally."""
    if os.environ.get("DEEPSEEK_API_KEY", "").strip():
        return True
    dsh_home = Path(os.environ.get("DSH_HOME", str(Path.home() / ".dsh")))
    return (dsh_home / ".credentials.yaml").is_file()


def write_dsh_model_patch(patch_path: Path, provider: str, model: str) -> None:
    """Write a temporary DSH Cordis patch YAML overriding agent-default-model."""
    content = (
        "- id: agent-default-model\n"
        '  name: "@deepseek-ai/dsh-agent-default-model"\n'
        "  config:\n"
        f"    provider: {json.dumps(provider)}\n"
        f"    model: {json.dumps(model)}\n"
    )
    patch_path.write_text(content, encoding="utf-8")


def build_dsh_command(
    dsh_bin: str,
    patch_path: Path,
    sandbox_mode: str,
    prompt: str,
    resume_session: Optional[str] = None,
) -> List[str]:
    """Build a non-interactive DSH headless CLI command."""
    cmd = [
        dsh_bin,
        "--profile",
        "headless",
        "--patch",
        str(patch_path),
        "--permission-mode",
        sandbox_mode,
        "--approval-policy",
        "never",
    ]
    if resume_session:
        cmd.extend(["--session-id", resume_session])
    cmd.append(prompt)
    return cmd


def run_dsh_headless(
    dsh_bin: str,
    provider: str,
    model: str,
    sandbox_mode: str,
    workdir: Path,
    prompt: str,
    resume_session: Optional[str] = None,
    on_start: Optional[Callable[[int], None]] = None,
) -> tuple[int, str]:
    """Execute a DSH headless command with an ephemeral model patch YAML."""
    import subprocess
    import sys

    fd, tmp_name = tempfile.mkstemp(prefix="tri-dsh-patch-", suffix=".yml")
    os.close(fd)
    patch_path = Path(tmp_name)
    output_lines: List[str] = []
    try:
        write_dsh_model_patch(patch_path, provider, model)
        cmd = build_dsh_command(
            dsh_bin=dsh_bin,
            patch_path=patch_path,
            sandbox_mode=sandbox_mode,
            prompt=prompt,
            resume_session=resume_session,
        )
        proc = subprocess.Popen(
            cmd,
            cwd=str(workdir),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        if on_start is not None:
            on_start(proc.pid)
        assert proc.stdout is not None
        for line in proc.stdout:
            output_lines.append(line)
            sys.stdout.write(line)
            sys.stdout.flush()
        code = proc.wait()
        return code, "".join(output_lines)
    finally:
        patch_path.unlink(missing_ok=True)


def now_ts() -> float:
    """Return current Unix timestamp in seconds."""
    return round(time.time(), 3)


def make_default_state(
    tier: Optional[str] = None,
    session_id: str = "",
    workspace: str = "",
) -> Dict[str, Any]:
    """Create a fresh idle state dictionary matching TriSwarmBar's schema."""
    active_tier = tier or load_user_config()["active_tier"]
    ts = now_ts()
    stages: Dict[str, Any] = {}
    for stage in STAGE_ORDER:
        entry: Dict[str, Any] = {"status": "pending", "detail": "", "updatedAt": ts}
        if stage == "review":
            entry["round"] = 0
            entry["maxRounds"] = 2
        stages[stage] = entry

    return {
        "version": 1,
        "sessionId": session_id,
        "title": "TriSwarm",
        "status": "idle",
        "tier": active_tier,
        "workspacePath": normalize_workspace(workspace),
        "conversationIds": [],
        "currentStage": "intake",
        "stages": stages,
        "workers": {
            "gemini": {
                "state": "idle",
                "role": "主控",
                "task": "",
                "workerName": "coordinator",
                "pid": None,
                "updatedAt": ts,
            },
            "claude": {
                "state": "idle",
                "role": "方案与前端",
                "task": "",
                "workerName": "",
                "pid": None,
                "updatedAt": ts,
            },
            "gpt": {
                "state": "idle",
                "role": "后端与审查",
                "task": "",
                "workerName": "",
                "pid": None,
                "updatedAt": ts,
            },
        },
        "roster": {},
        "events": [],
        "startedAt": 0,
        "updatedAt": ts,
        "archived": False,
        "archivedAt": None,
    }


@contextmanager
def session_lock(session_id: str) -> Iterator[None]:
    """Exclusive flock protecting concurrent reads/writes of a single session JSON."""
    sdir = sessions_dir_path()
    sdir.mkdir(parents=True, exist_ok=True)
    lock_path = session_lock_path(session_id)
    with open(lock_path, "a+", encoding="utf-8") as lock_file:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)


def read_session_unlocked(
    session_id: str,
    tier: Optional[str] = None,
    workspace: str = "",
) -> Dict[str, Any]:
    """Read a session JSON file or synthesize a default state if absent/corrupt."""
    path = session_file_path(session_id)
    if not path.is_file():
        return make_default_state(tier=tier, session_id=session_id, workspace=workspace)
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
        if not isinstance(data, dict) or "stages" not in data or "workers" not in data:
            return make_default_state(tier=tier, session_id=session_id, workspace=workspace)
        data.setdefault("sessionId", session_id)
        data.setdefault("workspacePath", normalize_workspace(workspace))
        data.setdefault("conversationIds", [])
        data.setdefault("roster", {})
        data.setdefault("events", [])
        data.setdefault("archived", False)
        return data
    except Exception:
        return make_default_state(tier=tier, session_id=session_id, workspace=workspace)


def list_sessions(active_only: bool = False) -> List[Dict[str, Any]]:
    """List all persisted sessions sorted by active status first, then updatedAt desc."""
    sdir = sessions_dir_path()
    items: List[Dict[str, Any]] = []
    if sdir.is_dir():
        for entry in sdir.glob("*.json"):
            try:
                with open(entry, "r", encoding="utf-8") as handle:
                    data = json.load(handle)
                if isinstance(data, dict) and "stages" in data and "workers" in data:
                    if not data.get("sessionId"):
                        data["sessionId"] = entry.stem
                    data.setdefault("workspacePath", "")
                    data.setdefault("conversationIds", [])
                    if active_only and data.get("status") not in ACTIVE_STATUSES:
                        continue
                    items.append(data)
            except Exception:
                continue

    items.sort(
        key=lambda s: (
            1 if s.get("status") in ACTIVE_STATUSES else 0,
            float(s.get("updatedAt") or 0),
        ),
        reverse=True,
    )
    return items


def _workspace_match_score(session_ws: str, target_ws: str) -> int:
    """Return >0 when two normalized workspace paths match (exact scores highest)."""
    if not session_ws or not target_ws:
        return 0
    if session_ws == target_ws:
        return 10_000 + len(session_ws)
    if target_ws.startswith(session_ws.rstrip("/") + "/"):
        return 5_000 + len(session_ws)
    if session_ws.startswith(target_ws.rstrip("/") + "/"):
        return 1_000 + len(target_ws)
    return 0


def resolve_session_id(
    explicit_id: Optional[str] = None,
    workspace: Optional[str] = None,
    conversation_id: Optional[str] = None,
    allow_ambiguous_workspace: bool = True,
    allow_fallback_latest: bool = True,
) -> Optional[str]:
    """Resolve target session ID from explicit ID, conversationId, workspace, or active list."""
    env_sid = os.environ.get("TRI_SWARM_SESSION", "").strip()
    if explicit_id:
        return sanitize_session_id(explicit_id)
    if env_sid:
        return sanitize_session_id(env_sid)

    sessions = list_sessions(active_only=False)
    if not sessions:
        return None

    if conversation_id:
        for sess in sessions:
            if conversation_id in (sess.get("conversationIds") or []):
                return sess["sessionId"]
            roster = sess.get("roster") or {}
            for meta in roster.values():
                if isinstance(meta, dict) and meta.get("conversationId") == conversation_id:
                    return sess["sessionId"]

    active = [s for s in sessions if s.get("status") in ACTIVE_STATUSES]
    norm_ws = normalize_workspace(workspace) if workspace else ""
    if norm_ws and active:
        scored = []
        for sess in active:
            score = _workspace_match_score(normalize_workspace(sess.get("workspacePath")), norm_ws)
            if score > 0:
                scored.append((score, float(sess.get("updatedAt") or 0), sess["sessionId"]))
        if scored:
            scored.sort(reverse=True)
            top_score = scored[0][0]
            top_matches = [item for item in scored if item[0] == top_score]
            if len(top_matches) > 1 and not allow_ambiguous_workspace:
                return None
            return scored[0][2]

    if allow_fallback_latest:
        if len(active) == 1:
            return active[0]["sessionId"]
        if active:
            return active[0]["sessionId"]
        return sessions[0]["sessionId"]

    return None


def append_event(state: Dict[str, Any], brand: str, message: str, stage: str = "") -> None:
    """Append a bounded telemetry event to state['events']."""
    events = state.setdefault("events", [])
    events.append(
        {
            "timestamp": now_ts(),
            "brand": brand if brand in (*VALID_BRANDS, "system") else "system",
            "stage": stage or state.get("currentStage", ""),
            "message": message,
        }
    )
    if len(events) > MAX_EVENTS:
        state["events"] = events[-MAX_EVENTS:]


def bind_conversation_id(state: Dict[str, Any], conversation_id: Optional[str]) -> None:
    """Bind an AGY conversationId to a session without duplicates."""
    if not conversation_id:
        return
    cids = state.setdefault("conversationIds", [])
    if conversation_id not in cids:
        cids.append(conversation_id)


def mutate_session(
    session_id: str,
    mutator: Callable[[Dict[str, Any]], Optional[Dict[str, Any]]],
    tier: Optional[str] = None,
    workspace: str = "",
) -> Dict[str, Any]:
    """Lock, load, mutate, and atomically persist a specific session JSON."""
    sid = sanitize_session_id(session_id)
    with session_lock(sid):
        state = read_session_unlocked(sid, tier=tier, workspace=workspace)
        updated = mutator(state)
        if updated is None:
            updated = state
        updated["sessionId"] = sid
        if workspace and not updated.get("workspacePath"):
            updated["workspacePath"] = normalize_workspace(workspace)
        updated["updatedAt"] = now_ts()
        atomic_write_json(session_file_path(sid), updated)
        return updated


def delete_session(session_id: str) -> bool:
    """Remove a session JSON and its lockfile."""
    sid = sanitize_session_id(session_id)
    removed = False
    for p in (session_file_path(sid), session_lock_path(sid)):
        if p.exists():
            p.unlink()
            if p.suffix == ".json":
                removed = True
    return removed


def prune_sessions(keep_active: bool = True) -> List[str]:
    """Delete inactive/completed sessions (or all sessions if keep_active=False)."""
    removed_ids: List[str] = []
    for sess in list_sessions(active_only=False):
        if keep_active and sess.get("status") in ACTIVE_STATUSES:
            continue
        sid = sess.get("sessionId")
        if sid and delete_session(sid):
            removed_ids.append(sid)
    if not keep_active and legacy_state_file_path().exists():
        legacy_state_file_path().unlink(missing_ok=True)
    return removed_ids


def infer_brand(worker_name: str = "", model_name: str = "", tier: Optional[str] = None) -> str:
    """Map an AGY worker name or model ID to one of gemini / claude / gpt."""
    w = (worker_name or "").lower()
    m = (model_name or "").lower()

    if "claude" in w or "claude" in m:
        return "claude"
    if "gpt" in w or "codex" in w or "gpt" in m or "codex" in m:
        return "gpt"
    if tier is None:
        tier = load_user_config()["active_tier"]
    # In mid tier, Claude's underlying model is gemini-4-carbon-high, while UI still presents Claude.
    if tier == "mid" and "carbon" in m:
        return "claude"
    return "gemini"


def new_session_id() -> str:
    """Generate a short deterministic-length session identifier."""
    return uuid.uuid4().hex[:12]
