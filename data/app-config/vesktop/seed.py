"""Seed Vencord preferences and refresh the wrapper's themes."""

import json
import os
import sys
from pathlib import Path
from tempfile import NamedTemporaryFile


def fill_missing(settings, defaults):
    for key, value in defaults.items():
        if key not in settings:
            settings[key] = value
        elif isinstance(value, dict) and isinstance(settings[key], dict):
            fill_missing(settings[key], value)


def replace(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, delete_on_close=False) as tmp:
        tmp.write(content)
        tmp.close()
        Path(tmp.name).replace(path)


config = Path(os.getenv("XDG_CONFIG_HOME") or Path.home() / ".config")
profile = Path(os.getenv("VENCORD_USER_DATA_DIR") or config / "vesktop")
themes = {profile / "themes" / src.name: src for src in sorted(Path(sys.argv[1]).glob("*.theme.css"))}
settings = profile / "settings/settings.json"
marker = settings.with_name(".dotfiles-seeded-plugins.json")
defaults = json.loads(Path(sys.argv[2]).read_text())
plugins = defaults.get("plugins", {})
seeded = set(json.loads(marker.read_text())) if marker.exists() and settings.exists() else set()
new_plugins = plugins.keys() - seeded

new_themes = [t.name for t in themes if not t.exists() or not settings.exists()]
if new_themes or new_plugins:
    preferences = json.loads(settings.read_text()) if settings.exists() else {}
    fill_missing(preferences, defaults)
    # Vencord writes enabled=false even for plugins the user never touched.
    # Override that value once per plugin, not on every launch or theme update.
    for name in new_plugins:
        if "enabled" in plugins[name]:
            preferences["plugins"][name]["enabled"] = plugins[name]["enabled"]
    if new_themes:
        enabled = preferences.setdefault("enabledThemes", [])
        if not isinstance(enabled, list):
            raise ValueError("Expected Vencord enabledThemes to be a list")
        enabled.extend(name for name in new_themes if name not in enabled)
    replace(settings, json.dumps(preferences, indent=4).encode())
    if new_plugins:
        replace(marker, json.dumps(sorted(seeded | new_plugins)).encode())

for theme, source in themes.items():
    css = source.read_bytes()
    if not theme.exists() or theme.read_bytes() != css:
        replace(theme, css)
