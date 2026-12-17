{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.lanser.backups;
  mount = config.nas.services.mountpoint;
  forgejo = config.serve.forgejo.dataRoot;
  repository = "${mount}/backups/lanser";
  capture = pkgs.writeShellApplication {
    name = "lanser-backup-capture";
    runtimeInputs = [
      config.services.postgresql.finalPackage
      pkgs.procps
      pkgs.rsync
      pkgs.systemd
      pkgs.util-linux
    ];
    text = self.data.read "utils/lanser-backup/capture.sh";
  };
  job = {
    after = [ "nas-detach.service" ];
    restartIfChanged = false;
    path = [ pkgs.restic pkgs.util-linux ];
    environment = {
      RESTIC_REPOSITORY = repository;
      RESTIC_PASSWORD_FILE = config.age.secrets.lanser-restic-password.path;
      RESTIC_CACHE_DIR = "/var/cache/lanser-restic/restic";
    };
    unitConfig.RequiresMountsFor = mount;
    serviceConfig = {
      Type = "oneshot";
      UMask = "0077";
      CacheDirectory = "lanser-restic";
      CacheDirectoryMode = "0700";
      TimeoutStartSec = "2h";
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };
  guard = ''
    exec 9>"$CACHE_DIRECTORY/lock"
    flock 9
    if [[ "$(findmnt -n -T "$RESTIC_REPOSITORY" -t nfs,nfs4 -o TARGET)" != ${lib.escapeShellArg mount} ]]; then
      echo "Lanser restic repository is not on the expected NFS mount" >&2
      exit 1
    fi
    restic cat config >/dev/null
  '';
in
{
  options.lanser.backups = {
    enable = lib.mkEnableOption "Lanser's scheduled local-state backups to the NAS";
    retention = lib.genAttrs [ "daily" "weekly" "monthly" ] (
      period:
      lib.mkOption {
        type = lib.types.ints.positive;
        default = { daily = 7; weekly = 4; monthly = 3; }.${period};
        description = "Number of ${period} restic snapshots to retain.";
      }
    );
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.nas.services.enable && !config.nas.services.readonly;
        message = "Lanser restic backups require the writable NAS Services mount.";
      }
      {
        assertion = config.serve.forgejo.enable && lib.hasPrefix "/var/lib/" forgejo;
        message = "Enable recurring Lanser backups only after Forgejo state is local.";
      }
    ];

    age.secrets.lanser-restic-password.file = self.secrets.path "lanser-restic-password.age";

    systemd.services.lanser-backup = job // {
      description = "Back up Lanser local service state";
      script = ''
        ${guard}
        tree="$CACHE_DIRECTORY/tree"
        trap 'rm -rf -- "$tree"' EXIT
        rm -rf -- "$tree"
        install -d -m 0700 "$tree"
        if [[ -z "$(findmnt -n -T ${lib.escapeShellArg forgejo} -t btrfs,ext4,xfs -o TARGET)" ]]; then
          echo "Refusing to back up nonlocal Forgejo state" >&2
          exit 1
        fi
        ${lib.getExe capture} "$tree" ${lib.escapeShellArg forgejo}
        cd "$tree"
        restic backup --host lanser .
      '';
    };

    systemd.services.lanser-backup-retention = job // {
      description = "Expire old Lanser backup snapshots";
      script = ''
        ${guard}
        restic forget --host lanser --keep-daily ${toString cfg.retention.daily} \
          --keep-weekly ${toString cfg.retention.weekly} --keep-monthly ${toString cfg.retention.monthly} \
          --prune --max-repack-size 1G
      '';
    };

    systemd.timers = lib.mapAttrs (_: calendar: {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = calendar;
        Persistent = true;
      };
    }) {
      lanser-backup = "03:15";
      lanser-backup-retention = "Sun 05:30";
    };
  };
}
