{ config, ... }:
{
  security.apparmor = {
    enable = true;
    desktopProfiles = {
      mpv.mediaRoots = [ "/mnt" "/run/media" ];
      librewolf.scratchDirectory = "${config.users.users.${config.hostIdentity.primaryUser}.home}/tmp";
    };
  };
}
