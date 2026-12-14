import json
import os
import socket
import subprocess
import sys
import time

argv = sys.argv[1:]
log_path = os.environ.get("FAKE_SSH_LOG")
if log_path:
    with open(log_path, "a") as handle:
        handle.write(json.dumps({"argv": argv}) + "\n")


def get_opt(flag):
    for i, arg in enumerate(argv):
        if arg == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


sock_path = get_opt("-S")
ctl_cmd = get_opt("-O")

if ctl_cmd:
    if not sock_path:
        sys.stderr.write("missing -S\n")
        sys.exit(255)
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        client.connect(sock_path)
        client.sendall((ctl_cmd + "\n").encode())
        reply = client.recv(1024).decode()
    except OSError as exc:
        sys.stderr.write(f"Control socket connect({sock_path}): {exc.strerror}\r\n")
        sys.exit(255)
    finally:
        client.close()
    if reply.startswith("OK "):
        sys.stderr.write(reply[3:] + "\r\n")
        sys.exit(0)
    sys.stderr.write(reply + "\r\n")
    sys.exit(255)

if "-M" in argv and sock_path:
    fail_code = os.environ.get("FAKE_SSH_FAIL_OPEN")
    if fail_code:
        # Leave a stale socket behind to ensure ts-sock cleans up on failure.
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.bind(sock_path)
        s.close()
        sys.stderr.write("fake ssh open failure\n")
        sys.exit(int(fail_code))

    mode = os.environ.get("FAKE_SSH_MODE", "normal")
    daemon_code = """
import os, signal, socket, sys, time
sock_path, mode = sys.argv[1], sys.argv[2]
if os.path.exists(sock_path):
    os.unlink(sock_path)
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sock_path)
srv.listen(5)
with open(sock_path + ".pid", "w") as handle:
    handle.write(str(os.getpid()))
def cleanup(*_):
    try:
        os.unlink(sock_path)
    except OSError:
        pass
    sys.exit(0)
if mode != "stubborn":
    signal.signal(signal.SIGTERM, cleanup)
else:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
while True:
    conn, _ = srv.accept()
    cmd = conn.recv(64).decode().strip()
    if cmd == "check":
        if mode == "hang_check":
            time.sleep(30)
            conn.close()
            continue
        conn.sendall(f"OK Master running (pid={os.getpid()})".encode())
        conn.close()
    elif cmd == "exit":
        if mode == "stubborn":
            conn.sendall(b"OK Exit request sent.")
            conn.close()
            continue
        conn.sendall(b"OK Exit request sent.")
        conn.close()
        cleanup()
    else:
        conn.sendall(b"ERR unknown")
        conn.close()
"""
    proc = subprocess.Popen(
        [sys.executable, "-c", daemon_code, sock_path, mode],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if os.path.exists(sock_path) and os.path.exists(sock_path + ".pid"):
            sys.exit(0)
        if proc.poll() is not None:
            sys.exit(1)
        time.sleep(0.02)
    sys.exit(1)

sys.stderr.write("unexpected fake ssh invocation\n")
sys.exit(255)
