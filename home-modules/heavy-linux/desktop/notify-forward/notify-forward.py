# routes desktop notifications to wherever the user is: the fleet's active
# host (see overlays/fleet), as a `notification` message, or the phone, over
# tgfy; `notify-forward show`, the handler of those messages, shows one that
# came from another host, which is never routed again
# usage: notify-forward HOST | notify-forward show
import base64
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

from jeepney import DBusAddress, new_method_call
from jeepney.io.blocking import open_dbus_connection
from PIL import Image

# apps that notify on the phone natively
SKIP = {"org.telegram.desktop"}
# at most BURST messages per WINDOW seconds, in case a loop slips through
BURST, WINDOW = 10, 60
# seconds that the active host has to take a notification in, before it goes
# to the phone instead; also its ttl, so that it can't show up there later
WAIT = 5
IMAGES = os.path.join(os.environ["XDG_RUNTIME_DIR"], "notify-forward")

notifications = DBusAddress(
    "/org/freedesktop/Notifications",
    bus_name="org.freedesktop.Notifications",
    interface="org.freedesktop.Notifications",
)


def image(hints):
    """{name, data} of the notification's image, if any, data in base64"""
    if "image-path" in hints:
        path = urllib.parse.unquote(hints["image-path"][1].removeprefix("file://"))
        try:  # may also be an icon name
            with open(path, "rb") as f:
                data = f.read()
        except OSError:
            return None
        name = os.path.basename(path)
    elif "image-data" in hints:
        w, h, stride, alpha, _, _, raw = hints["image-data"][1]
        mode = "RGBA" if alpha else "RGB"
        png = io.BytesIO()
        Image.frombytes(mode, (w, h), bytes(raw), "raw", mode, stride).save(png, "PNG")
        name, data = "image.png", png.getvalue()
    else:
        return None
    return {"name": name, "data": base64.b64encode(data).decode()}


def tgfy(n):
    """tgfy reports its own errors on stderr; images are dropped"""
    title = n.get("title")
    text = f"[{n['origin']}] " + (f"{title}\n{n['message']}" if title else n["message"])
    subprocess.run(["tgfy"], input=text, text=True)


def active():
    """the active host, None if there's none, or if the daemon can't tell"""
    out = subprocess.run(["fleet", "active"], capture_output=True, text=True)
    return out.stdout.strip() or None if out.returncode == 0 else None


def route(n, host):
    """to the active host, unless that's this one, or else the phone"""
    to = active()
    if to == host:
        return
    if to:
        sent = subprocess.run(
            ["fleet", "send", "-t", str(WAIT), "--ttl", str(WAIT), to, "notification"],
            input=json.dumps(n),
            text=True,
        )
        if sent.returncode == 0:
            return
    tgfy(n)


def show():
    """the notification on stdin, as a desktop notification, from its origin"""
    n = json.load(sys.stdin)
    hints = {"x-forwarded": ("s", n["origin"])}
    if img := n.get("image"):
        # a directory per message keeps the file name
        os.makedirs(IMAGES, exist_ok=True)
        path = os.path.join(tempfile.mkdtemp(dir=IMAGES), os.path.basename(img["name"]))
        with open(path, "wb") as f:
            f.write(base64.b64decode(img["data"]))
        hints["image-path"] = ("s", path)
    title = n.get("title") or n["message"]
    body = n["message"] if n.get("title") else ""
    # the daemon that runs it can start before the graphical session
    # exports the bus's address
    os.environ.setdefault(
        "DBUS_SESSION_BUS_ADDRESS", f"unix:path={os.environ['XDG_RUNTIME_DIR']}/bus"
    )
    conn = open_dbus_connection("SESSION")
    conn.send_and_get_reply(
        new_method_call(
            notifications,
            "Notify",
            "susssasa{sv}i",
            (n["origin"], 0, "", title, body, [], hints, -1),
        )
    )


def monitor(host):
    bus = DBusAddress(
        "/org/freedesktop/DBus",
        bus_name="org.freedesktop.DBus",
        interface="org.freedesktop.DBus.Monitoring",
    )
    rule = (
        "type='method_call',interface='org.freedesktop.Notifications',member='Notify'"
    )
    conn = open_dbus_connection("SESSION")
    conn.send_and_get_reply(new_method_call(bus, "BecomeMonitor", "asu", ([rule], 0)))
    sent, dropped = [], 0
    while True:
        msg = conn.receive()
        if msg.header.fields.get(8) != "susssasa{sv}i":  # 8: signature
            continue
        app, _, _, summary, body, _, hints, _ = msg.body
        # the phone's own notifications, mirrored by ancs4linux, and the ones
        # from other hosts
        if (
            "x-ancs4linux" in hints
            or "x-forwarded" in hints
            or hints.get("desktop-entry", ("", ""))[1] in SKIP
        ):
            continue
        now = time.monotonic()
        sent = [t for t in sent if now - t < WINDOW]
        if len(sent) >= BURST:
            dropped += 1
            continue
        sent.append(now)
        body = body.strip()
        if dropped:
            body += f"\n(+{dropped} dropped)"
            dropped = 0
        n = {"origin": host, "message": body or summary}
        # without a body, the summary is the message
        if body:
            n["title"] = f"[{app}] {summary}" if app else summary
        elif app:
            n["title"] = app
        if img := image(hints):
            n["image"] = img
        # the send waits for the active host
        threading.Thread(target=route, args=(n, host), daemon=True).start()


if sys.argv[1] == "show":
    show()
else:
    monitor(sys.argv[1])
