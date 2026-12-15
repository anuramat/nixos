# runs the labeled cases through the decision model with the Stop hook's
# question, ../blocked.json, and prints the ones it gets wrong at the hook's
# threshold, and how far apart the two labels' probabilities are;
# usage: python3 eval.py http://anuramat-bgm5:11344/v1/systemone
import json
import pathlib
import sys
import urllib.request

from cases import CASES

url = sys.argv[1]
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
