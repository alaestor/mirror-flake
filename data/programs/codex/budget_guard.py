"""Advise the root Codex turn without blocking prompts or starting continuations."""

import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import sys
import time


def latest_window(path):
    # Rollouts can be huge. Ignore partial records at either end of the tail.
    with open(path, "rb") as stream:
        size = stream.seek(0, os.SEEK_END)
        stream.seek(max(0, size - 1024 * 1024))
        if stream.tell():
            stream.readline(1024 * 1024)
        lines = stream.read(1024 * 1024).split(b"\n")
    for line in reversed(lines[:-1]):
        if b'"rate_limits"' not in line:
            continue
        try:
            record = json.loads(line)
        except (ValueError, RecursionError):
            continue
        match record:
            case {"type": "event_msg", "payload": {
                "type": "token_count", "rate_limits": dict(limits)
            }} if limits.get("limit_id") in (None, "codex"):
                return limits.get("primary")


def claim(session, turn, now, reset):
    # Parallel tools may finish together. Keep one small cache entry per
    # warned session; reset timestamps can drift by seconds between samples.
    cache = Path(os.getenv("XDG_CACHE_HOME") or Path.home() / ".cache")
    directory = cache / "codex-budget"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (directory / hashlib.sha256(session.encode()).hexdigest()).open("a+") as state:
        fcntl.flock(state, fcntl.LOCK_EX)
        state.seek(0)
        previous = state.read().splitlines()
        active = len(previous) == 2 and previous[1].isdigit() and int(previous[1]) > now
        if active and previous[0] == turn:
            return None
        state.truncate(0)
        state.write(f"{turn}\n{reset}\n")
        return not active and reset - now > 30 * 60


def main():
    event = json.load(sys.stdin)
    if event.get("agent_id") or not event.get("transcript_path"):
        return
    session, turn = event.get("session_id"), event.get("turn_id")
    if not session or not turn:
        return
    match latest_window(event["transcript_path"]):
        case {"window_minutes": 300, "used_percent": used, "resets_at": int(reset)}:
            now = time.time()
            if not (isinstance(used, (int, float)) and 95 < used <= 100 and reset > now):
                return
        case _:
            return

    handoff = claim(session, turn, now, reset)
    if handoff is None:
        return
    minutes = math.ceil((reset - now) / 60)
    notice = f"Codex 5-hour allowance: {100 - used:g}% remaining; resets in about {minutes} min."
    context = notice
    if handoff:
        context += (
            " This message is to inform you of an approaching usage limit"
            "which will interrupt your work if you continue much longer."
            "We suggest that you clean up and follow the handoff procedure."
            "If finished, answer normally without writing a handoff.\n\n"
            f"{Path(sys.argv[1]).read_text()}"
        )
    print(json.dumps({
        "systemMessage": notice,
        "hookSpecificOutput": {
            "hookEventName": event["hook_event_name"],
            "additionalContext": context,
        },
    }))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError):
        # Missing rollout or unwritable cache: never interrupt the user's turn.
        pass
