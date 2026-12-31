# Coding agents and their isolation

A coding-agent harness is a wrapper around a vendor CLI that decides which
prompt, tools, and state the agent gets, and where the session runs. The
`ai-coding` bundle selects harnesses independently of subscriptions. Each
harness feature in `modules/features/slop/` owns the default for
`ai-coding.harnesses.<name>.enable`, whether imported alone or in the bundle.
Change that default to switch a harness on or off across hosts, or override
it in a Home Manager host-user attachment. The switch controls the harness's
configuration and both wrappers without affecting other harnesses or the
shared `herdr` package. The wrapper tests enable every harness they exercise
independently of these defaults.

Hosts opt into one shared guest for the bundle. It reduces the damage a bad
instruction can do to the host; it does **not** isolate sessions from one
another. Every guest session can use the same writable trees and open sockets.

Use the short command for isolation or `<name>-native` for deliberate host
access. An isolated wrapper refuses an unshared working directory or a missing
VM instead of falling back to native execution.

## Layers and ownership

| Layer | Export | Owns |
|---|---|---|
| Harness library | `flake.lib.agents` | Prompt fragments and resolution, tool lists, directives, selector-loop and wrapper factories, and per-harness VM contributions. |
| Harness feature | `flake.modules.homeManager.<harness>` | One CLI: its packages, prompt depths, settings, and the `sandbox` seam that hands a session to the isolation boundary. |
| VM layer | `flake.lib.agents.mkAgentVm` | A guest NixOS configuration: shares, guest identity, sshd, and the guest half of each channel. |
| Host mechanism | `flake.modules.nixos.agent-vm` | The single VM instance, the host half of each channel, session lifecycle, and the `agent-vm-session` entry point. |
| Host | `host.<name>` and its fragments | Whether to isolate the bundle, which trees the agent may work on, and platform sizing. |

Harness features live in `modules/features/slop/`. The shared library and
VM mechanism live in `modules/mechanisms/libagents/`. Installing a harness
does not provision a guest.

### The layering rule

The VM layer must never name a harness fact: not a config directory, not a
model, not a prompt. It receives opaque lists (`projectRoots`, `stateDirs`),
opaque `name = value` pairs (`guestEnvironment`), and opaque `/etc`-relative
paths (`guestEtc`), and it is the harness layer's job to know what they mean.
Conversely the harness library must never mention vsock, virtiofs, or systemd
units.

The seam between them is deliberately thin: a harness feature's `sandbox`
function hands its own `-native` package to the host's session entry point. That
one call is the only place a harness knows isolation exists, so replacing the
isolation technology is a change to that function and nothing else.

### One owner for the instance

Several harnesses share one guest, so exactly one module declares it
([Module ownership](modules.md), §Shared instances). The host enables the
guest and chooses which work trees to share. Identity and platform
parameters (guest name, user, uid, vCPUs, memory, forwarded port) belong to the
mechanism as defaults and to the host as policy.

The `ai-coding` aspect pairs harness record names with Home Manager modules.
It derives both the imports and `flake.lib.agents.codingVmContributionsFor`
from that catalogue. The latter conservatively includes all catalogue entries,
independent of Home Manager switches: a host evaluates its VM separately from
a standalone home, so disabling a harness does not remove its guest state
shares or host-managed Codex hooks. A host enabling isolation supplies the owner's home path
to this function, without evaluating standalone Home Manager. The result
includes directive log storage, but managed Codex hooks are separate host and
guest policy. Native settings select only their own harness record.

The allowed work trees follow the same single-source rule. Harness wrappers use
`flake.lib.agents.sandboxWritableRootsFor` for their admission check, and the
host uses that list as the VM's fixed `projectRoots` shares. For optional
volumes, pass the host's `agent-vm.projectMounts` to the owner's Home Manager
`agents.projectMounts` through `userEnvironment.sharedModules`.

## Session configuration

The wrappers configure prompts and tools directly in the vendor CLI. They do
not rewrite API requests or tool output to compress context. RTK is available
for selected noisy commands; exact source, diffs, and machine-readable output
must remain unfiltered.

Set `codex.modelInstructionsFile` to choose the default base instructions for
`codex` and `cx`, or set it to `null` for the model's own instructions.
`cx small` selects the bundled prompt and `cx full` selects the model's own
instructions. Keep `model_instructions_file` out of the shared TOML settings:
the CLI can override a file path but cannot unset it for `full`.

Claude starts with an explicit MCP configuration rather than inheriting stale
registrations from its auth-bearing state. Its native tool-search and extended
context settings belong to the Claude wrapper, not to a proxy. Its status line
(`data/programs/claude/statusline.py`) renders live context remaining and, when
present in the payload, the plan's 5-hour and weekly quota windows (omitting
quota fields for API-key, Bedrock, and Vertex auth).

### Subagent roles

`data/agents/subagent-profiles.nix` owns shared role descriptions, worker instructions,
and delegation policy. Keep vendor names, model choices, and reasoning levels
out of that file. `data/programs/codex/agents.nix` maps those roles to Codex
presets and adds Codex-specific context and role-selection guidance. Claude
integration is not implemented yet.

The Codex feature generates store-backed role TOML files and registers their
paths under `programs.codex.settings.agents`. Role instructions include the
shared tool preamble because Codex role overrides replace developer instructions
rather than appending them. Both native and VM sessions reference the same store
files through their managed configuration; no guest role-directory links are
needed. Home Manager activation and a new session pick up changes.

Delegation contains context-heavy work and provides independent review, rather
than splitting ordinary implementation into small assignments. Task briefs must
state the objective, constraints, edit authority, ownership, and expected evidence.
Workers do not delegate further. The primary agent retains integration and final
validation. Reviewers receive no copied conversation history or implementer
rationale, only the objective and relevant requirements and constraints. Other
roles default to fresh context as well.

Model and reasoning presets are explicit policy. The orchestrator must not
substitute models or escalate automatically; it reports insufficient results so
the user can revise the presets. Context isolation, read-only roles, and this
escalation policy are prompt requirements, not security boundaries. The VM remains
the isolation boundary. If the runtime does not expose role selection, report the
limitation rather than silently falling back to a generic worker.

## Explicit directives

Directives are named programs invoked by the user's current prompt. `^^name`
invokes one without arguments; `^^{ name raw arguments }` passes the text after
the name as one argument, including spaces and newlines. A backslash before
`^^` makes a literal example. The parser does not exempt quotes or code blocks.
Multiple directives run in prompt order before the model sees the turn. They
may change files, and normally their stdout becomes one combined context injection.
The original prompt remains visible, so this is not textual expansion. A
directive can produce no stdout. On success, stderr is its user-facing note;
if stderr is empty, the resolver shows a short completion receipt. It does not
copy stdout into the receipt. The resolver checks every name before running
any command. An unknown name blocks the prompt without running any directives.
A command failure or timeout blocks the prompt and skips later directives;
earlier side effects are not rolled back.
`^^list` shows the available names to the user and blocks the turn, so the
agent does not answer a catalogue request. Script entries include descriptions;
macro entries show names only. Put `^^list` alone to avoid running earlier
directives before it.

Every invocation appends metadata to
`$XDG_STATE_HOME/agent-directives/events.jsonl`, or
`~/.local/state/agent-directives/events.jsonl` when `XDG_STATE_HOME` is unset.
The JSONL records time, source, directive name, working directory, outcome,
and duration. Unknown names are recorded as `<unknown>`. It does not store raw
arguments, stdout, or stderr. New log files have mode `0600`. The runner
records a start before executing a command and an outcome afterward; if it
cannot write the log, it blocks rather than run an unlogged command. The VM
shares this state directory with native sessions, so guest restarts do not
discard the log.

The catalogue is discovered recursively from `data/agents/directives/macro/`
and `data/agents/directives/script/`. A Markdown file under `macro/` injects
its text and rejects arguments; a Nix file under `script/` returns a definition
with a description and either a packaged command or an alias. Each filename
becomes a directive name, regardless of its subdirectory. The loader in
`data/agents/directives/default.nix` rejects duplicate basenames across both
trees before constructing the catalogue. See the
[directive authoring guide](../data/agents/directives/README.md) for local
conventions. Put supporting files outside these two trees so they are not
accidentally registered. The command
receives the raw argument string as its only argument and runs in the prompt's
working directory. It writes optional model context to stdout and a user note
or error to stderr. It returns nonzero on failure. Hook and expansion calls run
commands directly, without a shell or word splitting, with a 30-second timeout.
The resolver passes the catalogue path to scripts in
`AGENT_DIRECTIVES_CATALOGUE`. A script marked `displayOnly` writes user-facing
text to stderr. The resolver shows that text and blocks the turn after the
script succeeds; it does not inject stdout from that script.
Terminal calls have no hook timeout. The resolver exposes
`agent-directives list --json` for clients that need a catalogue and
`agent-directives expand --json` for callers outside the hook protocol. Failed
expansion returns `ok = false` and exits with status 2. Hook failures likewise
exit 2 with the blocking reason on stderr, which both harnesses use to reject
the prompt. The same package works at a terminal:
`agent-directives run pickup` writes the command's raw stdout and stderr and
returns its exit status. Pass optional raw arguments as one quoted shell
argument, for example
`agent-directives run example 'two words'`.

Procedural directives such as `handoff`, `testing`, and `what` inject instructions
rather than performing the work themselves. The agent must still write the
handoff file or compose the revised answer.
`pickup` differs: it reads the latest handoff and injects its contents. These
workflows need no vendor skill. `grill` injects the interview procedure;
`grill-with-docs` composes it with the `domain-modeling` macro, which includes
its document formats in one file. Both live under `data/agents/directives/macro/`.
Reading a `CONTEXT.md` for vocabulary does not invoke domain modeling; use its
directive when deliberately changing the domain model or recording decisions.
These composed directives do not call a vendor Skill tool. The two
`subagents-*` procedures are also explicit directives, not skills.
Deprecated Nix skills have no directive replacement. The unused `speaking`
skill is absent because these harnesses do not provide a Speak tool.

The harnesses register five model-invocable skills: `docs`,
`git-conventional-commits`, `git-howto-change-commit-message-history`,
`nix-flake-component-flake-parts`, and `memory`. Their source files remain under
`data/agents/skills/`; `flake.lib.agents.skills` selects them. They are not
directive names. On launch, the Codex guest wrapper refreshes links to the
flake's packaged skill tree and removes obsolete managed links, preserving
user-owned skills. Home Manager activation and a fresh session are enough to
pick up skill changes; the guest's persistent volume need not be rebuilt.
Antigravity links skills under `~/.gemini/config/skills/` on both the host and
the guest.

Codex disables the bundled skill-creator through `skills.config` in
`data/programs/codex/config.toml` to avoid loading its long authoring instructions
for small skill edits. Its source remains available for explicit inspection.
Home Manager activation and a new session apply this setting.

Both harnesses call the same resolver at `UserPromptSubmit`. Claude registers
it through Home Manager; Codex registers it in managed system configuration
(`/etc/codex/config.toml`), where a store-backed hook can run without a
per-generation trust prompt (user-level Codex hooks require persisted trust,
which a Nix-managed user config cannot record). Because the guest runs no Home
Manager and standalone Home Manager environments are not evaluated during a
`nixos-rebuild`, the host installs that file through both `environment.etc`
(for native sessions) and `guestEtc` (for VM sessions). The
Codex hook is a fixed shim, not a path to one directive generation. `cx-native`
exports the current Home Manager package path before launching Codex, including
inside the VM. Direct native `codex` may fall back to the host's Home Manager
profile. The shim requires the executable to resolve inside `/nix/store` and
fails if it cannot find one. It never follows a guest-writable shared pointer
back to the host. Restart an already running VM for the initial shim deployment.
After that, directive edits need only a Home Manager activation and a new Codex
session; the running VM does not need a restart.

The hook adapter sends stderr or its fallback receipt as `systemMessage` and
ordinary directive stdout as `additionalContext`; the directive scripts need
no harness-specific protocol. The successful `pickup` note contains an
absolute path for copying.
The resolver wraps injected output in `BEGIN`/`END EXPLICIT DIRECTIVE OUTPUT`
markers and a short note identifying it as output from the current prompt's
directives. The original prompt stays separate. Hook UIs may or may not turn
the `pickup` path into a clickable link. Codex accepts
`systemMessage`, but `codex exec` does not print it in normal or JSON output;
interactive Codex displays it as a hook line.
Codex's handler raises its context limit to 200 KB; the default truncates
ordinary directive output. A wrapped session executes commands inside the
shared VM. An explicitly native session does not gain that isolation, so only
trusted Nix-packaged programs belong in the catalogue. Vendor skills do not
provide directive dispatch.

### Codex quota guard

The same managed shim runs a separate advisory hook at `UserPromptSubmit`
and `PostToolUse`. Below 5% remaining on the five-hour allowance it warns
the user and model once per root turn. If the first warning comes more than
30 minutes before reset, it also supplies the [handoff instructions](../data/agents/directives/macro/handoff.md)
for unfinished work. The model writes the handoff, not the hook. A per-session
cache under `$XDG_CACHE_HOME/codex-budget` suppresses repeat requests until
reset. The hook never blocks a prompt or starts a continuation.

This is best effort. Codex doesn't supply quota in the hook payload. The
guard reads the latest Codex token-count snapshot in the last MiB of the
local rollout, whose format is not a stable API. Missing or expired readings
produce no warning; a new session may not have a reading until after a tool
call. When upgrading Codex, compare a live rollout against the fixtures in
`agent-wrappers`. Deploy hook registrations through NixOS and restart any
running agent VM; guard and handoff edits follow Home Manager.

## Agent memory

Both harnesses expose the shared `memory` CLI and inject its complete scoped
index at session start. Project knowledge lives under `.agents/memory/` at the
project root; global knowledge lives under `~/.agents/memory/`, contributed by
the harness layer as shared VM state. Neither scope silently shadows the other.
Claude's vendor auto-memory is disabled to avoid a competing store.

The CLI owns deterministic admission budgets, revision-safe publication,
telemetry, and maintenance findings. Memories own directories with a README,
metadata, and optional supporting files. Agents own admission judgment, manual
checks of remembered assumptions, curation, and promotion proposals. Attached
scripts never run automatically. Substantial curation can use a
fresh-context read-only subagent; the parent reviews and applies its proposals.
The tool never launches a model or interrupts a task to perform curation.

Editable prompts live under `data/agents/memory/prompts/`; the memory skill
points to their CLI-rendered procedures. See [Agent memory](memory.md) for
storage, quotas, human inspection, deletion, and validation. The old TOML store
and `project-memory` CLI are no longer supported. Keep secrets and session
handoffs out of memory. Projects decide whether to track their store in Git.

## Codex status display

The Codex Home Manager feature applies a small package patch by default.
Its `context-used` item displays, for example, `ctx 42.5 / 200.0 Kt`: live context tokens
and the explicitly configured compaction budget, each in thousands. This is
not cumulative session usage. Without an explicit budget, the item retains
the upstream percentage display. The denominator is the configured budget;
model-specific clamps can trigger compaction earlier if that budget exceeds
the model's supported limit.

The patch also removes routine hints beneath the status line while keeping
explicit shortcut help and transient notices. Set `codex.patchedStatusLine =
false` to restore the upstream package and percentage display. Package
overrides take precedence over this default. When upgrading Codex, validate
patch application and the affected TUI behavior before activating it.

## DeepSeek Harness

The `deepseek-harness` Home Manager feature composes declarative profiles through
the upstream `dsh` package's profile seeder and wraps the resulting runtime as
`ds` (in the agent VM, forwarding the web UI port) and `ds-native` (on the host).
`~/.dsh` is shared state so sessions, credentials, and materialized profiles stay
visible on both sides.

Open the URL printed by `ds` in the host browser. The UI forward listens on
all host interfaces, so the host firewall must restrict remote access. For a
provider at `127.0.0.1`, set `deepseek-harness.localInferencePort` to the
same fleet port used in the provider URL. While `ds` runs, a reverse SSH
forward connects guest loopback to host loopback on that port. This makes the
API reachable by other guest processes too. It does not forward API keys or
the host shell environment.

Each entry in `deepseek-harness.profiles.<name>` materializes at
`$DSH_HOME/profiles/nix-<name>` on Home Manager activation and before `dsh`
starts. `ds` passes `--profile <defaultProfile>` (defaulting to `nix-web` when
a `web` profile is declared), while caller arguments come last so an explicit
`--profile` overrides it. Unmanaged profile directories such as `web` are never
taken over.

In `managed` mode (the default), Nix keeps `package.json`,
`pnpm-workspace.yaml`, and `cordis.patch.yml` synchronized with the flake; UI
edits to those files revert on the next activation or launch. Put portable
settings in the feature's `profiles.web.patch` and host-specific providers or
default models in the host-user fragment—`patch` lists merge across modules.
Use `mode = "mutable"` only when a profile should be seeded once and edited
imperatively afterward.

### Prompt submission

The web profile's `before-submit` bundle adapts DSH's `agent/pre-step`
waterfall to `session/before-submit`. It runs when the agent claims input,
not when the browser queues it. Listeners receive the step plus `prompts`:
newly claimed owner RPC messages that survived downstream admission. Do not
scan session history or the full step for commands; those include generated
content. Call `await next()`, preserve rejection, and return an updated
`enter` decision or `{ kind: 'reject' }` to block the step.

The `directives` bundle sends that batch's text to `agent-directives hook dsh`
in the session's working directory. It runs alongside DSH (inside the guest
for `ds`, on the host for `ds-native`) and refuses remote execution hosts.
Directive stdout enters the model context separately. Receipts, errors and
`^^list` output go to the browser through session notifications. Display-only
directives and failures block the step before inference but after queue
admission. Resubmitting a prompt can repeat side effects.

### Session notifications

Host plugins can inject `sessionNotifications` and publish plain text to
the owner's browser without adding messages to the conversation or model
context. Use the session ID from the event, not the active browser tab:

```js
ctx.sessionNotifications.publish(agent.session.id, {
  level: 'info',
  title: 'Report ready',
  text: reportPath,
  copy: { label: 'Copy path', text: reportPath },
})
```

`level` is `info` (default), `success` or `error`. Omit `copy` to copy the
whole notice. Set `transient: true` for live-only receipts that disappear
after six seconds. Other notices can be minimized or dismissed. The host
keeps up to 64 for five minutes across sessions so the authenticated,
owner-only event stream can replay them on reconnect. Dismissal is local to
the page. Keep messages short and free of secrets; text is capped at 16,384
UTF-16 code units. This channel is not a durable log.

Build the `dsh-directives` check to exercise both waterfalls with the pinned
Cordis runtime and the shared resolver. The profile smoke test separately
checks plugin loading.

### Agent presets and delegation

An agent preset is one `@deepseek-ai/dsh-agent-preset` declaration carried by a
bundle, so presets arrive through the same vendored-bundle path as plugins:
`lean-preset` and `lean-subagents-preset` under
`data/programs/deepseek-harness/bundles/` declare the `lean` and
`lean-subagents` presets, and each declaration's `order` places it in the roster
a session selects from. A preset's plugin list is a complete composition, not a
diff, so a variant restates the rows it wants and omits the rest; the
`lean-subagents` variant is `lean` with the delegation tools mounted. Children
join the parent's preset unless the delegation tool names a default and an
allowlist.

Mounting the delegation tools is not the gate on delegation — the Host settings
are, and `deepseek-harness.subagent` owns them. `maxDepth` caps recursion
(`0` forbids delegation, so a preset with the tools mounted still fails every
call), `maxActiveSubagents` sizes the shared child-slot pool, and
`modelSelection` authorizes the exact provider/model routes a delegation may
select. That list is what `list_subagent_models` reports and what lets one
session spread root work and a delegated task across separate inference
endpoints; enable it only with at least one route, and list ids the providers
actually advertise, because discovery intersects the authorized routes with what
a provider serves. Routes name concrete models, so a host-user fragment
contributes them beside the providers that declare those ids.

These rows carry `volatile` settings that the Web UI also writes into
`cordis.patch.yml`. Declaring them in the flake makes it the deployment base,
and activation replaces the file, so UI-only edits to the same rows do not
survive it.

### Context capacity and compaction

Automatic condensation is arithmetic on the routed model, not a session
setting. The trigger is
`floor(min(contextWindow × thresholdRatio, contextWindow − reservedCompletion − headroomTokens))`,
where `reservedCompletion` is the request envelope's `maxTokens`, else the
adapter's per-model default, else nothing. Two places feed that arithmetic and
they have different owners: a preset owns `thresholdRatio`, `headroomTokens`,
the summary `maxTokens`, and `compactionRetries`, while the host-user fragment
declaring a provider owns the model ids, `contextWindow`, and `maxTokens`. A
per-route override is a `modelPolicies` entry naming an exact provider/model
pair, so it belongs in the profile patch beside that provider, never in a
shared vendored preset.

Two failures are quiet by design, so audit the patch, not the UI:

- A reservation at or near `contextWindow` leaves no pressure budget. The
  backend rejects that target, the step-pressure hook logs one warning per
  route, and the turn continues — automatic condensation is off for the route
  under *every* preset. An OpenAI-compatible local server's advertised
  `max_tokens` (llama.cpp reports `n_ctx − 8`) counts as a configured per-model
  cap and reaches the envelope as the reservation, so a model entry mirroring
  the advertised window disables condensation. Omit `maxTokens` on big-window
  self-hosted models and confirm the reservation in a session's
  `request/header`.
- A condensation whose summary call yields no text lands nothing. The
  summarizer reuses the model that answered last — that is the design, since
  the prefix is already warm — under an output cap defaulting to
  `headroomTokens`. A local server clamps completion to the window remainder,
  and a model that spends it on reasoning returns no text, because only text
  becomes the checkpoint. Compact early enough that the summary request keeps
  real completion room, state that cap explicitly, and keep the tool-result
  pruner: its model-free pass can relieve pressure with no summary call at all.

The shipped presets mount `@deepseek-ai/dsh-compaction-basic` bare and so run
at the plugin's defaults; the vendored lean presets restate that row with dials
tuned so a small self-hosted route keeps a positive pressure budget. Small
windows condense early by construction, so big-window ratios must not be
carried onto them.

### Migrating an imperatively prototyped plugin

Prototype plugins in an unmanaged profile (`ds -- --profile web` or
`ds-native --profile web`) so runtime edits do not collide with `managed` sync.
Once a plugin is worth keeping:

1. **Home-made, dependency-free bundle.**
   - Ensure `package.json` declares `name`, `version`, and `dsh.bundle.patch`
     (relative `./...` path(s) to its Cordis patch file) with no hardcoded home
     paths or secrets.
   - Copy the bundle directory into
     `data/programs/deepseek-harness/bundles/<dir>/` and stage it in Git so flake
     evaluation can see it. The feature discovers directories there
     automatically and packages them as store-backed `dsh` bundles.
   - Add `localBundles.<dir>` (or `config.deepseek-harness.vendoredBundles.<dir>`
     from another module) to `deepseek-harness.profiles.<name>.bundles` in the
     desired Cordis load order.
2. **External npm or Git bundle.**
   - Add its pnpm spec string (`"<pkg>@^1.0.0"` or
     `"<pkg>@github:owner/repo#<rev>"`) to
     `deepseek-harness.profiles.<name>.bundles`. Home Manager updates the
     profile manifest; the `dsh` launcher installs external bundles on the next
     start whenever the declared set changes.
   - If an external bundle has a build step and needs fully offline store-backed
     packaging, build it with the upstream input's `mkDshBundle` helper and pass
     the resulting derivation instead of a spec string.
3. **Settings and activation.**
   - Copy any durable plugin settings from the prototype profile's
     `cordis.patch.yml` into `profiles.<name>.patch` (keeping credentials in
     `$DSH_HOME/.credentials.yaml` or environment variables, never in the flake).
   - Validate the composed `dsh` build (its `installCheckPhase` boots each
     managed profile offline to verify all Nix-built bundles load) and activate
     Home Manager.

## Shares and state

Every share is mounted at the **identical host path**. Path identity is what
makes a store path, a `result` symlink, a `gcroot`, or an error message mean the
same thing on both sides, and it is why a session can be handed a host-built
wrapper by store path and simply execute it.

The host declares four kinds of storage:

- `projectRoots`: fixed writable work trees.
- `projectMounts`: optional writable volumes. At startup the share service
  bind-mounts active volumes in its private namespace. Missing or unmounted
  paths get inaccessible read-only placeholders, never the underlying host
  directory. Wrappers also check that the host volume is mounted.
- `stateDirs`: what must outlive the guest: sessions, memories, caches,
  credentials.
- `localStateDirs`: durable state that must remain on a guest-local filesystem,
  such as SQLite WAL databases that must not be placed on virtiofs.

**Before mounting, unmounting or swapping a volume**, finish sessions, run
`agent-vm-stop` and wait for the VM and share service to stop. The bind can
keep a decrypted volume accessible even after its host path disappears.
The next session picks up the new mounts.

Anything neither shared nor backed by a local-state volume is ephemeral. The
guest's root filesystem is tmpfs, so a home directory, shell history, or
configuration file that neither mechanism covers is gone at shutdown.

Antigravity's `ag` wrapper runs `agy` in the same guest, with `ag-native` as its
explicit host bypass. Its settings and conversation cache under
`~/.gemini/antigravity-cli` are shared state. By default `ag` selects a managed
custom primary agent (`~/.gemini/config/agents/lean/agent.md`) that combines the
shared prompt fragments with an explicit tool allowlist (omitting `swarm`,
`run_workflow`, and built-in skills); pass `default` or `--agent default` to
fall back to stock `agy`, or `--agent <name>` for another custom agent. Effort,
mode, and bypass selectors map to Antigravity's CLI flags; `--model` remains a
vendor argument because available models vary by account. Its `PreInvocation`
and `Stop` hooks run
explicit directives once per turn using a per-conversation ledger. The hook
file is global to Antigravity products, but its commands are inert unless the
`ag` wrapper sets `AGENT_DIRECTIVES_ANTIGRAVITY=1`. Antigravity cannot reliably
block a prompt when a directive fails, so the hook tells the model to stop and
report the error. The adapter uses the payload's agent `cwd`, not the hook
process's directory, when resolving project files. Do not treat the failure
message as an enforcement boundary.

Freehand keeps credentials, sessions, snapshots and SQLite indexes together
under `~/.freehand`. Its session lock on a shared tree does not stop a writer
on the other side, so the guest keeps that directory on a persistent local volume.
Run `fh login` from a shared project and sign in separately for `fh-native` if
needed. Both commands pass arguments through to Freehand. The native client
runs shell commands on the host without asking for approval.

Freehand reads the shared [user guidance](../data/agents/AGENTS.md) from
`~/.freehand/AGENTS.md` as part of the first message in a new session. Home
Manager owns the host file. The guest wrapper reinstalls the same store link
on launch, replacing any local edits. Change the source file and activate Home
Manager to update both. A custom `FREEHAND_HOME` uses its own instructions.
Project instructions still depend on Freehand's trust decision.

Codex's `~/.codex` is a local-state volume. The sandbox wrapper recreates its
declarative Home Manager links on entry, while sessions, credentials, and
SQLite databases remain together on that volume. Host-native Codex keeps using
the host's ordinary `~/.codex`; the two stores are intentionally independent.

The ownership rule: the guest runs no Home Manager. Home Manager symlinks at
file granularity, so a second generation over a shared directory renames the
first one's files out of the way. The host's generation is the sole manager of
managed files; the guest gets packages, wrappers, and live state only.

The consequence is that a *rendered* configuration file the host keeps under
`$HOME` does not exist in the guest at all, even though the store path holding
it does. Where a tool supports it, point the tool at that store path from the
harness wrapper rather than adding a share: git identity travels as
`GIT_CONFIG_GLOBAL`, and without it the guest has no `user.email` and no
signing configuration. Such a value is a function of the *home* configuration,
which the VM layer cannot see, so it cannot travel through `guestEnvironment`
and must be exported by each wrapper. It therefore belongs in a shared fragment
in `flake.lib.agents` (`gitEnvironmentText`) and not in one harness, or the
next harness silently ships without it.

## Channels

Host-side channel units remain in `vm-host.nix`: they refine the same
`agent-vm` option schema, user attachment, and VM lifecycle as the rest of the
host mechanism. Splitting them would create an internal NixOS module export
without an independent consumer. Only reusable channel constants and the proxy
service constructor live in `vm-channels.nix`.

A channel gives the guest one host capability without giving it the host. Each
is a unix socket in the guest, socket-activated per connection and proxied over
`AF_VSOCK` to a host listener that connects to the real socket. Guest and host
halves are separate modules; the constants they must agree on (host CID, ports,
the CID derivation) live in one place.

Channels are not authenticated: any guest with vsock access can dial them. The
security of a channel is therefore a property of what sits behind it, and every
channel must be safe to expose to an untrusted guest:

- The nix daemon channel runs as an account that is deliberately *not* a trusted
  user, so the guest may build and add store paths but cannot tell the daemon
  what content to trust. The guest's own daemon is disabled rather than left
  running, because two daemons over one store corrupt it, and a silent local
  fallback would hide a broken channel behind a slow build.
- The gpg-agent channel forwards the *restricted* agent socket, which signs and
  decrypts but refuses to export a key. Private key material never leaves the
  host, and every operation still requires whatever the host's agent demands.
  Because the socket is per-session, the channel works only while the host user
  has a session, which is honest, since a signature needs the human anyway.

Ports are host-wide and must not be renumbered once a guest exists in the wild;
CIDs are per-VM and derived from the guest name so no registry is needed.

### Tailnet SSH from the guest

From a host terminal, run `ts-sock --vm [user@]<host>` to open or close a
guest connection. Verify the remote host key in the guest and authenticate
with the forwarded SSH agent. Use `^^ts` in a guest session to discover the
socket, `ts-sock --vm --list` on the host to inspect guest sockets, or
`ts-sock --vm --exit` to close them all. These commands can start the guest.

The host's `~/.ssh` stays private. OpenSSH multiplexing passes file descriptors,
so sharing a socket directory across kernels would not work. The guest master
does not keep the VM alive. Shutdown discards both the connection and the
guest's remembered remote host keys; native sockets are unaffected.

## Lifecycle

The guest does not run at boot. `agent-vm-session` is the single entry point: it
registers a user-manager scope before startup, starts the fixed installed VM
unit if needed, waits for sshd, and executes the requested command over SSH.
A scope remains active while it has processes, with no release step to miss
when a wrapper dies. Startup counts as an active session. Long sessions do not
expire merely because they outlast the idle interval.

A supervised user controller checks only this guest's scopes. After the final
scope disappears it waits the configured idle interval, then stops the VM.
Acquisition, idle shutdown and recovery use the same user-owned lock. A failed
scope query restarts the controller rather than pretending no sessions exist.
Controller failure may extend idle resource use until it restarts. The VM is
also bound to the owner's user manager, so logout and manager failure tear it
down. The host account must have a fixed matching UID; enabling this mechanism
does not enable login linger.

`agent-vm-stop` requests immediate shutdown once existing sessions finish. A
new session cancels that request. `agent-vm-restart` is disruptive recovery: it
stops the guest and shares, interrupts sessions, and leaves the next session to
start fresh. Neither command deletes persistent state.

The polkit grant names only the exact installed VM start/stop and shares stop
operations for the owner. It grants no transient root-unit definitions,
prefix-based unit names, property changes, or auxiliary units. Session scopes
and the idle controller run entirely in the user manager. Do not restore a
system-manager scope grant to solve a lifecycle problem.

An exact-name grant is safe only if the installed unit cannot execute
user-replaceable privileged scripts. Upstream MicroVM metadata is writable by
the `kvm` group, so this mechanism protects the metadata parent and removes
group write access to its instance. Root-run helpers use immutable store paths;
supervisor logs and PID state use a root-only runtime directory. Optional
root registration hooks are disabled for this guest. Existing block-image and
socket paths do not move. Other users in `kvm` can still run their own VMs,
but cannot imperatively manage this metadata directory through group writes.

The host key the guest presents is pinned in a scratch `known_hosts` computed
from the same source the guest uses, so no session ever prompts for or writes a
TOFU entry. Only the required credential-materialization service creates that
key; automatic sshd key generation is disabled to avoid replacing the pinned
identity during a fresh-root boot.

## What the boundary is, and is not

It is filesystem and process isolation: a separate kernel, a separate process
tree, and no access to host paths that were not shared.

It is not a network boundary. The guest has ordinary outbound connectivity
because the agent has to reach its vendor API, so anything reachable from the
host's network is reachable from a session. Nor is it a credential boundary in the
general case: an agent forwarded into the guest can use whatever the forwarded
sockets can do.

It also does not cover every agent-adjacent tool on a host, by design. It
exists for agentic CLI harnesses run through wrappers (`cc`/`cx`/`ag`/`ds`/`fh`),
where the whole point is reducing blast radius for a process that runs
unattended. Zed's built-in agent (`modules/programs/zed.nix`'s
worktree trust, `modules/aspects/ai-coding-local.nix`'s
`tool_permissions`) runs natively on the host with a GUI and a human present,
which is a different trust model with its own mitigations (interactive
review, no unattended sessions) rather than this one. If a host-level tool
grant like that starts running unattended, it needs this boundary too.

Zed no longer trusts every worktree automatically. For personal development,
grant recursive parent-directory trust once through Zed's trust dialog to the
personal project root and the flake checkout. Other locations still
require a decision unless already trusted. Zed persists these grants in its own
database, not a supported settings path list; Home Manager does not rewrite it
or revoke prior grants. This is convenience policy, not filesystem confinement.
SSH and restricted GPG forwarding into CLI guests remain intentional for
remote access and token-confirmed signing. The VM is not a credential boundary.

## Extending

**A new harness.** Build its wrappers through the shared factory, use
`flake.lib.agents.mkVmSandbox` to hand `<name>-native` to the session entry
point, add its state record and pair it with the module in
`modules/aspects/ai-coding.nix`. Review every new writable path in the wrapper
test: all sessions in the shared guest gain access. If that is not roughly all it takes, the factory boundary is
wrong; report it rather than working around it.

**A new channel.** Add the constant, the guest half, and the host half. Decide
what an untrusted guest may do with the thing behind the socket *before* wiring
it, and prefer a restricted socket over a full one.

**Validation.** The VM layer is a plain guest configuration, not a registry
entry, so it can be built and thrown away:

```sh
timeout 300s nix eval --raw \
  .#nixosConfigurations.<host>.config.system.build.toplevel.drvPath

nix run .#agent-vm-run -- agent-vm-smoke-test   # boots a throwaway guest
```

Booting a guest by its runner alone is not enough: virtiofs shares need their
daemons started first, which is what `agent-vm-run` exists to do.

Connect from another terminal with `ssh -p 2223 user@localhost`. This manual
guest probes path identity, storage and channels, not the full coding bundle.
Its explicit subset keeps new writable personal shares out until reviewed.
The SSH ports are separate, but the guests can write the same personal state.
Avoid concurrent use. For unattended tests use disposable identities and state:

```sh
timeout 120s nix build .#checks.x86_64-linux.agent-wrappers \
  .#checks.x86_64-linux.agent-vm-scripts --no-link
timeout 900s nix build .#checks.x86_64-linux.agent-vm --no-link
```

The wrapper check records successful isolated dispatch, exact cwd and argv,
refusal outside shared roots, and failure without host-native fallback. The
script check executes the generated lifecycle packages against recording
commands. These are cheap regressions, not proof of guest isolation.

The runtime check boots the production MicroVM inside a disposable NixOS host,
using actual QEMU, virtiofs and vsock. It requires nested KVM and forwards the
host CPU to the outer test VM. It exercises real system-manager authorization, session lifecycle,
shared paths and numeric ownership, a read-only store, guest-local block state,
mounted and absent volumes, a loopback reverse forward, host Nix/restricted
GPG channels, and SSH-agent authentication and guest socket reuse without
sharing the private key. Tests must cover both an allowed operation
and a denied one; configuration evaluation alone does not establish a boundary.
Record executed coverage separately from a fixture that merely builds. No
test uses personal private keys or accesses the production user manager.

**Inspecting the guest's own evaluated config from the host flake.**
`microvm.vms.<name>` is a `types.submodule` option, so
`nixosConfigurations.<host>.config.microvm.vms.<name>.config` is the
submodule's own module-instance wrapper (`config`/`options`/`_module`/...),
*not* the guest's evaluated NixOS config; that's one `.config` deeper:

```sh
nix eval .#nixosConfigurations.<host>.config.microvm.vms.<name>.config.config.<path...>
```

e.g. `...config.config.systemd.services.<unit>.serviceConfig` to check a
guest-side systemd unit without a real boot. `.evaluatedConfig` looks like
the obvious accessor and is not it (evaluates to `null` under `nix eval`
without something forcing it). This is a microvm.nix shape, not something
this repo controls; it's vendored, so it's worth restructuring only if the
upstream option shape changes.

Prompt resolution has its own read-only window, so a prompt can be inspected
without spending a session:

```sh
nix run .#agent-prompt-preview -- <harness> <variant>
```

## Invariants

- Exactly one module declares the VM instance.
- The VM layer never names a harness fact; the harness library never names a
  VM concept.
- Shares are mounted at the identical host path.
- The guest runs no Home Manager.
- No channel gives an untrusted guest a capability the host would refuse it.
- A wrapped harness never silently degrades to running on the host; the
  `-native` package is the only bypass, and it is explicit.
