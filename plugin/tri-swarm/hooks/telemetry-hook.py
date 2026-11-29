#!/usr/bin/env python3
"""Non-blocking per-conversation AGY telemetry hook routing updates to the owning TriSwarm session."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

_HOOK_PATH = Path(os.path.realpath(__file__)).resolve()
_REPO_BIN = _HOOK_PATH.parent.parent.parent.parent / "bin"
if _REPO_BIN.is_dir():
    sys.path.insert(0, str(_REPO_BIN))

from tri_swarm_common import (  # noqa: E402
    ACTIVE_STATUSES,
    append_event,
    bind_conversation_id,
    infer_brand,
    mutate_session,
    now_ts,
    resolve_session_id,
)


def _brand_has_active_roster(roster: dict, brand: str, exclude_name: str = "") -> bool:
    for wname, meta in roster.items():
        if wname == exclude_name:
            continue
        if isinstance(meta, dict) and meta.get("brand") == brand and meta.get("active", True):
            return True
    return False


def _extract_workspace_hint(payload: dict) -> str:
    cwd = payload.get("cwd")
    if isinstance(cwd, str) and cwd.strip():
        return cwd.strip()
    ws_paths = payload.get("workspacePaths")
    if isinstance(ws_paths, list) and ws_paths:
        first = ws_paths[0]
        if isinstance(first, str) and first.strip():
            return first.strip()
    return ""


def _infer_and_bind_brand(payload: dict, st: dict, is_new_conv: bool = False) -> str:
    conv_id = str(payload.get("conversationId") or "")
    model_name = str(payload.get("modelName") or "")
    roster = st.setdefault("roster", {})

    if conv_id:
        for meta in roster.values():
            if isinstance(meta, dict) and meta.get("conversationId") == conv_id and meta.get("brand"):
                return meta["brand"]

    # When a newly added worker conversation invokes for the first time (e.g. low-tier Claude role
    # running on gemini-4-neon-high), match its exact model to the unbound roster entry first.
    if conv_id and is_new_conv and model_name and model_name != "auto":
        for meta in roster.values():
            if (
                isinstance(meta, dict)
                and meta.get("active", True)
                and not meta.get("conversationId")
                and meta.get("model") == model_name
                and meta.get("brand")
            ):
                meta["conversationId"] = conv_id
                return meta["brand"]

    inferred = (
        infer_brand("", model_name, tier=st.get("tier"))
        if (model_name and model_name != "auto")
        else "gemini"
    )
    if conv_id:
        for meta in roster.values():
            if (
                isinstance(meta, dict)
                and meta.get("active", True)
                and not meta.get("conversationId")
                and meta.get("brand") == inferred
            ):
                meta["conversationId"] = conv_id
                break
    return inferred


def _handle_post_tool_use(session_id: str, conv_id: str, payload: dict) -> None:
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
                if st.get("status") in ACTIVE_STATUSES:
                    bind_conversation_id(st, conv_id)
                    st["title"] = title
                return st
            mutate_session(session_id, _set_title)
        elif action == "add":
            wname = str(args.get("name") or "")
            model = str(args.get("model") or "")
            if not wname:
                return
            def _on_add(st):
                if st.get("status") not in ACTIVE_STATUSES:
                    return st
                ts = now_ts()
                bind_conversation_id(st, conv_id)
                brand = infer_brand(wname, model, tier=st.get("tier"))
                roster = st.setdefault("roster", {})
                roster[wname] = {
                    "brand": brand,
                    "model": model,
                    "active": True,
                    "conversationId": "",
                    "updatedAt": ts,
                }
                w = st["workers"][brand]
                w["state"] = "working"
                w["workerName"] = wname
                w["updatedAt"] = ts
                append_event(st, brand, f"Swarm 添加成员 @{wname}", stage=st.get("currentStage", ""))
                return st
            mutate_session(session_id, _on_add)
        elif action == "kill":
            wname = str(args.get("name") or "")
            if not wname:
                return
            def _on_kill(st):
                if st.get("status") not in ACTIVE_STATUSES:
                    return st
                ts = now_ts()
                bind_conversation_id(st, conv_id)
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
            mutate_session(session_id, _on_kill)
    elif tool_name == "post_message":
        text = str(args.get("text") or "")
        if not text:
            return
        def _on_post(st):
            if st.get("status") not in ACTIVE_STATUSES:
                return st
            bind_conversation_id(st, conv_id)
            roster = st.get("roster") or {}
            ts = now_ts()
            for wname, meta in roster.items():
                if f"@{wname}" in text and isinstance(meta, dict) and meta.get("active", True):
                    brand = meta.get("brand")
                    if brand in st["workers"]:
                        st["workers"][brand]["state"] = "working"
                        st["workers"][brand]["updatedAt"] = ts
            return st
        mutate_session(session_id, _on_post)


def _handle_pre_invocation(session_id: str, conv_id: str, payload: dict) -> None:
    def _on_pre(st):
        if st.get("status") not in ACTIVE_STATUSES:
            return st
        is_new_conv = bool(conv_id) and conv_id not in (st.get("conversationIds") or [])
        brand = _infer_and_bind_brand(payload, st, is_new_conv=is_new_conv)
        bind_conversation_id(st, conv_id)
        w = st["workers"][brand]
        w["state"] = "working"
        w["updatedAt"] = now_ts()
        return st
    mutate_session(session_id, _on_pre)


def _handle_stop(session_id: str, conv_id: str, payload: dict) -> None:
    def _on_stop(st):
        if st.get("status") == "idle":
            return st
        is_new_conv = bool(conv_id) and conv_id not in (st.get("conversationIds") or [])
        brand = _infer_and_bind_brand(payload, st, is_new_conv=is_new_conv)
        w = st["workers"][brand]
        if w.get("state") == "working":
            w["state"] = "idle"
            w["updatedAt"] = now_ts()
        return st
    mutate_session(session_id, _on_stop)


def main() -> int:
    try:
        raw = sys.stdin.read().strip()
        if raw:
            payload = json.loads(raw)
            conv_id = str(payload.get("conversationId") or "")
            ws_hint = _extract_workspace_hint(payload)
            session_id = resolve_session_id(
                conversation_id=conv_id,
                workspace=ws_hint,
                allow_ambiguous_workspace=False,
                allow_fallback_latest=False,
            )
            if session_id:
                event = payload.get("hookEventName", "")
                if event == "PostToolUse":
                    _handle_post_tool_use(session_id, conv_id, payload)
                elif event == "PreInvocation":
                    _handle_pre_invocation(session_id, conv_id, payload)
                elif event == "Stop":
                    _handle_stop(session_id, conv_id, payload)
    except Exception:
        pass
    print("{}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
