{ inputs }:
{ config, lib, pkgs, ... }:
let
  mpv = inputs.self.wrappers.mpv.wrap { inherit pkgs; };
  librewolf = pkgs.librewolf;
  jellium = inputs.alpkgs.packages.${pkgs.stdenv.hostPlatform.system}.jellium-desktop;
in
{
  security.apparmor = {
    enable = true;
    policies.apc-mpv.profile = ''
      profile apc-mpv ${lib.getExe mpv} {
        ${builtins.storeDir}/** rixm,
        /etc/** r,
        /proc/** r,
        /sys/** r,
        /dev/null rw,
        /dev/urandom r,
        /dev/dri/ r,
        /dev/dri/** rw,
        /dev/snd/** rw,
        owner /dev/shm/** rw,
        owner /run/user/** rwk,
        owner /tmp/** r,
        owner /home/user/** r,
        owner /home/user/.cache/mpv/** rwk,
        owner /home/user/Pictures/mpv/** rwk,
        deny /home/user/.ssh/** r,
        deny /home/user/.gnupg/** r,
        deny /home/user/.local/share/keyrings/** r,
        deny /home/user/.config/** r,
        deny /home/user/.mozilla/** r,
        deny /home/user/.librewolf/** r,
        ${lib.concatMapStringsSep "\n" (root: ''
          ${root}/ r,
          ${root}/** r,
        '') (config.nas.mountpoints or [ ])}
        network unix,
        deny network inet,
        deny network inet6,
        signal (receive) peer=unconfined,
        signal (send, receive) peer=apc-mpv,
      }
    '';
    policies.apc-librewolf.profile = ''
      profile apc-librewolf ${lib.getExe librewolf} flags=(attach_disconnected) {
        ${builtins.storeDir}/** rixm,
        /etc/** r,
        /proc/** r,
        /sys/** r,
        /run/dbus/system_bus_socket rw,
        /run/nscd/socket rw,
        /run/udev/data/** r,
        /dev/null rw,
        /dev/zero r,
        /dev/random r,
        /dev/urandom r,
        /dev/dri/** rw,
        /dev/snd/** rw,
        owner /dev/shm/** rwk,
        owner /run/user/** rwk,
        owner /tmp/** rwk,
        owner /home/user/.librewolf/ rw,
        owner /home/user/.librewolf/** rwk,
        owner /home/user/.cache/librewolf/ rw,
        owner /home/user/.cache/librewolf/** rwk,
        owner /home/user/.config/librewolf/ rw,
        owner /home/user/.config/librewolf/** rwk,
        owner /home/user/Downloads/ rw,
        owner /home/user/Downloads/** rwk,
        owner /home/user/tmp/ rw,
        owner /home/user/tmp/** rwk,
        owner /home/user/.config/gtk-3.0/** r,
        owner /home/user/.config/gtk-4.0/** r,
        owner /home/user/.config/dconf/** r,
        owner /home/user/.config/fontconfig/** r,
        owner /home/user/.local/share/fonts/** r,
        owner /home/user/.fonts/** r,
        owner /home/user/.icons/** r,
        network inet,
        network inet6,
        network unix,
        userns,
        signal (receive) peer=unconfined,
        signal (send, receive) peer=apc-librewolf,
        ptrace (trace, read) peer=apc-librewolf,
      }
    '';
    policies.apc-jellium.profile = ''
      profile apc-jellium ${lib.getExe jellium} flags=(attach_disconnected) {
        ${builtins.storeDir}/** rixm,
        /etc/** r,
        /proc/ r,
        /proc/** r,
        /sys/** r,
        /run/dbus/system_bus_socket rw,
        /run/nscd/socket rw,
        /run/udev/data/** r,
        /dev/null rw,
        /dev/zero r,
        /dev/random r,
        /dev/urandom r,
        /dev/dri/ r,
        /dev/dri/** rw,
        /dev/snd/** rw,
        owner /dev/shm/** rwk,
        owner /run/user/** rwk,
        owner /tmp/** rwk,
        /tmp/.X11-unix/** rw,
        owner /home/user/.config/jellium-desktop/ rw,
        owner /home/user/.config/jellium-desktop/** rwk,
        owner /home/user/.cache/jellium-desktop/ rw,
        owner /home/user/.cache/jellium-desktop/** rwk,
        owner /home/user/.local/share/jellium-desktop/ rw,
        owner /home/user/.local/share/jellium-desktop/** rwk,
        owner /home/user/.config/gtk-3.0/** r,
        owner /home/user/.config/gtk-4.0/** r,
        owner /home/user/.config/dconf/** r,
        owner /home/user/.config/fontconfig/** r,
        owner /home/user/.local/share/fonts/** r,
        owner /home/user/.fonts/** r,
        owner /home/user/.icons/** r,
        network inet,
        network inet6,
        network unix,
        userns,
        signal (receive) peer=unconfined,
        signal (send, receive) peer=apc-jellium,
        ptrace (trace, read) peer=apc-jellium,
      }
    '';
  };
}
