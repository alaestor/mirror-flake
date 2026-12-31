{ ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      python = pkgs.python3Packages;

      # Freehand requires the 1.x SDK's API-key authentication. Match uv.lock.
      anthropic = python.anthropic.overridePythonAttrs (old: rec {
        version = "1.13.0";
        src = old.src.override {
          tag = "v${version}";
          hash = "sha256-slAzRfL6v31R59mCo3ta4Gixws0aIyykE0LJgQ96vws=";
        };
      });
    in
    {
      packages.freehand = python.buildPythonApplication (finalAttrs: {
        pname = "freehand-ai";
        passthru.updatePackage = true;
        version = "0.2.1";
        pyproject = true;

        src = pkgs.fetchFromGitHub {
          owner = "microsoft";
          repo = "FreeHand";
          tag = "v${finalAttrs.version}";
          hash = "sha256-n+oRhY0WNkGKYyriPGnq0i6Kh4jJxECVYbnAVgxsaRc=";
        };

        build-system = [ python.setuptools ];
        dependencies = [
          anthropic
          python.pillow
          python.prompt-toolkit
          python.rich
        ];

        makeWrapperArgs = [
          "--set"
          "FREEHAND_NO_UPDATE_CHECK"
          "1"
          "--suffix"
          "PATH"
          ":"
          "${lib.makeBinPath [
            pkgs.bashInteractive
            pkgs.gitMinimal
          ]}"
        ];

        nativeCheckInputs = [ python.pytestCheckHook ];
        pytestFlags = [
          "tests/test_anthropic_images.py"
          "tests/test_model_icons.py"
          "tests/test_model_metadata.py"
          "tests/test_runtime.py"
        ];

        meta = {
          description = "AI agent harness with a single Bash tool and model-managed context";
          homepage = "https://github.com/microsoft/FreeHand";
          license = lib.licenses.mit;
          mainProgram = "freehand";
          platforms = lib.platforms.unix;
        };
      });
    };
}
