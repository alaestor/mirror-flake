"""Mount private LUKS2/ext4 files at /run/luksvault/NAME."""

import argparse
import fcntl
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

ROOT = Path("/run/luksvault")
PREFIX = "luksvault-"


def size_bytes(value):
    match = re.fullmatch(r"([1-9][0-9]{0,9})([MGTP])(?:i?B)?", value, re.I)
    if not match:
        raise argparse.ArgumentTypeError("use a whole binary size such as 512M or 10G")
    size = int(match[1]) * 1024 ** "BKMGTP".index(match[2].upper())
    if not 64 * 1024**2 <= size < 2**63:
        raise argparse.ArgumentTypeError("expected at least 64 MiB and less than 8 EiB")
    return size


def arguments():
    parser = argparse.ArgumentParser(prog="luks", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for command, description in [
        ("create", "allocate a new file, format it, and mount it"),
        ("open", "unlock and mount an existing container"),
    ]:
        sub = commands.add_parser(command, help=description)
        sub.add_argument("file", type=Path)
        if command == "create":
            sub.add_argument("size", type=size_bytes, help="allocated size, e.g. 50G or 512M")
        sub.add_argument("--name", help="mount name (default: filename without .luks)")
    commands.add_parser("ls", help="list open vaults")
    cd = commands.add_parser("cd", help="enter a mounted vault (prints the path outside a configured shell)")
    cd.add_argument("prefix", nargs="?", default="", help="exact name or unique prefix; omit for the only mount")
    close = commands.add_parser("close", help="unmount and lock a vault by name or file")
    close.add_argument("target", metavar="NAME|FILE")
    args = parser.parse_args()
    if args.command in ("create", "open"):
        if args.name is None:
            args.name = args.file.name.removesuffix(".luks")
        if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}", args.name):
            parser.error("use --name with 1–96 letters, digits, dots, underscores or dashes; start with a letter or digit")
    return args


def vaults():
    # Derive the live list from dm-crypt and its loop devices, not a saved catalogue.
    for dm in Path("/sys/block").glob("dm-*"):
        name = (dm / "dm/name").read_text().strip()
        if not name.startswith(PREFIX) or not (dm / "dm/uuid").read_text().startswith("CRYPT-LUKS2-"):
            continue
        for backing in dm.glob("slaves/loop*/loop/backing_file"):
            yield name.removeprefix(PREFIX), Path(backing.read_text().rstrip("\n")), dm


def run(*cmd, **kwargs):
    subprocess.run(cmd, check=True, **kwargs)


def mounted(name, dm):
    point = ROOT / name
    if not point.is_mount():
        return None
    if point.stat().st_dev != (Path("/dev") / dm.name).stat().st_rdev:
        sys.exit(f"luks: unexpected filesystem at {point}")
    return point


def destination(prefix):
    matches = []
    for name, _, dm in vaults():
        if name.lower().startswith(prefix.lower()) and (point := mounted(name, dm)):
            if name == prefix:
                return point
            matches.append(point)
    if not matches:
        sys.exit(f"luks: no mounted vault matches {prefix!r}; check 'luks ls'")
    if len(matches) > 1:
        sys.exit("luks: ambiguous vault; choose from: " + ", ".join(sorted(p.name for p in matches)))
    return matches[0]


def close(target):
    matches = []
    by_file = Path(target).is_file()
    for name, file, dm in vaults():
        if target == name or (by_file and file.is_file() and file.samefile(target)):
            matches.append((name, dm))
    if len(matches) != 1:
        sys.exit("luks: no unique open vault for that name or file; check 'luks ls'")
    name, dm = matches[0]
    point = ROOT / name
    if mounted(name, dm):
        run("umount", point)
    run("cryptsetup", "close", PREFIX + name)
    if point.exists():
        point.rmdir()
    print(f"Locked {name}")


def open_image(path, create, uid, gid):
    # Resolve the caller's path with their permissions, never root's. Pin the
    # opened file across allocation and formatting, even if its name changes.
    os.setegid(gid)
    os.seteuid(uid)
    try:
        if create:
            return os.open(path, os.O_RDWR | os.O_EXCL | os.O_CREAT, 0o600)
        # Inspect without opening devices or FIFOs for I/O.
        handle = os.open(path, os.O_PATH | os.O_NOFOLLOW)
        info = os.fstat(handle)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != uid:
            sys.exit("luks: expected a regular file owned by the caller")
        return os.open(f"/proc/self/fd/{handle}", os.O_RDWR)
    finally:
        os.seteuid(0)
        os.setegid(0)


def mount(args):
    uid = int(os.environ.get("SUDO_UID", os.getuid()))
    gid = int(os.environ.get("SUDO_GID", os.getgid()))
    create = args.command == "create"
    point = ROOT / args.name
    mapper = PREFIX + args.name
    device = Path("/dev/mapper") / mapper
    if os.path.lexists(device):
        sys.exit(f"luks: {mapper} already exists; choose another --name")
    fd = None
    point.mkdir(mode=0o700)
    try:
        fd = open_image(args.file, create, uid, gid)
        image = f"/proc/self/fd/{fd}"
        if subprocess.check_output(["losetup", "--associated", image], pass_fds=(fd,)):
            sys.exit("luks: this file already has a loop device; check 'luks ls'")
        if create:
            print(f"Allocating {args.file} …", flush=True)
            os.posix_fallocate(fd, 0, args.size)
            run("cryptsetup", "luksFormat", "--type", "luks2", "--verify-passphrase",
                image, pass_fds=(fd,))
        print(f"Unlocking {args.file} …", flush=True)
        run("cryptsetup", "open", "--type", "luks2", image, mapper, pass_fds=(fd,))
        try:
            if create:
                run("mkfs.ext4", "-q", "-m", "0", "-E",
                    f"root_owner={uid}:{gid},root_perms=0700", device)
            run("mount", "-t", "ext4", "-o", "nodev,nosuid", device, point)
        except BaseException:
            run("cryptsetup", "close", mapper)
            raise
    except BaseException:
        if not point.is_mount():
            point.rmdir()
        if create and fd is not None:
            print(f"luks: creation incomplete; inspect {args.file} before retrying", file=sys.stderr)
        raise
    print(point)


def main():
    args = arguments()
    if args.command == "ls":
        print("NAME\tMOUNT\tFILE")
        for name, file, dm in sorted(vaults()):
            print(name, mounted(name, dm) or "(unmounted)", file, sep="\t")
        return
    if args.command == "cd":
        print(destination(args.prefix))
        return
    if os.geteuid() != 0:
        os.execv("/run/wrappers/bin/sudo", ["sudo", "--", sys.executable, "-I", __file__, *sys.argv[1:]])
    os.environ["PATH"] = "@binPath@"
    ROOT.mkdir(mode=0o755, exist_ok=True)
    info = ROOT.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid or info.st_mode & 0o022:
        sys.exit(f"luks: expected a root-owned directory without group or public write access: {ROOT}")
    # Serialize collision checks and loop allocation across names.
    try:
        fcntl.flock(os.open(ROOT, os.O_DIRECTORY), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("luks: another vault operation is in progress")
    if args.command == "close":
        close(args.target)
    else:
        mount(args)


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"luks: {error}")
    except KeyboardInterrupt:
        sys.exit(130)
