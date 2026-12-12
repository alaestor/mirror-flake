## discord

Discord via the WebCord client.

## ghostty

Ghostty terminal emulator, enabled by default.

## git

Git, configured with this author's default settings and ignores.

## gpg

GnuPG, configured for smartcard/agent use.

## jellium-desktop

Jellium Desktop, an unofficial Jellyfin client with optional AppArmor confinement.

## librewolf

LibreWolf with managed browser policy, bookmarks, search engines, and uBlock
Origin rules. Add lasting uBlock exceptions to the rule file under `data/`.
The browser retains cookies and site storage on exit so logins can persist.
It also keeps browsing and download history so session restore can reopen
tabs. DRM stays enabled for protected playback.

rixm,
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
owner "${home}/.librewolf/" rw,
owner "${home}/.librewolf/**" rwk,
owner "${home}/.cache/librewolf/" rw,
owner "${home}/.cache/librewolf/**" rwk,
owner "${home}/.config/librewolf/" rw,
owner "${home}/.config/librewolf/**" rwk,
owner "${home}/Downloads/" rw,
owner "${home}/Downloads/**" rwk,
${lib.optionalString (scratch != null) ''
owner "${escapePath scratch}/" rw,
owner "${escapePath scratch}/**" rwk,
''}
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
signal (send, receive) peer=desktop-librewolf,
ptrace (trace, read) peer=desktop-librewolf,
}
'';
};
};

flake.modules.homeManager.librewolf =
{ lib, pkgs, ... }:
let
default-profile-name = "default";
in
{
programs.librewolf = {
enable = lib.mkDefault true;
package = lib.mkDefault (package pkgs);

languagePacks = [ ];

profiles = {
"${default-profile-name}" = {
id = 0;
name = "${default-profile-name}";
isDefault = true;
settings = {
"browser.uiCustomization.state"                         = builtins.replaceStrings ["\n" "  "] ["" ""] (self.data.read "programs/librewolf/firefox/uiCustomizationState.json");
# Ask servers for other formats first. This does not disable WebP decoding.
"image.http.accept"                                     = "image/avif,image/png,image/jpeg,

## mpv

Standalone mpv, wrapped via `inputs.self.wrappers.mpv`.

## nushell

Nushell, this author's default interactive shell.

## ssh

OpenSSH client program defaults, shared across host/user environments.

## vscodium

VSCodium with Cheat Engine Auto Assembler support, enabled by default.

## zed

Zed editor, enabled by default.
