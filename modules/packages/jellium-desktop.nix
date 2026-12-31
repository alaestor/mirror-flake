/**
  Jellium Desktop: an unofficial Jellyfin client built on CEF and mpv.

  The upstream project has no versioned releases.  Pin the revision and its
  CEF SDK explicitly so updates remain reproducible.
*/
{ ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      version = "0-unstable-2026-12-29";
      src = pkgs.fetchFromGitHub {
        owner = "andrewrabert";
        repo = "jellium-desktop";
        rev = "f1c05fde646d9a091ecc47552a4b527958719acc";
        fetchSubmodules = true;
        hash = "sha256-fbT2rLBiFyJMasWZMWSZW5z4xWJ1OWHALWKTg37dZ+o=";
      };

      # Resolve the full SDK version from the vendored bindings at build time.
      cefArchive =
        pkgs.runCommand "jellium-cef-linux64-minimal.tar.bz2"
          {
            nativeBuildInputs = [ pkgs.curl ];
            SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
            outputHashAlgo = "sha256";
            outputHashMode = "flat";
            outputHash = "sha256-wwANHEBdCD7MhgeQihwhGh6gacIIoSneMtH99GI4EIU=";
          }
          ''
            shopt -s nullglob
            bindings=(${jellium.cargoDeps}/source-*/cef-dll-sys-*/src/bindings/x86_64_unknown_linux_gnu.rs)
            if (( ''${#bindings[@]} != 1 )); then
              echo "Expected exactly one set of vendored CEF Linux x86_64 bindings" >&2
              exit 1
            fi
            version=$(sed -nE 's/^pub const CEF_VERSION: .* = b"([^"]+)\\0";$/\1/p' "''${bindings[0]}")
            if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]+\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
              echo "Could not determine CEF SDK version from vendored bindings: $version" >&2
              exit 1
            fi
            curl --fail --location --silent --show-error --retry 3 \
              "https://cef-builds.spotifycdn.com/cef_binary_''${version//+/%2B}_linux64_minimal.tar.bz2" \
              --output "$out"
          '';

      cef = pkgs.runCommand "jellium-cef-sdk" { nativeBuildInputs = [ pkgs.bzip2 ]; } ''
        tar -xf ${cefArchive}
        sdk=(cef_binary_*_linux64_minimal)
        if [[ ''${#sdk[@]} != 1 || ! -d "''${sdk[0]}" ]]; then
          echo "Expected one CEF Linux x86_64 minimal SDK directory" >&2
          exit 1
        fi
        sha1=$(sha1sum ${cefArchive})
        mv "''${sdk[0]}" "$out"
        cd "$out"
        # Cargo uses the full SDK to build the wrapper and the flat layout
        # to link libcef and stage its resources.
        ln -s Release/* Resources/* .
        cat >archive.json <<EOF
        {"type":"minimal","name":"''${sdk[0]}","sha1":"''${sha1%% *}"}
        EOF
      '';

      jelliumMpv = pkgs.mpv-unwrapped.overrideAttrs (old: {
        inherit version;
        src = "${src}/third_party/mpv";
        outputs = [ "out" ];
        patches = [ ];
        postPatch = ''
          patchShebangs TOOLS
        '';
        dontVersionCheck = true;
      });

      cefRuntimeLibraries = with pkgs; [
        alsa-lib
        at-spi2-atk
        atk
        cairo
        cups
        dbus
        expat
        glib
        libGL
        libgbm
        libx11
        libxcb
        libxcomposite
        libxdamage
        libxext
        libxfixes
        libxkbcommon
        libxrandr
        nspr
        nss
        pango
        systemd
      ];

      jellium = pkgs.rustPlatform.buildRustPackage {
        pname = "jellium-desktop";
        inherit version src;

        cargoRoot = "src";
        buildAndTestSubdir = "src";
        cargoHash = "sha256-J5+E9VlU3wUufBFlKtDEP4ctOUSCrKXg+1jF0WZomAQ=";
        cargoBuildFlags = [
          "--bin"
          "jellium-desktop"
        ];
        # Workspace tests try to execute CEF-linked binaries before CEF's
        # runtime library closure is wrapped; the upstream Nix flakes skip them too.
        doCheck = false;

        nativeBuildInputs = [
          pkgs.cmake
          pkgs.ninja
          pkgs.python3
          pkgs.makeWrapper
          pkgs.pkg-config
          pkgs.rustPlatform.bindgenHook
        ];
        # Only cef-dll-sys's build script runs CMake and Ninja.
        dontUseCmakeConfigure = true;
        dontUseNinjaBuild = true;
        dontUseNinjaInstall = true;
        buildInputs = [
          pkgs.aws-lc
          pkgs.ffmpeg
          jelliumMpv
          pkgs.libxcb
          pkgs.libxkbcommon
        ];

        CEF_PATH = cef;
        CEF_RESOURCES_DIR = "${cef}";
        JFN_MPV_INCLUDE_DIR = "${src}/third_party/mpv/include";
        JFN_MPV_LIB_DIR = "${jelliumMpv}/lib";
        JFN_GIT_HASH = builtins.substring 0 7 src.rev;
        JFN_GIT_DIRTY = "0";
        NIX_LDFLAGS = "--allow-shlib-undefined";

        # Validate the actual vendored bindings even with GUI tests disabled.
        preBuild = ''
          LD_LIBRARY_PATH="${lib.makeLibraryPath cefRuntimeLibraries}:$LD_LIBRARY_PATH" python3 <<'PYCEF'
          import ctypes
          import json
          import pathlib
          import re
          import subprocess

          metadata = json.loads(subprocess.check_output([
              "cargo", "metadata", "--offline", "--locked", "--format-version", "1",
              "--manifest-path", "src/Cargo.toml",
          ]))
          package, = [p for p in metadata["packages"] if p["name"] == "cef-dll-sys"]
          bindings = (pathlib.Path(package["manifest_path"]).parent /
                      "src/bindings/x86_64_unknown_linux_gnu.rs").read_text()
          api = int(re.search(r"pub const CEF_API_VERSION_LAST: i32 = (\d+);", bindings)[1])
          required = re.search(r'pub const CEF_VERSION:.*?= b"(.*?)\\0";', bindings)[1]
          header = pathlib.Path("${cef}/include/cef_version.h").read_text()
          bundled = re.search(r'#define CEF_VERSION "(.*?)"', header)[1]
          if required != bundled:
              raise SystemExit(f"CEF SDK mismatch: bindings require {required}, bundled {bundled}")
          cef = ctypes.CDLL("${cef}/libcef.so")
          cef.cef_api_hash.argtypes = [ctypes.c_int, ctypes.c_int]
          cef.cef_api_hash.restype = ctypes.c_char_p
          actual_hash = cef.cef_api_hash(api, 0)
          if not actual_hash:
              raise SystemExit(f"Bundled libcef does not support bindings API {api}")
          hashes = pathlib.Path("${cef}/include/cef_api_versions.h").read_text()
          expected_hash = re.search(
              rf'#elif defined\(OS_LINUX\)\s+#define CEF_API_HASH_{api} "(.*?)"', hashes,
          )[1].encode()
          if actual_hash != expected_hash:
              raise SystemExit(f"Bundled libcef API {api} hash differs from SDK headers")
          print(f"CEF SDK check passed: {bundled}, API {api}")
          PYCEF
        '';

        postInstall = ''
          install -Dm755 \
            target/${pkgs.stdenv.hostPlatform.rust.rustcTarget}/release/jellium-desktop \
            $out/libexec/jellium-desktop/jellium-desktop
          ln -s ${cef}/Release/* ${cef}/Resources/* $out/libexec/jellium-desktop/
          install -Dm644 resources/linux/net.nullsum.JelliumDesktop.desktop \
            $out/share/applications/net.nullsum.JelliumDesktop.desktop
          install -Dm644 resources/linux/net.nullsum.JelliumDesktop.metainfo.xml \
            $out/share/metainfo/net.nullsum.JelliumDesktop.metainfo.xml
          install -Dm644 resources/linux/net.nullsum.JelliumDesktop.svg \
            $out/share/icons/hicolor/scalable/apps/net.nullsum.JelliumDesktop.svg
          makeWrapper $out/libexec/jellium-desktop/jellium-desktop $out/bin/jellium-desktop \
            --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath cefRuntimeLibraries}"
        '';

        passthru = {
          updatePackage = true;
          inherit cefArchive;
          updateCustomDeps = [ "cefArchive" ];
        };

        meta = {
          description = "Unofficial Jellyfin desktop client built on CEF and mpv";
          homepage = "https://github.com/andrewrabert/jellium-desktop";
          license = lib.licenses.gpl2Plus;
          mainProgram = "jellium-desktop";
          platforms = [ "x86_64-linux" ];
        };
      };
    in
    {
      packages.jellium-desktop = jellium;
    };
}
