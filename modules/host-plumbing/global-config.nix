{ inputs, ... }:
{
  /**
    Global configurations included automatically into all hosts of a class.
    Each class states the same intent in its own platform vocabulary; neither
    export is a reusable feature, and hosts never import them explicitly.
  */

  flake.modules.nixos.global-config = { config, pkgs, lib, options, ... } :
  let
    default_locale = "en_CA.UTF-8";
    default_timezone = "America/Toronto";
    logs = inputs.self.fleet.logging;
    journalSettings = {
      SystemMaxUse = lib.mkDefault logs.journalMaxUse;
      RuntimeMaxUse = lib.mkDefault logs.runtimeJournalMaxUse;
      MaxRetentionSec = lib.mkDefault "${toString logs.retentionDays}day";
      MaxFileSec = lib.mkDefault "${toString logs.journalRotationDays}day";
    };
    coreSettings = {
      Storage = lib.mkDefault "none";
      ProcessSizeMax = lib.mkDefault 0;
      # Bound old dumps too; disabling processing does not erase them.
      MaxUse = lib.mkDefault "1G";
    };
  in
  {

    system.configurationRevision = inputs.self.rev or inputs.self.dirtyRev or null;
    system.nixos.tags = [ (inputs.self.shortRev or inputs.self.dirtyShortRev or "dirty") ];

    # Fleet policy includes loopback and overlays. Sysctls alone are not
    # sufficient: NetworkManager can re-enable IPv6 in an existing profile.
    networking.enableIPv6 = lib.mkDefault false;
    boot.kernelParams = lib.optionals (!config.networking.enableIPv6) [ "ipv6.disable=1" ];

    nix = {
      gc = {
        dates = lib.mkDefault "monthly";
        options = lib.mkDefault "--delete-older-than 90d";
        automatic = lib.mkDefault true;
      };
      optimise.automatic = lib.mkDefault true;
      settings = {
        auto-optimise-store = lib.mkDefault true;
        experimental-features = [ "nix-command" "flakes" ];
      };
    };

    nixpkgs.config.allowUnfree = lib.mkDefault true;

    # Journald rotates and expires its own files, independently of logrotate.
    # Age is a maximum, not guaranteed history: size limits can expire it sooner.
    # Disable both core storage and processing to avoid temporary dump files.
    # `services.journald.settings` and `systemd.coredump.settings`
    # (drop-in-based) replaced `extraConfig` in newer nixpkgs;
    # `cryptid-nixpkgs` is deliberately pinned old for reproducibility and
    # only has the latter, so both are wired here rather than picking one and
    # breaking the other host.
    services.journald =
      if options.services.journald ? settings then
        { settings.Journal = journalSettings; }
      else
        {
          extraConfig = lib.mkDefault ''
            SystemMaxUse=${logs.journalMaxUse}
            RuntimeMaxUse=${logs.runtimeJournalMaxUse}
            MaxRetentionSec=${toString logs.retentionDays}day
            MaxFileSec=${toString logs.journalRotationDays}day
          '';
        };

    systemd.coredump =
      if options.systemd.coredump ? settings then
        { settings.Coredump = coreSettings; }
      else
        {
          extraConfig = lib.mkDefault ''
            MaxUse=1G
            Storage=none
            ProcessSizeMax=0
          '';
        };

    environment.systemPackages = with pkgs; [
      neovim
    ];

    time.timeZone = lib.mkDefault default_timezone;
    i18n = {
      defaultLocale        = lib.mkDefault default_locale;
      extraLocaleSettings  = {
        LC_ADDRESS         = lib.mkDefault default_locale;
        LC_IDENTIFICATION  = lib.mkDefault default_locale;
        LC_MEASUREMENT     = lib.mkDefault default_locale;
        LC_MONETARY        = lib.mkDefault default_locale;
        LC_NAME            = lib.mkDefault default_locale;
        LC_NUMERIC         = lib.mkDefault default_locale;
        LC_PAPER           = lib.mkDefault default_locale;
        LC_TELEPHONE       = lib.mkDefault default_locale;
        LC_TIME            = lib.mkDefault default_locale;
      };
    };

  };

  flake.modules.nixOnDroid.global-config = { pkgs, ... }:
  {
    imports = [ inputs.self.modules.nixOnDroid.user-environment ];

    environment = {
      etcBackupExtension = ".bak";
      packages = with pkgs; [
        busybox
        git
        neovim
      ];
    };

    nix.extraOptions = ''
      experimental-features = nix-command flakes
    '';

    # Nix's `haveInternet()` check inspects interfaces via `getifaddrs()`, which
    # Android/proot restricts for unprivileged apps. When it returns false, Nix
    # calls `setDefault(...)` on these five settings (disabling substitution and
    # cutting `connect-timeout` to 1s). `/etc/nix/nix.conf` does not prevent
    # this because Nix resets `overridden` after reading the system config;
    # user config (`~/.config/nix/nix.conf`) is loaded afterward, so declaring
    # them here keeps Nix's normal values intact despite the warning.
    # Explicit `--option` flags (e.g. `--option substitute false`) still win.
    # tests/droid-nix-offline-override.nix intentionally fails with GOOD NEWS
    # when upstream stops degrading network settings; see docs/hosts-and-homes.md.
    # TODO(workaround): #nix-on-droid triggers Nix's offline fallback under restricted getifaddrs(); no [upstream issue](https://github.com/nix-community/nix-on-droid/issues) yet
    userEnvironment.sharedModules = [
      {
        xdg.configFile."nix/nix.conf".text = ''
          substitute = true
          connect-timeout = 15
          download-attempts = 5
          tarball-ttl = 3600
          narinfo-cache-meta-ttl = 604800
        '';
      }
    ];

    # Still needed on-device as of 2026-11-14; tests/droid-nix-path.nix
    # intentionally fails with GOOD NEWS when upstream lookup starts working.
    # See docs/hosts-and-homes.md for verification and removal instructions.
    nix.nixPath = [ "nixpkgs=${pkgs.path}" ]; # TODO(workaround): #nix-on-droid flakes dont expose nixpkgs in NIX_PATH; see [nix-on-droid#499](https://github.com/nix-community/nix-on-droid/issues/499)

  };
}
