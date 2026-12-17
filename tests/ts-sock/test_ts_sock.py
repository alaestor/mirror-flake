import json
import os
import pwd
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

TS_SOCK_REAL = os.environ["TS_SOCK_REAL"]
TS_SOCK_STUB = os.environ["TS_SOCK_STUB"]
TS_SOCK_NO_DOMAIN = os.environ["TS_SOCK_NO_DOMAIN"]
AGENT_DIRECTIVES = os.environ["AGENT_DIRECTIVES"]
CURRENT_USER = pwd.getpwuid(os.getuid()).pw_name
DOMAIN = "tailnet.example.test"


def run(cmd, env=None, input_text=None):
    return subprocess.run(
        cmd,
        env=env,
        input=input_text,
        text=True,
        capture_output=True,
    )


def make_env(home, extra=None):
    env = os.environ.copy()
    env["HOME"] = str(home)
    env["XDG_STATE_HOME"] = str(Path(home) / ".local" / "state")
    if extra:
        env.update(extra)
    return env


def create_stale_socket(path):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.bind(str(path))
    finally:
        sock.close()


def pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def test_stub_unit_cases():
    with tempfile.TemporaryDirectory(prefix="ts-") as tmp:
        home = Path(tmp) / "h"
        log_file = Path(tmp) / "ssh.log"
        env = make_env(home, {"FAKE_SSH_LOG": str(log_file)})

        # Usage and argument validation.
        res = run([TS_SOCK_STUB], env=env)
        assert res.returncode == 2 and "Usage:" in res.stderr, res

        res = run([TS_SOCK_STUB, "--help"], env=env)
        assert res.returncode == 0 and "Usage:" in res.stdout, res

        for bad_args in (
            ["--list", "extra"],
            ["--exit", "extra"],
            ["--unknown"],
            ["bad.other.domain"],
            ["../escape"],
            ["bad_host"],
            ["a@b@c"],
            ["@armatus"],
            ["user@"],
            ["..@armatus"],
            ["-user@armatus"],
        ):
            res = run([TS_SOCK_STUB, *bad_args], env=env)
            assert res.returncode == 2, f"expected rc=2 for {bad_args}: {res}"

        # Empty / missing ~/.ssh behavior for --list and --exit.
        res = run([TS_SOCK_STUB, "--list"], env=env)
        assert res.returncode == 0 and res.stdout == "" and "No active" in res.stderr, res

        res = run([TS_SOCK_STUB, "--exit"], env=env)
        assert res.returncode == 0 and "No tailnet SSH sockets found." in res.stdout, res

        # Refuse to clobber a non-socket file at the target socket path.
        ssh_dir = home / ".ssh"
        ssh_dir.mkdir(parents=True, exist_ok=True)
        blocker = ssh_dir / f"blocker_{CURRENT_USER}.sock"
        blocker.write_text("not a socket\n")
        res = run([TS_SOCK_STUB, "blocker"], env=env)
        assert res.returncode == 1 and "not a socket" in res.stderr, res
        assert blocker.read_text() == "not a socket\n"
        blocker.unlink()

        # Opening a socket creates ~/.ssh/<host>_<user>.sock with short hostname (stripping tailnet domain).
        res = run([TS_SOCK_STUB, f"Armatus.{DOMAIN.upper()}"], env=env)
        assert res.returncode == 0, res
        armatus_sock = ssh_dir / f"armatus_{CURRENT_USER}.sock"
        assert armatus_sock.exists() and stat.S_ISSOCK(armatus_sock.stat().st_mode)
        assert f"Opened socket: {armatus_sock} ({CURRENT_USER}@armatus.{DOMAIN})" in res.stdout, res
        assert "Opening socket:" in res.stderr, res
        assert (ssh_dir.stat().st_mode & 0o777) == 0o700

        # Explicit user and forwarded ssh arguments.
        res = run([TS_SOCK_STUB, "alice@lanser", "-p", "2222", "-i", "/tmp/id"], env=env)
        assert res.returncode == 0, res
        lanser_sock = ssh_dir / "lanser_alice.sock"
        assert lanser_sock.exists() and stat.S_ISSOCK(lanser_sock.stat().st_mode)
        assert f"Opened socket: {lanser_sock} (alice@lanser.{DOMAIN})" in res.stdout, res

        log_entries = [json.loads(line) for line in log_file.read_text().splitlines()]
        open_lanser = [e for e in log_entries if f"alice@lanser.{DOMAIN}" in e["argv"]][-1]["argv"]
        assert "-M" in open_lanser and "-fN" in open_lanser
        assert "-S" in open_lanser and str(lanser_sock) in open_lanser
        assert "-o" in open_lanser and "ControlPersist=no" in open_lanser
        # User args precede keepalive defaults so user overrides win in OpenSSH.
        assert open_lanser.index("-p") < open_lanser.index("ServerAliveInterval=15")

        # Create a stale socket and an unrelated socket file in ~/.ssh.
        stale_sock = ssh_dir / f"ghost_{CURRENT_USER}.sock"
        create_stale_socket(stale_sock)
        unrelated_sock = ssh_dir / "agent-manual.sock"
        create_stale_socket(unrelated_sock)

        # --list reports only active managed sockets and warns about stale ones.
        res = run([TS_SOCK_STUB, "--list"], env=env)
        assert res.returncode == 0, res
        lines = res.stdout.splitlines()
        assert f"{armatus_sock} ({CURRENT_USER}@armatus.{DOMAIN})" in lines, lines
        assert f"{lanser_sock} (alice@lanser.{DOMAIN})" in lines, lines
        assert len(lines) == 2, lines
        assert str(stale_sock) in res.stderr and "stale" in res.stderr, res.stderr
        assert "agent-manual.sock" not in res.stdout and "agent-manual.sock" not in res.stderr

        # Toggle active socket off (even when extra ssh args are recalled from history).
        res = run([TS_SOCK_STUB, "armatus", "-i", "/tmp/id"], env=env)
        assert res.returncode == 0, res
        assert f"Closed socket: {armatus_sock}" in res.stdout, res
        assert not armatus_sock.exists()

        # Toggle stale socket cleans it up without opening a new connection.
        before_count = len(log_file.read_text().splitlines())
        res = run([TS_SOCK_STUB, "ghost"], env=env)
        assert res.returncode == 0, res
        assert f"Removed stale socket: {stale_sock}" in res.stdout, res
        assert not stale_sock.exists()
        after_entries = [json.loads(line) for line in log_file.read_text().splitlines()[before_count:]]
        assert not any("-M" in e["argv"] for e in after_entries), after_entries

        # Failed open propagates ssh exit status and cleans up any dead socket left behind.
        fail_env = make_env(home, {"FAKE_SSH_LOG": str(log_file), "FAKE_SSH_FAIL_OPEN": "255"})
        res = run([TS_SOCK_STUB, "broken"], env=fail_env)
        assert res.returncode == 255, res
        assert "failed to open socket" in res.stderr, res
        assert not (ssh_dir / f"broken_{CURRENT_USER}.sock").exists()

        # Durable --exit: mix of normal active socket, stale socket, stubborn master (ignores -O exit),
        # and unresponsive master (times out -O check).
        stubborn_env = make_env(home, {"FAKE_SSH_LOG": str(log_file), "FAKE_SSH_MODE": "stubborn"})
        res = run([TS_SOCK_STUB, "stubborn"], env=stubborn_env)
        assert res.returncode == 0, res
        stubborn_sock = ssh_dir / f"stubborn_{CURRENT_USER}.sock"
        stubborn_pid = int((ssh_dir / f"stubborn_{CURRENT_USER}.sock.pid").read_text().strip())
        assert pid_alive(stubborn_pid)

        hung_env = make_env(home, {"FAKE_SSH_LOG": str(log_file), "FAKE_SSH_MODE": "hang_check"})
        res = run([TS_SOCK_STUB, "hung"], env=hung_env)
        assert res.returncode == 0, res
        hung_sock = ssh_dir / f"hung_{CURRENT_USER}.sock"
        hung_pid = int((ssh_dir / f"hung_{CURRENT_USER}.sock.pid").read_text().strip())

        stale2 = ssh_dir / "dead_bob.sock"
        create_stale_socket(stale2)

        try:
            res = run([TS_SOCK_STUB, "--exit"], env=env)
            assert res.returncode == 0, res
            assert f"Closed socket: {lanser_sock}" in res.stdout, res
            assert f"Closed socket (forced): {stubborn_sock}" in res.stdout, res
            assert f"Removed unresponsive socket: {hung_sock}" in res.stdout, res
            assert f"Removed stale socket: {stale2}" in res.stdout, res
            assert not lanser_sock.exists()
            assert not stubborn_sock.exists()
            assert not hung_sock.exists()
            assert not stale2.exists()
            assert not pid_alive(stubborn_pid)
            # Unrelated sockets must remain untouched.
            assert unrelated_sock.exists()
        finally:
            if pid_alive(hung_pid):
                os.kill(hung_pid, signal.SIGKILL)

        # tailnetDomain = null mode: --list / --exit work, opening fails cleanly.
        res = run([TS_SOCK_NO_DOMAIN, "armatus"], env=env)
        assert res.returncode == 2 and "no tailnet domain configured" in res.stderr, res
        res = run([TS_SOCK_NO_DOMAIN, "--list"], env=env)
        assert res.returncode == 0 and res.stdout == "", res


def test_directive_integration():
    with tempfile.TemporaryDirectory(prefix="tsdir-") as tmp:
        home = Path(tmp) / "h"
        bin_dir = Path(tmp) / "bin"
        bin_dir.mkdir(parents=True)
        shutil.copy2(TS_SOCK_STUB, bin_dir / "ts-sock")
        log_file = Path(tmp) / "ssh.log"
        env = make_env(home, {
            "FAKE_SSH_LOG": str(log_file),
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
        })

        # Catalogue includes ts.
        catalogue = json.loads(run([AGENT_DIRECTIVES, "list", "--json"], env=env).stdout)
        ts_entries = [item for item in catalogue if item["name"] == "ts"]
        assert len(ts_entries) == 1 and ts_entries[0]["kind"] == "script", catalogue

        # Rejects arguments.
        res = run([AGENT_DIRECTIVES, "run", "ts", "extra"], env=env)
        assert res.returncode == 2 and "ts takes no arguments" in res.stderr, res

        # Fails with actionable guidance when no active sockets exist.
        res = run([AGENT_DIRECTIVES, "run", "ts"], env=env)
        assert res.returncode == 1 and "ts-sock [user@]<host>" in res.stderr, res
        res = run([AGENT_DIRECTIVES, "run", "ts"], env={**env, "AGENT_VM_GUEST": "1"})
        assert res.returncode == 1 and "ts-sock --vm [user@]<host>" in res.stderr, res

        hook_empty = run(
            [AGENT_DIRECTIVES, "hook", "codex"],
            env=env,
            input_text=json.dumps({"hook_event_name": "UserPromptSubmit", "prompt": "^^ts"}),
        )
        assert hook_empty.returncode == 2 and "ts-sock [user@]<host>" in hook_empty.stderr, hook_empty

        # Open two sockets + create one stale socket.
        assert run([TS_SOCK_STUB, "armatus"], env=env).returncode == 0
        assert run([TS_SOCK_STUB, "lanser"], env=env).returncode == 0
        stale = home / ".ssh" / f"old_{CURRENT_USER}.sock"
        create_stale_socket(stale)

        try:
            # Terminal run injects socket paths, targets, and reuse instructions.
            direct = run([AGENT_DIRECTIVES, "run", "ts"], env=env)
            assert direct.returncode == 0, direct
            assert f"armatus_{CURRENT_USER}.sock ({CURRENT_USER}@armatus.{DOMAIN})" in direct.stdout, direct.stdout
            assert f"lanser_{CURRENT_USER}.sock ({CURRENT_USER}@lanser.{DOMAIN})" in direct.stdout, direct.stdout
            assert "ControlMaster" in direct.stdout and "BatchMode=yes" in direct.stdout, direct.stdout
            assert "Loaded 2 active tailnet SSH socket(s)." in direct.stderr, direct.stderr
            assert str(stale) in direct.stderr, direct.stderr

            # Codex hook wraps stdout into additionalContext and keeps receipt concise in systemMessage.
            hook = run(
                [AGENT_DIRECTIVES, "hook", "codex"],
                env=env,
                input_text=json.dumps({"hook_event_name": "UserPromptSubmit", "prompt": "^^ts check logs"}),
            )
            assert hook.returncode == 0, hook
            payload = json.loads(hook.stdout)
            ctx = payload["hookSpecificOutput"]["additionalContext"]
            msg = payload["systemMessage"]
            assert f"armatus_{CURRENT_USER}.sock" in ctx
            assert f"lanser_{CURRENT_USER}.sock" in ctx
            assert "Loaded 2 active tailnet SSH socket(s)." in msg
            assert "BatchMode=yes" not in msg
        finally:
            run([TS_SOCK_STUB, "--exit"], env=env)


def test_real_openssh_loopback():
    with tempfile.TemporaryDirectory(prefix="tsreal-") as tmp:
        tmp_path = Path(tmp)
        home = tmp_path / "h"
        home.mkdir(mode=0o700)
        sshd_dir = tmp_path / "sshd"
        sshd_dir.mkdir(mode=0o700)

        host_key = sshd_dir / "host_ed25519"
        client_key = sshd_dir / "client_ed25519"
        auth_keys = sshd_dir / "authorized_keys"
        subprocess.run(["ssh-keygen", "-q", "-N", "", "-t", "ed25519", "-f", str(host_key)], check=True)
        subprocess.run(["ssh-keygen", "-q", "-N", "", "-t", "ed25519", "-f", str(client_key)], check=True)
        auth_keys.write_text((client_key.with_suffix(".pub")).read_text())
        auth_keys.chmod(0o600)

        # Find an unused loopback port.
        probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()

        sshd_config = sshd_dir / "sshd_config"
        sshd_config.write_text(
            "\n".join([
                f"Port {port}",
                "ListenAddress 127.0.0.1",
                f"HostKey {host_key}",
                f"AuthorizedKeysFile {auth_keys}",
                "PidFile none",
                "StrictModes no",
                "PasswordAuthentication no",
                "KbdInteractiveAuthentication no",
                "PubkeyAuthentication yes",
                "UsePAM no",
                "PerSourcePenalties no",
                "LogLevel VERBOSE",
            ]) + "\n"
        )

        # In the Nix build sandbox, nixbld's /etc/passwd shell is /noshell, which sshd rejects.
        # Use nss_wrapper for the test sshd so the current uid resolves to a valid shell.
        uid = os.getuid()
        gid = os.getgid()
        passwd_file = sshd_dir / "passwd"
        group_file = sshd_dir / "group"
        passwd_file.write_text(f"{CURRENT_USER}:x:{uid}:{gid}:test:{home}:{shutil.which('sh')}\n")
        group_file.write_text(f"users:x:{gid}:{CURRENT_USER}\n")

        sshd_env = os.environ.copy()
        sshd_env["LD_PRELOAD"] = os.environ["NSS_WRAPPER_LIB"]
        sshd_env["NSS_WRAPPER_PASSWD"] = str(passwd_file)
        sshd_env["NSS_WRAPPER_GROUP"] = str(group_file)

        sshd_bin = shutil.which("sshd")
        assert sshd_bin, "sshd not found on PATH"
        sshd_proc = subprocess.Popen(
            [sshd_bin, "-D", "-e", "-f", str(sshd_config)],
            env=sshd_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        # Wait for sshd to accept TCP connections.
        deadline = time.monotonic() + 10
        ready = False
        while time.monotonic() < deadline:
            if sshd_proc.poll() is not None:
                _, err = sshd_proc.communicate()
                raise AssertionError(f"sshd exited early: {err}")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                    ready = True
                    break
            except OSError:
                time.sleep(0.05)
        assert ready, "sshd did not become ready"

        env = make_env(home)
        ssh_opts = [
            "-o", "HostName=127.0.0.1",
            "-p", str(port),
            "-i", str(client_key),
            "-o", "IdentitiesOnly=yes",
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
        ]

        try:
            # Open real ControlMaster socket via ts-sock.
            res = run([TS_SOCK_REAL, "armatus", *ssh_opts], env=env)
            if res.returncode != 0:
                sshd_proc.terminate()
                _, sshd_err = sshd_proc.communicate(timeout=5)
                raise AssertionError(f"ts-sock failed: {res}\nsshd stderr:\n{sshd_err}")
            armatus_sock = home / ".ssh" / f"armatus_{CURRENT_USER}.sock"
            assert armatus_sock.exists() and stat.S_ISSOCK(armatus_sock.stat().st_mode)
            assert f"Opened socket: {armatus_sock}" in res.stdout, res

            # --list reports it as active.
            listed = run([TS_SOCK_REAL, "--list"], env=env)
            assert listed.returncode == 0, listed
            assert f"{armatus_sock} ({CURRENT_USER}@armatus.{DOMAIN})" in listed.stdout, listed

            # Directive works end-to-end against real ControlMaster socket without ts-sock on PATH (fallback).
            clean_env = make_env(home)
            directive_out = run([AGENT_DIRECTIVES, "run", "ts"], env=clean_env)
            assert directive_out.returncode == 0, directive_out
            assert str(armatus_sock) in directive_out.stdout, directive_out

            # Reuse socket with the documented agent invocation (without passing -i or HostName!).
            mux = run(
                [
                    "ssh", "-S", str(armatus_sock),
                    "-o", "ControlMaster=no", "-o", "BatchMode=yes",
                    f"{CURRENT_USER}@armatus.{DOMAIN}", "--", "echo", "hello-mux",
                ],
                env=env,
            )
            assert mux.returncode == 0 and mux.stdout.strip() == "hello-mux", mux

            # Toggle armatus closed cleanly.
            closed = run([TS_SOCK_REAL, "armatus"], env=env)
            assert closed.returncode == 0 and f"Closed socket: {armatus_sock}" in closed.stdout, closed
            assert not armatus_sock.exists()

            # Open another real socket, kill sshd (simulating remote host down), then verify --exit succeeds!
            res = run([TS_SOCK_REAL, "lanser", *ssh_opts], env=env)
            assert res.returncode == 0, res
            lanser_sock = home / ".ssh" / f"lanser_{CURRENT_USER}.sock"
            assert lanser_sock.exists()

            sshd_proc.kill()
            sshd_proc.wait(timeout=5)

            exit_res = run([TS_SOCK_REAL, "--exit"], env=env)
            assert exit_res.returncode == 0, exit_res
            assert not lanser_sock.exists()
        finally:
            run([TS_SOCK_REAL, "--exit"], env=env)
            if sshd_proc.poll() is None:
                sshd_proc.kill()
                sshd_proc.wait(timeout=5)


if __name__ == "__main__":
    test_stub_unit_cases()
    test_directive_integration()
    test_real_openssh_loopback()
    print("all ts-sock tests passed")
