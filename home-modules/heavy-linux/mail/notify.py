# shows a notification for each new message in the inbox, with its sender and
# subject, if this host is the fleet's active one; a click opens the message
# in aerc
# usage: mail-notify HOST USER PASSWORD_FILE ACCOUNT
import email
import email.policy
import fcntl
import imaplib
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time

HOST, USER, PASSWORD_FILE, ACCOUNT = sys.argv[1:]
RUNTIME = os.environ["XDG_RUNTIME_DIR"]


def aerc(command):
    """runs a command in the running aerc, returns its error, if any"""
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(f"{RUNTIME}/aerc.sock")
        s.sendall(json.dumps({"arguments": [command]}).encode() + b"\n")
        return json.loads(s.makefile().readline())["error"]


def view(mid):
    """opens the message in aerc, starting it if needed"""
    # the account's tab: the other commands only exist there
    tab = f":change-tab {ACCOUNT}"
    try:
        aerc(tab)
    except OSError:  # not running
        # the login shell, for the session's PATH and EDITOR
        subprocess.Popen(["ghostty", "+new-window", "-e", "bash", "-lc", "aerc"])
    # the sender picks the id, and aerc expands templates in its commands,
    # which can run programs
    if not re.fullmatch(r"[\w.@+=$%!/~#*&?^|-]+", mid, re.ASCII):
        return
    deadline = time.monotonic() + 30
    for commands in (
        [tab, ":cf Inbox"],
        # the search is asynchronous, and its result is lost if the folder is
        # still loading, so it's repeated; the template fails the last command
        # unless that result is already the selected message
        [
            f':search -H "Message-ID:{mid}"',
            ":next-result",
            ':view{{if ne .MessageId "%s"}}{{index "" 1}}{{end}}' % mid,
        ],
    ):
        # each fails while aerc is starting
        while time.monotonic() < deadline:
            try:
                if not any(aerc(c) for c in commands):
                    break
            except OSError:
                pass
            time.sleep(0.3)


def notify(headers):
    # the policy decodes the headers
    msg = email.message_from_bytes(headers, policy=email.policy.default)
    sender = msg["From"].addresses[0]
    action = subprocess.run(
        [
            "notify-send",
            "--app-name=aerc",
            "--hint=string:desktop-entry:aerc",
            "--action=default=Open",
            sender.display_name or sender.addr_spec,
            # notify-send expands backslash escapes in the body
            msg.get("Subject", "").replace("\\", "\\\\"),
        ],
        capture_output=True,
        text=True,
    ).stdout.strip()
    if action == "default":
        view(msg.get("Message-ID", "").strip().strip("<>"))


# holds the uid after the last message shown; the lock is for overlapping runs
with open(f"{RUNTIME}/mail-notify", "a+") as state:
    fcntl.flock(state, fcntl.LOCK_EX)
    state.seek(0)
    with imaplib.IMAP4_SSL(HOST) as imap:
        imap.login(USER, open(PASSWORD_FILE).read().strip())
        imap.select("Inbox", readonly=True)
        uidnext = int(imap.response("UIDNEXT")[1][0])
        # nothing to show on the first run of a session
        shown = int(state.read() or uidnext)
        data = []
        if shown < uidnext:
            fields = "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT MESSAGE-ID)])"
            data = imap.uid("FETCH", f"{shown}:{uidnext - 1}", fields)[1]
    state.truncate(0)
    state.write(str(uidnext))
# a message is an (envelope, headers) tuple
active = subprocess.run(["fleet", "active"], capture_output=True, text=True).stdout
for part in data if active.strip() == socket.gethostname() else []:
    if isinstance(part, tuple):
        threading.Thread(target=notify, args=(part[1],)).start()
