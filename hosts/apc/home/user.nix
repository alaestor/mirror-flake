{ inputs, tailnet }:
{ pkgs, ... }:
let
  inherit (pkgs.lib) attrNames concatLists;

  # The profile's OpenAI-compatible gateways: one per inference host. Keeping
  # them as one attribute set lets the subagent route list be derived from the
  # models the providers actually advertise instead of restating every id.
  #
  # These entries own each route's capacity and reservation, which is what the
  # compaction trigger arithmetic reads. Under the dials the vendored lean
  # presets ship (headroom 16384, thresholdRatio 0.7) the trigger is the lesser
  # of 0.7 x contextWindow and contextWindow - maxTokens - 16384: Q3.8 IQ3S
  # 114688, inkling-2-mini 127590, qwen4-35b-a3b 126156, Q3.8 Q3XXS 8192. The
  # Q3.8 entry declares no maxTokens on purpose: mirroring a local server's
  # advertised max_tokens (llama.cpp reports n_ctx - 8) reserves the whole
  # window, leaves no pressure budget, and silently disables condensation for
  # that route under every preset. Under the shipped presets' 65536 headroom
  # the 32K Q3XXS route has no pressure budget at all.
  strataProviders = {
    local-strata = {
      displayName = "Strata (local)";
      api = "openai-completions";
      baseURL = "http://127.0.0.1:${toString inputs.self.fleet.ports.apc.inference}/v1";
      apiKeyEnv = "LOCAL_STRATA_API_KEY";
      models = [
        {
          id = "/home/user/Documents/llm/qwen38/ukisai/Swift-Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf";
          name = "APC: Q3.8-FN Swift IQ3S";
          contextWindow = 163840;
          input = [
            "text"
            "image"
          ];
        }
        {
          id = "inkling-2-mini";
          name = "APC: inkling2mini";
          contextWindow = 182272;
          maxTokens = 32768;
          input = [
            "text"
            "image"
          ];
          reasoningEfforts = {
            off = null;
            low = "0.1";
            medium = "0.2";
            high = "0.35";
            xhigh = "0.5";
            max = "0.7";
          };
        }
      ];
    };
    strata-armatus = {
      displayName = "Strata (armatus)";
      api = "openai-completions";
      baseURL = "http://armatus.${tailnet.dnsSuffix}:${toString inputs.self.fleet.ports.armatus.inference}/v1";
      apiKeyEnv = "STRATA_ARMATUS_API_KEY";
      models = [
        {
          id = "/home/user/Downloads/Swift-Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf";
          name = "Armatus: Q3.8-FN Q3XXS";
          contextWindow = 32768;
          maxTokens = 8192;
          input = [
            "text"
            "image"
          ];
        }
        {
          id = "swift-qwen4-35b-a3b-iq3s";
          name = "Armatus: Swift Q4-35BA3B IQ3S";
          contextWindow = 180224;
          maxTokens = 16384;
          input = [
            "text"
            "image"
          ];
          reasoningEfforts = {
            off = null;
            low = "low";
            medium = "medium";
            high = "high";
            xhigh = "xhigh";
          };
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
  # A browser reaching `ds` by this host's tailnet name sends that name as
  # `Host`, and the web UI's `/api` fence rejects every authority it was not
  # told about — the page renders and then nothing works. The bind address
  # is decided by `agent-vm.forwardPorts`, so this list has to name the same
  # port the firewall admits on `tailscale0`.
  deepseek-harness = {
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
          provider = "strata-armatus";
          model = "qwen4-35b-a3b";
          reasoningEffort = "medium";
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
        (bottles.override { removeWarningPopup = true; })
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
        discord
        webcord
        element-desktop
        jellyfin-desktop
        ripgrep
      ]
      ++ (with inputs.alpkgs.packages.${pkgs.stdenv.hostPlatform.system}; [
        ffmpeg-hdr
        readability-cli
      ]);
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
