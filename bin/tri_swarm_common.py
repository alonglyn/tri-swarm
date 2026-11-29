#!/usr/bin/env python3
"""Shared configuration, discovery, locking, and state utilities for TriSwarm."""

from __future__ import annotations

import fcntl
import json
import os
import shutil
import tempfile
import time
import uuid
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Dict, Iterator, Optional

STAGE_ORDER = ("intake", "plan", "design", "dev", "review", "verify")
VALID_TIERS = ("max", "mid")
VALID_BRANDS = ("gemini", "claude", "gpt")
VALID_WORKER_STATES = ("idle", "working", "waiting")
VALID_STAGE_STATES = ("pending", "active", "done", "blocked")
MAX_EVENTS = 40

DEFAULT_CODEX_CANDIDATES = (
    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
    "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
)


def repo_root() -> Path:
    """Resolve the repository root even when scripts are symlinked elsewhere."""
    return Path(os.path.realpath(__file__)).resolve().parent.parent


def tiers_file_path() -> Path:
    """Return the path to the fixed two-tier configuration JSON."""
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
    """Return the runtime state directory."""
    env_dir = os.environ.get("TRI_SWARM_STATE_DIR")
    if env_dir:
        return Path(env_dir).expanduser()
    return Path.home() / ".tri-swarm"


def state_file_path() -> Path:
    """Return the runtime state JSON path."""
    return state_dir_path() / "state.json"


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
    """Load the fixed two-tier registry from config/tiers.json."""
    path = tiers_file_path()
    with open(path, "r", encoding="utf-8") as handle:
        return json.load(handle)


def load_user_config() -> Dict[str, Any]:
    """Load user configuration, defaulting to max tier when absent."""
    registry = load_tiers_registry()
    default_tier = registry.get("default_tier", "max")
    cfg_path = user_config_path()
    if not cfg_path.exists():
        return {"active_tier": default_tier, "codex_bin": ""}
    try:
        with open(cfg_path, "r", encoding="utf-8") as handle:
            raw = json.load(handle)
        if not isinstance(raw, dict):
            return {"active_tier": default_tier, "codex_bin": ""}
    except Exception:
        return {"active_tier": default_tier, "codex_bin": ""}

    tier = raw.get("active_tier", default_tier)
    if tier not in VALID_TIERS:
        tier = default_tier
    return {
        "active_tier": tier,
        "codex_bin": str(raw.get("codex_bin") or ""),
    }


def save_user_config(active_tier: str, codex_bin: Optional[str] = None) -> Dict[str, Any]:
    """Validate and atomically persist the user tier configuration."""
    if active_tier not in VALID_TIERS:
        raise ValueError(f"Invalid tier '{active_tier}'. Must be one of: {', '.join(VALID_TIERS)}")
    current = load_user_config()
    new_cfg = {
        "active_tier": active_tier,
        "codex_bin": current["codex_bin"] if codex_bin is None else codex_bin,
    }
    atomic_write_json(user_config_path(), new_cfg)
    return new_cfg


def resolve_tier_config(tier: Optional[str] = None) -> Dict[str, Any]:
    """Resolve full tier metadata and role mappings for the active or specified tier."""
    registry = load_tiers_registry()
    active_tier = tier or load_user_config()["active_tier"]
    if active_tier not in registry.get("tiers", {}):
        raise ValueError(f"Unknown tier: {active_tier}")
    tier_spec = dict(registry["tiers"][active_tier])
    tier_spec["tier"] = active_tier
    return tier_spec


def discover_codex_binary() -> Optional[str]:
    """Locate an executable Codex CLI binary using priority lookup."""
    candidates = []
    env_bin = os.environ.get("TRI_SWARM_CODEX_BIN", "").strip()
    if env_bin:
        candidates.append(env_bin)

    cfg_bin = load_user_config().get("codex_bin", "").strip()
    if cfg_bin:
        candidates.append(cfg_bin)

    which_bin = shutil.which("codex")
    if which_bin:
        candidates.append(which_bin)

    candidates.extend(DEFAULT_CODEX_CANDIDATES)

    for candidate in candidates:
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def codex_auth_exists() -> bool:
    """Check whether Codex CLI authentication credentials exist locally."""
    codex_home = Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex")))
    return (codex_home / "auth.json").is_file()


def now_ts() -> float:
    """Return current Unix timestamp in seconds."""
    return round(time.time(), 3)


def make_default_state(tier: Optional[str] = None) -> Dict[str, Any]:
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
        "sessionId": "",
        "title": "TriSwarm",
        "status": "idle",
        "tier": active_tier,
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
    }


@contextmanager
def state_lock() -> Iterator[None]:
    """Exclusive flock protecting concurrent reads/writes of state.json."""
    sdir = state_dir_path()
    sdir.mkdir(parents=True, exist_ok=True)
    lock_path = sdir / "state.lock"
    with open(lock_path, "a+", encoding="utf-8") as lock_file:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)


def read_state_unlocked() -> Dict[str, Any]:
    """Read state.json or synthesize a default idle state if absent/corrupt."""
    path = state_file_path()
    if not path.is_file():
        return make_default_state()
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
        if not isinstance(data, dict) or "stages" not in data or "workers" not in data:
            return make_default_state()
        return data
    except Exception:
        return make_default_state()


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


def mutate_state(mutator) -> Dict[str, Any]:
    """Lock, load, mutate, and atomically persist state.json."""
    with state_lock():
        state = read_state_unlocked()
        updated = mutator(state)
        if updated is None:
            updated = state
        updated["updatedAt"] = now_ts()
        atomic_write_json(state_file_path(), updated)
        return updated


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
