/**
  Reusable local LLM inference host feature backed by InfereNix.

  Declares the `inferenix` flake input beside its sole consumer, configures
  `services.inferenix.qwen38` and/or `services.inferenix.qwen4` systemd units
  with Nix-generated `--env-file` configs and optional Qwen-Image-2.1-Turbo
  image generation (`sd-cli`), optionally opens their ports on a
  single firewall interface (such as `tailscale0`), enforces mutual exclusion
  when multiple models are configured, grants the service user passwordless
  polkit control over enabled units, and installs the `inference` management
  helper (`start`, `stop`, `restart`, `status`, `logs`, `prepare`, `env`,
  `list`).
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
      cfg = config.inference;
      q38 = cfg.qwen38;
      q4 = cfg.qwen4;
      q21 = cfg.qwenimage21;
      q38Svc = config.services.inferenix.qwen38;
      q4Svc = config.services.inferenix.qwen4;
      q21Svc = config.services.inferenix.qwenimage21;

      anyEnabled = q38.enable || q4.enable || q21.enable;

      enabledSpecs =
        lib.optional q4.enable {
          name = "qwen4";
          unitName = q4Svc.unitName;
          unit = "${q4Svc.unitName}.service";
          envFile = toString q4Svc.resolvedEnvFile;
          prepareBin = "${q4Svc.preparePackage}/bin/strata-prepare-qwen4";
          inherit (q4)
            user
            port
            openFirewallInterface
            autoStart
            ;
        }
        ++ lib.optional q38.enable {
          name = "qwen38";
          unitName = q38Svc.unitName;
          unit = "${q38Svc.unitName}.service";
          envFile = toString q38Svc.resolvedEnvFile;
          prepareBin = "${q38Svc.preparePackage}/bin/strata-prepare-qwen38";
          inherit (q38)
            user
            port
            openFirewallInterface
            autoStart
            ;
        }
        ++ lib.optional q21.enable {
          name = "qwenimage21";
          unitName = q21Svc.unitName;
          unit = "${q21Svc.unitName}.service";
          envFile = toString q21Svc.resolvedEnvFile;
          prepareBin = "";
          inherit (q21)
            user
            port
            openFirewallInterface
            autoStart
            ;
        };

      enabledNames = map (s: s.name) enabledSpecs;
      effectiveDefault =
        if builtins.elem cfg.defaultModel enabledNames then
          cfg.defaultModel
        else if enabledNames != [ ] then
          builtins.head enabledNames
        else
          cfg.defaultModel;

      firewallSpecs = builtins.filter (s: s.openFirewallInterface != null) enabledSpecs;
      firewallInterfaces = lib.unique (map (s: s.openFirewallInterface) firewallSpecs);

      inferenceWrapper = pkgs.writeShellApplication {
        name = "inference";
        runtimeInputs = [ pkgs.systemd ];
        text = ''
          default_model=${lib.escapeShellArg effectiveDefault}
          models=(${lib.concatMapStringsSep " " lib.escapeShellArg enabledNames})
          declare -A unit_of=()
          declare -A env_of=()
          declare -A prepare_of=()
          ${lib.concatMapStringsSep "\n" (s: ''
            unit_of[${lib.escapeShellArg s.name}]=${lib.escapeShellArg s.unit}
            env_of[${lib.escapeShellArg s.name}]=${lib.escapeShellArg s.envFile}
            prepare_of[${lib.escapeShellArg s.name}]=${lib.escapeShellArg s.prepareBin}
          '') enabledSpecs}

          usage() {
            cat <<EOF
          Usage: inference <command> [model] [args...]

          Models: ''${models[*]} (default: $default_model)

          Commands:
            start   [model]           Start a model service (refuses if another model is active)
            stop    [model]           Stop a model service (defaults to active model, else $default_model)
            restart [model]           Restart a model service (refuses if a different model is active)
            status  [model]           Show model states and systemd service status
            logs    [model] [args...] Follow journal logs for a model
            prepare [model] [args...] Prepare model packs using the configured env file
            env     [model]           Print the Nix-generated env file path
            list                      List configured models and active state
          EOF
          }

          is_known_model() {
            [[ -n ''${1:-} && -v unit_of[$1] ]]
          }

          resolve_model_or_fail() {
            local candidate=''${1:-$default_model}
            if ! is_known_model "$candidate"; then
              echo "Unknown or disabled model: $candidate (available: ''${models[*]})" >&2
              exit 2
            fi
            printf '%s\n' "$candidate"
          }

          find_active_model() {
            local m
            for m in "''${models[@]}"; do
              if systemctl is-active --quiet "''${unit_of[$m]}"; then
                printf '%s\n' "$m"
                return 0
              fi
            done
            return 1
          }

          ensure_no_other_active() {
            local target=$1 other
            for other in "''${models[@]}"; do
              [[ $other == "$target" ]] && continue
              if systemctl is-active --quiet "''${unit_of[$other]}"; then
                echo "Cannot start $target: $other (''${unit_of[$other]}) is currently active." >&2
                echo "Stop it first with: inference stop $other" >&2
                exit 1
              fi
            done
          }

          cmd=''${1:-}
          case "$cmd" in
            start)
              shift
              if (( $# > 1 )); then echo 'inference start takes at most one model name.' >&2; exit 2; fi
              model=$(resolve_model_or_fail "''${1:-}")
              ensure_no_other_active "$model"
              systemctl start "''${unit_of[$model]}"
              echo "Started $model (''${unit_of[$model]}, config: ''${env_of[$model]})"
              echo "Check logs: inference logs $model"
              ;;
            stop)
              shift
              if (( $# > 1 )); then echo 'inference stop takes at most one model name.' >&2; exit 2; fi
              if (( $# == 1 )); then
                model=$(resolve_model_or_fail "$1")
              else
                model=$(find_active_model || printf '%s\n' "$default_model")
              fi
              systemctl stop "''${unit_of[$model]}"
              echo "Stopped $model (''${unit_of[$model]})"
              ;;
            restart)
              shift
              if (( $# > 1 )); then echo 'inference restart takes at most one model name.' >&2; exit 2; fi
              model=$(resolve_model_or_fail "''${1:-}")
              ensure_no_other_active "$model"
              systemctl restart "''${unit_of[$model]}"
              echo "Restarted $model (''${unit_of[$model]}, config: ''${env_of[$model]})"
              ;;
            status)
              shift
              if (( $# > 1 )); then echo 'inference status takes at most one model name.' >&2; exit 2; fi
              if (( $# == 1 )); then
                model=$(resolve_model_or_fail "$1")
                exec systemctl --no-pager --full status "''${unit_of[$model]}"
              fi
              for m in "''${models[@]}"; do
                state=$(systemctl is-active "''${unit_of[$m]}" || true)
                tag=""
                [[ $m == "$default_model" ]] && tag=" (default)"
                printf '%-8s %-10s %s%s\n' "$m" "$state" "''${unit_of[$m]}" "$tag"
              done
              active=$(find_active_model || printf '%s\n' "$default_model")
              echo
              exec systemctl --no-pager --full status "''${unit_of[$active]}"
              ;;
            logs)
              shift
              if (( $# >= 1 )) && is_known_model "$1"; then
                model=$1
                shift
              else
                model=$default_model
              fi
              exec journalctl -u "''${unit_of[$model]}" -f "$@"
              ;;
            prepare)
              shift
              if (( $# >= 1 )) && is_known_model "$1"; then
                model=$1
                shift
              else
                model=$default_model
              fi
              if [[ -z ''${prepare_of[$model]} ]]; then
                echo "Model $model does not require offline pack preparation." >&2
                exit 2
              fi
              exec "''${prepare_of[$model]}" --env-file "''${env_of[$model]}" "$@"
              ;;
            env)
              shift
              if (( $# > 1 )); then echo 'inference env takes at most one model name.' >&2; exit 2; fi
              model=$(resolve_model_or_fail "''${1:-}")
              printf '%s\n' "''${env_of[$model]}"
              ;;
            list)
              shift
              if (( $# )); then echo 'inference list takes no arguments.' >&2; exit 2; fi
              for m in "''${models[@]}"; do
                state=$(systemctl is-active "''${unit_of[$m]}" || true)
                tag=""
                [[ $m == "$default_model" ]] && tag=" (default)"
                printf '%-8s %-10s %s%s\n' "$m" "$state" "''${unit_of[$m]}" "$tag"
              done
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

      mkCommonOptions =
        {
          familyLabel,
          envSuffix,
          defaultMemoryMax ? "48G",
        }:
        {
          enable = lib.mkEnableOption "${familyLabel} inference service";

          autoStart = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Start the ${familyLabel} service automatically at boot.";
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
            default = "gfx1100";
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
            description = "Enable experimental Pascal/Volta (`sm_60`/`sm_61`/`sm_70`) CUDA build path.";
          };

          host = lib.mkOption {
            type = lib.types.nonEmptyStr;
            default = "127.0.0.1";
            description = "Listen address written to `INFERENIX_HOST_${envSuffix}`.";
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = 8080;
            description = "Listen TCP port written to `INFERENIX_PORT_${envSuffix}`.";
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
            description = "User running the service and granted polkit control via `inference`.";
          };

          group = lib.mkOption {
            type = lib.types.nonEmptyStr;
            default = "users";
            description = "Primary group for the service.";
          };

          modelPath = lib.mkOption {
            type = lib.types.nonEmptyStr;
            description = "Path to the first ${familyLabel} GGUF shard on the host.";
          };

          preparedDir = lib.mkOption {
            type = lib.types.nonEmptyStr;
            description = "Path to the prepared pack directory on the host.";
          };

          mmprojPath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional vision projector GGUF path (`INFERENIX_MMPROJ_${envSuffix}`).";
          };

          ctx = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Optional context length (`INFERENIX_CTX_${envSuffix}`).";
          };

          ramCapGib = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Optional resident expert RAM budget in GiB (`INFERENIX_RAM_CAP_GIB_${envSuffix}`).";
          };

          vramReserveMib = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Optional VRAM headroom reserved for the system in MiB (`INFERENIX_VRAM_RESERVE_MIB_${envSuffix}`).";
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
            description = "Optional PLE shard I/O mode (`INFERENIX_PLE_IO_${envSuffix}`).";
          };

          modelName = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional model ID advertised by `/v1/models` (`INFERENIX_MODEL_NAME_${envSuffix}`).";
          };

          enableImages = lib.mkEnableOption "Qwen-Image-2.1-Turbo image generation via stable-diffusion.cpp (`sd-cli`)";

          imageModelPath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional Qwen-Image-2.1-Turbo denoiser GGUF path (`INFERENIX_IMAGE_MODEL_${envSuffix}`).";
          };

          imageVaePath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional Qwen-Image VAE safetensors path (`INFERENIX_IMAGE_VAE_${envSuffix}`).";
          };

          imageLlmPath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional Qwen-Image text encoder GGUF path (`INFERENIX_IMAGE_LLM_${envSuffix}`).";
          };

          imageModelName = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional image model ID advertised by `/v1/models` (`INFERENIX_IMAGE_MODEL_NAME_${envSuffix}`).";
          };

          imageGpuPolicy = lib.mkOption {
            type = lib.types.nullOr (
              lib.types.enum [
                "auto"
                "keep"
                "shrink"
                "unload"
              ]
            );
            default = null;
            description = "Optional GPU handoff policy for image jobs (`INFERENIX_IMAGE_GPU_POLICY_${envSuffix}`, runner default `auto`).";
          };

          imageReload = lib.mkOption {
            type = lib.types.nullOr (
              lib.types.enum [
                "lazy"
                "eager"
              ]
            );
            default = null;
            description = "Optional LLM reload policy after image jobs (`INFERENIX_IMAGE_RELOAD_${envSuffix}`, runner default `lazy`).";
          };

          imageOffload = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Optional CPU staging flag for `sd-cli` (`INFERENIX_IMAGE_OFFLOAD_${envSuffix}`, runner default enabled).";
          };

          imageVaeTiling = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Optional VAE tiling flag for `sd-cli` (`INFERENIX_IMAGE_VAE_TILING_${envSuffix}`, passes `--vae-tiling --vae-tile-overlap 0.25`; required for 1024x1024 on 16 GiB CUDA GPUs).";
          };

          memoryMax = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = defaultMemoryMax;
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

      mkImageSettings =
        envSuffix: modelCfg:
        lib.optionalAttrs (modelCfg.imageModelPath != null) {
          "INFERENIX_IMAGE_MODEL_${envSuffix}" = modelCfg.imageModelPath;
        }
        // lib.optionalAttrs (modelCfg.imageVaePath != null) {
          "INFERENIX_IMAGE_VAE_${envSuffix}" = modelCfg.imageVaePath;
        }
        // lib.optionalAttrs (modelCfg.imageLlmPath != null) {
          "INFERENIX_IMAGE_LLM_${envSuffix}" = modelCfg.imageLlmPath;
        }
        // lib.optionalAttrs (modelCfg.imageModelName != null) {
          "INFERENIX_IMAGE_MODEL_NAME_${envSuffix}" = modelCfg.imageModelName;
        }
        // lib.optionalAttrs (modelCfg.imageGpuPolicy != null) {
          "INFERENIX_IMAGE_GPU_POLICY_${envSuffix}" = modelCfg.imageGpuPolicy;
        }
        // lib.optionalAttrs (modelCfg.imageReload != null) {
          "INFERENIX_IMAGE_RELOAD_${envSuffix}" = modelCfg.imageReload;
        }
        // lib.optionalAttrs (modelCfg.imageOffload != null) {
          "INFERENIX_IMAGE_OFFLOAD_${envSuffix}" = if modelCfg.imageOffload then 1 else 0;
        }
        // lib.optionalAttrs (modelCfg.imageVaeTiling != null) {
          "INFERENIX_IMAGE_VAE_TILING_${envSuffix}" = if modelCfg.imageVaeTiling then 1 else 0;
        };
    in
    {
      imports = [
        inputs.inferenix.nixosModules.qwen38
        inputs.inferenix.nixosModules.qwen4
        inputs.inferenix.nixosModules.qwenimage21
      ];

      options.inference = {
        defaultModel = lib.mkOption {
          type = lib.types.enum [
            "qwen4"
            "qwen38"
            "qwenimage21"
          ];
          default = "qwen4";
          description = "Default model used by `inference` when no model argument is given (falls back to the sole enabled model if only one is enabled).";
        };

        qwen38 = mkCommonOptions {
          familyLabel = "Qwen3.8";
          envSuffix = "QWEN38";
        };

        qwen4 =
          mkCommonOptions {
            familyLabel = "Qwen4-35B-A3B";
            envSuffix = "QWEN4";
          }
          // {
            pleModelPath = lib.mkOption {
              type = lib.types.nullOr lib.types.nonEmptyStr;
              default = null;
              description = "Optional explicit shard 2 PLE GGUF path (`INFERENIX_PLE_MODEL_QWEN4`). Auto-derived from `modelPath` when unset.";
            };

            kv = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.enum [
                  "fp16"
                  "int8"
                  "fp8"
                  "k8v4"
                  "q4_0"
                ]
              );
              default = null;
              description = "Optional KV cache format (`INFERENIX_KV_QWEN4`, runner default `int8`).";
            };

            prefill = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.positive;
              default = null;
              description = "Optional prefill chunk size (`INFERENIX_PREFILL_QWEN4`, runner default `2048`).";
            };

            spec = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.unsigned;
              default = null;
              description = "Optional speculative / suffix draft length (`INFERENIX_SPEC_QWEN4`, runner default `4`).";
            };

            useMtp = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether to enable MTP drafting (`INFERENIX_USE_MTP_QWEN4=1`). Disabled by default (faster without MTP on 16 GiB cards).";
            };

            mtpSource = lib.mkOption {
              type = lib.types.nullOr lib.types.nonEmptyStr;
              default = null;
              description = "Optional MTP sidecar GGUF path used by `inference prepare qwen4` (`INFERENIX_MTP_SOURCE_QWEN4`).";
            };

            useDflash2 = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether to enable DFlash2 block drafting (`INFERENIX_USE_DFLASH2_QWEN4=1`). Supersedes MTP when active.";
            };

            dflash2Source = lib.mkOption {
              type = lib.types.nullOr lib.types.nonEmptyStr;
              default = null;
              description = "Optional DFlash2 HuggingFace source directory or pre-packed `.pack` file used by `inference prepare qwen4` (`INFERENIX_DFLASH2_SOURCE_QWEN4`).";
            };

            dflash2Model = lib.mkOption {
              type = lib.types.nullOr lib.types.nonEmptyStr;
              default = null;
              description = "Optional explicit DFlash2 `.pack` file path (`INFERENIX_DFLASH2_MODEL_QWEN4`). Auto-discovered under `<preparedDir>/dflash2/` when unset.";
            };

            draftConf = lib.mkOption {
              type = lib.types.nullOr lib.types.nonEmptyStr;
              default = null;
              description = "Optional DFlash2 confidence threshold (`INFERENIX_DRAFT_CONF_QWEN4`, runner default `0.5`).";
            };

            visionTokens = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.positive;
              default = null;
              description = "Optional max vision tokens per image (`INFERENIX_VISION_TOKENS_QWEN4`, runner default `300`).";
            };

            visionThreads = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.positive;
              default = null;
              description = "Optional CPU threads for `strata-vision` (`INFERENIX_VISION_THREADS_QWEN4`).";
            };

            allowedHosts = lib.mkOption {
              type = lib.types.listOf lib.types.nonEmptyStr;
              default = [ ];
              description = "Additional HTTP `Host` header names accepted by Strata's DNS-rebinding check (`INFERENIX_ALLOWED_HOSTS_QWEN4`), such as a tailnet FQDN.";
            };
          };

        qwenimage21 = {
          enable = lib.mkEnableOption "Standalone Qwen-Image-2.1-Turbo image server (sd-server)";

          autoStart = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Start the standalone Qwen-Image-2.1-Turbo service automatically at boot.";
          };

          backend = lib.mkOption {
            type = lib.types.enum [
              "hip"
              "cuda"
              "cpu"
            ];
            default = "hip";
            description = "Compute backend built by InfereNix for `sd-server`.";
          };

          gpuArch = lib.mkOption {
            type = lib.types.str;
            default = "gfx1100";
            description = "Target GPU architecture (`gfx1100`/`gfx1201` for HIP, `61`/`86`/`89`/`120` for CUDA).";
          };

          cudaPackages = lib.mkOption {
            type = lib.types.raw;
            default = pkgs.cudaPackages;
            defaultText = lib.literalExpression "pkgs.cudaPackages";
            description = "CUDA package set when `backend = \"cuda\"`.";
          };

          host = lib.mkOption {
            type = lib.types.nonEmptyStr;
            default = "127.0.0.1";
            description = "Bind address (`INFERENIX_HOST_QWENIMAGE21`).";
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = 8080;
            description = "Listen port (`INFERENIX_PORT_QWENIMAGE21`).";
          };

          openFirewallInterface = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional single firewall interface (such as `tailscale0`) on which to open `port`.";
          };

          user = lib.mkOption {
            type = lib.types.nonEmptyStr;
            default = config.hostIdentity.primaryUser;
            defaultText = lib.literalExpression "config.hostIdentity.primaryUser";
            description = "User account under which the standalone image service runs.";
          };

          group = lib.mkOption {
            type = lib.types.nonEmptyStr;
            default = "users";
            description = "Primary group under which the standalone image service runs.";
          };

          memoryMax = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "24G";
            description = "Cgroup v2 `MemoryMax` limit for the service.";
          };

          memorySwapMax = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "0";
            description = "Cgroup v2 `MemorySwapMax` limit for the service.";
          };

          imageModelPath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Path to Qwen-Image-2.1-Turbo denoiser GGUF (`INFERENIX_IMAGE_MODEL_QWENIMAGE21`).";
          };

          imageVaePath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional explicit VAE path (`INFERENIX_IMAGE_VAE_QWENIMAGE21`; auto-discovered beside denoiser when unset).";
          };

          imageLlmPath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional explicit Qwen3-VL-8B GGUF path (`INFERENIX_IMAGE_LLM_QWENIMAGE21`; auto-discovered beside denoiser when unset).";
          };

          imageLlmVisionPath = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional Qwen3-VL-8B vision mmproj GGUF path (`INFERENIX_IMAGE_LLM_VISION_QWENIMAGE21`; required for `/v1/images/edits`).";
          };

          imageModelName = lib.mkOption {
            type = lib.types.nullOr lib.types.nonEmptyStr;
            default = null;
            description = "Optional `/v1/models` ID (`INFERENIX_IMAGE_MODEL_NAME_QWENIMAGE21`, runner default `qwen-image-2.1-turbo`).";
          };

          imageOffload = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Stage weights through RAM via `--offload-to-cpu` (`INFERENIX_IMAGE_OFFLOAD_QWENIMAGE21`, runner default true).";
          };

          imageMmap = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Memory-map GGUF weights via `--mmap` (`INFERENIX_IMAGE_MMAP_QWENIMAGE21`, runner default true).";
          };

          imageVaeTiling = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Enable `--vae-tiling --vae-tile-overlap 0.25` (`INFERENIX_IMAGE_VAE_TILING_QWENIMAGE21`, runner default false).";
          };

          steps = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Optional default sampling steps (`INFERENIX_IMAGE_STEPS_QWENIMAGE21`, runner default `8` with Turbo sigmas).";
          };

          width = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Optional default width (`INFERENIX_IMAGE_WIDTH_QWENIMAGE21`, runner default `1024`).";
          };

          height = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Optional default height (`INFERENIX_IMAGE_HEIGHT_QWENIMAGE21`, runner default `1024`).";
          };

          environment = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
            description = "Additional environment variables passed to the systemd service.";
          };

          extraArgs = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Additional CLI arguments appended after `--env-file`.";
          };

          extraSettings = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.oneOf [
                lib.types.str
                lib.types.int
              ]
            );
            default = { };
            description = "Additional `INFERENIX_*` settings merged into the generated env file.";
          };
        };
      };

      config = lib.mkIf anyEnabled {
        assertions = [
          {
            assertion = builtins.length (builtins.filter (s: s.autoStart) enabledSpecs) <= 1;
            message = "inference: cannot enable autoStart on more than one model service simultaneously.";
          }
          {
            assertion =
              !(
                q21.enable
                && q21.imageModelPath == null
                && !(q21.extraSettings ? INFERENIX_IMAGE_MODEL_QWENIMAGE21)
              );
            message = "inference.qwenimage21: requires imageModelPath (or extraSettings.INFERENIX_IMAGE_MODEL_QWENIMAGE21).";
          }
          {
            assertion =
              !(
                q38.enable
                && !q38.enableImages
                && (q38.imageModelPath != null || q38.imageVaePath != null || q38.imageLlmPath != null)
              );
            message = "inference.qwen38: set enableImages = true when configuring imageModelPath, imageVaePath, or imageLlmPath.";
          }
          {
            assertion =
              !(
                q4.enable
                && !q4.enableImages
                && (q4.imageModelPath != null || q4.imageVaePath != null || q4.imageLlmPath != null)
              );
            message = "inference.qwen4: set enableImages = true when configuring imageModelPath, imageVaePath, or imageLlmPath.";
          }
          {
            assertion =
              !(
                q38.enable
                && q38.enableImages
                && q38.imageModelPath == null
                && !(q38.extraSettings ? INFERENIX_IMAGE_MODEL_QWEN38)
              );
            message = "inference.qwen38: enableImages requires imageModelPath (or extraSettings.INFERENIX_IMAGE_MODEL_QWEN38).";
          }
          {
            assertion =
              !(
                q4.enable
                && q4.enableImages
                && q4.imageModelPath == null
                && !(q4.extraSettings ? INFERENIX_IMAGE_MODEL_QWEN4)
              );
            message = "inference.qwen4: enableImages requires imageModelPath (or extraSettings.INFERENIX_IMAGE_MODEL_QWEN4).";
          }
        ];

        services.inferenix.qwen38 = lib.mkIf q38.enable {
          enable = true;
          inherit (q38)
            autoStart
            backend
            gpuArch
            cudaPackages
            experimentalSm60
            enableImages
            user
            group
            memoryMax
            memorySwapMax
            environment
            extraArgs
            ;
          settings = {
            INFERENIX_HOST_QWEN38 = q38.host;
            INFERENIX_PORT_QWEN38 = q38.port;
            INFERENIX_MODEL_QWEN38 = q38.modelPath;
            INFERENIX_PREPARED_DIR_QWEN38 = q38.preparedDir;
          }
          // lib.optionalAttrs (q38.mmprojPath != null) {
            INFERENIX_MMPROJ_QWEN38 = q38.mmprojPath;
          }
          // lib.optionalAttrs (q38.ctx != null) {
            INFERENIX_CTX_QWEN38 = q38.ctx;
          }
          // lib.optionalAttrs (q38.ramCapGib != null) {
            INFERENIX_RAM_CAP_GIB_QWEN38 = q38.ramCapGib;
          }
          // lib.optionalAttrs (q38.vramReserveMib != null) {
            INFERENIX_VRAM_RESERVE_MIB_QWEN38 = q38.vramReserveMib;
          }
          // lib.optionalAttrs (q38.pleIo != null) {
            INFERENIX_PLE_IO_QWEN38 = q38.pleIo;
          }
          // lib.optionalAttrs (q38.modelName != null) {
            INFERENIX_MODEL_NAME_QWEN38 = q38.modelName;
          }
          // mkImageSettings "QWEN38" q38
          // q38.extraSettings;
        };

        services.inferenix.qwen4 = lib.mkIf q4.enable {
          enable = true;
          inherit (q4)
            autoStart
            backend
            gpuArch
            cudaPackages
            experimentalSm60
            enableImages
            user
            group
            memoryMax
            memorySwapMax
            environment
            extraArgs
            ;
          settings = {
            INFERENIX_HOST_QWEN4 = q4.host;
            INFERENIX_PORT_QWEN4 = q4.port;
            INFERENIX_MODEL_QWEN4 = q4.modelPath;
            INFERENIX_PREPARED_DIR_QWEN4 = q4.preparedDir;
            INFERENIX_USE_MTP_QWEN4 = if q4.useMtp then 1 else 0;
          }
          // lib.optionalAttrs (q4.pleModelPath != null) {
            INFERENIX_PLE_MODEL_QWEN4 = q4.pleModelPath;
          }
          // lib.optionalAttrs (q4.mmprojPath != null) {
            INFERENIX_MMPROJ_QWEN4 = q4.mmprojPath;
          }
          // lib.optionalAttrs (q4.visionTokens != null) {
            INFERENIX_VISION_TOKENS_QWEN4 = q4.visionTokens;
          }
          // lib.optionalAttrs (q4.visionThreads != null) {
            INFERENIX_VISION_THREADS_QWEN4 = q4.visionThreads;
          }
          // lib.optionalAttrs (q4.ctx != null) {
            INFERENIX_CTX_QWEN4 = q4.ctx;
          }
          // lib.optionalAttrs (q4.kv != null) {
            INFERENIX_KV_QWEN4 = q4.kv;
          }
          // lib.optionalAttrs (q4.prefill != null) {
            INFERENIX_PREFILL_QWEN4 = q4.prefill;
          }
          // lib.optionalAttrs (q4.ramCapGib != null) {
            INFERENIX_RAM_CAP_GIB_QWEN4 = q4.ramCapGib;
          }
          // lib.optionalAttrs (q4.vramReserveMib != null) {
            INFERENIX_VRAM_RESERVE_MIB_QWEN4 = q4.vramReserveMib;
          }
          // lib.optionalAttrs (q4.pleIo != null) {
            INFERENIX_PLE_IO_QWEN4 = q4.pleIo;
          }
          // lib.optionalAttrs (q4.spec != null) {
            INFERENIX_SPEC_QWEN4 = q4.spec;
          }
          // lib.optionalAttrs (q4.mtpSource != null) {
            INFERENIX_MTP_SOURCE_QWEN4 = q4.mtpSource;
          }
          // lib.optionalAttrs q4.useDflash2 {
            INFERENIX_USE_DFLASH2_QWEN4 = 1;
          }
          // lib.optionalAttrs (q4.dflash2Source != null) {
            INFERENIX_DFLASH2_SOURCE_QWEN4 = q4.dflash2Source;
          }
          // lib.optionalAttrs (q4.dflash2Model != null) {
            INFERENIX_DFLASH2_MODEL_QWEN4 = q4.dflash2Model;
          }
          // lib.optionalAttrs (q4.draftConf != null) {
            INFERENIX_DRAFT_CONF_QWEN4 = q4.draftConf;
          }
          // lib.optionalAttrs (q4.modelName != null) {
            INFERENIX_MODEL_NAME_QWEN4 = q4.modelName;
          }
          // lib.optionalAttrs (q4.allowedHosts != [ ]) {
            INFERENIX_ALLOWED_HOSTS_QWEN4 = lib.concatStringsSep "," q4.allowedHosts;
          }
          // mkImageSettings "QWEN4" q4
          // q4.extraSettings;
        };

        services.inferenix.qwenimage21 = lib.mkIf q21.enable {
          enable = true;
          inherit (q21)
            autoStart
            backend
            gpuArch
            cudaPackages
            user
            group
            memoryMax
            memorySwapMax
            environment
            extraArgs
            ;
          settings = {
            INFERENIX_HOST_QWENIMAGE21 = q21.host;
            INFERENIX_PORT_QWENIMAGE21 = q21.port;
          }
          // lib.optionalAttrs (q21.imageModelPath != null) {
            INFERENIX_IMAGE_MODEL_QWENIMAGE21 = q21.imageModelPath;
          }
          // lib.optionalAttrs (q21.imageVaePath != null) {
            INFERENIX_IMAGE_VAE_QWENIMAGE21 = q21.imageVaePath;
          }
          // lib.optionalAttrs (q21.imageLlmPath != null) {
            INFERENIX_IMAGE_LLM_QWENIMAGE21 = q21.imageLlmPath;
          }
          // lib.optionalAttrs (q21.imageLlmVisionPath != null) {
            INFERENIX_IMAGE_LLM_VISION_QWENIMAGE21 = q21.imageLlmVisionPath;
          }
          // lib.optionalAttrs (q21.imageModelName != null) {
            INFERENIX_IMAGE_MODEL_NAME_QWENIMAGE21 = q21.imageModelName;
          }
          // lib.optionalAttrs (q21.imageOffload != null) {
            INFERENIX_IMAGE_OFFLOAD_QWENIMAGE21 = if q21.imageOffload then 1 else 0;
          }
          // lib.optionalAttrs (q21.imageMmap != null) {
            INFERENIX_IMAGE_MMAP_QWENIMAGE21 = if q21.imageMmap then 1 else 0;
          }
          // lib.optionalAttrs (q21.imageVaeTiling != null) {
            INFERENIX_IMAGE_VAE_TILING_QWENIMAGE21 = if q21.imageVaeTiling then 1 else 0;
          }
          // lib.optionalAttrs (q21.steps != null) {
            INFERENIX_IMAGE_STEPS_QWENIMAGE21 = q21.steps;
          }
          // lib.optionalAttrs (q21.width != null) {
            INFERENIX_IMAGE_WIDTH_QWENIMAGE21 = q21.width;
          }
          // lib.optionalAttrs (q21.height != null) {
            INFERENIX_IMAGE_HEIGHT_QWENIMAGE21 = q21.height;
          }
          // q21.extraSettings;
        };

        # Belt-and-suspenders systemd mutual exclusion so enabled model services
        # can never contend for GPU VRAM and system RAM simultaneously.
        systemd.services = lib.mkIf (builtins.length enabledSpecs > 1) (
          builtins.listToAttrs (
            map (s: {
              name = s.unitName;
              value.conflicts = map (other: other.unit) (
                builtins.filter (other: other.unitName != s.unitName) enabledSpecs
              );
            }) enabledSpecs
          )
        );

        networking.firewall.interfaces = lib.genAttrs firewallInterfaces (iface: {
          allowedTCPPorts = lib.unique (
            map (s: s.port) (builtins.filter (s: s.openFirewallInterface == iface) firewallSpecs)
          );
        });

        # Allow the configured service user to start/stop/restart enabled
        # inference units via `inference` without elevating to root.
        security.polkit.extraConfig = lib.concatMapStringsSep "\n" (s: ''
          polkit.addRule(function(action, subject) {
            if (action.id == "org.freedesktop.systemd1.manage-units" &&
                action.lookup("unit") == ${builtins.toJSON s.unit} &&
                subject.user == ${builtins.toJSON s.user}) {
              var verb = action.lookup("verb");
              if (verb == "start" || verb == "stop" || verb == "restart") {
                return polkit.Result.YES;
              }
            }
          });
        '') enabledSpecs;

        environment.systemPackages = [ inferenceWrapper ];
      };
    };
}
