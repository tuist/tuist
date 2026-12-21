# Runs one batch of device ops on a simulator with AXe, as the resident
# helper (infra/simstream) answers the same batch over its connection:
# `Tuist.Sandboxes.Devices.batch/3` sends `{"ops": [...], "stop_on_error": true}`
# in TUIST_OPS and reads `{"device", "results", "failed"}` from stdout, one
# result per op that ran. Values reach AXe as arguments or stdin, never shell
# text. A stand-in until the helper serves every simulator: each AXe call here
# is a process start (about 280 ms for an accessibility read on a warm Mac).
import json
import os
import subprocess
import time

AXE = os.environ["TUIST_AXE"]
UDID = os.environ["TUIST_UDID"]
BATCH = json.loads(os.environ["TUIST_OPS"])

# Elements an agent can act on. Text inside one belongs to it, not to the
# screen's text. Keep in step with `Tuist.Sandboxes.DeviceActions`.
ACTIONABLE = {
    "Button", "Link", "Cell", "TextField", "SecureTextField", "SearchField",
    "TextView", "TextArea", "Switch", "Toggle", "Slider", "Stepper", "CheckBox",
    "RadioButton", "PopUpButton", "MenuItem", "Tab", "ComboBox", "Incrementor",
    "DisclosureTriangle",
}
FIELDS = {"TextField", "SecureTextField", "SearchField", "TextView", "TextArea"}
# Elements that only group others; they draw nothing of their own.
CONTAINERS = {"Group", "Application", "GenericElement"}
POLL_SECONDS = 0.2


class Failure(Exception):
    def __init__(self, code, message="", matches=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.matches = matches


def axe(args, stdin=None):
    proc = subprocess.run([AXE] + args + ["--udid", UDID], input=stdin, capture_output=True, text=True)
    if proc.returncode != 0:
        raise Failure("input_failed", (proc.stderr or proc.stdout).strip()[-2000:])
    return proc.stdout


def help_text(args):
    """AXe's help for a subcommand, or None when it has no such subcommand."""
    proc = subprocess.run([AXE] + args + ["--help"], capture_output=True, text=True)
    return proc.stdout + proc.stderr if proc.returncode == 0 else None


# The last tree read and whether input came since, so a describe right after
# a settle reuses the settle's last read.
cache = {"tree": None}


def read_tree():
    # A read fails for a moment while an app launches or a screen changes.
    error = ""
    for _ in range(3):
        proc = subprocess.run([AXE, "describe-ui", "--minimal-keys", "--udid", UDID], capture_output=True, text=True)
        if proc.returncode == 0:
            try:
                tree = json.loads(proc.stdout)
                tree = tree if isinstance(tree, list) else [tree]
                cache["tree"] = tree
                return tree
            except ValueError:
                error = "AXe printed no accessibility tree."
        else:
            error = (proc.stderr or proc.stdout).strip()[-2000:]
        time.sleep(POLL_SECONDS)
    raise Failure("describe_failed", error)


def signature(tree):
    def strip(node):
        frame = node.get("frame") or {}
        return [
            node.get("type"), node.get("AXLabel"), node.get("AXUniqueId"), node.get("AXValue"), node.get("enabled"),
            [round(frame.get(k) or 0) for k in ("x", "y", "width", "height")],
            [strip(child) for child in node.get("children") or []],
        ]
    return json.dumps([strip(node) for node in tree])


def visible(node, screen):
    frame = node.get("frame") or {}
    width, height = frame.get("width") or 0, frame.get("height") or 0
    if width <= 0 or height <= 0 or screen is None:
        return width > 0 and height > 0
    x, y = frame.get("x") or 0, frame.get("y") or 0
    return x < screen["width"] and y < screen["height"] and x + width > 0 and y + height > 0


def identity(node):
    frame = node.get("frame") or {}
    return (node.get("type"), node.get("AXLabel"), node.get("AXUniqueId"),
            tuple(round(frame.get(k) or 0) for k in ("x", "y", "width", "height")))


def summary(node):
    return {
        "type": node.get("type"),
        "label": node.get("AXLabel"),
        "id": node.get("AXUniqueId"),
        "value": node.get("AXValue"),
        "enabled": node.get("enabled") is not False,
        "frame": node.get("frame"),
    }


def spans(node, screen):
    frame = node.get("frame") or {}
    x, y = frame.get("x") or 0, frame.get("y") or 0
    w, h = frame.get("width") or 0, frame.get("height") or 0
    return x <= 0.5 and y <= 0.5 and x + w >= screen["width"] - 0.5 and y + h >= screen["height"] - 0.5


def all_elements(nodes):
    for node in nodes:
        yield node
        yield from all_elements(node.get("children") or [])


# Text that only shows, such as a paragraph with links, reads as a TextArea
# too: a field holding a link is not one. Keep in step with `DeviceActions`.
def fillable(node):
    return node.get("type") in FIELDS and not any(
        e.get("type") == "Link" for e in all_elements(node.get("children") or []))


# Keep in step with `Tuist.Sandboxes.DeviceActions`' `overlay/2` and
# `covers_for/3`: a later sibling that spans the screen (a sheet, an alert, a
# search view, the keyboard) covers, for each of its surfaces, the box around
# its elements other than groups, and it covers only earlier siblings that
# span the screen too. A bar is drawn over the layers after it.
def overlay(node, screen):
    if screen is None or not spans(node, screen):
        return []

    def surfaces(n):
        if n.get("type") in CONTAINERS and spans(n, screen):
            return [s for child in n.get("children") or [] for s in surfaces(child)]
        return [n]

    boxes = []
    for surface in surfaces(node):
        rects = []
        for element in all_elements([surface]):
            if element.get("type") in CONTAINERS or not visible(element, screen):
                continue
            f = element["frame"]
            rects.append((max(f["x"], 0), max(f["y"], 0),
                          min(f["x"] + f["width"], screen["width"]), min(f["y"] + f["height"], screen["height"])))
        if rects:
            boxes.append((min(r[0] for r in rects), min(r[1] for r in rects),
                          max(r[2] for r in rects), max(r[3] for r in rects)))
    return boxes


def covered(node, covers, screen):
    cx, cy = center(node, screen)
    return any(left <= cx <= right and top <= cy <= bottom for left, top, right, bottom in covers)


def contains(node, x, y):
    frame = node.get("frame") or {}
    try:
        return frame["x"] <= x <= frame["x"] + frame["width"] and frame["y"] <= y <= frame["y"] + frame["height"]
    except (KeyError, TypeError):
        return False


def selected(selector):
    if selector.get("id"):
        return lambda node: node.get("AXUniqueId") == selector["id"]
    if selector.get("label"):
        return lambda node: node.get("AXLabel") == selector["label"]
    # A fill at a point: the text field there, as `screen` offers a field without an id or label.
    return lambda node: fillable(node) and contains(node, selector["x"], selector["y"])


# The outermost visible elements whose label or identifier is exactly the
# selector's (or the text fields at its point), split into those a tap
# reaches and those under a sheet or the keyboard. A button and the text
# inside it share a label, so when several match, only actionable ones count.
def matches(tree, selector):
    wanted = selected(selector)
    screen = (tree[0].get("frame") if tree else None) or None
    found, hidden = [], []

    def walk(nodes, inside_match, covers):
        boxes = [overlay(node, screen) for node in nodes]
        for index, node in enumerate(nodes):
            node_covers = covers
            if screen is not None and spans(node, screen):
                node_covers = covers + [box for later in boxes[index + 1:] for box in later]
            # The app's root carries the app's name, and tapping its middle is never what was meant.
            hit = (not inside_match and wanted(node) and node.get("type") != "Application"
                   and visible(node, screen))
            if hit:
                (hidden if covered(node, node_covers, screen) else found).append(node)
            walk(node.get("children") or [], inside_match or hit, node_covers)

    walk(tree, False, [])
    return prefer_actionable(unique(found)), prefer_actionable(unique(hidden))


# A remote view (a system sign-in sheet) appears twice in AXe's tree:
# copies with the same type, label, identifier and frame are one element.
def unique(nodes):
    seen = {}
    for node in nodes:
        seen.setdefault(identity(node), node)
    return list(seen.values())


def prefer_actionable(nodes):
    if len(nodes) > 1:
        actionable = [node for node in nodes if node.get("type") in ACTIONABLE]
        if actionable:
            return actionable
    return nodes


def describe_selector(selector):
    if selector.get("id"):
        return "element with the identifier %s" % json.dumps(selector["id"])
    if selector.get("label"):
        return "element with the label %s" % json.dumps(selector["label"])
    return "text field at (%s, %s)" % (selector["x"], selector["y"])


# Waits up to `wait_ms` for exactly one enabled element a tap reaches. Several
# matches on a screen that stopped changing are refused at once; a disabled or
# covered one is waited on, since forms enable their buttons as fields fill and
# sheets and the keyboard go away.
def find(op):
    deadline = time.monotonic() + op.get("wait_ms", 5000) / 1000
    previous = None
    while True:
        tree = read_tree()
        found, hidden = matches(tree, op)
        if len(found) == 1 and found[0].get("enabled") is not False:
            return found[0], center(found[0], (tree[0].get("frame") if tree else None) or None)
        current = signature(tree)
        if len(found) > 1 and current == previous:
            raise Failure("element_ambiguous", "The %s matches %d elements." % (describe_selector(op), len(found)),
                          [summary(node) for node in found[:10]])
        if time.monotonic() >= deadline:
            if len(found) > 1:
                raise Failure("element_ambiguous", "The %s matches %d elements." % (describe_selector(op), len(found)),
                              [summary(node) for node in found[:10]])
            if not found and hidden:
                raise Failure("element_covered", "The %s is under a sheet or the keyboard." % describe_selector(op),
                              [summary(node) for node in hidden[:10]])
            if found:
                raise Failure("element_disabled", "The %s is disabled." % describe_selector(op),
                              [summary(found[0])])
            raise Failure("element_not_found", "The screen has no %s." % describe_selector(op))
        previous = current
        time.sleep(POLL_SECONDS)


# Where a tap on the element lands: the middle of its part on the screen,
# so a text taller than the screen is tapped where it shows.
def center(node, screen):
    frame = node["frame"]
    left, top = frame["x"], frame["y"]
    right, bottom = left + frame["width"], top + frame["height"]
    if screen:
        left, top = max(left, 0), max(top, 0)
        right, bottom = min(right, screen["width"]), min(bottom, screen["height"])
    return (left + right) / 2, (top + bottom) / 2


def number(value):
    return "%.2f" % value


def tap(op):
    if op.get("label") or op.get("id"):
        node, (x, y) = find(op)
        axe(["tap", "-x", number(x), "-y", number(y)])
        cache["tree"] = None
        return {"element": summary(node)}
    axe(["tap", "-x", number(op["x"]), "-y", number(op["y"])])
    cache["tree"] = None
    return {}


# Focuses the field and replaces its text (`replace_text`).
def fill(op):
    node, (x, y) = find(op)
    if not fillable(node):
        what = " that only shows text" if node.get("type") in FIELDS else ", not a text field"
        raise Failure("not_a_field", "The %s is a %s%s." % (describe_selector(op), node.get("type"), what),
                      [summary(node)])
    axe(["tap", "-x", number(x), "-y", number(y)])
    time.sleep(0.3)
    replace_text({"text": op.get("text"), "clear": bool(node.get("AXValue"))})
    return {"element": summary(node)}


# Replaces the focused field's text: select all (Cmd+A), then typing replaces
# the selection. The resident helper has no modifier keys, so a fill through
# it sends this op alone once it tapped the field.
def replace_text(op):
    axe(["key-combo", "--modifiers", "227", "--key", "4"])
    if op.get("clear"):
        axe(["key", "42"])
    if op.get("text"):
        axe(["type", "--stdin"], stdin=op["text"])
    cache["tree"] = None
    return {}


def settle(op):
    quiet = op.get("quiet_ms", 300) / 1000
    start = time.monotonic()
    deadline = start + op.get("timeout_ms", 5000) / 1000
    previous, stable_since = None, start
    while True:
        read_at = time.monotonic()
        current = signature(read_tree())
        now = time.monotonic()
        if current != previous:
            previous, stable_since = current, read_at
        elif now - stable_since >= quiet:
            return {"settled": True, "waited_ms": round((now - start) * 1000)}
        if now >= deadline:
            return {"settled": False, "waited_ms": round((now - start) * 1000)}
        time.sleep(POLL_SECONDS)


def run(op):
    kind = op.get("op")
    if kind == "describeUI":
        return {"tree": cache["tree"] if cache["tree"] is not None else read_tree()}
    if kind == "find":
        return {"element": summary(find(op)[0])}
    if kind == "tap":
        return tap(op)
    if kind == "fill":
        return fill(op)
    if kind == "replace_text":
        return replace_text(op)
    if kind == "settle":
        return settle(op)
    cache["tree"] = None
    if kind == "swipe":
        axe(["swipe", "--start-x", number(op["x"]), "--start-y", number(op["y"]),
             "--end-x", number(op["end_x"]), "--end-y", number(op["end_y"])])
    elif kind == "type":
        axe(["type", "--stdin"], stdin=op["text"])
    elif kind == "key":
        axe(["key", str(op["key"])])
    elif kind == "button":
        axe(["button", op["button"]])
    # AXe builds before the runner image's staging pin have neither.
    elif kind == "pinch":
        if "pinch" not in (help_text(["gesture"]) or ""):
            raise Failure("input_unavailable", "This image's AXe can't pinch.")
        center = ["-x", number(op["x"]), "-y", number(op["y"])] if "x" in op else []
        axe(["gesture", "pinch", "--scale", "%.3f" % op["scale"]] + center)
    elif kind == "rotate":
        if help_text(["rotate"]) is None:
            raise Failure("input_unavailable", "This image's AXe can't rotate the device.")
        axe(["rotate", op["direction"]])
    else:
        raise Failure("invalid_op", "Unknown op %s." % json.dumps(kind))
    return {}


results, failed = [], None
for index, op in enumerate(BATCH["ops"]):
    started = time.monotonic()
    try:
        result = dict(run(op), ok=True)
    except Failure as failure:
        result = {"ok": False, "error": failure.code, "message": failure.message}
        if failure.matches is not None:
            result["matches"] = failure.matches
    result["ms"] = round((time.monotonic() - started) * 1000)
    results.append(result)
    if not result["ok"]:
        failed = index
        if BATCH.get("stop_on_error", True):
            break

print(json.dumps({"device": UDID, "results": results, "failed": failed}))
