/**
  Reusable local LLM inference host feature backed by InfereNix.

  Declares the `inferenix` flake input beside its sole consumer, configures the
  `services.inferenix.qwen38` systemd unit with a Nix-generated `--env-file`,
  optionally opens its port on a single firewall interface (such as
  `tailscale0`), grants the service user passwordless polkit control over that
  unit, and installs the `qwen` management helper (`start`, `stop`, `restart`,
  `status`, `logs`, `prepare`, `env`).
*/
{ inputs, ... }:
{
  nucleus.inputs.inferenix = {
    url = "git+https://git.0x04.cc/alaestor/inferenix.git";
    inputs.nixpkgs.follows = "nixpkgs";
    inputs.flake-parts.follows = "flake-parts";
  };

  flake.modules.nixos.inference =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.inference.qwen38;
      qwenService = config.services.inferenix.qwen38;
      unit = "${qwenService.unitName}.service";
      qwenWrapper = pkgs.writeShellApplication {
        name = "qwen";
        runtimeInputs = [ pkgs.systemd ];
        text = ''
          unit=${lib.escapeShellArg unit}
          env_file=${lib.escapeShellArg (toString qwenService.resolvedEnvFile)}
          prepare_bin=${lib.escapeShellArg "${qwenService.preparePackage}/bin/strata-prepare-qwen38"}

          usage() {
            cat <<'EOF'
          Usage: qwen <command> [args...]

          Commands:
            start              Start the Qwen3.8 inference service
            stop               Stop the Qwen3.8 inference service
            restart            Restart the Qwen3.8 inference service
            status             Show systemd service status
            logs               Follow journal logs for the service
            prepare [args...]  Prepare model packs using the configured env file
            env                Print the Nix-generated env file path
          EOF
          }

          cmd=''${1:-}
          case "$cmd" in
            start)
              shift
              if (( $# )); then echo 'qwen start takes no arguments.' >&2; exit 2; fi
              systemctl start "$unit"
              echo "Started $unit (config: $env_file)"
              echo "Check logs: qwen logs"
              ;;
            stop)
              shift
              if (( $# )); then echo 'qwen stop takes no arguments.' >&2; exit 2; fi
              systemctl stop "$unit"
              echo "Stopped $unit"
              ;;
            restart)
              shift
              if (( $# )); then echo 'qwen restart takes no arguments.' >&2; exit 2; fi
              systemctl restart "$unit"
              echo "Restarted $unit (config: $env_file)"
              ;;
            status)
              shift
              if (( $# )); then echo 'qwen status takes no arguments.' >&2; exit 2; fi
              exec systemctl --no-pager --full status "$unit"
              ;;
            logs)
              shift
              exec journalctl -u "$unit" -f "$@"
              ;;
            prepare)
              shift
              exec "$prepare_bin" --env-file "$env_file" "$@"
              ;;
            env)
              shift
              if (( $# )); then echo 'qwen env takes no arguments.' >&2; exit 2; fi
              printf '%s\n' "$env_file"
              ;;
            -h|--help|help|"")
              usage
              ;;
            *)
              echo "Unknown command: $cmd" >&2
              usage >&2
              exit 2
              ;;
          esac
        '';
      };
    in
    {
      imports = [ inputs.inferenix.nixosModules.qwen38 ];

      options.inference.qwen38 = {
        enable = lib.mkEnableOption "Qwen3.8 inference service and `qwen` management wrapper";

        autoStart = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Start the Qwen3.8 service automatically at boot.";
        };

        backend = lib.mkOption {
          type = lib.types.enum [
            "hip"
            "cuda"
          ];
          default = "hip";
          description = "GPU backend built by InfereNix.";
        };

        gpuArch = lib.mkOption {
          type = lib.types.str;
          default = if cfg.backend == "cuda" then "89" else "gfx1100";
          defaultText = lib.literalExpression ''if config.inference.qwen38.backend == "cuda" then "89" else "gfx1100"'';
          description = "Target GPU architecture (`gfx1100`/`gfx1201` for HIP, `61`/`86`/`89`/`120` for CUDA).";
        };

        cudaPackages = lib.mkOption {
          type = lib.types.raw;
          default = pkgs.cudaPackages;
          defaultText = lib.literalExpression "pkgs.cudaPackages";
          description = "CUDA package set when `backend = \"cuda\"`.";
        };

        experimentalSm60 = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Enable UnbiasedStrata's experimental Pascal/Volta (`sm_60`/`sm_61`/`sm_70`) CUDA build path.";
        };

        host = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "127.0.0.1";
          description = "Listen address written to `INFERENIX_HOST_QWEN38`.";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 8080;
          description = "Listen TCP port written to `INFERENIX_PORT_QWEN38`.";
        };

        openFirewallInterface = lib.mkOption {
          type = lib.types.nullOr lib.types.nonEmptyStr;
          default = null;
          description = "When non-null, allow `port` in the NixOS firewall on this interface only (for example `tailscale0`).";
        };

        user = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = config.hostIdentity.primaryUser;
          defaultText = lib.literalExpression "config.hostIdentity.primaryUser";
          description = "User running the service and granted polkit control via `qwen`.";
        };

        group = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "users";
          description = "Primary group for the service.";
        };

        modelPath = lib.mkOption {
          type = lib.types.nonEmptyStr;
          description = "Path to the first Qwen3.8 GGUF shard on the host.";
        };

        preparedDir = lib.mkOption {
          type = lib.types.nonEmptyStr;
          description = "Path to the prepared pack directory (containing `pack/` and optional `mtp/`).";
        };

        mmprojPath = lib.mkOption {
          type = lib.types.nullOr lib.types.nonEmptyStr;
          default = null;
          description = "Optional vision projector GGUF path (`INFERENIX_MMPROJ_QWEN38`).";
        };

        ctx = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Optional context length (`INFERENIX_CTX_QWEN38`).";
        };

        ramCapGib = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Optional resident expert RAM budget in GiB (`INFERENIX_RAM_CAP_GIB_QWEN38`).";
        };

        vramReserveMib = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Optional VRAM headroom reserved for the system in MiB (`INFERENIX_VRAM_RESERVE_MIB_QWEN38`).";
        };

        pleIo = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.enum [
              "direct"
              "mmap"
              "ram"
            ]
          );
          default = null;
          description = "Optional PLE shard I/O mode (`INFERENIX_PLE_IO_QWEN38`).";
        };

        memoryMax = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "48G";
          description = "Cgroup v2 `MemoryMax` limit for the systemd unit.";
        };

        memorySwapMax = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "0";
          description = "Cgroup v2 `MemorySwapMax` limit for the systemd unit.";
        };

        extraSettings = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.oneOf [
              lib.types.str
              lib.types.int
            ]
          );
          default = { };
          description = "Additional `INFERENIX_*` variables merged into the generated env file.";
        };

        environment = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "Extra environment variables passed to the systemd service.";
        };

        extraArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra CLI arguments appended to the runner command.";
        };
      };

      config = lib.mkIf cfg.enable {
        services.inferenix.qwen38 = {
          enable = true;
          inherit (cfg)
            autoStart
            backend
            gpuArch
            cudaPackages
            experimentalSm60
            user
            group
            memoryMax
            memorySwapMax
            environment
            extraArgs
            ;
          settings =
            {
              INFERENIX_HOST_QWEN38 = cfg.host;
              INFERENIX_PORT_QWEN38 = cfg.port;
              INFERENIX_MODEL_QWEN38 = cfg.modelPath;
              INFERENIX_PREPARED_DIR_QWEN38 = cfg.preparedDir;
            }
            // lib.optionalAttrs (cfg.mmprojPath != null) {
              INFERENIX_MMPROJ_QWEN38 = cfg.mmprojPath;
            }
            // lib.optionalAttrs (cfg.ctx != null) {
              INFERENIX_CTX_QWEN38 = cfg.ctx;
            }
            // lib.optionalAttrs (cfg.ramCapGib != null) {
              INFERENIX_RAM_CAP_GIB_QWEN38 = cfg.ramCapGib;
            }
            // lib.optionalAttrs (cfg.vramReserveMib != null) {
              INFERENIX_VRAM_RESERVE_MIB_QWEN38 = cfg.vramReserveMib;
            }
            // lib.optionalAttrs (cfg.pleIo != null) {
              INFERENIX_PLE_IO_QWEN38 = cfg.pleIo;
            }
            // cfg.extraSettings;
        };

        networking.firewall.interfaces = lib.mkIf (cfg.openFirewallInterface != null) {
          ${cfg.openFirewallInterface}.allowedTCPPorts = [ cfg.port ];
        };

        # Allow the configured service user to start/stop/restart only this unit
        # via `qwen start` / `qwen stop` without elevating to root.
        security.polkit.extraConfig = ''
          polkit.addRule(function(action, subject) {
            if (action.id == "org.freedesktop.systemd1.manage-units" &&
                action.lookup("unit") == ${builtins.toJSON unit} &&
                subject.user == ${builtins.toJSON cfg.user}) {
              var verb = action.lookup("verb");
              if (verb == "start" || verb == "stop" || verb == "restart") {
                return polkit.Result.YES;
              }
            }
          });
        '';

        environment.systemPackages = [ qwenWrapper ];
      };
    };
}
