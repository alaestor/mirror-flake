{ self, ... }:
{
  # Accept the caller's package set so Android can use its own Python and Git.
  flake.lib.mkGitsummary =
    pkgs:
    pkgs.stdenvNoCC.mkDerivation rec {
      pname = "gitsummary";
      passthru.updatePackage = true;
      version = "3.3.1";

      src = pkgs.fetchFromGitHub {
        owner = "glenreesor";
        repo = "gitsummary";
        tag = version;
        hash = "sha256-UYR5BEVZqenLUnDjDRScHGPzwkcyo1DEGv+MHzQ5hBM=";
      };

      nativeBuildInputs = [ pkgs.makeWrapper ];
      dontBuild = true;
      installPhase = ''
        runHook preInstall
        install -Dm644 gitsummary.py "$out/share/gitsummary/gitsummary.py"
        makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/gitsummary" \
          --add-flags "$out/share/gitsummary/gitsummary.py" \
          --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.git ]}
        runHook postInstall
      '';

      meta = {
        description = "Formatted overview of Git repository status and branches";
        homepage = "https://github.com/glenreesor/gitsummary";
        license = pkgs.lib.licenses.gpl3Only;
        mainProgram = "gitsummary";
        platforms = pkgs.lib.platforms.all;
      };
    };

  perSystem = { pkgs, ... }: {
    packages.gitsummary = self.lib.mkGitsummary pkgs;
  };
}
