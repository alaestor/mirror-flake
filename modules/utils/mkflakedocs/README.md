## mkflakedocs

Destructively regenerates `README.md` files recursively by extracting `/**` doc-strings from nix files. By default, it only recurses subfolders and doesn't generate a top-level `./README.md` unless the `--include-root` argument is used.

Run inside a Git worktree. Processes tracked and nonignored untracked
files under the current directory, honoring Git's ignore rules. Start
docstrings on their own line, with whitespace after the opening delimiter.
Protect a handwritten README by starting it with `<!-- mkflakedocs: skip -->`.

E.g. in flake root:
```
nix run .#mkflakedocs
```
