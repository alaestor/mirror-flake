"""Compact status line for Antigravity CLI."""

import json
import os
import re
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


WINDOW_ORDER = {"5h": 0, "1d": 1, "7d": 2}
WINDOW_LABELS = {"5h": "h", "1d": "d", "7d": "w"}


def parse_bucket(name):
    tokens = [t for t in re.split(r"[-_]+", name.lower()) if t]
    window = None
    pool_tokens = []
    for tok in tokens:
        if window is None and tok in ("week", "weekly", "7d"):
            window = "7d"
        elif window is None and tok in ("5h", "five", "5hr", "5hour"):
            window = "5h"
        elif window is None and tok in ("day", "daily", "24h", "1d"):
            window = "1d"
        else:
            pool_tokens.append(tok)
    if window is None:
        return "", name
    return "-".join(pool_tokens), window


def bucket_matches_model(pool, model_text):
    if "gemini" in model_text:
        if pool == "gemini":
            return True
        return pool.startswith("gemini-") and pool.removeprefix("gemini-") in model_text
    return pool == "3p" or (bool(pool) and pool in model_text)


def select_quota_buckets(quota, model_text):
    entries = []
    for bucket, info in quota.items():
        if not isinstance(info, dict) or info.get("disabled"):
            continue
        pool, window = parse_bucket(bucket)
        entries.append((bucket, info, pool, window))

    if model_text:
        matched = [e for e in entries if bucket_matches_model(e[2], model_text)]
        if matched:
            entries = matched
    else:
        gemini = [e for e in entries if e[2] == "gemini"]
        if gemini:
            entries = gemini

    entries.sort(key=lambda e: (WINDOW_ORDER.get(e[3], 3), e[0]))
    return entries


def render_model(payload):
    model = (payload.get("model") or {}).get("display_name") or ""
    if not model:
        return ""
    model = re.sub(r"^Gemini\s+\d+(?:\.\d+)*\s+", "", model)
    return f"\033[2m{model}\033[0m"


def render_mode(payload):
    mode = payload.get("cycle_mode") or ""
    skip = os.environ.get("AG_SKIP_PERMISSIONS") == "1"
    if skip:
        if mode and mode != "auto":
            return f"\033[2m{mode}\033[0m \033[33m(bypass)\033[0m"
        return "\033[33mbypass\033[0m"
    if mode:
        return f"\033[2m{mode}\033[0m"
    return ""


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
        return []
    model_info = payload.get("model") or {}
    model_text = " ".join(
        str(model_info.get(k) or "") for k in ("id", "display_name")
    ).lower()

    entries = select_quota_buckets(quota, model_text)
    window_counts = {}
    for _, _, _, window in entries:
        window_counts[window] = window_counts.get(window, 0) + 1

    items = []
    for _, info, pool, window in entries:
        short = WINDOW_LABELS.get(window, window)
        label = f"{pool} {short}" if pool and window_counts[window] > 1 else short
        rem_frac = info.get("remaining_fraction")
        reset = fmt_duration(info.get("reset_in_seconds"))
        if isinstance(rem_frac, (int, float)):
            rem_pct = max(0.0, min(100.0, rem_frac * 100.0))
            color = usage_color(100.0 - rem_pct)
            reset_part = f"\033[2m{reset}\033[0m" if reset else ""
            items.append(
                f"\033[2m{label}\033[0m\033[{color}m{rem_pct:.0f}%\033[0m{reset_part}"
            )
        elif info.get("remaining_amount") is not None:
            suffix = f" \033[2m{reset}\033[0m" if reset else ""
            items.append(f"\033[2m{label}:\033[0m {info['remaining_amount']}{suffix}")
    return items


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(payload, dict):
        return

    parts = []
    ctx = render_context(payload)
    if ctx:
        parts.append(ctx)

    parts.extend(render_quota(payload))

    mode = render_mode(payload)
    if mode:
        parts.append(mode)

    model = render_model(payload)
    if model:
        parts.append(model)

    if parts:
        print(" \033[2m·\033[0m ".join(parts), end="")


if __name__ == "__main__":
    main()
