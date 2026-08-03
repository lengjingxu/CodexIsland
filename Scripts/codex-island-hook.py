#!/usr/bin/env python3
"""
Codex CLI -> CodexIsland Bridge Hook Script
Translates native Codex CLI hooks into CodexIsland IPC /event POST requests.
"""
import sys
import json
import urllib.request
import time

ISLAND_URL = "http://127.0.0.1:4711/event"

def main():
    if len(sys.argv) < 2:
        sys.exit(0)

    event_kind = sys.argv[1].lower()
    
    # Read hook payload from stdin if available
    raw_input = ""
    if not sys.stdin.isatty():
        raw_input = sys.stdin.read().strip()

    payload = {}
    if raw_input:
        try:
            payload = json.loads(raw_input)
        except Exception:
            payload = {"raw_text": raw_input}

    # Map hook kinds
    event_type = "progress"
    if event_kind in ["permissionrequest", "pretooluse"]:
        event_type = "pretooluse"
    elif event_kind in ["stop", "sessionend"]:
        event_type = "stop"
    elif event_kind in ["userpromptsubmit", "sessionstart"]:
        event_type = "progress"

    request_data = {
        "session_id": payload.get("session_id", "sess-codex-cli"),
        "event_type": event_type,
        "agent": "codex",
        "tool_name": payload.get("tool_name") or payload.get("command") or event_kind,
        "risk_level": payload.get("risk_level", "medium"),
        "current_step": f"Codex CLI: {event_kind}",
        "status": "executing" if event_type == "pretooluse" else "thinking",
        "tool_args": payload,
        "timestamp": int(time.time())
    }

    try:
        req = urllib.request.Request(
            ISLAND_URL,
            data=json.dumps(request_data).encode("utf-8"),
            headers={"Content-Type": "application/json"}
        )
        with urllib.request.urlopen(req, timeout=120) as resp:
            body = resp.read().decode("utf-8")
            res_json = json.loads(body)
            
            # If pretooluse, echo back authorization output format
            if event_type == "pretooluse":
                action = res_json.get("action", "allow")
                if action == "deny":
                    print(json.dumps({"action": "deny", "reason": res_json.get("reason", "Denied from Dynamic Island")}))
                    sys.exit(1)
                else:
                    print(json.dumps({"action": "allow"}))
                    sys.exit(0)
    except Exception as e:
        # Fallback to allow if island server is offline
        if event_type == "pretooluse":
            print(json.dumps({"action": "allow"}))
    
    sys.exit(0)

if __name__ == "__main__":
    main()
