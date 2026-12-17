## antigravity-cli

Antigravity CLI, with explicit native and agent-VM-backed entry points.

`ag` runs in the shared guest; `ag-native` is the explicit host bypass.
The vendor's `agy` binary remains an implementation detail of the wrappers.

## claude-code

Claude Code, wrapped so its environment/state paths agree with the
agent-vm guest (see docs/agents.md's "Shared state" section).

## codex

Codex CLI with shared agent tools, prompts, and model selectors.

## deepseek-harness

DeepSeek Harness (`dsh`) serving its browser UI, wrapped so a session runs
in the agent VM.

`ds` boots the configured profile inside the guest and forwards its port back
out; `ds-native` is the unsandboxed escape hatch, exactly as with `cc` and
`cx`. Neither takes selectors: the UI is where a model, an effort level, or a
profile gets chosen, so a command line that duplicated those choices would
only be a second place for them to disagree.

Declarative profiles under `deepseek-harness.profiles` materialize as
`$DSH_HOME/profiles/nix-<name>` via Home Manager activation and the `dsh`
launcher wrapper. Vendored local bundles are discovered under
`data/programs/deepseek-harness/bundles/` and packaged as store-backed
bundles; external npm/Git specs install on first launch. Unmanaged profiles
such as `web` are never taken over and remain available for imperative
prototyping (`ds -- --profile web`).

Agent presets are carried by such bundles: the vendored `lean-preset` and
`lean-subagents-preset` bundles declare the `lean` and `lean-subagents`
presets. Presets only mount the delegation tools; whether a child may run on
a route other than the parent's is a Host setting, so
`deepseek-harness.subagent` owns the depth, child capacity, and the exact
provider/model routes a profile authorizes. The route list names models a host
exposes, so it is contributed by the host-user fragment beside the providers
that declare them. Values written into a `managed` profile's
`cordis.patch.yml` are the deployment base: the UI writes user edits to that
file, and the next Nix sync replaces them.

`$DSH_HOME` (`~/.dsh`) is a shared state directory rather than a guest-local
volume, which keeps sessions, credentials, and materialized profiles visible
on both sides. See `stateDirs.deepseek` in `libagents.nix` for the SQLite
caveat that comes with putting it on virtiofs.
