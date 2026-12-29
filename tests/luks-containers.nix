{ inputs, pkgs, system }:
let
  luks = inputs.self.packages.${system}.luks;
  fixture = inputs.unstable-home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    modules = [
      inputs.self.modules.homeManager.luks-containers
      {
        home.username = "fixture";
        home.homeDirectory = "/home/fixture";
        home.stateVersion = "24.11";
        programs.bash.enable = true;
        programs.nushell.enable = true;
      }
    ];
  };
  bash = pkgs.writeText "luks-init.bash" fixture.config.programs.bash.initExtra;
  nu = pkgs.writeText "luks-init.nu" fixture.config.programs.nushell.extraConfig;
  python = pkgs.python3.withPackages (p: [ p.pexpect ]);
  session = pkgs.writeText "luks-session.py" ''
    import pexpect
    import sys

    child = pexpect.spawn("${luks}/bin/luks", sys.argv[1:], encoding="utf-8", timeout=90)
    child.logfile_read = sys.stdout
    while True:
        match = child.expect([pexpect.EOF, "Type 'yes'", "(?i)passphrase.*?: "])
        if match == 0:
            break
        if match == 1 and sys.argv[-1] == "cancel":
            child.sendline("NO")
            continue
        child.sendline("YES" if match == 1 else "fixture-only passphrase")
    child.close()
    sys.exit(child.exitstatus if child.exitstatus is not None else 1)
  '';
in
pkgs.testers.runNixOSTest {
  name = "luks-containers";
  nodes.machine = {
    virtualisation.memorySize = 3072;
    boot.kernelModules = [ "loop" "dm-crypt" ];
    users.users.fixture = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
    };
    security.sudo.wheelNeedsPassword = false;
    environment.systemPackages = [ luks pkgs.cryptsetup pkgs.nushell ];
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    user = "runuser -u fixture -- "
    cli = user + "${python}/bin/python3 ${session} "
    image = "/home/fixture/assets.luks"
    mount = "/run/luksvault/assets"
    device = "/dev/mapper/luksvault-assets"
    bash = user + "bash -c 'source ${bash}; "
    nu = user + "nu --no-config-file -c 'source ${nu}; "

    with subtest("refuse existing files, non-regular files and path traversal"):
        machine.succeed(user + "touch /home/fixture/keep")
        machine.fail(cli + "create /home/fixture/keep 128M")
        machine.succeed("test ! -s /home/fixture/keep")
        machine.fail(cli + "open /dev/null")
        machine.fail(cli + "create " + image + " 128M --name ../unsafe")
        machine.succeed("test ! -e " + image)

    with subtest("cancelled creation releases the name without deleting the allocated file"):
        machine.fail(cli + "create /home/fixture/partial.luks 64M --name cancel")
        machine.succeed("test -f /home/fixture/partial.luks && test ! -e /run/luksvault/cancel")
        machine.succeed("test ! -e /dev/mapper/luksvault-cancel")

    with subtest("create a caller-owned private filesystem and refuse collisions"):
        machine.succeed(cli + "create " + image + " 128M")
        machine.succeed("cryptsetup isLuks --type luks2 " + image)
        machine.succeed(f"test $(stat -c %U:%a {image}) = fixture:600")
        machine.succeed(f"test $(stat -c %U:%a {mount}) = fixture:700")
        machine.succeed(f"findmnt -M {mount} -t ext4 -O nosuid,nodev")
        machine.succeed(user + f"touch {mount}/marker")
        machine.succeed(user + "luks ls | grep -F " + image)
        machine.fail(cli + "create /home/fixture/other 128M --name assets")
        machine.succeed("test ! -e /home/fixture/other")
        machine.fail(cli + "open " + image + " --name duplicate")
        machine.succeed("test ! -e /run/luksvault/duplicate")

    with subtest("shells enter the sole mount; ambiguous prefixes never select a vault"):
        machine.succeed(bash + "luks cd && test -f marker'")
        machine.succeed(nu + "luks cd; open marker'")
        machine.succeed(cli + "create /home/fixture/extra.luks 64M --name assets2")
        machine.fail(user + "luks cd")
        machine.fail(user + "luks cd ass")
        machine.fail(user + "luks cd missing")
        machine.succeed(bash + "luks cd assets && test -f marker'")
        machine.succeed(nu + "luks cd ASSETS2; pwd' | grep -Fx /run/luksvault/assets2")
        machine.succeed(bash + "before=$PWD; ! luks cd a && test \"$PWD\" = \"$before\"'")
        machine.fail(cli + "close ass")
        machine.succeed(cli + "close assets2")

    with subtest("busy close leaves the mount live; data survives a close and reopen"):
        machine.fail(f"cd {mount} && " + cli + "close assets")
        machine.succeed(f"mountpoint {mount} && test -b {device}")
        machine.succeed(cli + "close " + image)
        machine.succeed(f"test ! -e {device} && test ! -e {mount}")
        machine.succeed(cli + "open " + image + " --name second")
        machine.succeed(user + "test -f /run/luksvault/second/marker")
        machine.succeed(cli + "close second")
        machine.fail(user + "luks cd")
        machine.succeed("test -z \"$(losetup -j " + image + ")\"")
  '';
}
