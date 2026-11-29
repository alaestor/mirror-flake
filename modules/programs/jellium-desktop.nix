/** Jellium Desktop, an unofficial Jellyfin client with optional AppArmor confinement. */
{ inputs, ... }:
let
  package = pkgs: inputs.alpkgs.packages.${pkgs.stdenv.hostPlatform.system}.jellium-desktop;
in
{
  flake.modules.nixos.jellium-desktop =
    { config, lib, pkgs, ... }:
    let
      escapePath = path: lib.escape [ "\\" "\"" "*" "?" "[" "]" "{" "}" ] (toString path);
      home = escapePath config.users.users.${config.hostIdentity.primaryUser}.home;
    in
    {
      config = lib.mkIf config.security.apparmor.enable {
        security.apparmor.policies.desktop-jellium-desktop.profile = ''
          profile desktop-jellium-desktop ${lib.getExe (package pkgs)} flags=(attach_disconnected) {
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
            owner "${home}/.config/jellium-desktop/" rw,
            owner "${home}/.config/jellium-desktop/**" rwk,
            owner "${home}/.cache/jellium-desktop/" rw,
            owner "${home}/.cache/jellium-desktop/**" rwk,
            owner "${home}/.local/share/jellium-desktop/" rw,
            owner "${home}/.local/share/jellium-desktop/**" rwk,
            owner "${home}/.config/gtk-3.0/**" r,
            owner "${home}/.config/gtk-4.0/**" r,
            owner "${home}/.config/dconf/**" r,
            owner "${home}/.config/fontconfig/**" r,
            owner "${home}/.local/share/fonts/**" r,
            owner "${home}/.fonts/**" r,
            owner "${home}/.icons/**" r,
            network inet,
            network inet6,
            network unix,
            userns,
            signal (receive) peer=unconfined,
            signal (send, receive) peer=desktop-jellium-desktop,
            ptrace (trace, read) peer=desktop-jellium-desktop,
          }
        '';
      };
    };

  flake.modules.homeManager.jellium-desktop = { pkgs, ... }: {
    home.packages = [ (package pkgs) ];
  };
}
