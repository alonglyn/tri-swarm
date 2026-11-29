#!/usr/bin/env python3
"""Non-blocking AGY lifecycle telemetry hook updating TriSwarmBar state.json."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

# Resolve repo root -> bin/ so we reuse tri_swarm_common without duplicating logic.
_HOOK_PATH = Path(os.path.realpath(__file__)).resolve()
_REPO_BIN = _HOOK_PATH.parent.parent.parent.parent / "bin"
if _REPO_BIN.is_dir():
    sys.path.insert(0, str(_REPO_BIN))

from tri_swarm_common import (  # noqa: E402
    append_event,
    infer_brand,
    mutate_state,
    now_ts,
    read_state_unlocked,
    state_file_path,
)


def _brand_has_active_roster(roster: dict, brand: str, exclude_name: str = "") -> bool:
    for wname, meta in roster.items():
        if wname == exclude_name:
            continue
        if isinstance(meta, dict) and meta.get("brand") == brand and meta.get("active", True):
            return True
    return False


def _handle_post_tool_use(payload: dict) -> None:
    tool_call = payload.get("toolCall") or {}
    tool_name = tool_call.get("name", "")
    args = tool_call.get("args") or {}
    if not isinstance(args, dict):
        return

    if tool_name == "swarm":
        action = str(args.get("action") or "").lower()
        if action == "title" and args.get("title"):
            title = str(args["title"])
            def _set_title(st):
                if st.get("status") != "idle":
                    st["title"] = title
                return st
            mutate_state(_set_title)
        elif action == "add":
            wname = str(args.get("name") or "")
            model = str(args.get("model") or "")
            if not wname:
                return
            def _on_add(st):
                if st.get("status") == "idle":
                    return st
                ts = now_ts()
                brand = infer_brand(wname, model, tier=st.get("tier"))
                roster = st.setdefault("roster", {})
                roster[wname] = {
                    "brand": brand,
                    "model": model,
                    "active": True,
                    "updatedAt": ts,
                }
                w = st["workers"][brand]
                w["state"] = "working"
                w["workerName"] = wname
                w["updatedAt"] = ts
                append_event(st, brand, f"Swarm 添加成员 @{wname}", stage=st.get("currentStage", ""))
                return st
            mutate_state(_on_add)
        elif action == "kill":
            wname = str(args.get("name") or "")
            if not wname:
                return
            def _on_kill(st):
                if st.get("status") == "idle":
                    return st
                ts = now_ts()
                roster = st.get("roster") or {}
                meta = roster.get(wname)
                if isinstance(meta, dict):
                    meta["active"] = False
                    brand = meta.get("brand")
                    if brand in st["workers"] and not _brand_has_active_roster(roster, brand, wname):
                        st["workers"][brand]["state"] = "idle"
                        st["workers"][brand]["task"] = ""
                        st["workers"][brand]["updatedAt"] = ts
                return st
            mutate_state(_on_kill)
    elif tool_name == "post_message":
        text = str(args.get("text") or "")
        if not text:
            return
        def _on_post(st):
            if st.get("status") == "idle":
                return st
            roster = st.get("roster") or {}
            ts = now_ts()
            for wname, meta in roster.items():
                if f"@{wname}" in text and isinstance(meta, dict) and meta.get("active", True):
                    brand = meta.get("brand")
                    if brand in st["workers"]:
                        st["workers"][brand]["state"] = "working"
                        st["workers"][brand]["updatedAt"] = ts
            return st
        mutate_state(_on_post)


def _infer_invocation_brand(payload: dict, st: dict) -> str:
    model_name = str(payload.get("modelName") or "")
    conv_id = str(payload.get("conversationId") or "")
    roster = st.get("roster") or {}
    for wname, meta in roster.items():
        if isinstance(meta, dict) and meta.get("conversationId") == conv_id and meta.get("brand"):
            return meta["brand"]
    if model_name and model_name != "auto":
        return infer_brand("", model_name, tier=st.get("tier"))
    return "gemini"


def _handle_pre_invocation(payload: dict) -> None:
    def _on_pre(st):
        if st.get("status") not in ("running", "waiting_approval", "blocked"):
            return st
        brand = _infer_invocation_brand(payload, st)
        w = st["workers"][brand]
        w["state"] = "working"
        w["updatedAt"] = now_ts()
        return st
    mutate_state(_on_pre)


def _handle_stop(payload: dict) -> None:
    def _on_stop(st):
        if st.get("status") == "idle":
            return st
        brand = _infer_invocation_brand(payload, st)
        w = st["workers"][brand]
        if w.get("state") == "working":
            w["state"] = "idle"
            w["updatedAt"] = now_ts()
        return st
    mutate_state(_on_stop)


def main() -> int:
    try:
        raw = sys.stdin.read().strip()
        if raw and state_file_path().is_file():
            st = read_state_unlocked()
            if st.get("status") != "idle":
                payload = json.loads(raw)
                event = payload.get("hookEventName", "")
                if event == "PostToolUse":
                    _handle_post_tool_use(payload)
                elif event == "PreInvocation":
                    _handle_pre_invocation(payload)
                elif event == "Stop":
                    _handle_stop(payload)
    except Exception:
        pass
    print("{}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
