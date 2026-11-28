"""Compact status line for Antigravity CLI."""

import json
import sys


def fmt_tokens(n):
    if n >= 1_000_000:
        val = n / 1_000_000
        return f"{val:.0f}M" if abs(val - round(val)) < 0.05 else f"{val:.1f}M"
    if n >= 1_000:
        return f"{n // 1_000}k"
    return str(n)


def fmt_duration(seconds):
    if not isinstance(seconds, (int, float)) or seconds <= 0:
        return ""
    minutes = int(seconds // 60)
    if minutes < 60:
        return f"{minutes}m"
    hours, minutes = divmod(minutes, 60)
    if hours < 24:
        return f"{hours}h{minutes:02d}m"
    days, hours = divmod(hours, 24)
    return f"{days}d{hours:02d}h"


def usage_color(used_pct):
    return "32" if used_pct < 50 else "33" if used_pct < 80 else "31"


def short_bucket(name):
    lower = name.lower()
    if "week" in lower or "7d" in lower:
        return "7d"
    if "5h" in lower or "five" in lower:
        return "5h"
    if "day" in lower or "daily" in lower or "24h" in lower:
        return "1d"
    return name.removeprefix("gemini-")


def render_context(payload):
    window = payload.get("context_window")
    if not isinstance(window, dict):
        return ""
    limit = window.get("context_window_size") or 0
    current = window.get("current_usage")
    if isinstance(current, dict):
        used = sum(
            current.get(k) or 0
            for k in (
                "input_tokens",
                "cache_creation_input_tokens",
                "cache_read_input_tokens",
            )
        )
    else:
        used = window.get("total_input_tokens") or 0

    pct = window.get("used_percentage")
    if not isinstance(pct, (int, float)):
        pct = (used / limit * 100) if limit > 0 else None

    if not used and pct is None:
        return ""

    size_str = (
        f"{fmt_tokens(used)}/{fmt_tokens(limit)}" if limit > 0 else fmt_tokens(used)
    )
    if pct is not None:
        color = usage_color(pct)
        return f"\033[2mctx {size_str}\033[0m \033[{color}m{pct:.0f}%\033[0m"
    return f"\033[2mctx {size_str}\033[0m"


def render_quota(payload):
    quota = payload.get("quota")
    if not isinstance(quota, dict):
        return ""
    items = []
    for bucket, info in quota.items():
        if not isinstance(info, dict) or info.get("disabled"):
            continue
        label = short_bucket(bucket)
        rem_frac = info.get("remaining_fraction")
        reset = fmt_duration(info.get("reset_in_seconds"))
        suffix = f" \033[2m{reset}\033[0m" if reset else ""
        if isinstance(rem_frac, (int, float)):
            used_pct = max(0.0, min(100.0, (1.0 - rem_frac) * 100.0))
            color = usage_color(used_pct)
            items.append(f"\033[2m{label}\033[0m \033[{color}m{used_pct:.0f}%\033[0m{suffix}")
        elif info.get("remaining_amount") is not None:
            items.append(f"\033[2m{label}\033[0m {info['remaining_amount']}{suffix}")
    return " ".join(items)


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(payload, dict):
        return

    parts = []
    model = (payload.get("model") or {}).get("display_name") or ""
    if model:
        parts.append(f"\033[2m{model}\033[0m")

    agent_name = (payload.get("agent") or {}).get("name") or ""
    if agent_name:
        parts.append(f"\033[2m[{agent_name}]\033[0m")

    mode = payload.get("cycle_mode") or ""
    if mode:
        parts.append(f"\033[2m{mode}\033[0m")

    ctx = render_context(payload)
    if ctx:
        parts.append(ctx)

    quota = render_quota(payload)
    if quota:
        parts.append(quota)

    if parts:
        print(" \033[2m·\033[0m ".join(parts), end="")


if __name__ == "__main__":
    main()
