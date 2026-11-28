{ inputs, nasRoots }:
{ lib, pkgs, ... }:
let
  mpv = inputs.self.wrappers.mpv.wrap { inherit pkgs; };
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
        '') nasRoots}
        network unix,
        deny network inet,
        deny network inet6,
        signal (receive) peer=unconfined,
        signal (send, receive) peer=apc-mpv,
      }
    '';
  };
}
