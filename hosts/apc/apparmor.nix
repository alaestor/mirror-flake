{ config, ... }:
{
  security.apparmor = {
    enable = true;
    desktopProfiles = {
      mpv.mediaRoots = config.nas.mountpoints;
      librewolf.scratchDirectory = "${config.users.users.${config.hostIdentity.primaryUser}.home}/tmp";
    };
  };
}
