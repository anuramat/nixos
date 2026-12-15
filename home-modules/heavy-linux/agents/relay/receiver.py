# host side of a relay; one instance per connection (systemd Accept=yes):
# logs the call, runs the handler on the caller's stdio, stops it once the
# caller hangs up, and passes its exit status back
import contextlib
import hashlib
import os
import select
import socket
import struct
import subprocess
import sys
import time

sock = socket.socket(fileno=0)


def caller(pid):
    # the name and the pid of its sandbox, found by the argv0 that sandbox.nix
    # gives bwrap, see ../sessions: the outermost one, as bwrap forks a copy
    # of itself
    found = "unsandboxed", pid
    while pid:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            argv0 = f.read().split(b"\0")[0].decode()
        if argv0.startswith("agent-sandbox:"):
            found = argv0.removeprefix("agent-sandbox:"), pid
        with open(f"/proc/{pid}/stat") as f:
            pid = int(f.read().rsplit(")", 1)[1].split()[1])
    return found


def session(pid):
    # the id of the session in that sandbox, if it has one, see ../sessions
    path = f"{os.environ['XDG_RUNTIME_DIR']}/agent-sessions/{pid}/id"
    with contextlib.suppress(OSError), open(path, "rb") as f:
        if own := f.read():
            return hashlib.sha256(own).hexdigest()[:4]
    return ""


creds = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
who, pid = caller(struct.unpack("3i", creds)[0])
sid = session(pid)
data, fds, _, _ = socket.recv_fds(sock, 65536, 3)
while chunk := sock.recv(65536):
    data += chunk
cwd, *args = os.fsdecode(data).split("\0")
print(who, sid or "-", repr(cwd), repr(args), file=sys.stderr)
started = time.monotonic()
env = {
    "RELAY_CALLER": who,
    "RELAY_PID": str(pid),
    "RELAY_SESSION": sid,
    "RELAY_CWD": cwd,
}
handler = subprocess.Popen(
    [*sys.argv[1:], *args],
    stdin=fds[0],
    stdout=fds[1],
    stderr=fds[2],
    env=os.environ | env,
)
for fd in fds:
    os.close(fd)
poll = select.poll()
poll.register(sock, 0)  # a hangup is reported even though it's not asked for
poll.register(os.pidfd_open(handler.pid), select.POLLIN)
if sock.fileno() in dict(poll.poll()):
    print("caller gone, stopping the handler", file=sys.stderr)
    handler.terminate()
rc = handler.wait()
rc = rc if rc >= 0 else 128 - rc  # killed by a signal, as a shell reports it
print(f"rc={rc} dur={time.monotonic() - started:.0f}s", file=sys.stderr)
with contextlib.suppress(OSError):
    sock.sendall(b"%d\n" % rc)
