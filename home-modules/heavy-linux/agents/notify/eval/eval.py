# runs the labeled cases through one of the Stop hook's two checks:
# - `python3 eval.py decision http://anuramat-bgm5:11344/v1/systemone`: the
#   decision model's, ../blocked.json; prints the ones it gets wrong at the
#   hook's threshold, and how far apart the two labels' probabilities are;
#   takes minutes
# - `python3 eval.py haiku AGENT_BLOCKER`, the path of ../default.nix's
#   `blocker`: haiku's, ../blocker.txt, whose answers vary; prints the blockers
#   that it sees in each in ROUNDS tries, null if none, with the wrong ones
#   marked
import json
import pathlib
import subprocess
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor

from cases import CASES

ROUNDS = 3


def decision(url):
    question = json.loads(
        (pathlib.Path(__file__).parent.parent / "blocked.json").read_text()
    )

    def ask(message):
        body = json.dumps({"state": message, "questions": {"q": question}}).encode()
        req = urllib.request.Request(url, body, {"Content-Type": "application/json"})
        return json.load(urllib.request.urlopen(req))["answers"]["q"]["noul"]

    # one at a time: the model is shared
    ps = {"y": [], "n": []}
    for want, message in CASES:
        p = ask(message)
        ps[want].append(p)
        if (p > 0.5) != (want == "y"):
            print(f"want={want} p={p:.2f} {message!r:.90}")
    right = sum(p > 0.5 for p in ps["y"]) + sum(p <= 0.5 for p in ps["n"])
    print(
        f"accuracy: {right}/{len(CASES)}; min y: {min(ps['y']):.2f}; max n: {max(ps['n']):.2f}"
    )


def haiku(blocker):
    def ask(message):
        out = subprocess.run(
            [blocker], input=message, text=True, stdout=subprocess.PIPE
        )
        return out.stdout.strip() if out.returncode == 0 else "FAILED"

    right = 0
    with ThreadPoolExecutor(16) as pool:
        tries = [
            (want, message, [pool.submit(ask, message) for _ in range(ROUNDS)])
            for want, message in CASES
        ]
        for want, message, answers in tries:
            print(f"{message[-70:]!r}")
            for answer in (a.result() for a in answers):
                ok = answer != "FAILED" and (answer != "null") == (want == "y")
                right += ok
                print(f"  {' ' if ok else '!'} {want} {answer}")
    print(f"accuracy: {right}/{len(CASES) * ROUNDS}")


{"decision": decision, "haiku": haiku}[sys.argv[1]](sys.argv[2])
