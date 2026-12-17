# Nucleation

> Each flake begins by forming around a tiny particle, called its nucleus.

`nucleus` replaces the previously-used [flake-file](https://github.com/denful/flake-file), [import-tree](https://github.com/denful/import-tree) stack with a small local implementation. It preserves only the three properties this repo's architecture needs:

1. Every flake-parts module below `modules/` is discovered automatically.
2. A module can declare a flake input beside the configuration that consumes it.
3. Modules can contribute named NixOS and Home Manager modules through the mergeable `flake.modules.<class>.<name>` registry.

## Scope

The nucleus is not intended to reproduce flake-file's general API or import-tree's combinators. It excludes alternative output presets, npins, custom filtering pipelines, scoped imports, arbitrary writer hooks, and a configurable formatting policy.

Keeping the contract narrow makes local ownership practical. nucleus is not a general-purpose utility meant to be consumed; it should always be built-to-purpose.

The writer restores the active flake and lock when validation fails and retains diagnostic artifacts. Bootstrap preserves the previous source but does not restore it automatically. Git remains the recovery route for semantic module failures and earlier lock states.

## Architecture and invariants

The generated `flake.nix` is a committed artifact: it provides the input graph needed to evaluate the modules that generate its next revision. This bootstrap cycle retains ordinary `nix flake update`, input overrides, and lock-file tooling.

```mermaid
flowchart LR
    M[flake-parts modules] --> W[module walker]
    M --> I[distributed input declarations]
    W --> R[canonical flake.nix renderer]
    I --> R
    R --> F[committed flake.nix]
    F --> E[evaluated flake]
    E --> G[write-flake and consistency check]
    G --> F
```

`nucleus/list-modules.nix` discovers Nix files below `modules/` in deterministic lexical order. It preserves import-tree's default exclusion of underscore-prefixed files and directories. Since the generated flake supplies these paths to flake-parts, every discovered file must remain a flake-parts module.

The local flake-parts module declares `flake.modules` as two lazy attribute layers whose leaves are deferred modules. The outer key identifies the module class, such as `nixos` or `homeManager`, and the inner key is its exported name. This schema lets separate discovered files contribute independent exports while allowing definitions of the same class/name pair to compose through the deferred module type. This is part of the repository architecture, not a general nucleus API.

## Declaring inputs

The local flake-parts module exposes `nucleus.inputs`. A consumer declares an input adjacent to the module that uses it:

```nix
{
  nucleus.inputs.example = {
    url = "github:owner/example";
    inputs.nixpkgs.follows = "nixpkgs";
  };
}
```

Declarations merge through the Nix module system. The initial schema is intentionally narrow: `url`, `flake`, `follows`, and recursive input overrides. This isn't intended to be a general-purpose consumable, so additional fields should only be implemented when a real dependency requires them.

Input ownership follows this repo's ownership convention:

- Place broadly shared or foundational inputs in `modules/inputs/`. These need occasionally auditing to determine usage across the flake.
- Keep a one-off input in the flake-parts module that consumes it. This way, removal of a sole consumer also removes the input.

## Generation, validation, and recovery

Importing the nucleus module provides a generated source package, a `write-flake` app, and a consistency check. The check reports when committed `flake.nix` differs from the canonical rendering.

Normal writing is transactional:

1. Parse the generated candidate.
2. Back up the active `flake.nix` and `flake.lock`.
3. Temporarily install the candidate and refresh its lock graph.
4. Unify same-named dependencies with the pinned `nix-auto-follow` tool when `nucleus.autoFollow.enable` is enabled, as it is in this repository.
5. Run `nix flake check --no-build` without rewriting the resulting lock.
6. Keep the candidate only if validation succeeds; otherwise restore both active files.

On failure, the writer retains the candidate, attempted lock file, validation log, and backups in a reported temporary artifact directory. The `write-flake --no-check` escape hatch installs generated source without parsing, lock refresh, or validation.

Auto-follow also runs when the generated source is unchanged. It overrides upstream dependency pins, so review lock changes and validate affected consumers. To preserve a dependency subtree, add its non-aliased root input name to `nucleus.autoFollow.ignore`; aliases declared with `follows` are rejected. Pass `write-flake --no-auto-follow` to skip unification for one run while retaining normal validation. `--no-check` skips it along with lock refresh and validation.

`nix flake check --no-build` evaluates NixOS configurations (including integrated
homes) and check derivations. The [activation check](../tests/activation-outputs.nix)
also forces the activation derivation paths of standalone homes and Nix-on-Droid
configurations. Evaluation can require substantial memory and may build inputs
needed during evaluation. It does not run check builders, boot VMs, or activate
systems. Build affected checks explicitly with
`nix build --no-link .#checks.x86_64-linux.<name>`. There is deliberately no CI.

To initialize the project, or to recover if a broken input declaration prevents the normal writer from evaluating, run:

```sh
./nucleus/bootstrap.sh
```

It temporarily installs `nucleus/bootstrap-flake.nix`, then asks the local
generator to write without validation and refreshes the generated flake's lock
graph. The bootstrap evaluates this repository's module tree, so its seed inputs
must include dependencies used by outer flake-parts imports. Here that includes
`nix-wrapper-modules` alongside `nixpkgs` and `flake-parts`. Inputs used only
inside deferred NixOS or Home Manager modules do not need bootstrap entries.

Nucleus is vendored and tailored to each project. Its bootstrap is a small
project-specific seed, not an independent evaluator that can bypass broken
module source. When adding an outer import from a new input, update the seed as
well as the distributed declaration.

The script accepts a missing `flake.nix` when initializing a project. For
recovery, it preserves an existing non-seed source as
`flake.nix.pre-bootstrap.<unique suffix>` before replacing it. This backup does not
restore automatically if generation fails.

When `modules/` is absent, bootstrap seeds it from `nucleus/project.nix`; it leaves an existing module tree untouched. `--git` makes new bootstrap files visible to Nix and stages their final contents only after success. Existing tracked files are not restaged.
