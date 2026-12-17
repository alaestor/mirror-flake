{ inputs, pkgs, system }:
let
  inherit (inputs) self;
  jellium = inputs.alpkgs.packages.${system}.jellium-desktop;
  check = name: home:
    let
      host = self.nixosConfigurations.${name}.config;
      inherit (host.security.apparmor) enable policies;
      policy = policies.desktop-jellium-desktop or null;
    in
    assert pkgs.lib.assertMsg (builtins.elem jellium home.home.packages)
      "${name}: Jellium is missing from the primary user's home";
    assert pkgs.lib.assertMsg (
      if enable then
        policy != null && policy.state == "enforce"
        && pkgs.lib.hasPrefix "profile desktop-jellium-desktop ${pkgs.lib.getExe jellium} " policy.profile
      else policy == null
    ) "${name}: Jellium confinement must match the installed executable and host AppArmor policy";
    true;
in
assert check "apc" self.homeConfigurations."user@apc".config;
assert check "armatus" self.nixosConfigurations.armatus.config.home-manager.users.user;
pkgs.runCommand "jellium-pairing" { } ''touch "$out"''
