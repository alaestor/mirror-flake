/**
  Standalone Vesktop with independent decluttering, Darknacho, and Home Icon themes.
  Uses packaged Vencord with a local HideLockedEmojis picker plugin.
  Launches refresh the stylesheets and enable new themes and plugins once.
  Disabling a theme or a seeded plugin in Vencord persists.
  QuickCSS, other themes, and Electron state remain user-owned.
*/
{ self, ... }:
{
  flake.wrappers.vesktop =
    {
      config,
      lib,
      pkgs,
      wlib,
      ...
    }:
    let
      disblock = pkgs.fetchurl {
        url = "https://codeberg.org/AllPurposeMat/Disblock-Origin/raw/commit/cdec8814f0229acbe3a96630dae17be38515452e/DisblockOrigin.theme.css";
        hash = "sha256-Q6GyK2+jVX7OqzL4EWukh+IgYc3FpDVrs84GEq/hk2E=";
      };
      # Stop after the composer rules, before unrelated changes to navigation,
      # activities, profiles, and branding. Check the boundary on upgrades.
      themes = pkgs.runCommand "vesktop-themes" { } ''
        mkdir "$out"
        declutter="$out/dotfiles-discord.theme.css"
        grep -Fxq '/* Hide emoji suggestions on message hover */' ${disblock}
        sed -e 's/@name Adblock for Discord/@name Dotfiles — Disblock Origin/' \
            -e '/^\/\* Hide emoji suggestions on message hover/,$d' ${disblock} > "$declutter"
        cat ${self.data.path "app-config/vesktop/declutter.css"} >> "$declutter"

        cp ${self.data.path "app-config/vesktop/darknacho.css"} "$out/darknacho.theme.css"

        icon=${lib.escapeShellArg "${config.homeIcon}"}
        mime=$(${pkgs.file}/bin/file -Lb --mime-type "$icon")
        case "$mime" in
          image/gif|image/png|image/svg+xml|image/webp) ;;
          *) echo "Unsupported Vesktop homeIcon type: $mime" >&2; exit 1 ;;
        esac
        # Read the substitution from a file: large images exceed the argv limit.
        {
          printf 's|@icon@|data:%s;base64,' "$mime"
          base64 -w0 "$icon"
          echo '|'
        } > embed.sed
        sed -f embed.sed ${self.data.path "app-config/vesktop/home-icon.css"} > "$out/home-icon.theme.css"
      '';
      seed = pkgs.writeText "vesktop-seed.py" (self.data.read "app-config/vesktop/seed.py");
      defaults = (pkgs.formats.json { }).generate "vencord-defaults.json" config.vencordDefaults;
    in
    {
      imports = [ wlib.modules.default ];
      options.homeIcon = lib.mkOption {
        type = lib.types.path;
        # Vendored from https://i.imgur.com/frFzz7e.gif.
        default = self.data.path "app-config/vesktop/nacho.gif";
        description = "GIF, PNG, SVG, or WebP image embedded in the Home Icon theme.";
      };

      options.vencordDefaults = lib.mkOption {
        type = lib.types.attrsOf (pkgs.formats.json { }).type;
        default = { };
        description = "Vencord settings to seed at first launch, preserving existing preferences.";
      };

      config.vencordDefaults.useQuickCss = lib.mkDefault true;
      config.vencordDefaults.plugins = lib.genAttrs [
        # Suppresses both untrusted-domain and suspicious-download prompts.
        "AlwaysTrust"
        "BetterGifAltText"
        "CharacterCounter"
        "ClearURLs"
        "DirectFileDownload"
        "FixCodeblockGap"
        "FixImagesQuality"
        "ForceOwnerCrown"
        "HideLockedEmojis"
        "ImageFilename"
        "MessageLatency"
        "MutualGroupDMs"
        "NoMaskedUrlPaste"
        "NoOnboardingDelay"
        "NoServerEmojis"
        "RelationshipNotifier"
        "ReplyTimestamp"
        "SortFriendRequests"
        "StartupTimings"
        "TypingTweaks"
        "Unindent"
        "UserVoiceShow"
        "VoiceChatDoubleClick"
        "VoiceDownload"
      ] (_: { enabled = lib.mkDefault true; })
      // {
        MessageLogger = {
          enabled = lib.mkDefault true;
          inlineEdits = lib.mkDefault false;
        };
      };

      config.package = pkgs.vesktop.override {
        withSystemVencord = true;
        vencord = pkgs.vencord.overrideAttrs (old: {
          postPatch = (old.postPatch or "") + ''
            install -Dm644 ${self.data.path "app-config/vesktop/hideLockedEmojis.ts"} \
              src/userplugins/hideLockedEmojis/index.ts
          '';
        });
      };
      config.runShell = [ "${pkgs.python3}/bin/python3 ${seed} ${themes} ${defaults} || exit 1" ];

      config.buildCommand.desktopEntry = {
        after = [ "symlinkScript" ];
        data = ''
          desktopFile=${placeholder config.outputName}/share/applications/vesktop.desktop
          rm "$desktopFile"
          substitute ${config.package}/share/applications/vesktop.desktop "$desktopFile" \
            --replace-fail 'Exec=vesktop ' 'Exec=${config.wrapperPaths.placeholder} '
        '';
      };
    };
}
