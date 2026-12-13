## mkstatus

Generates a self-contained repository status report from scoped TODO,
warning, and note comments, grouped by scope or directory and filtered by
marker, scope, inline `#tag`, or search query.

Ignores README files, case-insensitively, to avoid counting annotations
copied into generated documentation.

Run from the flake root with `nix run .#mkstatus`.
