/**
  Install `luks` for file-backed LUKS2/ext4 containers on a NixOS desktop.
  Run `luks create ~/assets.luks 50G` to create and mount a new private volume
  at `/run/luksvault/assets`. Use `luks ls`, `luks close assets`, and
  `luks open ~/assets.luks` for subsequent sessions. Supply `--name NAME`
  on create or open to disambiguate filenames. In Bash and Nushell, `luks cd`
  enters the sole mount; `luks cd a` selects the exact name or a unique prefix.
  Leave the mount before closing it. The mount root is host-local;
  this feature does not add guest shares, boot-time unlocks, or sudo rules.
*/
{ self, ... }:
{
  perSystem = { pkgs, lib, ... }: {
    packages.luks = pkgs.writeShellApplication {
      name = "luks";
      text = ''
        exec ${pkgs.python3}/bin/python3 -I ${pkgs.replaceVars (self.data.path "features/luks-containers/luks.py") {
          binPath = lib.makeBinPath (with pkgs; [ cryptsetup e2fsprogs util-linux coreutils ]);
        }} "$@"
      '';
    };
  };

  flake.modules.homeManager.luks-containers = { config, lib, pkgs, ... }: {
    home.packages = [ self.packages.${pkgs.stdenv.hostPlatform.system}.luks ];

    programs.bash.initExtra = lib.mkIf config.programs.bash.enable (lib.mkAfter ''
      luks() {
        if [[ ''${1-} == cd && ''${2-} != -* ]]; then
          local target
          target="$(command luks "$@")" || return
          builtin cd -- "$target"
        else
          command luks "$@"
        fi
      }
    '');
    programs.nushell.extraConfig = lib.mkIf config.programs.nushell.enable (lib.mkAfter ''
      def --env "luks cd" [prefix?: string] {
        let target = (^luks cd ($prefix | default "") | complete)
        if $target.exit_code != 0 {
          error make {msg: ($target.stderr | str trim)}
        }
        cd ($target.stdout | str trim)
      }
    '');
  };
}
