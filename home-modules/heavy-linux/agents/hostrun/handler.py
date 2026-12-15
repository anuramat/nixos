# the hostrun relay's handler, see ../relay
import atexit
import json
import os
import shlex
import signal
import socket
import subprocess
import sys
import urllib.request

from systemd import journal

# questions are the decision model's questions about the command, see
# questions.json; target is the -h host, or empty; root is non-empty for -r
prompt, decision_url, questions, desc, target, root, cmd = sys.argv[1:]
cwd = os.environ["RELAY_CWD"]
# with the id of the caller's session, if it has one
who = f"{os.environ['RELAY_CALLER']} {os.environ['RELAY_SESSION']}".strip()
who += f" @ {socket.gethostname()}"


def verdicts():
    # whether the command can destroy data in $HOME or on other disks, one line
    # per question, for the review; tested by eval/eval.py; the request waits
    # for it, so a decision model host that's asleep or offline only gets a few
    # seconds
    body = {"state": cmd, "questions": json.load(open(questions))}
    req = urllib.request.Request(
        decision_url, json.dumps(body).encode(), {"Content-Type": "application/json"}
    )
    try:
        answers = json.load(urllib.request.urlopen(req, timeout=10))["answers"]
    except Exception as e:
        return f" unavailable ({e})"
    return "".join(
        f"\n  {q}: {a['choice']} ({', '.join(f'{k} {v:.2f}' for k, v in a['probabilities'].items())})"
        for q, a in answers.items()
    )


def fail(rc, message):
    print(f"hostrun: {message}", file=sys.stderr)
    sys.exit(rc)


# the relay's signal that the requester is gone; exits through withdraw()
signal.signal(signal.SIGTERM, lambda *_: sys.exit())
run = ["bash", "-c", cmd]
if root:
    # -k: always reads the password, so that the command's stdin never gets it;
    # the user services' PATH may lack the wrappers, a login shell's doesn't
    sudo = "sudo" if target else "/run/wrappers/bin/sudo"
    run = [sudo, "-k", "-S", "-p", "", "--", *run]
where = f"cwd: {shlex.quote(cwd)}"
if target:
    # in the user's home there, as with a plain ssh
    run = ["ssh", "-o", "BatchMode=yes", "--", target, shlex.join(run)]
    where = f"ssh: {shlex.quote(target)}"
    cwd = None
elif not os.path.isdir(cwd):
    fail(1, f"{cwd} doesn't exist outside the sandbox")

# the first line is the notification's title
as_root = "\nas: root" if root else ""
request = f"{who}\ndescription: {desc}\n{where}{as_root}\ndecision model:{verdicts()}\n$ {cmd}\n"
# prints the answer line; stderr is the requester's, so it reports to the
# journal instead
ask = subprocess.Popen(
    [prompt, desc, request, root],
    stdin=subprocess.DEVNULL,
    stdout=subprocess.PIPE,
    stderr=journal.stream("hostrun"),
)


@atexit.register
def withdraw():
    # lets a prompt that's still up close its review before systemd stops the
    # unit and kills it
    ask.terminate()
    ask.wait()


# not stripped: the rest of the line after allow may be sudo's password
answer, _, password = ask.stdout.readline().removesuffix(b"\n").partition(b" ")
ask.wait()
if answer == b"deny":
    fail(77, "denied by the user")
if answer != b"allow":
    fail(255, f"unexpected answer {answer!r}, see the journal")
# sudo reads the password, then the command gets EOF, as with /dev/null
stdin = {"input": password + b"\n"} if root else {"stdin": subprocess.DEVNULL}
sys.exit(subprocess.run(run, cwd=cwd, **stdin).returncode)
