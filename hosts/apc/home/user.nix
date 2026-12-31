{ inputs, tailnet }:
{ pkgs, ... }:
let
  inherit (pkgs.lib) attrNames concatLists;
  localPackages = inputs.self.packages.${pkgs.stdenv.hostPlatform.system};
  localInferencePort = inputs.self.fleet.ports.apc.inference;

  # Mirror APC's inferenix.toml: [shared].ctx unless a runner overrides it.
  # Omit maxTokens: reserving the server's near-window output limit disables
  # compaction. The lean presets scale their trigger with contextWindow.
  apcModel = model: model // {
    contextWindow = model.contextWindow or 163840;
    name = "APC: ${model.name}";
    input = [
      "text"
      "image"
    ];
  };
  qwenEfforts = {
    "off" = null;
    low = "low";
    high = "high";
    xhigh = "xhigh";
  };
  qwen4 = apcModel {
    id = "qwen4-35b-iq3s-uncensored";
    name = "Qwen 4 35B";
    contextWindow = 180224;
    reasoningEfforts = qwenEfforts;
  };

  # Derive delegation routes from the models each gateway advertises.
  strataProviders = {
    local-strata = {
      displayName = "Strata (local)";
      api = "openai-completions";
      baseURL = "http://127.0.0.1:${toString localInferencePort}/v1";
      apiKeyEnv = "LOCAL_STRATA_API_KEY";
      models = [
        (apcModel {
          id = "qwen3.8-fn-iq3s-swift";
          name = "Qwen 3.8 FN";
          reasoningEfforts = qwenEfforts;
        })
        qwen4
        (apcModel {
          # Inferenix's muse15glimmer runner supplies the default model_name.
          id = "muse-glimmer-1.5-30b";
          name = "Glimmer 1.5 30B";
          contextWindow = 180224;
        })
        (apcModel {
          id = "nemochonknano-q4";
          name = "NemoChonk Nano 95B";
        })
      ];
    };
    strata-armatus = {
      displayName = "Strata (armatus)";
      api = "openai-completions";
      baseURL = "http://armatus.${tailnet.dnsSuffix}:${toString inputs.self.fleet.ports.armatus.inference}/v1";
      apiKeyEnv = "STRATA_ARMATUS_API_KEY";
      # A cold compaction prefill on this host can take several minutes.
      streamIdleTimeoutMs = 900000;
      models = [
        {
          # model_name and ctx from data/features/inference/inferenix-armatus.toml
          # (ISTA Qwen4 IQ3 XXS, selected in 3b2fbe0).
          id = "ista-qwen4-35b-a3b-gsq-rco-iq3xxs";
          name = "Armatus: Qwen4 ISTA 35B IQ3XXS";
          contextWindow = 180224;
          input = [
            "text"
            "image"
          ];
          reasoningEfforts = qwenEfforts;
        }
      ];
    };
  };

  # Every advertised model is a route a delegation may select, which is what
  # makes Armatus usable for one delegated task from a session rooted on APC.
  strataRoutes = concatLists (
    map (
      name:
      map (model: {
        provider = name;
        model = model.id;
      }) strataProviders.${name}.models
    ) (attrNames strataProviders)
  );
in
{
  imports = [ inputs.tinyasribe.homeManagerModules.default ];

  services.tinyasribe = {
    enable = true;
    autoStart = true;
    startMinimized = true;
    # keybind = "Shift+F1";
    keybind = "Shift+Space";
  };

  # A browser reaching `ds` by this host's tailnet name sends that name as
  # `Host`, and the web UI's `/api` fence rejects every authority it was not
  # told about — the page renders and then nothing works. The bind address
  # is decided by the `ds` SSH forward, so this list has to name the same
  # port the firewall admits on `tailscale0`.
  deepseek-harness = {
    inherit localInferencePort;
    trustedHosts = [
      "apc.${tailnet.dnsSuffix}:${toString inputs.self.lib.agents.webPorts.deepseek}"
    ];

    # Delegation depth and child capacity come from the feature's defaults;
    # only the route authorization is host policy, because it names the
    # gateways this host exposes.
    subagent.modelSelection = {
      enable = true;
      allowedModels = strataRoutes;
    };

    profiles.web.patch = [
      {
        id = "llm-pi-ai";
        name = "@deepseek-ai/dsh-llm-pi-ai";
        config.providers = strataProviders;
      }
      {
        id = "agent-default-model";
        name = "@deepseek-ai/dsh-agent-default-model";
        config = {
          provider = "local-strata";
          model = qwen4.id;
          reasoningEffort = "low";
        };
      }
    ];
  };

  ssh-client.identityFiles = [
    "~/.ssh/ssh_sk"
    "~/.ssh/id_ed25519_apc"
  ];

  home = {
    # This account was created under Home Manager 23.11, predating apc's
    # own declared stateVersion ("24.05" in modules/host/apc.nix) — do not
    # sync this to the host baseline; it's compatibility metadata for when
    # this account's state was first written, not the host's age.
    stateVersion = "23.11";
    packages =
      with pkgs;
      [
        (bottles.override {
          removeWarningPopup = true;
          # extraLibraries because the rootfs ships only direct multiPkgs paths, so
          # transitive codec libs the bundled GStreamer plugins need are missing and
          # H.264/AAC decode fails. extraLibraries adds them directly;
          # Use APC's HDR-capable headless FFmpeg consistently.
          extraLibraries =
            p:
            with p;
            [
              localPackages.ffmpeg-hdr
              openh264
              faad2
              fdk_aac
              x264
            ];
        })
        veracrypt
        keepassxc
        btop-rocm
        #iftop
        #chromium
        #tauon
        #colordiff
        podman-compose
        #podman-tui
        #mediainfo
        protonmail-desktop
        #libreoffice-qt6-fresh
        obsidian
        element-desktop
        jellyfin-desktop
        ripgrep
        readability-cli
      ]
      ++ [ localPackages.ffmpeg-hdr ];
  };

  programs = {
    neovim = {
      enable = true;
      viAlias = true;
      vimAlias = true;
      defaultEditor = true;
      withPython3 = false;
      withRuby = false;
    };

    chromium = {
      enable = true;
      extensions = [
        "oboonakemofpalcgghocfoadofidjkkk" # KeePassXC-Browser
      ];
    };

    # has been really under-performing ... unfortunate
    #freetube = {
    #  enable = true;
    #  settings = {
    #    useRssFeeds = true;
    #    backendPreference = "local";
    #    enableSearchSuggestions = false;
    #    checkForBlogPosts = false;
    #    checkForUpdates = false;
    #    autoplayVideos = true;
    #    defaultVolume = 0.5;
    #    defaultPlayback = 2;
    #    defaultQuality = "1080";
    #    defaultTheatreMode = true;
    #    maxVideoPlaybackRate = true;
    #    videoPlaybackRateMouseScroll = true;
    #    videoVolumeMouseScroll = true;
    #    useSponsorBlock = true;
    #    sponsorBlockIntro = {
    #      color = "Orange";
    #      skip = "autoSkip";
    #    };
    #    sponsorBlockMusicOffTopic = {
    #      color = "Orange";
    #      skip = "autoSkip";
    #    };
    #    sponsorBlockOutro = {
    #      color = "Orange";
    #      skip = "showInSeekBar";
    #    };
    #    baseTheme = "dark";
    #    listType = "grid";
    #    disableSmoothScrolling = true;
    #    displayVideoPlayButton = false;
    #    commentAutoLoadEnabled = false;
    #    hideHeaderLogo = true;
    #    hidePopularVideos = true;
    #    hideTrendingVideos = true;
    #    hideActiveSubscriptions = true;
    #    enableScreenshot = true;
    #    screenshotFormat = "jpg";
    #    screenshotQuality = 85;
    #  };
    #};
  };

  xdg = {
    enable = true;
    configFile."mimeapps.list".force = true;
    mimeApps = {
      enable = true;
      associations.added = {
        "application/xml" = "org.kde.kate.desktop";
        "text/xml" = "org.kde.kate.desktop";
      };
      defaultApplications = {
        "application/xml" = "org.kde.kate.desktop";
        "text/html" = "librewolf.desktop";
        "text/xml" = "org.kde.kate.desktop";
        "x-scheme-handler/http" = "librewolf.desktop";
        "x-scheme-handler/https" = "librewolf.desktop";
        "x-scheme-handler/about" = "librewolf.desktop";
        "x-scheme-handler/unknown" = "librewolf.desktop";
      };
    };
  };
}
