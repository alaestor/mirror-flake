# Module ownership

This flake separates reusable configuration policy from repository composition
and state. Choose the narrowest owner that can express a behavior through a
typed, refinable interface; importing a module must not be a substitute for an
explicit ownership boundary.

## Reusable modules

Reusable modules are exported in the namespace for their target module system.
They may be composed by hosts, aspects, or attachments, but do not know which
concrete host consumes them.

Enabling a capability should provide a working, opinionated configuration,
including its prerequisites. Ask the host only for facts or decisions the
capability cannot infer. For example, a confined service knows it needs a VPN;
the host knows which credentials to deploy and which clients to admit. Reject
missing prerequisites rather than silently falling back to another deployment's
settings. This does not change which module kinds activate on import.

| Kind | Owns |
|---|---|
| Program | One Home Manager program and its reusable, refinable defaults. Importing its Home Manager module enables it. An optional NixOS companion may own [AppArmor policy](security-hardening.md#desktop-applications) for the same executable. |
| App config | A package-coupled configuration exported as a wrapper module, consumed by a thin program adapter. It owns configuration that must travel with the package rather than with a user's Home Manager state. |
| Mechanism | Shared infrastructure other modules build on, living in `modules/mechanisms/` and exported as a flake library and, where a module is its delivery vehicle, as a reusable module. It is not a capability a host would name. |
| Feature | A coherent capability with neutral typed options. It may export NixOS and Home Manager implementations separately. |
| Aspect | A high-level, composable bundle of features that wires their interoperability or shared policy for a use case. |
| Serve | A network-hosted feature with an explicit disabled-by-default enable option. |
| Domain | A high-level ingress aspect for a public domain. It imports a curated serve set, but opens routes and ports only for explicitly enabled services. |

A mechanism is distinguished from a feature by who wants it. A feature is a
capability a host chooses; a mechanism exists to serve other modules, and a host
gains it as a consequence of choosing something else. Isolation and sandboxing
machinery are the usual examples. Keep a mechanism in `modules/mechanisms/`
until there is host-facing policy worth naming, and promote it to a feature
then, not in anticipation.

A mechanism directory owns its whole concern: the library it is built from, the
reusable modules it exports, and any apps that exist to exercise it. Splitting
those across trees to sort them by kind separates things that change together.
General-purpose library code that decorates or builds derivations without being
infrastructure a module configures is not a mechanism; it stays in
`modules/utils/`.

An aspect is the repository term for high-level reusable composition. Do not use
"profile" or "featureset" for that meaning; retain "profile" only when it is an
upstream application's own term.

### Dependencies between features

A feature may import another feature. That import expresses a prerequisite, and
it is not a reason to introduce an aspect. Aspects express a domain interest,
such as "gaming" or "coding", and must not be used to describe a dependency
relationship between modules.

Import a feature from a feature when the importing module is an extension of
that base, and the base is meaningfully usable on its own or shared by more
than one consumer. Otherwise write the dependency into the module that needs
it, and rip it out into shared infrastructure only once a second consumer
exists. Anticipating that consumer produces a shared module with one caller
and no evidence about the shape of the seam.

App config is an experimental kind. It lives in `modules/app-config/` and is
exported through `flake.wrappers` rather than a module class registry, so the
Home Manager program module for the same application stays a thin adapter over
it. Prefer a plain program module unless configuration genuinely belongs to the
package; see [package-coupled application configuration](research/appconfig.md)
for the rationale and its open questions.

Exported modules remain in the flat target-specific registries such as
`flake.modules.homeManager`. Aspect ownership is conveyed by the
`modules/aspects/` path and module docstrings, not an `aspect-` name suffix or
an additional registry namespace.

## Local packages

Prefer the pinned nixpkgs package when it meets the need. For a missing
package or an intentional variant, define `perSystem.packages.<name>` in
`modules/packages/<name>.nix` using the flake’s `pkgs`. Use a directory named
after the output for adjacent patches or fixtures. Keep feature-specific
tools with their feature. Neither a registry nor an overlay is necessary.

Build with `nix build --no-link .#<name>`. Other per-system outputs consume
`self'.packages.<name>`; host and Home Manager modules use
`self.packages.${pkgs.stdenv.hostPlatform.system}.<name>`. Re-evaluating the
recipe with host overlays can produce a different derivation even with the
same lock. If a second platform needs its own runtime, export a constructor
that accepts its package set and use that constructor for the normal output too.

Run upstream tests during the package build. Put independent smoke tests in
the same module as `perSystem.checks.pkg-<name>-<behavior>`, exercising the
published output. A check that only returns that derivation adds no coverage.
Keep tests of installed policy or host integration in `tests/`.

### Updating recipes

Run `nix run .#update-packages -- --help` from the checkout to list candidates.
Pass one or more output names after `--` to limit the run. With no names the
app updates all candidates. It uses the existing lock and builds every successful
candidate, even if unchanged. Review the diff: failed edits remain available
for repair, other candidates still run, and any failure makes the command fail.

Opt a recipe in with `passthru.updatePackage = true;` only when `nix-update`
can refresh it. Use `passthru.updateCustomDeps` for extra source hashes and
`passthru.updateVersionRegex` for unusual release tags. For a custom script,
set `passthru.updateScript` and `passthru.useUpdateScript = true;`. Keep the
script relative to the flake root. The updater reports matching attribute names
in pinned nixpkgs for review; a name alone cannot establish equivalence.

For a cached local checkout, `nup` refreshes the lock, verifies or repairs the
Caddy source hash when applicable, runs the package updater, then builds the
fleet without activating it. A failure stops the next step.

- `--no-packages` skips recipe updates but still builds the fleet.
- `--no-build` skips the fleet build. The updater still builds each candidate.
- `--lite` skips both steps, just like `--no-packages --no-build`. Use this mode
  for remote targets, which support only the lock update.

Run the `update-packages` and `nup` checks to exercise both workflows without
contacting upstream or editing real recipes.

## Repository composition and state

These concepts are not generic reusable configuration modules.

| Kind | Owns |
|---|---|
| Fleet | Typed, public, non-secret shared facts and the [port plan](ports.md). It never exposes an evaluated host configuration. |
| Host | One concrete machine's identity, compatibility baseline, selected reusable modules, and private implementation fragments. |
| Preference | A person's identity and choices that follow them across hosts, rather than reusable policy. |
| Attachment | The final Home Manager refinements for one user on one host, plus that attachment's activation mode. |

Fleet facts have one declared source of truth. Service credentials, storage
paths, and machine topology remain owned by the relevant host or secret system.
Hosts consume fleet values directly; they must not evaluate another host to
discover shared state.

Known general-LAN address reservations belong in `fleet.lan.reservations`, keyed
by host name, rather than in `hostIdentity`. They describe externally managed
assignments for consumers such as service listeners; declaring a reservation
does not configure DHCP or assign an address to an interface.

## Promotion rule

Repeated policy is an architectural signal. When substantially identical policy
appears in private host fragments, promote it to the narrowest reusable typed
module, normally a program, feature, or aspect, when it has shared semantics
and lifecycle. Do not eliminate duplication with unstructured imports.

Move repeated concrete values to fleet only when every consumer intentionally
shares one fact and one owner. Similar-looking machine facts with independent
ownership remain host-local. The port plan is a deliberate exception for
discoverability: host-specific port assignments are grouped by host in one file.

The same rule governs scope generally, not just duplicated policy. Something
used by one owner lives with that owner; a second genuine consumer is what
promotes it to shared ownership one level out. A flake input stays in the module
that consumes it until more than one does, and then becomes flake-wide in
`modules/inputs/`; library code shared by two mechanisms is split out into
`modules/utils/` at that point and not before. Promotion is evidence-driven, so
that removing the sole consumer also removes what served it.

The [units library](../modules/utils/lib.nix) is a deliberate exception.
Keep it even with few consumers. For numeric byte or bit counts, prefer
explicit units such as `self.lib.units.IEC.bytes.MiB 32` over `33554432` or
repeated multiplication. Match the consumer's scale (SI or IEC) and quantity
(bits or bytes). If the option already takes MiB or a string such as `"32MiB"`,
use its native format instead of converting to bytes.

## Shared instances

When several modules need one instance of a mechanism rather than one each,
exactly one module owns that instance. The others contribute to it through
typed options that merge cleanly, and may raise its enable only as a default so
a host can still decline it. Two modules declaring the instance is a defect even
when it evaluates: it is either an outright conflict or an accidental merge, and
anything that counts or coordinates over the instance becomes meaningless.

Contributions are limited to what merges and what the contributor legitimately
knows. A module contributes the facts that are its own: the paths it needs, the
state it keeps. Identity and platform parameters belong to the owner as defaults
and to the host as policy; a contributor holding an opinion about them is a
conflict rather than a merge, and it is not a contributor's concern in the first
place.

Use ordinary definitions for list contributions that should compose with other
modules. `lib.mkDefault` makes the whole list a fallback: an ordinary definition
replaces it rather than appending to it.

## Composition boundaries

Outer flake-parts modules define fleet and host registries and export reusable
modules. NixOS, Home Manager, and Nix-on-Droid implementations remain separate
module classes.

Every flake-parts module under `modules/` is a position-independent component.
Its dependencies must not change when the file moves within the module tree, so
it must not use relative paths to reach external repository source. Resolve
ordinary source from the flake root with `${self}/...`; resolve `data/` through
the richer `self.data` interface. Adjacent scripts, templates, or tests that are
intrinsic parts of a self-contained component may remain relative.

Host-only fragments live outside the nucleus-discovered module tree under
`hosts/<hostname>/`. Each host tree exposes one conventional `default.nix`
entrypoint that may use relative paths internally to assemble its fragments.
The position-independent host declaration reaches only that entrypoint, through
`flake.lib.importHostFragments "<hostname>"`; private fragments are not exported
as reusable modules.

Every entrypoint is a function of one attribute set and receives the same
arguments, ignoring what it does not use with `{ ... }`. Repository-wide facts
a fragment tree needs are passed in through those arguments rather than reached
for, so no private fragment evaluates `config.flake`, and gaining a dependency
is not a signature change at the call site.

For host and Home Manager attachment mechanics, see
[Hosts and user environments](hosts-and-homes.md). For hosted ingress, see
[Hosted services and domains](serve.md). For the worked example of a mechanism
that several features share one instance of, see
[Coding agents and their isolation](agents.md).

Fleet-wide observability uses the `telemetry` client feature and its
`telemetry-server` extension. The tailnet aspect owns default client enrollment;
fleet facts own destination and scrape membership. These features expose no
public ingress. See [Fleet telemetry](telemetry.md) for their trust boundary,
alert policy, and rollout requirements.
