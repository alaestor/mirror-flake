"""Status line renderer for Claude Code.

Reads Claude Code's status-line JSON payload on stdin and renders the active
model, live context remaining, and (when present) the plan's 5-hour and weekly
quota windows.
"""

import datetime
import json
import os
import sys

DEFAULT_LIMIT = 200_000


def env_int(name, fallback):
    try:
        return int(os.environ[name])
    except (KeyError, ValueError):
        return fallback


def reset_in(stamp):
    """`resets_at` as a compact duration from now, or None if unusable.

    The status-line payload carries an ISO 8601 timestamp rather than an epoch
    count. Rendered coarsely on purpose: the point is whether the window turns
    over before the work does, not the exact minute.
    """
    if not stamp:
        return None
    try:
        when = datetime.datetime.fromisoformat(stamp)
    except (TypeError, ValueError):
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=datetime.timezone.utc)
    seconds = (when - datetime.datetime.now(datetime.timezone.utc)).total_seconds()
    if seconds <= 0:
        return None
    minutes = int(seconds // 60)
    if minutes < 60:
        return f"{minutes}m"
    hours, minutes = divmod(minutes, 60)
    if hours < 24:
        return f"{hours}h{minutes:02d}m"
    days, hours = divmod(hours, 24)
    return f"{days}d{hours:02d}h"


def plan_usage(payload):
    """The 5-hour and weekly plan windows, or "" when they do not apply.

    `rate_limits` is null for API-key, Bedrock, and Vertex auth, and absent
    until a response has carried the quota headers, so every field here is
    treated as optional. Model-scoped weekly windows are deliberately omitted
    so the status line keeps one predictable shape across plans.
    """
    limits = payload.get("rate_limits")
    if not isinstance(limits, dict):
        return ""

    rendered = []
    for label, key in (("5h", "five_hour"), ("7d", "seven_day")):
        window = limits.get(key)
        if not isinstance(window, dict):
            continue
        used = window.get("utilization")
        if not isinstance(used, (int, float)):
            continue
        colour = "32" if used < 50 else "33" if used < 80 else "31"
        resets = reset_in(window.get("resets_at"))
        suffix = f" \033[2m{resets}\033[0m" if resets else ""
        rendered.append(f"\033[2m{label}:\033[0m \033[{colour}m{used:.0f}%\033[0m{suffix}")

    return " \033[2m—\033[0m ".join(rendered)


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        sys.exit(0)
    if not isinstance(payload, dict):
        sys.exit(0)

    window = payload.get("context_window") or {}
    used = window.get("total_input_tokens") or 0
    limit = window.get("context_window_size") or env_int("CC_CONTEXT_LIMIT", DEFAULT_LIMIT)
    model = (payload.get("model") or {}).get("display_name") or ""

    if not used or limit <= 0:
        print(model, end="")
        sys.exit(0)

    remaining = max(0, limit - used) / limit * 100
    colour = "32" if remaining > 50 else "33" if remaining > 20 else "31"
    parts = [
        f"\033[2m{model}\033[0m",
        f"\033[2m{used // 1000}k/{limit // 1000}k\033[0m",
        f"\033[{colour}m{remaining:.0f}% context remaining\033[0m",
    ]

    quota = plan_usage(payload)
    if quota:
        parts.append(f"\033[2m—\033[0m {quota}")

    print(" ".join(parts), end="")


if __name__ == "__main__":
    main()
