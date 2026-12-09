# lists the messages of a folder in fzf, newest first, and prints the argument
# of the aerc ":search -H" that finds the picked one
# usage: mail-pick SESSION_URL USER PASSWORD_FILE FOLDER
import base64
import json
import re
import subprocess
import sys
import urllib.request

SESSION_URL, USER, PASSWORD_FILE, FOLDER = sys.argv[1:]
CORE = "urn:ietf:params:jmap:core"
MAIL = "urn:ietf:params:jmap:mail"
PASSWORD = open(PASSWORD_FILE).read().strip()
AUTH = "Basic " + base64.b64encode(f"{USER}:{PASSWORD}".encode()).decode()


def fetch(url, data=None):
    headers = {"Authorization": AUTH, "Content-Type": "application/json"}
    with urllib.request.urlopen(urllib.request.Request(url, data, headers)) as r:
        return json.load(r)


session = fetch(SESSION_URL)
account = session["primaryAccounts"][MAIL]
limits = session["capabilities"][CORE]


def call(*calls):
    """runs the (method, arguments) calls, returns the arguments of the responses"""
    calls = [
        [method, {"accountId": account, **args}, str(i)]
        for i, (method, args) in enumerate(calls)
    ]
    body = json.dumps({"using": [CORE, MAIL], "methodCalls": calls}).encode()
    return [args for _, args, _ in fetch(session["apiUrl"], body)["methodResponses"]]


def clean(text):
    # may hold the tabs and newlines that delimit the fields and the lines
    return " ".join((text or "").split())


def line(message):
    mid = (message["messageId"] or [""])[0]
    # the sender picks the id, and aerc expands templates in its commands,
    # which can run programs
    if not re.fullmatch(r"[\w.@+=$%!/~#*&?^|-]+", mid, re.ASCII):
        return ""
    sender = (message["from"] or [{}])[0]
    return "%s\t%s  %-20.20s  %s\n" % (
        mid,
        message["receivedAt"][:10],
        clean(sender.get("name") or sender.get("email")),
        clean(message["subject"]),
    )


def pages():
    """yields the lines of the folder, as many at once as a request can hold"""
    properties = ["name", "parentId", "role"]
    mailboxes = call(("Mailbox/get", {"ids": None, "properties": properties}))
    mailboxes = {m["id"]: m for m in mailboxes[0]["list"]}

    def path(mailbox):
        parent = mailboxes.get(mailbox["parentId"])
        return (path(parent) + "/" if parent else "") + mailbox["name"]

    junk = [i for i, m in mailboxes.items() if m["role"] in ("junk", "trash")]
    inside = [i for i, m in mailboxes.items() if path(m) == FOLDER]
    # no mailbox is called like aerc's folder of all mail, which leaves these out
    filter = {"inMailbox": inside[0]} if inside else {"inMailboxOtherThan": junk}
    size = limits["maxObjectsInGet"]
    position = 0
    while True:
        calls = []
        for i in range(limits["maxCallsInRequest"] // 2):
            query = {
                "filter": filter,
                "sort": [{"property": "receivedAt", "isAscending": False}],
                "position": position + i * size,
                "limit": size,
            }
            ids = {"resultOf": str(2 * i), "name": "Email/query", "path": "/ids"}
            properties = ["messageId", "receivedAt", "from", "subject"]
            calls += [
                ("Email/query", query),
                ("Email/get", {"#ids": ids, "properties": properties}),
            ]
        responses = call(*calls)
        ids = [i for query in responses[::2] for i in query["ids"]]
        messages = {m["id"]: m for got in responses[1::2] for m in got["list"]}
        yield [line(messages[i]) for i in ids]
        if len(ids) < len(calls) // 2 * size:
            return
        position += len(ids)


options = ["--delimiter=\t", "--with-nth=2..", "--tiebreak=index"]
# the defaults are for picking files
options += ["--no-multi", "--no-preview", "--no-height"]
fzf = subprocess.Popen(
    ["fzf", *options],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    text=True,
)
try:
    for page in pages():
        fzf.stdin.writelines(page)
        fzf.stdin.flush()
    fzf.stdin.close()
except BrokenPipeError:  # picked before the end of the listing
    pass
picked = fzf.stdout.read()
if picked:
    print('"Message-ID:%s"' % picked.split("\t")[0])
