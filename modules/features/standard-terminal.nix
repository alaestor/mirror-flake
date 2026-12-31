/**
  Implements the interactive terminal feature and packages every direct
  `data/features/standard-terminal/scripts/*.nix` declaration. Each script
  file must return a script declaration whose name and package name match its
  filename. Declarations can disable themselves from their supplied context.

  `flake.modules.homeManager.standard-terminal-tailnet` is the dormant option
  interface declaring `standard-terminal.tailscale.domain`; the Tailscale
  feature imports it to supply the suffix. The Nix-on-Droid adapter shares the
  terminal programs and Nushell configuration, but omits Ghostty.
  Bash and Nushell functions adapt the external ncd helper so it can change
  the current shell's directory to the cached local flake root.
  `nwhere` prints that cached flake reference without fetching or changing it.
  `hbuild` uses the same cached target and --flake override as `hswitch`.
  `nup` updates the cached flake, automatically repairing and verifying the
  Caddy plugin source hash for local checkouts containing its source manifest.
  It then updates and builds opted-in packages and builds the fleet without
  switching or creating result links. `--no-packages` skips package updates,
  `--no-build` skips the fleet build, and `--lite` skips both. Remote targets
  require `--lite` or both skip flags.
  `nup-refresh-caddy` performs only that repair from the current flake root.
  `pw` generates Diceware passphrases in any shell, defaulting to 4 to 7 words
  joined by underscores and a random number of fully uppercased words.
  --words, --caps, and --sep override those defaults. Random choices use the
  operating system's random source, including word positions to uppercase.
  `keygen` generates 32 random bytes as hex by default. --hex and --base64
  take byte counts; --stdin reads text and removes one final LF. --hash
  adds a SHA-256, SHA-384 or SHA-512 digest of the exact secret text.
  Both plain and --json output contain the secret, not just the digest.
  `lsblkrm` lists removable block devices as a table, or preserves lsblk's
  JSON structure with --json for structured consumers. A thin Nushell adapter
  returns device records so its existing pipelines and table display work.
  `gs` runs the pinned upstream gitsummary; `gc` and `gca` join their
  arguments into a commit message, and `gcas` amends without editing it.
  `np` searches packages and `no` searches NixOS options on search.nixos.org.
  Both default to unstable, return up to 10 results, cache successful searches
  for 24 hours, and support --channel stable, --detailed, and --refresh.
  `np` additionally accepts --program and --query-string filters.
  Package relevance follows the NixOS Search frontend's ranking, including
  popularity, executable names, and attribute-name length.
  `ngc` previews profile pruning and requires confirmation before store GC.
  It retains generations newer than `--older-than 14d`, the newest
  `--keep-last 5` per profile, and the selected generation. NixOS runs it
  through sudo; Droid runs it without elevation. It inspects standard system,
  per-user, and XDG profile directories, including the caller's XDG_STATE_HOME.
  `--clean-roots` also unregisters aged build-result and direnv roots, leaving
  project symlinks and manual roots alone. Store GC itself is not age-limited.
  `ssh-initrd <host>` connects over the LAN with a forced terminal and a
  dedicated host-key pin. Register the verified public key separately in
  `data/identities/default.nix` under `ssh-initrd`; the host also needs a
  fleet LAN reservation and an `ssh-initrd` port. No tailnet is required.
  `ts-sock` toggles durable OpenSSH ControlMaster sockets at
  `~/.ssh/<hostname>_<username>.sock` for tailnet hosts, lists active sockets
  with `--list`, and durably closes or cleans all managed sockets with `--exit`.
  Prefix any operation with `--vm` to run it in the shared agent guest instead.
  Guest connections are independent and last at most until guest shutdown.
*/
{ inputs, self, ... }:
let
  mkHomeModule =
    {
      includeGhostty,
      includePrograms,
      isNixOnDroid,
    }:
    { config, lib, pkgs, ... }:
    let

      # automatic discovery of scripts
      nixpkgsAllowUnfree = if pkgs.config.allowUnfree or false then "1" else "0";
      scriptDirectory = self.data.path "features/standard-terminal/scripts";
      scriptPackages = lib.filter (script: script.enable) (lib.mapAttrsToList (
        fileName: _:
        let
          expectedName = lib.removeSuffix ".nix" fileName;
          script = import "${scriptDirectory}/${fileName}" {
            inherit inputs nixpkgsAllowUnfree pkgs;
            inherit isNixOnDroid;
            fetchPrograms = if includePrograms then {
              inherit (config.programs) fastfetch hyfetch;
            } else null;
            tailnetDomain = config.standard-terminal.tailscale.domain;
          };
        in
        if script.name != expectedName || script.package.name != expectedName then
          throw "standard-terminal script ${fileName} declares the mismatched name ${script.name}"
        else
          script
      ) (lib.filterAttrs (fileName: fileType: fileType == "regular" && lib.hasSuffix ".nix" fileName) (
        builtins.readDir scriptDirectory
      )));

    in
    {
      imports = with inputs.self.modules.homeManager;
        [ standard-terminal-tailnet ]
        ++ lib.optional includePrograms nushell
        ++ lib.optional includeGhostty ghostty;

      config = {
        home.packages = map (script: script.package) scriptPackages;
        programs = lib.mkMerge [
          {
            bash = {
              enable = lib.mkDefault true;
              initExtra = lib.mkAfter ''
                ncd() {
                  local target
                  target="$(command ncd)" || return
                  builtin cd -- "$target"
                }

                ${self.data.read "features/standard-terminal/find-guard.bash"}
              '';
            };
            nushell.extraConfig = lib.mkAfter ''
              def --env ncd [] {
                let target = (^ncd)
                if $env.LAST_EXIT_CODE == 0 {
                  cd $target
                }
              }
            '';
          }
          (lib.optionalAttrs includePrograms (
            (lib.optionalAttrs includeGhostty {
              ghostty.settings = {
                command = lib.mkDefault "nu";
                working-directory = lib.mkDefault config.home.homeDirectory;
              };
            })
            // {
              fastfetch = {
                enable = lib.mkDefault true;
                settings = self.data.readJSON "features/standard-terminal/fastfetch.json";
              };

              hyfetch = {
                enable = lib.mkDefault true;
                settings = {
                  backend = lib.mkDefault "fastfetch";
                  mode = lib.mkDefault "rgb";
                  preset = lib.mkDefault "random";
                  light_dark = lib.mkDefault "dark";
                  pride_month_disable = lib.mkDefault true;
                  color_align.mode = lib.mkDefault "horizontal";
                };
              };

              carapace = {
                enable = lib.mkDefault true;
                enableNushellIntegration = lib.mkDefault true;
              };

              starship = {
                enable = lib.mkDefault true;
                enableNushellIntegration = lib.mkDefault true;
                enableBashIntegration = lib.mkDefault false;
                settings = {
                  add_newline = lib.mkDefault true;
                  character = {
                    success_symbol = lib.mkDefault "[λ](bold green)";
                    error_symbol = lib.mkDefault "[✗](bold red)";
                  };
                };
              };

              zoxide = {
                enable = lib.mkDefault true;
                enableNushellIntegration = lib.mkDefault true;
              };

              atuin = {
                enable = lib.mkDefault true;
                enableNushellIntegration = lib.mkDefault true;
              };

              nushell.extraConfig = lib.mkAfter ''
                if $nu.is-interactive {
                  clear
                }
              '';
            }
          ))
        ];
      };
    };
in
{
  flake.modules.homeManager.standard-terminal-tailnet = { lib, ... }: {
    # The interface may arrive through both standard-terminal and a contributing feature.
    key = "flake.modules.homeManager.standard-terminal-tailnet";

    options.standard-terminal.tailscale.domain = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Tailnet DNS suffix that enables the ts and ts-sock SSH shortcuts.";
    };
  };

  flake.modules.homeManager.standard-terminal = mkHomeModule {
    includeGhostty = true;
    includePrograms = true;
    isNixOnDroid = false;
  };

  flake.modules.nixOnDroid.standard-terminal = {
    userEnvironment.sharedModules = [
      (mkHomeModule {
        includeGhostty = false;
        includePrograms = true;
        isNixOnDroid = true;
      })
    ];
  };
}
