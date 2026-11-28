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
    { config, lib, options, pkgs, ... }:
    let
      cfg = config.serve.torrenting;
      hasPocketMountpoint = lib.hasAttrByPath [ "nas" "pocket" "mountpoint" ] options;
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
          default =
            if hasPocketMountpoint then
              "${config.nas.pocket.mountpoint}/qbittorrent"
            else
              "/mnt/Pocket/qbittorrent";
          defaultText = lib.literalExpression ''
            if the NAS module is present
            then "''${config.nas.pocket.mountpoint}/qbittorrent"
            else "/mnt/Pocket/qbittorrent"
          '';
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
        after = [ "apparmor.service" "nas-detach.service" ];
        unitConfig.AssertSecurity = "apparmor";
        serviceConfig = {
          AppArmorProfile = "serve-qbittorrent";
          # Replace upstream's ordinary definitions; hosts can still mkForce
          # an exception. PrivateTmp keeps temporary files writable under strict.
          ProtectSystem = lib.mkOverride 90 "strict";
          PrivateTmp = lib.mkOverride 90 true;
          ReadWritePaths = [
            config.services.qbittorrent.profileDir
            cfg.downloadPath
          ] ++ cfg.workspacePaths;
          ReadOnlyPaths = [ "/run" ];
        };
        # Stop before nas-detach lazily detaches network filesystems.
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
