{ inputs, pkgs, system }:
let
  lib = pkgs.lib;
  droid = lib.evalModules {
    modules = [
      inputs.self.modules.nixOnDroid.standard-terminal
      {
        options.userEnvironment.sharedModules = lib.mkOption {
          type = lib.types.listOf lib.types.deferredModule;
          default = [ ];
        };
      }
    ];
  };
  evaluate = homeManager: packages: modules: homeManager.lib.homeManagerConfiguration {
    pkgs = packages;
    inherit modules;
  };
  identity = {
    home.username = "terminal-fixture";
    home.homeDirectory = "/tmp/terminal-fixture";
    home.stateVersion = "24.11";
    home.sessionVariables.TERMINAL_FIXTURE = "loaded";
  };
  android = evaluate inputs.android-home-manager
    (import inputs.android-nixpkgs { inherit system; })
    (droid.config.userEnvironment.sharedModules ++ [ identity ]);
  desktop = evaluate inputs.unstable-home-manager pkgs [
    inputs.self.modules.homeManager.standard-terminal
    identity
  ];
  tailnetModule = {
    standard-terminal.tailscale.domain = "tailnet.example.test";
  };
  androidTailnet = evaluate inputs.android-home-manager
    (import inputs.android-nixpkgs { inherit system; })
    (droid.config.userEnvironment.sharedModules ++ [ identity tailnetModule ]);
  desktopTailnet = evaluate inputs.unstable-home-manager pkgs [
    inputs.self.modules.homeManager.standard-terminal
    identity
    tailnetModule
  ];
  programs = [ "nushell" "fastfetch" "hyfetch" "carapace" "starship" "zoxide" "atuin" ];
  enabled = config: lib.all (name: config.programs.${name}.enable) programs;
  hasPackage = config: name: lib.any (package: package.name == name) config.home.packages;
  androidConfig = android.config;
  desktopConfig = desktop.config;
  androidTailnetConfig = androidTailnet.config;
  desktopTailnetConfig = desktopTailnet.config;
  shortcut = name: (import (inputs.self.data.path "features/standard-terminal/scripts/${name}.nix") { inherit inputs pkgs; }).package;
  np = (import (inputs.self.data.path "features/standard-terminal/scripts/np.nix") {
    inherit pkgs;
    inputs.unstable-nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.nix-search-cli =
      pkgs.writeShellScriptBin "nix-search" ''
        printf '<%s>\n' "$@"
      '';
  }).package;
  initrd = (import (inputs.self.data.path "features/standard-terminal/scripts/ssh-initrd.nix") {
    inputs.self = {
      data.vars.identities.ssh-initrd.fixture = "ssh-ed25519 fixture-key";
      fleet.lan.reservations.fixture = "192.0.2.12";
      fleet.ports.fixture.ssh-initrd = 2022;
    };
    pkgs = pkgs // {
      openssh = pkgs.writeShellScriptBin "ssh" ''
        exec ${pkgs.openssh}/bin/ssh -G -F none "$@"
      '';
    };
  }).package;
in
assert lib.hasInfix (inputs.self.data.read "features/standard-terminal/find-guard.bash") desktop.config.programs.bash.initExtra;
assert lib.assertMsg (enabled androidConfig && enabled desktopConfig)
  "standard-terminal must enable its shared terminal programs on desktop and Droid";
assert lib.assertMsg (!androidConfig.programs.ghostty.enable && desktopConfig.programs.ghostty.enable)
  "standard-terminal must omit Ghostty only on Droid";
assert lib.assertMsg (androidConfig.programs.nushell.settings.show_banner == false)
  "Droid must receive the shared Nushell configuration";
assert lib.assertMsg desktopConfig.programs.nushell.loadSessionVariables
  "desktop must retain Nushell session-variable loading";
assert lib.assertMsg (lib.all (config: lib.all (hasPackage config) [ "np" "ngc" "pw" "lsblkrm" "gs" "gc" "gca" "gcas" ]) [
  androidConfig
  desktopConfig
]) "standard-terminal must package the terminal shortcuts on desktop and Droid";
assert lib.assertMsg (lib.all (config: lib.all (name: !(hasPackage config name)) [ "ts" "ts-sock" ]) [
  androidConfig
  desktopConfig
]) "standard-terminal must omit ts and ts-sock when tailscale.domain is unset";
assert lib.assertMsg (lib.all (config: lib.all (hasPackage config) [ "ts" "ts-sock" ]) [
  androidTailnetConfig
  desktopTailnetConfig
]) "standard-terminal must package ts and ts-sock on desktop and Droid when tailscale.domain is set";
pkgs.runCommand "standard-terminal-test" {
  nativeBuildInputs = [ androidConfig.programs.nushell.package pkgs.git ] ++ map shortcut [ "gs" "gc" "gca" "gcas" ];
  configFile = androidConfig.home.file."/tmp/terminal-fixture/.config/nushell/config.nu".source;
} ''
  ${np}/bin/np python linter > actual
  printf '%s\n' '<--max-results>' '<10>' '<--channel=unstable>' '<python>' '<linter>' > expected
  diff -u expected actual
  ${np}/bin/np --program python > actual
  printf '%s\n' '<--max-results>' '<10>' '<--channel=unstable>' '<--program>' '<python>' > expected
  diff -u expected actual
  ${np}/bin/np '--query-string=package_programs:(crystal OR irb)' > actual
  printf '%s\n' '<--max-results>' '<10>' '<--channel=unstable>' '<--query-string=package_programs:(crystal OR irb)>' > expected
  diff -u expected actual
  if ${initrd}/bin/ssh-initrd unknown; then exit 1; fi
  if ${initrd}/bin/ssh-initrd fixture extra; then exit 1; fi
  ${initrd}/bin/ssh-initrd fixture > settings
  for setting in 'user root' 'hostname 192.0.2.12' 'port 2022' 'requesttty force' 'stricthostkeychecking true'; do
    grep -Fx "$setting" settings
  done
  grep -Fx '[192.0.2.12]:2022 ssh-ed25519 fixture-key' "$(sed -n 's/^userknownhostsfile //p' settings)"

  export HOME="$TMPDIR/home"
  mkdir -p "$HOME" repo
  cd repo
  git init -q
  git config user.name Test
  git config user.email test@example.test
  echo first > file
  git add file
  if gc; then exit 1; fi
  gc initial message
  test "$(git log -1 --format=%s)" = 'initial message'
  if gca; then exit 1; fi
  gca amended message
  test "$(git log -1 --format=%s)" = 'amended message'
  echo second >> file
  git add file
  gcas
  test "$(git log -1 --format=%s)" = 'amended message'
  test "$(git show HEAD:file)" = "$(printf 'first\nsecond')"
  echo changed >> file
  gs --no-color > summary
  grep -F file summary
  gs --version
  cd ..

  export XDG_CONFIG_HOME="$TMPDIR/config"
  export XDG_CACHE_HOME="$TMPDIR/cache"
  export XDG_DATA_HOME="$TMPDIR/data"
  mkdir -p "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME"
  nu --config "$configFile" --no-history -c '
    if $env.config.show_banner { error make {msg: "shared Nushell settings missing"} }
    if (which ncd | is-empty) { error make {msg: "ncd missing"} }
    if $env.TERMINAL_FIXTURE != "loaded" { error make {msg: "session variables missing"} }
  '
  touch "$out"
''
