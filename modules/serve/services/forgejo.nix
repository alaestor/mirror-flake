/**
  Local Forgejo software-forge configuration.

  Forgejo expects to be reached via shared Caddy reverse proxy (`serve.caddy`),
  which terminates TLS itself. Git-over-SSH is served through
  the host's existing OpenSSH daemon (the upstream module's default).
  State defaults to local storage. Hosts own NAS placement, NAS shutdown
  ordering, and any storage-specific SSH authorized_keys workaround.
*/
{ self, ... }:
{
  flake.modules.nixos.serve-forgejo =
    { config, lib, options, pkgs, ... }:
    let
      cfg = config.serve.forgejo;
      hasSshHostAllowUsers = lib.hasAttrByPath [ "ssh-host" "allowUsers" ] options;
      forgejo = config.services.forgejo;
    in
    {
      imports = [ self.modules.nixos.service-hardening ];

      options.serve.forgejo = {
        enable = lib.mkEnableOption "the local Forgejo software-forge service";

        domain = lib.mkOption {
          type = lib.types.nonEmptyStr;
          description = "Public domain Forgejo is served under.";
        };

        address = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Local Forgejo HTTP listener address.";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 3000;
          description = "Local Forgejo HTTP listener port.";
        };

        sshPort = lib.mkOption {
          type = lib.types.port;
          default = 22;
          description = ''
            SSH port advertised in clone URLs. Git-over-SSH is served
            through the host's existing OpenSSH daemon (always on its
            real port, e.g. `ssh-host.port`), so only change this when a
            different *external* port is forwarded to it (e.g. NAT
            port-forwarding a non-standard public port to the host's
            internal port 22).
          '';
        };

        dataRoot = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/forgejo";
          description = "Root directory holding Forgejo's state and LFS data.";
        };
      };

      config = lib.mkIf cfg.enable {
        security.apparmor = {
          enable = true;
          policies.serve-forgejo.profile = ''
            profile serve-forgejo flags=(attach_disconnected) {
              ${lib.getExe forgejo.package} rix,
              ${forgejo.package}/bin/.forgejo-wrapped rix,
              ${forgejo.package}/bin/environment-to-ini rix,
              ${lib.getExe pkgs.bashNonInteractive} rix,
              ${lib.getExe pkgs.bash} rix,
              ${pkgs.git}/bin/git rix,
              ${pkgs.git}/libexec/git-core/* rix,
              ${pkgs.coreutils}/bin/* rix,
              ${pkgs.findutils}/bin/* rix,
              ${pkgs.gnugrep}/bin/* rix,
              ${pkgs.gnused}/bin/* rix,
              ${pkgs.gnupg}/bin/* rix,
              ${builtins.storeDir}/*-unit-script-forgejo-pre-start/bin/forgejo-pre-start rix,
              ${builtins.storeDir}/** r,
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              ${forgejo.stateDir}/repositories/**/hooks/** rix,
              ${forgejo.stateDir}/repositories/** l,
              ${cfg.dataRoot}/ rw,
              ${cfg.dataRoot}/** rwk,
              owner /run/forgejo/ rw,
              owner /run/forgejo/** rwk,
              /run/credentials/forgejo.service/** r,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/ssl/** r,
              /etc/localtime r,
              /etc/machine-id r,
              /proc/** r,
              /sys/** r,
              owner /tmp/** rwk,
              /dev/null rw,
              /dev/tty rw,
              /dev/urandom r,
              network inet,
              network inet6,
              network unix,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-forgejo,
            }
          '';
          policies.serve-forgejo-ssh.profile = ''
            profile serve-forgejo-ssh ${lib.getExe forgejo.package} flags=(attach_disconnected) {
              ${lib.getExe forgejo.package} rix,
              ${forgejo.package}/bin/.forgejo-wrapped rix,
              ${lib.getExe pkgs.bash} rix,
              ${lib.getExe pkgs.bashNonInteractive} rix,
              ${pkgs.git}/bin/git rix,
              ${pkgs.git}/libexec/git-core/* rix,
              ${pkgs.coreutils}/bin/* rix,
              ${pkgs.coreutils-full}/bin/coreutils rix,
              ${pkgs.findutils}/bin/* rix,
              ${pkgs.gnugrep}/bin/* rix,
              ${pkgs.gnused}/bin/* rix,
              ${pkgs.gnupg}/bin/* rix,
              ${builtins.storeDir}/** r,
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              ${forgejo.stateDir}/repositories/**/hooks/** rix,
              ${forgejo.stateDir}/repositories/** l,
              ${cfg.dataRoot}/ rw,
              ${cfg.dataRoot}/** rwk,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/ssl/** r,
              /etc/localtime r,
              /etc/machine-id r,
              /proc/** r,
              /sys/** r,
              owner /tmp/** rwk,
              /dev/null rw,
              /dev/tty rw,
              /dev/urandom r,
              network inet,
              network inet6,
              network unix,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-forgejo-ssh,
            }
          '';
        };

        serviceHardening.units.forgejo.exceptions.MemoryDenyWriteExecute = "Forgejo uses PCRE2 JIT.";

        services.forgejo = {
          enable = true;
          stateDir = "${cfg.dataRoot}/state";

          lfs = {
            enable = true;
            contentDir = "${cfg.dataRoot}/lfs";
          };

          settings = {
            DEFAULT = {
              APP_NAME = "「EOT」";
              RUN_MODE = "prod"; # default but make explicit
            };

            server = {
              DOMAIN = cfg.domain;
              ROOT_URL = "https://${cfg.domain}/";
              HTTP_ADDR = cfg.address;
              HTTP_PORT = cfg.port;
              PROTOCOL = "http";
              SSH_PORT = cfg.sshPort;
              LANDING_PAGE = "explore";
            };

            # Caddy will use TLS so session cookies should still be marked secure.
            session.COOKIE_SECURE = true;

            service = {
              # admin-provisioned only; no self-service sign-up.
              DISABLE_REGISTRATION = true;
              REGISTER_EMAIL_CONFIRM = false;
              # licenses to surface
              PREFERRED_LICENSES = "AGPL-3.0, MIT, Apache-2.0";
            };

            repository = {
              DISABLE_STARS = true;
              # allow creating repos via authenticated `git push`
              ENABLE_PUSH_CREATE_USER = true;
              ENABLE_PUSH_CREATE_ORG = true;
              DEFAULT_PRIVATE = "private";
              DEFAULT_PUSH_CREATE_PRIVATE = true;
              # units enabled by default ("mirror" = created via migration)
              DEFAULT_REPO_UNITS = "repo.code, repo.releases, repo.issues";
              DEFAULT_MIRROR_REPO_UNITS = "repo.code, repo.releases";
            };

            security = {
              # Be explicit about never using the web installer.
              INSTALL_LOCK = true;
              # trust X-Forwarded-For client IPs for accurate audit/fail2ban-relevant logging.
              REVERSE_PROXY_TRUSTED_PROXIES = "127.0.0.1/32";
              REVERSE_PROXY_LIMIT = 1;
            };

            # No external OpenID provider is wired up; keep the sign-in
            # surface limited to local accounts.
            openid.ENABLE_OPENID_SIGNIN = false;

            # Automate routine housekeeping (repo GC, deleted-repo archive cleanup, etc.)
            cron.ENABLED = true;
            "cron.git_gc_repos".ENABLED = true;
          };
        };

        # `dataRoot` may live on a network share. Do not make the global
        # tmpfiles boot unit depend on that optional share: only Forgejo's own
        # units wait for it. Hosts own any additional NAS shutdown ordering.
        systemd.services = (lib.genAttrs [ "forgejo-secrets" ] (_: {
          unitConfig.RequiresMountsFor = [ cfg.dataRoot ];
        })) // {
          forgejo = {
            requires = [ "apparmor.service" ];
            after = [ "apparmor.service" ];
            unitConfig = {
              RequiresMountsFor = [ cfg.dataRoot ];
              AssertSecurity = "apparmor";
            };
            serviceConfig.AppArmorProfile = "serve-forgejo";
          };
        };

        # expects REVERSE_PROXY_TRUSTED_PROXIES and and log MODE console.
        # This jail is inert unless fail2ban itself is enabled; mkDefault so
        # a host that also imports server-hardening (which hard-enables it)
        # doesn't conflict, and any other host still gets a working jail.
        services.fail2ban.enable = lib.mkDefault true;
        services.fail2ban.jails.forgejo = {
          filter = {
            Definition = {
              journalmatch = "_SYSTEMD_UNIT=forgejo.service";
              # fmting needed due to ini generator failing indentation
              failregex = lib.concatStringsSep "\n  " [
                "^.*Failed authentication attempt for .* from <HOST>$"
                "^.*invalid credentials from <HOST>$"
                "^.*Attempted access of unknown user .* from <HOST>$"
              ];
              ignoreregex = "";
            };
          };
          settings = {
            enabled = true;
            backend = "systemd";
            maxretry = 10;
            findtime = "10m";
            bantime = "1h";
          };
        };

        # Git-over-SSH authenticates against the `forgejo` system user's
        # own forced-command authorized_keys written/managed by Forgejo
        # itself; wire directly into sshd's AllowUsers: Don't use ssh-host.
        services.openssh.settings.AllowUsers = lib.mkIf hasSshHostAllowUsers [ "forgejo" ];
      };
    };
}
