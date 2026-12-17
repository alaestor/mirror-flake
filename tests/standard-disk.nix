{ inputs, pkgs, system }:
let
  inherit (inputs.self.modules) nixos;
  mkFixture = enable: (inputs.nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      nixos.host-identity
      nixos.standard-disk
      nixos.ssh-host
      nixos.agenix-host-identity
      {
        hostIdentity = {
          name = "fixture";
          description = "Root rotation check";
          primaryUser = "root";
          stateVersion = "26.11";
        };
        system.stateVersion = "26.11";
        boot.loader.systemd-boot.enable = true;
        standard-disk = {
          device = "/dev/vdb";
          impermanence = {
            inherit enable;
            persist-mountpoint = "/state";
          };
        };
        ssh-host.initrd.enable = true;
      }
    ];
  }).config;
  fixture = mkFixture true;
  disabled = mkFixture false;
  reset = fixture.boot.initrd.systemd.services.reset-root;
  ssh = fixture.ssh-host;
  roots = pkgs.writeShellApplication {
    name = "roots";
    runtimeInputs = with pkgs; [ btrfs-progs util-linux coreutils ];
    text = inputs.self.data.read "features/standard-disk/roots.sh";
  };
in
assert !(disabled.fileSystems ? "/state");
assert !(disabled.boot.initrd.systemd.services ? reset-root);
assert !(disabled.systemd.timers ? prune-roots);
assert disabled.ssh-host.hostKeyPath == "/etc/ssh/ssh_host_ed25519_key_fixture";
# Force the full system assertions, including options removed by nixpkgs.
assert builtins.isString fixture.system.build.toplevel.drvPath;
assert builtins.elem "sysroot.mount" reset.requiredBy && builtins.elem "sysroot.mount" reset.before;
assert fixture.fileSystems."/state".neededForBoot;
assert ssh.hostKeyPath == "/state/keys/ssh_host_ed25519_key_fixture";
assert fixture.age.identityPaths == [ ssh.hostKeyPath ];
assert !fixture.services.openssh.generateHostKeys;
assert fixture.standard-disk.impermanence.persist.files == [ "/etc/machine-id" ];
assert ssh.initrd.hostKeyPath == "/state/keys/ssh_host_ed25519_key_fixture_initrd";
assert fixture.boot.initrd.secrets.${ssh.initrd.hostKeyPath} == ssh.initrd.hostKeyPath;
pkgs.testers.runNixOSTest {
  name = "standard-disk";
  nodes.machine = {
    virtualisation.emptyDiskImages = [ 512 ];
    environment.systemPackages = [ pkgs.btrfs-progs roots ];
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkfs.btrfs /dev/vdb; mkdir /top; mount -o subvolid=5 /dev/vdb /top")
    for name in ["root", "nix", "persist"]:
        machine.succeed(f"btrfs subvolume create /top/{name}")

    def run(cmd):
        return machine.succeed("cd /top && " + cmd).strip()

    rotate = "roots rotate /dev/vdb 30"
    prune = "roots prune /dev/vdb 30"
    with subtest("invalid layout cannot replace the live root"):
        run("touch root/marker old_roots persist/marker")
        machine.fail(rotate)
        run("test -f root/marker && rm old_roots && mkdir old_roots")
        first = run("btrfs inspect-internal rootid root")
        slot = f"old_roots/pending-{first}"
        run(f"btrfs subvolume create {slot} && touch {slot}/.hidden")
        machine.fail(rotate)
        run(f"test -f root/marker && rm {slot}/.hidden")

    with subtest("resume a prepared exchange and preserve nested data despite stale root mtime"):
        run("btrfs subvolume create root/nested && touch -d '60 days ago' root && touch root/nested/recent")
        run(rotate)
        run(f"test -e {slot}/nested/recent && test ! -e root/marker && test -e persist/marker")
        run("touch root/second")
        run(rotate)
        run("touch root/third")
        run(rotate)

    with subtest("same sweep, separate archives, no immediate expiry"):
        run("mkdir old_roots/legacy")
        run(prune)
        run(prune)
        assert len(run("ls -d old_roots/[0-9]*-*").splitlines()) == 3
        run(f"test -f old_roots/*-{first}/nested/recent")

    with subtest("prune expired subvolumes recursively but protect the newest two"):
        run('for path in old_roots/[0-9]*-*; do mv "$path" "old_roots/1000000000-''${path##*-}"; done')
        run(prune)
        run(f"test ! -e old_roots/1000000000-{first} && test -d old_roots/legacy")
        run("test -f old_roots/*/second && test -f old_roots/*/third")

    with subtest("null discards only roots explicitly retired without retention"):
        run("roots rotate /dev/vdb null")
        run("roots prune /dev/vdb null")
        run("test -f old_roots/*/second && ! ls old_roots/discard-*")
  '';
}
