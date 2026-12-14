/**
  qBittorrent confined to a WireGuard VPN namespace.
  Writes are limited to its profile, downloads, any explicitly configured
  workspace paths, and private temporary storage.

  This is a private host service, not a public domain composition.
*/
{ inputs, self, ... }:
{
  nucleus.inputs.vpn-confinement.url = "git+https://git.0x04.cc/alaestor/mirror-VPN-Confinement";

  flake.modules.nixos.serve-torrenting =
    { config, lib, pkgs, utils, ... }:
    let
      cfg = config.serve.torrenting;
      normalizePath =
        path:
        let
          stripped = lib.removeSuffix "/" (toString path);
        in
        if stripped == "" then "/" else stripped;
      isSubPathOf =
        parent: child:
        let
          p = normalizePath parent;
          c = normalizePath child;
        in
        c == p || (p == "/" && lib.hasPrefix "/" c) || lib.hasPrefix "${p}/" c;
      # Nested ReadWritePaths create separate bind mounts in the unit's mount
      # namespace, causing rename(2) between parent and child paths to fail
      # with EXDEV even on the same underlying filesystem.
      pruneSubPaths =
        paths:
        let
          unique = lib.unique (map normalizePath paths);
        in
        builtins.filter (
          path: !(builtins.any (other: other != path && isSubPathOf other path) unique)
        ) unique;
      lockfilePath = "${config.services.qbittorrent.profileDir}/qBittorrent/config/lockfile";
    in
    {
      imports = [ inputs.vpn-confinement.nixosModules.default self.modules.nixos.service-hardening ];

      options.serve.torrenting = {
        enable = lib.mkEnableOption "qBittorrent in a confined WireGuard namespace";

        namespace = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "wgp2p";
          description = "VPN namespace used by qBittorrent.";
        };
        wireguardConfigFile = lib.mkOption {
          type = lib.types.str;
          default = "/etc/custom-secrets/P2PUSCA560.conf";
          description = "Runtime path to the WireGuard configuration.";
        };
        accessibleFrom = lib.mkOption {
          type = lib.types.listOf lib.types.nonEmptyStr;
          default = [ self.fleet.lan.cidr ];
          description = "Private networks allowed to reach mapped qBittorrent ports.";
        };
        downloadPath = lib.mkOption {
          type = lib.types.str;
          default = "${config.services.qbittorrent.profileDir}/downloads";
          defaultText = lib.literalExpression ''"''${config.services.qbittorrent.profileDir}/downloads"'';
          description = "Default qBittorrent download path.";
        };
        workspacePaths = lib.mkOption {
          type = lib.types.listOf lib.types.path;
          default = [ ];
          description = ''
            Additional workspace paths made writable in systemd and AppArmor.
            AppArmor does not require qBittorrent to own files at these paths,
            so they can be used with shared storage that maps ownership.
            Filesystem permissions still apply.
          '';
        };
        webuiPort = lib.mkOption {
          type = lib.types.port;
          default = 58080;
          description = "qBittorrent web interface port.";
        };
        torrentingPort = lib.mkOption {
          type = lib.types.port;
          default = 16868;
          description = "qBittorrent peer port.";
        };
      };

      config = lib.mkIf cfg.enable {
        serviceHardening.units.qbittorrent = { };

        security.apparmor = {
          enable = true;
          policies.serve-qbittorrent.profile = ''
            profile serve-qbittorrent {
              ${lib.getExe config.services.qbittorrent.package} rix,
              ${config.services.qbittorrent.package}/bin/.qbittorrent-nox-wrapped rix,
              # ExecStartPre clears stale lockfiles under this profile.
              ${lib.getExe' pkgs.coreutils "rm"} rix,
              # The package puts this interpreter on PATH for search plugins.
              ${lib.getExe pkgs.python3} rix,
              ${builtins.storeDir}/** r,
              # Qt plugins and shared libraries must be mapped executable.
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              owner ${config.services.qbittorrent.profileDir}/** rwk,
              owner ${config.services.qbittorrent.profileDir}/ rw,
              owner ${cfg.downloadPath}/** rwk,
              owner ${cfg.downloadPath}/ rw,
              ${lib.concatMapStringsSep "\n" (path: ''
                "${path}/**" rwk,
                "${path}/" rw,
              '') cfg.workspacePaths}
              owner /tmp/** rwk,
              owner /var/tmp/** rwk,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/localtime r,
              /etc/ssl/** r,
              /proc/** r,
              /sys/** r,
              /dev/null rw,
              /dev/tty rw,
              /dev/urandom r,
              network inet,
              network inet6,
              network unix,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-qbittorrent,
            }
          '';
        };

        vpnNamespaces.${cfg.namespace} = {
          enable = true;
          inherit (cfg) wireguardConfigFile;
          allowedIngress = cfg.accessibleFrom;
          portMappings = [
            {
              from = cfg.webuiPort;
              to = cfg.webuiPort;
            }
          ];
          vpn.allowedTCPPorts = [ cfg.torrentingPort ];
          vpn.allowedUDPPorts = [ cfg.torrentingPort ];
        };

        services.qbittorrent = {
          enable = true;
          package = pkgs.qbittorrent-nox;
          inherit (cfg) webuiPort torrentingPort;
          openFirewall = false;
          extraArgs = [
            "--confirm-legal-notice"
            "--save-path=${cfg.downloadPath}"
          ];
        };

      systemd.services.qbittorrent = {
        requires = [ "apparmor.service" ];
        # Order after the tunnel unit so shutdown stops qBittorrent before
        # WireGuard peers are removed (Type=simple avoids blocking boot).
        after = [
          "apparmor.service"
          "${cfg.namespace}-tunnel.service"
        ];
        unitConfig.AssertSecurity = "apparmor";
        serviceConfig = {
          AppArmorProfile = "serve-qbittorrent";
          # ProcSubset=pid and ProtectProc=invisible hide boot_id and other
          # processes, so Qt's QLockFile cannot recover a stale lockfile left
          # by an unclean shutdown. Systemd already enforces single-instance
          # lifecycle for this unit.
          ExecStartPre = [
            (utils.escapeSystemdExecArgs [
              (lib.getExe' pkgs.coreutils "rm")
              "-f"
              lockfilePath
            ])
          ];
          # Replace upstream's ordinary definitions; hosts can still mkForce
          # an exception. PrivateTmp keeps temporary files writable under strict.
          ProtectSystem = lib.mkOverride 90 "strict";
          PrivateTmp = lib.mkOverride 90 true;
          ReadWritePaths = pruneSubPaths (
            [
              config.services.qbittorrent.profileDir
              cfg.downloadPath
            ]
            ++ cfg.workspacePaths
          );
          ReadOnlyPaths = [ "/run" ];
        };
        vpnConfinement = {
            enable = true;
            vpnNamespace = cfg.namespace;
          };

          # `downloadPath` usually lives on a network share. Without this,
          # nothing stops qBittorrent before that share is unmounted, and the
          # unmount fails against its open files.
          unitConfig.RequiresMountsFor = [ cfg.downloadPath ] ++ cfg.workspacePaths;
        };
      };
    };
}
