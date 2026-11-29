/** Standalone mpv, wrapped via `inputs.self.wrappers.mpv`. */
{ inputs, ... }:
let
  package = pkgs: inputs.self.wrappers.mpv.wrap { inherit pkgs; };
in
{
  flake.modules.nixos.mpv =
    { config, lib, pkgs, ... }:
    let
      escapePath = path: lib.escape [ "\\" "\"" "*" "?" "[" "]" "{" "}" ] (toString path);
      home = escapePath config.users.users.${config.hostIdentity.primaryUser}.home;
    in
    {
      options.security.apparmor.desktopProfiles.mpv.mediaRoots = lib.mkOption {
        type = lib.types.listOf lib.types.path;
        default = [ ];
        description = "Additional directories mpv may read recursively.";
      };

      config = lib.mkIf config.security.apparmor.enable {
        security.apparmor.policies.desktop-mpv.profile = ''
          profile desktop-mpv ${lib.getExe (package pkgs)} {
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
            owner "${home}/**" r,
            owner "${home}/.cache/mpv/**" rwk,
            owner "${home}/Pictures/mpv/**" rwk,
            deny "${home}/.ssh/**" r,
            deny "${home}/.gnupg/**" r,
            deny "${home}/.local/share/keyrings/**" r,
            deny "${home}/.config/**" r,
            deny "${home}/.mozilla/**" r,
            deny "${home}/.librewolf/**" r,
            ${lib.concatMapStringsSep "\n" (root: ''
              "${escapePath root}/" r,
              "${escapePath root}/**" r,
            '') config.security.apparmor.desktopProfiles.mpv.mediaRoots}
            network unix,
            deny network inet,
            deny network inet6,
            signal (receive) peer=unconfined,
            signal (send, receive) peer=desktop-mpv,
          }
        '';
      };
    };

  flake.modules.homeManager.mpv =
    { pkgs, lib, ... }:
    {
      home.packages = [ (package pkgs) ];

      # NoDisplay only hides menus; Hidden also removes the MIME handler.
      xdg.dataFile."applications/umpv.desktop".text = ''
        [Desktop Entry]
        Type=Application
        Name=umpv
        Hidden=true
      '';

      xdg.mimeApps = {
        enable = lib.mkDefault true;
        defaultApplications = lib.mkDefault (builtins.listToAttrs (map (name: {
          inherit name;
          value = "mpv.desktop";
        }) [
          "application/mxf"
          "application/sdp"
          "application/smil"
          "application/streamingmedia"
          "application/vnd.apple.mpegurl"
          "application/vnd.ms-asf"
          "application/vnd.rn-realmedia"
          "application/vnd.rn-realmedia-vbr"
          "application/x-cue"
          "application/x-extension-m4a"
          "application/x-extension-mp4"
          "application/x-matroska"
          "application/x-mpegurl"
          "application/x-ogm"
          "application/x-ogm-video"
          "application/x-shorten"
          "application/x-smil"
          "application/x-streamingmedia"
          "video/3gp"
          "video/3gpp"
          "video/3gpp2"
          "video/avi"
          "video/divx"
          "video/dv"
          "video/fli"
          "video/flv"
          "video/mkv"
          "video/mp2t"
          "video/mp4"
          "video/mp4v-es"
          "video/mpeg"
          "video/msvideo"
          "video/ogg"
          "video/quicktime"
          "video/vnd.divx"
          "video/vnd.mpegurl"
          "video/vnd.rn-realvideo"
          "video/webm"
          "video/x-avi"
          "video/x-flc"
          "video/x-flic"
          "video/x-flv"
          "video/x-m4v"
          "video/x-matroska"
          "video/x-mpeg2"
          "video/x-mpeg3"
          "video/x-ms-afs"
          "video/x-ms-asf"
          "video/x-ms-wmv"
          "video/x-ms-wmx"
          "video/x-ms-wvxvideo"
          "video/x-msvideo"
          "video/x-ogm"
          "video/x-ogm+ogg"
          "video/x-theora"
          "video/x-theora+ogg"
        ]));
      };
    };
}
