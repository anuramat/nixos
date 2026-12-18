# the uc3 hub, see default.nix: `uc3-hub serve` is the forced command of the
# hub user's ssh sessions, and `uc3-hub poll` the poller; they share the state
# directory: `status` and `status.err`, the snapshot and the last line of the
# last fetch's error; `calls`, `sids` and `owners`, see owners(); `gone` and
# `finished`, see finish(); `watchers`, see watch(); `slots`, a lock per
# command that runs; and what
# uc3-login keeps there; and the runtime directory: `poke`, touched to have
# the poller fetch soon, and `watched`, touched by the fleet's side
# (default.nix) while the user is around
import fcntl
import os
import re
import secrets
import select
import signal
import subprocess
import sys
import syslog
import time
from pathlib import Path

STATE = Path(
    os.environ.setdefault("STATE_DIRECTORY", str(Path.home() / ".local/state/uc3"))
)
RUN = Path(os.environ.get("RUNTIME_DIRECTORY", "/run/uc3"))
# uc3-login's breaker
os.environ["UC3_BREAKER"] = str(STATE / "login-disabled")
# on the cluster: a line per command that a session ran, see run()
CALLS = "~/.cache/uc3-hub/calls"
# the commands that can run at once: they share a connection, which carries 10
# sessions, and the poller needs one
SLOTS = 8
# seconds between two fetches: the least that the cluster allows, and the
# usual ones with and without anyone to see the difference
FLOOR, BUSY, IDLE = 30, 60, 600
SSH = ["ssh", "-o", "BatchMode=yes", "-o", "ProxyCommand=false", "--", "_uc3"]
FINAL = "COMPLETED FAILED CANCELLED TIMEOUT OUT_OF_MEMORY NODE_FAIL PREEMPTED BOOT_FAIL DEADLINE".split()
# the lines that `finished` keeps
FINISHED = 1000
# `---` between the sections; a job's fields end with `|`, but for its name,
# which can have one itself
QUERY = (
    "sinfo_t_idle && echo --- && SLURM_TIME_FORMAT=%s squeue --me -h -O "
    "'JobID:|,ArrayJobID:|,ArrayTaskID:|,Partition:|,State:|,TimeUsed:|,TimeLimit:|,ReasonList:|,AllocSID:|,SubmitTime:|,Name:300'"
    f" && echo --- && {{ mv -f {CALLS} {CALLS}.read 2>/dev/null && cat {CALLS}.read && rm -f {CALLS}.read; true; }}"
)


def rows(name):
    # a state file, as the words of its lines
    try:
        return [line.split() for line in (STATE / name).read_text().splitlines()]
    except FileNotFoundError:
        return []


def save(name, text):
    tmp = STATE / f"{name}.tmp"
    tmp.write_text(text)
    tmp.rename(STATE / name)


def mtime(name, where=STATE):
    try:
        return (where / name).stat().st_mtime
    except FileNotFoundError:
        return 0


def sections(text):
    # the lines between the `---` ones
    parts = [[]]
    for line in text.splitlines():
        if line == "---":
            parts.append([])
        elif line:
            parts[-1].append(line)
    return parts


def queued():
    # the ids of the jobs in the snapshot
    jobs = sections((STATE / "status").read_text())[1] if mtime("status") else []
    return [line.split("|")[0] for line in jobs]


def part(i, j):
    # whether the job i is the queue's j or in it: an element of an array is
    # also in the snapshot as part of a range
    return i in (j, j.split("_")[0]) or i.split("_")[0] == j.split("_")[0] and "[" in j


def fail(rc, message):
    print(f"uc3: ERROR: {message}", file=sys.stderr)
    return rc


def supervise(argv):
    # runs it on our stdio, and stops it once the caller is gone: sshd then
    # closes its end of our stdout, which is reported even though it's not
    # asked for; without a pty, nothing else would stop it
    child = subprocess.Popen(argv, start_new_session=True)
    poll = select.poll()
    poll.register(1, 0)
    poll.register(os.pidfd_open(child.pid), select.POLLIN)
    if 1 in dict(poll.poll()):
        os.killpg(child.pid, signal.SIGTERM)
    rc = child.wait()
    return rc if rc >= 0 else 128 - rc  # killed by a signal, as a shell reports it


def run(cmd, session):
    # runs the command on the cluster, parsed by nothing but the shell there
    if not cmd:
        return fail(2, "usage: ssh uc3 COMMAND")
    (STATE / "slots").mkdir(exist_ok=True)
    for i in range(SLOTS):
        slot = open(STATE / "slots" / str(i), "w")
        try:
            fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            slot.close()
    else:
        return fail(75, f"busy: {SLOTS} commands are running already")
    if session:
        # the session isn't named on the cluster: the command's shell leaves
        # a token of ours there, with its pid, which the cluster knows the
        # jobs that the command submits by, see owners()
        token = secrets.token_hex(8)
        with open(STATE / "calls", "a") as calls:
            fcntl.flock(calls, fcntl.LOCK_EX)
            calls.write(f"{token} {session} {int(time.time())}\n")
        cmd = f"{{ mkdir -p {os.path.dirname(CALLS)} && echo {token} $$ >>{CALLS}; }} 2>/dev/null; {cmd}"
    # an hour at most, as a caller that vanished without a trace would
    # otherwise keep its slot for good
    rc = supervise(["timeout", "3600", "uc3-handler", cmd])
    (RUN / "poke").touch()
    return rc


def wait(cmd, _session):
    # returns once none of the jobs is in a snapshot taken since, with what
    # the accounting says of them, as `job wait` reports a job's end
    ids = cmd.split()
    if not ids or not all(re.fullmatch(r"\d+(_\d+)?", i) for i in ids):
        return fail(2, "usage: job wait uc3:JOBID")
    since = time.time()
    (RUN / "poke").touch()
    poll = select.poll()
    poll.register(1, 0)
    err = ""
    while mtime("status") < since or any(part(i, j) for i in ids for j in queued()):
        # sleeps, unless the caller is gone, see supervise()
        if poll.poll(5000):
            return 141
        new = (
            (STATE / "status.err").read_text().strip()
            if mtime("status.err") > since
            else ""
        )
        if new and new != err:
            print(new, file=sys.stderr, flush=True)
        err = new
    # the accounting can be a few seconds behind the queue
    for _ in range(6):
        out = subprocess.run(
            [
                "timeout",
                "60",
                "uc3-handler",
                f"sacct -X -n -P -o JobID,State,ExitCode -j {','.join(ids)}",
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            text=True,
        )
        states = [
            line.split("|")[1].split()[0]
            for line in out.stdout.splitlines()
            if line.count("|") == 2
        ]
        if out.returncode or states and all(s in FINAL for s in states):
            break
        time.sleep(10)
    if not out.returncode and not states:
        print(f"job uc3:{cmd}: no such job")
        return 2
    for line in out.stdout.splitlines():
        if line.count("|") == 2:
            # e.g. `CANCELLED by UID`
            i, state, code = line.split("|")
            print(f"job uc3:{i}: {state.split()[0]} {code}", flush=True)
    return out.returncode or int(any(s != "COMPLETED" for s in states))


def watch(cmd, session):
    # adds the session to the ones that the job's end goes to, see finish(),
    # as `ID SESSION TIME` in `watchers`; or, if it has ended, says how;
    # waits for a snapshot taken since, if the job isn't in the one there is
    if not re.fullmatch(r"\d+(_\d+)?", cmd):
        return fail(2, "usage: job watch uc3:JOBID")
    if not session:
        return fail(2, "only a session can watch a job")
    since = time.time()
    (RUN / "poke").touch()
    while True:
        # finish() saves `finished` under the same lock
        with open(STATE / "watchers", "a") as watchers:
            fcntl.flock(watchers, fcntl.LOCK_EX)
            if ended := [e for e in entries("finished") if e.split("|")[0] == cmd]:
                _, state, code, _ = ended[-1].split("|", 3)
                print(f"job uc3:{cmd}: {state} {code}")
                return int(state != "COMPLETED")
            gone = [e.split("|")[0] for e in entries("gone")]
            if any(part(cmd, j) for j in queued() + gone):
                watchers.write(f"{cmd} {session} {int(time.time())}\n")
                print(f"job uc3:{cmd}: watched")
                return 0
        if mtime("status") >= since:
            print(f"job uc3:{cmd}: no such job")
            return 2
        time.sleep(1)


def serve():
    # the client's command, whatever it is, comes as data; the session is
    # what the caller says it is, a label
    STATE.mkdir(parents=True, exist_ok=True)
    cmd = os.environ.get("SSH_ORIGINAL_COMMAND", "")
    session = os.environ.get("AGENT_SESSION", "")
    if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,100}", session):
        session = ""
    verb = os.environ.get("UC3_HUB", "run")
    client = os.environ.get("SSH_CONNECTION", "-").split()[0]
    syslog.openlog("uc3-hub", syslog.LOG_PID)
    syslog.syslog(f"{client} {session or '-'} {verb} {cmd!r}")
    started = time.monotonic()
    rc = {"run": run, "wait": wait, "watch": watch}.get(
        verb, lambda *_: fail(2, f"unknown request: {verb}")
    )(cmd, session)
    syslog.syslog(f"rc={rc} dur={time.monotonic() - started:.0f}s")
    return rc


def owners(jobs, calls):
    # the session of each job, a row of the query: `calls` has the tokens of
    # the commands that sessions ran and are yet to be read back from the
    # cluster with the pids of their shells; `sids` has those pids, the
    # numbers of the login sessions that the cluster knows jobs by, with the
    # session and the time of each command, for a month; and `owners` has the
    # jobs in the queue that were matched to one
    now = time.time()
    # rewritten in place: run() appends to it under the same lock
    with open(STATE / "calls", "a") as pending:
        fcntl.flock(pending, fcntl.LOCK_EX)
        tokens = {token: rest for token, *rest in rows("calls")}
        # the file on the cluster is the commands' to write
        sids = rows("sids") + [
            [c[1], *tokens.pop(c[0])] for c in calls if len(c) == 2 and c[0] in tokens
        ]
        pending.truncate(0)
        # a command lasts an hour at most, so a token that old was never left
        pending.write(
            "".join(
                f"{t} {s} {at}\n"
                for t, (s, at) in tokens.items()
                if now - int(at) < 7200
            )
        )
    sids = [row for row in sids if now - int(row[2]) < 30 * 86400]
    save("sids", "".join(" ".join(row) + "\n" for row in sids))
    known = dict(rows("owners"))
    found = {}
    for job in jobs:
        # the numbers get reused: the last command with it that began before
        # the job was submitted
        match = [
            (int(at), session)
            for sid, session, at in sids
            if sid == job[8] and int(at) <= int(job[9]) + 5
        ]
        if owner := known.get(job[1]) or max(match, default=(0, ""))[1]:
            found[job[1]] = owner
    save("owners", "".join(f"{job} {owner}\n" for job, owner in found.items()))
    return found


def finish(old, new):
    # the jobs that have left the queue, from the snapshots before and after
    # a fetch, with what the accounting says of them: `gone` has the ones
    # that it has no final state for yet, as `ID|OWNER|NAME`, and `finished`
    # the ones that it has, as `ID|STATE|EXITCODE|SESSIONS|NAME`, the last
    # FINISHED of them, SESSIONS being the owner and the watchers, which
    # leave `watchers` then, but for the ones of a whole array, which stay
    # for a month; a range of array elements leaves when they start
    left = {i for i in old if "[" not in i} - set(new)
    gone = {i: rest for i, *rest in (line.split("|", 2) for line in entries("gone"))}
    gone |= {i: old[i] for i in left}
    if not gone:
        return
    out = subprocess.run(
        [
            "timeout",
            "60",
            *SSH,
            f"sacct -X -n -P -o JobID,State,ExitCode -j {','.join(gone)}",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    ended = [
        (i, state.split()[0], code)
        for i, state, code in (
            line.split("|") for line in out.stdout.splitlines() if line.count("|") == 2
        )
        if i in gone and state.split() and state.split()[0] in FINAL
    ]
    # watch() reads `finished` and appends to `watchers` under the same lock,
    # so this is rewritten in place
    with open(STATE / "watchers", "a") as kept:
        fcntl.flock(kept, fcntl.LOCK_EX)
        watchers = rows("watchers")
        done = []
        for i, state, code in ended:
            owner, name = gone.pop(i)
            seen = [s for w, s, _ in watchers if w in (i, i.split("_")[0])]
            sessions = " ".join(dict.fromkeys([owner, *seen] if owner else seen))
            done.append(f"{i}|{state}|{code}|{sessions}|{name}")
        ids = {i for i, *_ in ended}
        kept.truncate(0)
        kept.write(
            "".join(
                f"{w} {s} {at}\n"
                for w, s, at in watchers
                if w not in ids and time.time() - int(at) < 30 * 86400
            )
        )
        save("gone", "".join(f"{i}|{'|'.join(rest)}\n" for i, rest in gone.items()))
        if done:
            save(
                "finished",
                "".join(
                    f"{line}\n" for line in (entries("finished") + done)[-FINISHED:]
                ),
            )


def entries(name):
    # a state file's lines
    try:
        return (STATE / name).read_text().splitlines()
    except FileNotFoundError:
        return []


def fetch():
    # the snapshot: sinfo_t_idle's lines, a `---` line, and the jobs, as
    # `ID|PARTITION|STATE|TIME|LIMIT|REASON|OWNER|NAME`, with an empty OWNER
    # for a job that no session is known to have submitted
    with open(STATE / "status.err", "w") as err:
        if subprocess.run(["uc3-login"], stderr=err).returncode:
            return False
        out = subprocess.run(
            ["timeout", "60", *SSH, QUERY],
            stdout=subprocess.PIPE,
            stderr=err,
            text=True,
        )
    if out.returncode:
        return False
    idle, jobs, *calls = sections(out.stdout)
    jobs = [
        [*line.split("|", 10)[:10], line.split("|", 10)[10].rstrip()] for line in jobs
    ]
    found = owners(jobs, [line.split() for part in calls for line in part])
    lines = [
        # as squeue's %i has it: 1_2, or 1_[2-3] for the elements yet to start
        "|".join(
            [
                (
                    array
                    if task == "N/A"
                    else f"{array}_{task if task.isdigit() else f'[{task}]'}"
                ),
                *rest,
                found.get(array, ""),
                name,
            ]
        )
        for _job, array, task, *rest, _sid, _at, name in jobs
    ]
    old = (
        {
            job.split("|")[0]: job.split("|", 7)[6:]
            for job in sections((STATE / "status").read_text())[1]
        }
        if mtime("status")
        else {}
    )
    finish(old, [line.split("|")[0] for line in lines])
    save("status", "\n".join([*idle, "---", *lines]) + "\n")
    return True


def poll():
    # fetches when a command has run, or else every minute while there's a
    # job in the queue or someone watches, and every ten otherwise; a fetch
    # that failed, e.g. for want of a login, is tried again after a minute,
    # then two, and so on up to an hour, unless a command has run since: that
    # one did log in
    last = retry = 0
    backoff = 60
    while True:
        time.sleep(1)
        now = time.time()
        poked = mtime("poke", RUN) > last
        busy = queued() or entries("gone") or now - mtime("watched", RUN) < 90
        if (
            now < last + (FLOOR if poked else BUSY if busy else IDLE)
            or now < retry
            and not poked
        ):
            continue
        last = now
        if fetch():
            retry, backoff = 0, 60
        else:
            retry, backoff = now + backoff, min(2 * backoff, 3600)


sys.exit({"serve": serve, "poll": poll}[sys.argv[1]]())
