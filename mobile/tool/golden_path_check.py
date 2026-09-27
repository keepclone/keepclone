#!/usr/bin/env python3
"""Golden-path check for keepclone, driven end to end on a real Android
device or emulator through adb.

It walks the golden path in the order a new user meets it -- enrol, create,
edit, format, label, restart, sync, delete, undo, delete, trash, sync --
against a real server, and it is the only check that exercises the shell
as shipped over the real core. Everything else stubs out the device, the
core or the network.

**Two kinds of assertion, deliberately kept apart.** The screens are read
from the accessibility tree (uiautomator dumps), because that is what the
user can see. What the screens cannot show is read straight out of the
core's own SQLite file on the device: that a note record was written,
sealed and delivered, that the outbox drained and the cursor moved, and --
from the note index, where a walk of the notes has just filled it -- that
the title, the heading, the label and the trash stamp are what the screen
said. Neither stands in for the other: a card can say "gplabel" while
nothing was sealed, and a row can be delivered while the list never
redraws.

**The database half reads what the core's tables publish, and no more.**
A note's content is a CRDT document in one BLOB, which only the core can
read. What SQL can read is `sync_records`, `sync_outbox`,
`sync_quarantine`, `sync_waiting` and `sync_cursor`, and `note_index`,
where the core keeps each closed note as the JSON of its `Note` once a
reader has walked it (`core/crates/keepclone-sync/src/note_index.rs`). So
the index is read only where the screen has just walked the note closed --
back on the list after labelling it, on the trash screen after deleting it
-- and there the entry is *required*: a check that skipped a missing one
could pass without reading anything. Its JSON is the core's serde shape,
not a contract; the keys read -- `title`, `meta`, `labels`, `lines` --
are named in `note_entry` below.

**Every control is found by the name it publishes.** Nothing here counts
along a bar: an icon-only button carries a `semanticLabel` beside its
tooltip, which is what reaches Android as a content description.

**It needs a running backend**, because enrolment is against a real
server, and the core's library packed into `jniLibs/` for the device's ABI
(the `cargo ndk` row in `doc/toolbox.md`): Gradle packs only what is there.
It builds a **debug** APK itself, since `run-as` reads an app's private
files only when the app is debuggable.

Usage:
    WEB_PORT=9191 BACKEND_PORT=8191 docker compose -p <project> up --build -d
    cd mobile
    python3 tool/golden_path_check.py [--device SERIAL] [--skip-build]
                                      [--server-url URL]

Requires a connected, booted device or emulator (`adb devices`).
"""

from __future__ import annotations

import argparse
import contextlib
import json
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

APP_ID = "dev.keepclone.keepclone"
ACTIVITY = f"{APP_ID}/.MainActivity"
PROJECT_DIR = Path(__file__).resolve().parent.parent

# Where `getApplicationSupportDirectory()` puts the core's database on
# Android, relative to the app's private directory (`lib/main.dart`).
DATABASE_ON_DEVICE = "files/keepclone.sqlite"

# The address typed into the connect screen, which is the *device's* view
# of the server: 10.0.2.2 is the emulator's alias for the host's loopback.
# A physical device needs --server-url with the host's address on the LAN.
DEFAULT_SERVER_URL = "http://10.0.2.2:8080"
EMULATOR_HOST_ALIAS = "10.0.2.2"

# Short, single, non-dictionary words: real words with spaces risk the
# on-screen keyboard's autocorrect mangling them mid-entry, and longer
# strings raise the odds of `adb shell input text` dropping a character.
TITLE_TEXT = "GpTitle"
BODY_TEXT = "GpBody"
LABEL_TEXT = "gplabel"

# Controls that publish a name. Grouped here because a renamed button is
# the likeliest reason this check ever breaks, and one list is a one-line
# repair.
TEST_CONNECTION = "Test connection"
CREATE_ACCOUNT = "Create a new account instead"
# The question the create control asks, and its yes. The yes is matched
# whole, so the control that asked is never taken for it.
CREATE_QUESTION = "Create a new account?"
CONFIRM_CREATE = "Create account"
SHOW_THE_KIT = "Show the kit"
KIT_SAVED = "I have saved this"
NEW_NOTE = "New note"
PIN = "Pin"
FORMATTING = "Formatting"
CLOSE_FORMATTING = "Close formatting"
# What the markup strip's heading control says to a screen reader: "H1"
# is what is drawn, "Heading 1" is what is announced.
HEADING_1 = "Heading 1"
CREATE_LABEL = f'Create "{LABEL_TEXT}"'
MORE = "More"
DELETE = "Delete"
# The dialog that stands between the more sheet's Delete and the trash.
# Its own action is called "Delete" too, but the sheet is gone by the time
# it is up, so the second tap needs only something to wait for.
TRASH_QUESTION = "Delete note?"
# What the screen beneath says once the editor has trashed the note, and
# the action beside it.
TRASH_NOTICE = "Note moved to trash"
UNDO = "Undo"
OPEN_DRAWER = "Open navigation menu"
TRASH = "Trash"
BACK = "Back"
# The sync icon is named "Sync status"; its tooltip carries whatever sync
# is saying, so only the stable half is asked for.
SYNC_STATUS = "Sync status"
SYNC_NOW = "Sync now"

# Sentences the app itself writes, asserted rather than tapped.
EVERYTHING_SYNCED = "Everything is synced"

KEY_BACK = 4
KEY_SPACE = 62
KEY_MOVE_END = 123
KEY_DELETE = 67

# Long enough that the IME keeps up: `input text` drops characters when it
# is handed a whole word while the keyboard is still settling after a tap,
# and the `#` picker recomputes what is under the caret on every keystroke.
KEYSTROKE_DELAY = 0.15

DEBUG_DIR = Path(tempfile.gettempdir()) / "keepclone_golden_path_debug"

ABI_TO_TARGET_PLATFORM = {
    "x86_64": "android-x64",
    "arm64-v8a": "android-arm64",
}


class GoldenPathError(RuntimeError):
    pass


def step(message: str) -> None:
    print(f"\n== {message}")


def ok(message: str) -> None:
    print(f"   [ok] {message}")


class Device:
    """One connected device, and the four things this check does to it:
    look at the screen, touch it, type at it, and read its files."""

    def __init__(self, serial: str | None):
        self.serial = serial
        self._last_tree: ET.ElementTree | None = None

    def adb(
        self,
        *args: str,
        binary: bool = False,
        check: bool = True,
    ) -> subprocess.CompletedProcess:
        prefix = ["adb"] + (["-s", self.serial] if self.serial else [])
        return subprocess.run(
            prefix + list(args), check=check, capture_output=True,
            text=not binary,
        )

    def shell(self, *args: str) -> subprocess.CompletedProcess:
        return self.adb("shell", *args)

    def tap(self, x: int, y: int) -> None:
        self.shell("input", "tap", str(x), str(y))

    def type_text(self, text: str) -> None:
        """Types [text] one character at a time (see KEYSTROKE_DELAY)."""
        for character in text:
            self.shell("input", "text", _shell_quoted(character))
            time.sleep(KEYSTROKE_DELAY)

    def key_event(self, code: int) -> None:
        self.shell("input", "keyevent", str(code))

    def keyboard_is_up(self) -> bool:
        """Whether the soft keyboard is showing.

        `mInputShown`, not `mIsInputViewShown`: the second was observed
        reading true on a screen with no field at all, and acting on it
        walks the app out of itself one back press at a time.
        """
        output = self.shell("dumpsys", "input_method").stdout
        return "mInputShown=true" in output

    def hide_keyboard(self) -> None:
        """Closes the soft keyboard, and does nothing when it is shut.

        The editor's bottom bar sits behind the keyboard, and a dump taken
        while typing reports it at its unshifted place, so a tap aimed from
        it lands on a key. Asked before back is pressed, since back with no
        keyboard up leaves the screen -- and twice at most, so a reading
        that never changes costs one wrong press.
        """
        for _ in range(2):
            if not self.keyboard_is_up():
                return
            self.key_event(KEY_BACK)
            time.sleep(1.5)

    def dump_ui(self, retries: int = 3) -> ET.ElementTree:
        # A dump occasionally races a transition (the file is not there for
        # the immediate pull); retried rather than failing the run.
        last_error: Exception | None = None
        for _ in range(retries):
            try:
                self.shell("uiautomator", "dump", "/sdcard/gp_dump.xml")
                with tempfile.TemporaryDirectory() as directory:
                    local = Path(directory) / "dump.xml"
                    self.adb("pull", "/sdcard/gp_dump.xml", str(local))
                    tree = ET.parse(local)
                self._last_tree = tree
                return tree
            except (subprocess.CalledProcessError, ET.ParseError) as error:
                last_error = error
                time.sleep(1.0)
        assert last_error is not None
        raise last_error

    def pull_database(self, destination: Path) -> None:
        """Copies the core's SQLite file off the device, with its sidecars.

        The core runs the file in WAL at `synchronous = NORMAL` and
        checkpoints at each pass (`keepclone-storage`), so the last commits
        can live only in `-wal`: a copy of the main file alone can miss the
        thing being checked. A sidecar that will not read is skipped; the
        main file is not.
        """
        main = self._read_app_file(DATABASE_ON_DEVICE)
        if not main:
            raise GoldenPathError(
                f"could not read {DATABASE_ON_DEVICE} from {APP_ID} -- is "
                "this a debug build? `run-as` only works on debuggable "
                "packages"
            )
        destination.write_bytes(main)
        for suffix in ("-wal", "-shm"):
            sidecar = self._read_app_file(f"{DATABASE_ON_DEVICE}{suffix}")
            if sidecar:
                destination.with_name(destination.name + suffix).write_bytes(
                    sidecar
                )

    def _read_app_file(self, path: str) -> bytes | None:
        result = self.adb(
            "shell", "run-as", APP_ID, "cat", path, binary=True, check=False
        )
        return result.stdout if result.returncode == 0 else None

    def save_debug_snapshot(self, label: str) -> None:
        DEBUG_DIR.mkdir(parents=True, exist_ok=True)
        try:
            shot = self.adb("exec-out", "screencap", "-p", binary=True)
            (DEBUG_DIR / f"{label}.png").write_bytes(shot.stdout)
        except subprocess.CalledProcessError:
            pass
        if self._last_tree is not None:
            self._last_tree.write(DEBUG_DIR / f"{label}.xml")


def _shell_quoted(text: str) -> str:
    """`adb shell` hands its arguments to a shell *on the device*, so an
    unquoted `#` would start a comment and a space would split a word."""
    return "'" + text.replace("'", "'\\''") + "'"


# --------------------------------------------------------------------------
# Reading the screen
# --------------------------------------------------------------------------


def parse_bounds(bounds: str) -> tuple[int, int, int, int]:
    # bounds look like "[x1,y1][x2,y2]"
    left, right = bounds.replace("][", "|").strip("[]").split("|")
    x1, y1 = (int(value) for value in left.split(","))
    x2, y2 = (int(value) for value in right.split(","))
    return x1, y1, x2, y2


def center(node) -> tuple[int, int]:
    x1, y1, x2, y2 = parse_bounds(node.get("bounds"))
    return (x1 + x2) // 2, (y1 + y2) // 2


def all_nodes(tree: ET.ElementTree):
    return tree.iter("node")


def labels_of(node) -> tuple[str, str]:
    """What a node answers to: its text, and its content description.

    Flutter puts a field's contents in the first and everything else's
    visible text in the second, and which of the two carries a control is
    not worth a caller knowing.
    """
    return node.get("text") or "", node.get("content-desc") or ""


def named(node, label: str) -> bool:
    """Whether [node] is named [label]: exactly, or as the first line of a
    description a tooltip was merged into."""
    return any(
        value == label or value.split("\n")[0] == label
        for value in labels_of(node)
    )


def find_labelled(tree: ET.ElementTree, label: str):
    """The node a user would tap for [label], preferring a clickable one.

    A control whose name comes from a child publishes two nodes, and it is
    the clickable ancestor whose bounds are worth tapping.
    """
    matches = [node for node in all_nodes(tree) if named(node, label)]
    for node in matches:
        if node.get("clickable") == "true":
            return node
    return matches[0] if matches else None


def find_containing(tree: ET.ElementTree, text: str):
    """The node whose name *contains* [text], a clickable one first.

    For what Flutter may merge into one node: a card can publish its title
    and preview as one description, or as a node each inside the ink well.
    """
    matches = [
        node for node in all_nodes(tree)
        if any(text in label for label in labels_of(node))
    ]
    for node in matches:
        if node.get("clickable") == "true":
            return node
    return matches[0] if matches else None


def find_text_fields(tree: ET.ElementTree) -> list:
    """Every editable field on screen, top to bottom.

    Flutter publishes a `TextField` as an `EditText`, and reading them by
    position is what finds the connect screen's address field before
    anything has been typed into it.
    """
    fields = [
        node
        for node in all_nodes(tree)
        if node.get("class") == "android.widget.EditText"
    ]
    fields.sort(key=lambda node: parse_bounds(node.get("bounds"))[1])
    return fields


def editor_is_open(tree: ET.ElementTree) -> bool:
    """Whether a note's editor is the screen on top: its back button and
    both of its fields, the title and the body."""
    return (
        find_labelled(tree, BACK) is not None
        and len(find_text_fields(tree)) >= 2
        and find_labelled(tree, FORMATTING) is not None
    )


def visible_text(tree: ET.ElementTree) -> str:
    parts = []
    for node in all_nodes(tree):
        parts.extend(labels_of(node))
    return " ".join(part for part in parts if part)


def is_on(node) -> bool:
    """Whether a toggle-like control reads as on. An `IconButton` with
    `isSelected` reaches Android as selected or as checked, by release."""
    return node.get("selected") == "true" or node.get("checked") == "true"


def require(condition: bool, message: str, device: Device, label: str) -> None:
    if not condition:
        device.save_debug_snapshot(label)
        raise GoldenPathError(
            f"{message} (debug snapshot saved: {DEBUG_DIR / label}.*)"
        )


def wait_for_ui(
    device: Device,
    predicate,
    timeout: float = 8.0,
    interval: float = 1.0,
) -> ET.ElementTree:
    """Polls dump_ui() until predicate(tree) holds, and returns the last
    tree either way; callers assert on it with require()."""
    deadline = time.time() + timeout
    tree = device.dump_ui()
    while time.time() < deadline:
        if predicate(tree):
            return tree
        time.sleep(interval)
        tree = device.dump_ui()
    return tree


def tap_until(
    device: Device,
    locate,
    predicate,
    attempts: int = 10,
    interval: float = 2.0,
) -> ET.ElementTree:
    """Re-taps whatever locate(tree) finds until predicate(tree) holds.

    The launch splash can swallow touches for a variable stretch after the
    semantics tree already shows real content, and a bar slides while the
    keyboard opens or closes; re-locating in a fresh tree and pressing
    again self-corrects both. It is also what drives a sync: *Sync now* is
    safe to press again, and pressing until the status settles is what a
    user does.
    """
    tree = device.dump_ui()
    for _ in range(attempts):
        if predicate(tree):
            return tree
        target = locate(tree)
        if target is not None:
            device.tap(*center(target))
        time.sleep(interval)
        tree = device.dump_ui()
    return tree


def tap_labelled(device: Device, label: str, timeout: float = 8.0) -> None:
    """Waits for the control named [label] and taps it."""
    tree = wait_for_ui(
        device, lambda t: find_labelled(t, label) is not None, timeout=timeout
    )
    node = find_labelled(tree, label)
    require(
        node is not None,
        f"no control named {label!r} on screen",
        device,
        f"no_{_slug(label)}",
    )
    device.tap(*center(node))


def tap_control_until(device: Device, locate, predicate, what: str):
    tree = tap_until(device, locate, predicate, attempts=6, interval=2.0)
    require(predicate(tree), f"the {what} did nothing", device, _slug(what))
    return tree


def tap_card(device: Device, node) -> None:
    """Taps a note's card a quarter of the way across its top line, clear
    of anything a card carries on its right."""
    x1, y1, x2, y2 = parse_bounds(node.get("bounds"))
    device.tap(x1 + (x2 - x1) // 4, (y1 + y2) // 2)


def require_visible(
    device: Device, text: str, why: str, timeout: float = 8.0
) -> ET.ElementTree:
    tree = wait_for_ui(
        device, lambda t: text in visible_text(t), timeout=timeout
    )
    require(text in visible_text(tree), why, device, _slug(text))
    return tree


def _slug(label: str) -> str:
    return re.sub(r"[^a-z0-9]+", "_", label.lower()).strip("_")


# --------------------------------------------------------------------------
# Preflight
# --------------------------------------------------------------------------


def require_device() -> None:
    listing = subprocess.run(
        ["adb", "devices"], check=True, capture_output=True, text=True
    ).stdout
    connected = [
        line for line in listing.splitlines()[1:]
        if line.strip().endswith("device")
    ]
    if not connected:
        raise GoldenPathError(
            "no adb device or emulator connected -- start one and try again"
        )


def require_server(server_url: str) -> None:
    """Fails here rather than as a connect screen that will not connect.

    The address given to the app is the *device's*, so the emulator's alias
    for the host loopback is swapped back for the probe from here.
    """
    probe = server_url.replace(EMULATOR_HOST_ALIAS, "127.0.0.1")
    url = probe.rstrip("/") + "/server/info"
    try:
        with urllib.request.urlopen(url, timeout=5) as response:
            info = json.load(response)
    except (urllib.error.URLError, OSError) as error:
        raise GoldenPathError(
            f"no keepclone server answered at {url} ({error}) -- bring up a "
            "stack of this branch (doc/toolbox.md)"
        ) from error
    if not info.get("registration_open"):
        raise GoldenPathError(
            f"the server at {url} has registration closed, and this check "
            "enrols by creating an account"
        )
    ok(f"server at {url} is up, api version {info.get('api_version')}")


def build_and_install(device: Device, skip_build: bool) -> None:
    abi = device.shell("getprop", "ro.product.cpu.abi").stdout.strip()
    if not skip_build:
        require_packed_core(device, abi)
        step("Building a debug APK")
        # One ABI: `flutter build apk` builds every one by default, which is
        # slower for no benefit when installing to one device.
        build_args = ["fvm", "flutter", "build", "apk", "--debug"]
        target_platform = ABI_TO_TARGET_PLATFORM.get(abi)
        if target_platform:
            build_args += ["--target-platform", target_platform]
        subprocess.run(build_args, cwd=PROJECT_DIR, check=True)
        ok("build succeeded")

    step("Installing on the device")
    apk = PROJECT_DIR / "build/app/outputs/flutter-apk/app-debug.apk"
    require(apk.exists(), f"APK not found at {apk}", device, "no_apk")
    device.adb("install", "-r", str(apk))
    ok("installed")


def require_packed_core(device: Device, abi: str) -> None:
    """The core's library has to be in `jniLibs/` before Gradle runs:
    nothing builds it there, and an APK without it cannot open the core."""
    library = (
        PROJECT_DIR
        / "android/app/src/main/jniLibs"
        / abi
        / "libkeepclone_flutter.so"
    )
    require(
        library.exists(),
        f"no core library at {library} -- run the `cargo ndk` row in "
        "doc/toolbox.md for this device's ABI first",
        device,
        "no_core_library",
    )


# --------------------------------------------------------------------------
# The golden path, one step at a time
# --------------------------------------------------------------------------


def step_enrol(device: Device, server_url: str) -> None:
    """Connects this device to the server by creating an account on it.

    Joining an existing account with its recovery kit is deliberately not
    driven here: it needs a kit from somewhere, and what this check is for
    is the path a first device takes.
    """
    step("Clearing app data for a clean, deterministic run")
    device.shell("pm", "clear", APP_ID)
    ok("cleared")

    step("Launching the app")
    device.shell("am", "start", "-n", ACTIVITY)
    tree = wait_for_ui(
        device,
        lambda t: find_labelled(t, TEST_CONNECTION) is not None,
        timeout=30.0,
    )
    require(
        find_labelled(tree, TEST_CONNECTION) is not None,
        "the connect screen never appeared",
        device,
        "no_connect_screen",
    )
    ok("connect screen is up")

    step(f"Pointing the app at {server_url}")
    _set_server_url(device, tree, server_url)

    step("Testing the connection (retrying past the launch splash)")
    tree = tap_until(
        device,
        locate=lambda t: find_labelled(t, TEST_CONNECTION),
        predicate=lambda t: find_labelled(t, CREATE_ACCOUNT) is not None,
    )
    require(
        find_labelled(tree, CREATE_ACCOUNT) is not None,
        f"the server at {server_url} never answered the connection test, "
        "or answered with registration closed",
        device,
        "server_never_answered",
    )
    ok("server answered and offers to create an account")

    step("Creating an account")
    # The connect screen does not move for the keyboard, so a docked one
    # can cover the create control.
    device.hide_keyboard()
    tap_labelled(device, CREATE_ACCOUNT)
    require_visible(
        device,
        CREATE_QUESTION,
        f"no {CREATE_QUESTION!r} question after tapping {CREATE_ACCOUNT!r}",
    )
    tap_labelled(device, CONFIRM_CREATE)
    _save_the_kit(device)
    ok("account created, this device enrolled, the kit marked saved")


def _set_server_url(device: Device, tree: ET.ElementTree, url: str) -> None:
    """Puts [url] in the address field, which opens empty."""
    fields = find_text_fields(tree)
    require(
        len(fields) >= 1,
        "no address field on the connect screen",
        device,
        "no_address_field",
    )
    field = fields[0]
    current = field.get("text") or ""
    device.tap(*center(field))
    time.sleep(2)
    if current and current != "Server address":
        device.key_event(KEY_MOVE_END)
        for _ in range(len(current)):
            device.key_event(KEY_DELETE)
    device.type_text(url)
    device.hide_keyboard()
    time.sleep(1)
    ok(f"typed {url}")


def _save_the_kit(device: Device) -> None:
    """Answers the open phase's one-shot offer by showing the kit and
    saying it was saved, so a restart does not ask again and the list
    underneath keeps the geometry the rest of the run taps against."""
    tree = wait_for_ui(
        device,
        lambda t: find_labelled(t, SHOW_THE_KIT) is not None,
        timeout=30.0,
    )
    require(
        find_labelled(tree, SHOW_THE_KIT) is not None,
        "the open phase never offered the recovery kit, so the account was "
        "never created or never opened",
        device,
        "no_kit_offer",
    )
    tap_labelled(device, SHOW_THE_KIT)
    tap_labelled(device, KIT_SAVED, timeout=20.0)
    wait_for_ui(
        device, lambda t: find_labelled(t, NEW_NOTE) is not None,
        timeout=10.0,
    )


def step_create(device: Device) -> None:
    step("Tapping the FAB to create a note")
    tree = tap_until(
        device,
        locate=lambda t: find_labelled(t, NEW_NOTE),
        predicate=editor_is_open,
    )
    require(
        editor_is_open(tree),
        "the note editor never opened after repeatedly tapping the FAB",
        device,
        "editor_never_opened",
    )
    ok("note created and its editor opened")


def step_edit(device: Device) -> None:
    """Types a title and a body, and pins the note."""
    step("Typing the title")
    _type_into_field(device, 0, TITLE_TEXT)

    step("Typing the body")
    _type_into_field(device, 1, BODY_TEXT)
    ok("title and body typed")

    step("Pinning the note")
    device.hide_keyboard()
    tap_labelled(device, PIN)
    time.sleep(1)
    ok("pinned")


def _type_into_field(device: Device, index: int, text: str) -> None:
    """Types [text] into the [index]th field, and makes sure that is what
    landed: read back, and cleared and retyped once before giving up."""
    for _ in range(2):
        fields = find_text_fields(device.dump_ui())
        require(
            len(fields) > index,
            f"no field {index} in the editor",
            device,
            f"no_field_{index}",
        )
        device.tap(*center(fields[index]))
        time.sleep(2)
        device.type_text(text)
        time.sleep(1)
        fields = find_text_fields(device.dump_ui())
        typed = fields[index].get("text") if len(fields) > index else None
        if typed == text:
            return
        print(f"   [warn] field reads {typed!r}, not {text!r}; retyping")
        device.key_event(KEY_MOVE_END)
        for _ in range(len(typed or "")):
            device.key_event(KEY_DELETE)
    require(False, f"the field would not take {text!r}", device, "bad_typing")


def step_format(device: Device) -> None:
    """Makes the body's line a heading, through the markup strip.

    H1 rather than bold, because a heading acts on the line the caret is
    in while a mark needs a selected run -- and selecting a run over adb
    means dragging two handles, the least reproducible gesture there is.
    """
    step("Putting the caret in the body")
    fields = find_text_fields(device.dump_ui())
    device.tap(*center(fields[1]))
    time.sleep(1.5)
    device.key_event(KEY_MOVE_END)
    device.hide_keyboard()

    step("Opening the markup strip")
    tap_control_until(
        device,
        lambda t: find_labelled(t, FORMATTING),
        lambda t: find_labelled(t, HEADING_1) is not None,
        "formatting button",
    )

    step("Making the body a heading")
    # The heading control reads as on when the line under the caret *is*
    # a heading, so that is the shell's own answer to whether the press
    # did anything.
    tree = tap_until(
        device,
        locate=lambda t: find_labelled(t, HEADING_1),
        predicate=_heading_applied,
        attempts=6,
    )
    require(
        _heading_applied(tree),
        "the H1 control never read as on, so the caret was not in the body "
        "when the markup strip opened",
        device,
        "heading_not_applied",
    )

    step("Closing the markup strip")
    tap_control_until(
        device,
        lambda t: find_labelled(t, CLOSE_FORMATTING),
        lambda t: find_labelled(t, HEADING_1) is None,
        "close-formatting button",
    )
    ok("body formatted as Heading 1")


def _heading_applied(tree: ET.ElementTree) -> bool:
    heading = find_labelled(tree, HEADING_1)
    return heading is not None and is_on(heading)


def step_label(device: Device) -> None:
    """Adds a label by typing `#gplabel` and accepting the offer to make
    it: the in-editor picker, which creates and attaches in one tap."""
    step("Typing a hashtag at the end of the body")
    fields = find_text_fields(device.dump_ui())
    device.tap(*center(fields[1]))
    time.sleep(2)
    device.key_event(KEY_MOVE_END)
    # A space first: a `#` is a hashtag only at the start of a word, which
    # is `hashtagUnderCaret`'s rule and not an accident of this check.
    device.key_event(KEY_SPACE)
    device.type_text(f"#{LABEL_TEXT}")
    time.sleep(1)

    step("Accepting the offer to create the label")
    tap_labelled(device, CREATE_LABEL, timeout=10.0)
    tree = wait_for_ui(
        device,
        lambda t: find_labelled(t, LABEL_TEXT) is not None,
        timeout=10.0,
    )
    require(
        find_labelled(tree, LABEL_TEXT) is not None,
        f"no {LABEL_TEXT!r} chip under the note after accepting the offer",
        device,
        "no_label_chip",
    )
    ok(f"label {LABEL_TEXT!r} created and attached")


def step_back_to_list(device: Device) -> None:
    step("Going back to the notes list")
    device.hide_keyboard()
    tap_labelled(device, BACK)
    tree = require_visible(
        device, TITLE_TEXT, "the note's card never appeared on the list",
        timeout=12.0,
    )
    text = visible_text(tree)
    for expected in (TITLE_TEXT, BODY_TEXT, LABEL_TEXT):
        require(
            expected in text,
            f"expected {expected!r} on the note's card, not found",
            device,
            "card_missing_content",
        )
    ok("the card shows title, body and label")


def step_restart(device: Device) -> None:
    step("Force-stopping and relaunching (persistence check)")
    device.shell("am", "force-stop", APP_ID)
    time.sleep(2)
    device.shell("am", "start", "-n", ACTIVITY)
    tree = require_visible(
        device,
        TITLE_TEXT,
        "the note did not survive a cold restart -- persistence is broken",
        timeout=30.0,
    )
    text = visible_text(tree)
    for expected in (BODY_TEXT, LABEL_TEXT):
        require(
            expected in text,
            f"expected {expected!r} after a cold restart, not found",
            device,
            "restart_missing_content",
        )
    ok("the note survived a full app restart")


def step_sync(device: Device) -> None:
    """Asks for a pass from the sync screen and waits for it to settle.

    A record pass waits at the network in steps, so it can be in flight
    while the screen is idle; this script cannot read the core's
    `pass_in_flight`, so it waits on what the screen publishes for it.
    *Sync now* is swapped for a progress indicator from the press until
    the schedule says no pass is in flight
    (`mobile/doc/architecture/sync.md`, "Sync now resolves on the
    schedule"), and "Everything is synced" needs no row owed, no edit
    unsealed and no picture owed. Settled is both. Pressing more than once
    is not impatience: a press may join a pass that sealed nothing yet.
    """
    step("Syncing from the sync screen")
    tap_control_until(
        device,
        lambda t: find_labelled(t, SYNC_STATUS)
        or find_containing(t, SYNC_STATUS),
        lambda t: find_labelled(t, SYNC_NOW) is not None,
        "sync icon",
    )

    def settled(tree: ET.ElementTree) -> bool:
        # Both halves: the sentence also rides on the list's own status
        # icon, so "everything is synced" alone would be satisfied by a
        # screen that never opened.
        return (
            find_labelled(tree, SYNC_NOW) is not None
            and EVERYTHING_SYNCED in visible_text(tree)
        )

    tree = tap_until(
        device,
        locate=lambda t: find_labelled(t, SYNC_NOW),
        predicate=settled,
        attempts=12,
        interval=3.0,
    )
    require(
        settled(tree),
        "the sync screen never said everything was synced -- something is "
        "still owed, held or quarantined",
        device,
        "never_synced",
    )
    ok(f"sync screen says {EVERYTHING_SYNCED!r}")


def leave_sync_screen(device: Device) -> None:
    tap_labelled(device, BACK)
    time.sleep(2)


def step_delete(device: Device) -> None:
    """Moves the note to the trash from the editor's more sheet, through
    the question the editor asks first; takes that back once with the
    notice's Undo, and sees the note return to the list; then trashes it
    again, which is what the steps after this one read."""
    _open_the_note(device, "Opening the note again")
    tree = _delete_from_the_editor(device)

    step("Taking it back with the notice's Undo")
    # Tapped from the tree that saw the notice: the notice is up for
    # seconds, and a second dump could outlast it.
    device.tap(*center(find_labelled(tree, UNDO)))
    tree = wait_for_ui(
        device,
        lambda t: TITLE_TEXT in visible_text(t)
        and TRASH_NOTICE not in visible_text(t),
        timeout=12.0,
    )
    require(
        TITLE_TEXT in visible_text(tree)
        and TRASH_NOTICE not in visible_text(tree),
        "the note did not come back to the list after Undo, or the notice "
        "stayed up",
        device,
        "undo_did_not_restore",
    )
    ok("Undo put the note back on the list")

    _open_the_note(device, "Opening the note once more")
    _delete_from_the_editor(device)


def _open_the_note(device: Device, what: str) -> None:
    step(what)
    tree = require_visible(
        device, TITLE_TEXT, "the note is not on the list to reopen",
        timeout=12.0,
    )
    card = find_containing(tree, TITLE_TEXT)
    require(card is not None, "the note's card is not on screen", device,
            "no_card")
    tap_card(device, card)
    tree = wait_for_ui(device, editor_is_open, timeout=12.0)
    require(
        editor_is_open(tree),
        "the editor never reopened on the note",
        device,
        "editor_never_reopened",
    )


def _delete_from_the_editor(device: Device) -> ET.ElementTree:
    """More, Delete, and Delete in the question; answers the tree that
    shows the notice with its Undo, the note off the list beneath it."""
    step("Deleting it to the trash")
    device.hide_keyboard()
    tap_control_until(
        device,
        lambda t: find_labelled(t, MORE),
        lambda t: find_labelled(t, DELETE) is not None,
        "more button",
    )
    tap_labelled(device, DELETE)
    require_visible(
        device,
        TRASH_QUESTION,
        f"no {TRASH_QUESTION!r} confirmation after choosing delete",
        timeout=12.0,
    )
    tap_labelled(device, DELETE)
    # Dumps back to back: the notice is up for about four seconds, and a
    # dump on a loaded host can take most of that.
    tree = wait_for_ui(
        device, _trashed_with_notice, timeout=12.0, interval=0.0
    )
    require(
        _trashed_with_notice(tree),
        f"the editor did not close, the deleted note is still on the list, "
        f"or there is no {TRASH_NOTICE!r} notice with {UNDO!r}",
        device,
        "no_trash_notice",
    )
    ok("the note left the notes list, and the list offers Undo")
    return tree


def _trashed_with_notice(tree: ET.ElementTree) -> bool:
    text = visible_text(tree)
    return (
        not editor_is_open(tree)
        and TITLE_TEXT not in text
        and TRASH_NOTICE in text
        and find_labelled(tree, UNDO) is not None
    )


def step_trash(device: Device) -> None:
    step("Looking for it in the trash")
    tap_labelled(device, OPEN_DRAWER)
    tap_labelled(device, TRASH)
    require_visible(
        device,
        TITLE_TEXT,
        "the deleted note is not in the trash either -- it is simply gone",
        timeout=12.0,
    )
    ok("the note is in the trash")


# --------------------------------------------------------------------------
# Reading what the core wrote
# --------------------------------------------------------------------------


@contextlib.contextmanager
def on_device_database(device: Device):
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "keepclone.sqlite"
        device.pull_database(path)
        connection = sqlite3.connect(path)
        try:
            yield connection.cursor()
        finally:
            connection.close()


def note_entry(cursor) -> list[tuple[str, dict]]:
    """Every note_index entry titled TITLE_TEXT, as (record id, Note).

    The keys read from the core's serde shape of `Note`
    (`keepclone-document/src/model.rs`): `title`; `meta`, a map from a
    `MetaKey` variant name to `{"Bool": ...}`, `{"Integer": ...}` or
    `{"Text": ...}`; `labels`, the label ids; and `lines`, each with
    `text.spans[].text` and `heading` ("None", "One", "Two").
    """
    cursor.execute("SELECT record_id, note FROM note_index")
    found = []
    for record_id, note in cursor.fetchall():
        parsed = json.loads(note)
        if parsed.get("title") == TITLE_TEXT:
            found.append((record_id, parsed))
    return found


def line_texts(note: dict) -> list[tuple[str, str]]:
    """Each line of [note] as (its text, its heading)."""
    lines = []
    for line in note.get("lines") or []:
        spans = (line.get("text") or {}).get("spans") or []
        text = "".join(span.get("text") or "" for span in spans)
        lines.append((text, line.get("heading")))
    return lines


def meta_value(note: dict, key: str):
    """The plain value of the register [key], or None when it is unset."""
    value = (note.get("meta") or {}).get(key)
    if not isinstance(value, dict) or len(value) != 1:
        return None
    return next(iter(value.values()))


def read_index_entry(device: Device, what: str) -> tuple[str, dict]:
    """The note's index entry, read where the screen has just walked it.

    Polled for a few seconds, because the walk that fills it answers a
    view's read and its write is a transaction of its own; but required,
    never skipped, so the content assertions cannot pass on nothing.
    """
    found: list[tuple[str, dict]] = []
    for _ in range(6):
        with on_device_database(device) as cursor:
            found = note_entry(cursor)
        if found:
            break
        time.sleep(2)
    require(
        len(found) == 1,
        f"expected one note_index entry titled {TITLE_TEXT!r} {what}, found "
        f"{len(found)} -- the walk that drew the note wrote no entry",
        device,
        "db_no_index_entry",
    )
    return found[0]


def check_content(device: Device) -> str:
    """Asserts the walked note's content, and answers with its record id."""
    step("Reading the note index the list's walk filled")
    record_id, note = read_index_entry(device, "on the list")
    headings = [
        text for text, heading in line_texts(note)
        if heading == "One" and BODY_TEXT in text
    ]
    require(
        len(headings) == 1,
        f"expected one level-1 heading line holding {BODY_TEXT!r}, found "
        f"{line_texts(note)}",
        device,
        "db_no_heading",
    )
    require(
        f"#{LABEL_TEXT}" not in " ".join(t for t, _ in line_texts(note)),
        "the #hashtag stayed in the body after the label was made",
        device,
        "db_hashtag_left",
    )
    require(
        meta_value(note, "Pinned") is True,
        f"the note is not pinned in its entry: {note.get('meta')}",
        device,
        "db_not_pinned",
    )
    # Every note is minted with a place in the user's own order
    # (`doc/adr/0015-ordering-via-rank-strings.md`).
    require(
        bool(meta_value(note, "Rank")),
        "the note was created without a rank",
        device,
        "db_no_rank",
    )
    require(
        meta_value(note, "TrashedAt") is None,
        "the note is trashed before anything deleted it",
        device,
        "db_trashed_early",
    )
    labels = note.get("labels") or []
    require(
        len(labels) == 1,
        f"expected the note to carry one label id, found {labels}",
        device,
        "db_label_count",
    )
    ok(
        f"note {record_id}: {TITLE_TEXT!r}, a level-1 heading "
        f"{headings[0]!r}, pinned, ranked, one label id {labels[0]}"
    )
    return record_id


def check_trashed(device: Device, record_id: str) -> None:
    step("Reading the note index the trash's walk filled")
    found_id, note = read_index_entry(device, "in the trash")
    require(
        found_id == record_id,
        f"the trashed entry is {found_id}, not the note {record_id}",
        device,
        "db_other_note",
    )
    stamp = meta_value(note, "TrashedAt")
    require(
        isinstance(stamp, int) and stamp > 0,
        f"the note carries no trash stamp: {note.get('meta')}",
        device,
        "db_not_trashed",
    )
    ok(f"the note carries TrashedAt {stamp}")


def check_sync(device: Device, record_id: str) -> bytes:
    """Asserts that nothing is owed, and answers with the note's delivered
    version.

    There is no "synced" column. An edit is owed with no outbox row until a
    pass seals it (`due_at` set); the seal writes a `sync_outbox` row and
    the record's `exported_version`; the ack deletes the row and sets
    `delivered_version` to it. So synced is: no outbox row, nothing due,
    the note delivered as far as it was exported, nothing quarantined or
    waiting, no rejoin verdict owed, and the cursor `ok` and past zero.
    """
    step("Reading the core's sync tables")
    with on_device_database(device) as cursor:
        facts = _sync_facts(cursor, record_id)
    for failure in _sync_failures(facts):
        require(False, failure, device, "db_not_synced")
    ok(
        f"outbox empty, nothing due, the note delivered, records "
        f"{facts['types']}, cursor at {facts['cursor'][0]}"
    )
    return facts["note"][1]


def _sync_facts(cursor, record_id: str) -> dict:
    def one(sql: str, *args):
        cursor.execute(sql, args)
        return cursor.fetchone()

    cursor.execute("SELECT type, COUNT(*) FROM sync_records GROUP BY type")
    return {
        "types": dict(cursor.fetchall()),
        "outbox": one("SELECT COUNT(*) FROM sync_outbox")[0],
        "due": one("SELECT COUNT(*) FROM sync_records "
                   "WHERE due_at IS NOT NULL")[0],
        "quarantined": one("SELECT COUNT(*) FROM sync_quarantine")[0],
        "waiting": one("SELECT COUNT(*) FROM sync_waiting")[0],
        "rereads": one("SELECT COUNT(*) FROM sync_records "
                       "WHERE awaiting_reread != 0")[0],
        "note": one(
            "SELECT exported_version, delivered_version, type "
            "FROM sync_records WHERE record_id = ?",
            record_id,
        ),
        "cursor": one(
            "SELECT cursor, account_state FROM sync_cursor WHERE id = 1"
        ),
    }


def _sync_failures(facts: dict) -> list[str]:
    failures = []
    if facts["outbox"]:
        failures.append(f"{facts['outbox']} row(s) still in sync_outbox")
    if facts["due"]:
        failures.append(f"{facts['due']} record(s) still owe a seal")
    if facts["quarantined"] or facts["waiting"]:
        failures.append(
            f"{facts['quarantined']} quarantined and {facts['waiting']} "
            "waiting row(s)"
        )
    if facts["rereads"]:
        failures.append(f"{facts['rereads']} record(s) await a re-read")
    note = facts["note"]
    if note is None or note[2] != "note":
        failures.append("the note has no row in sync_records")
    elif note[1] is None or note[0] != note[1]:
        failures.append("the note is not delivered as far as it was exported")
    if facts["types"].get("labels") != 1:
        failures.append(f"expected one labels record: {facts['types']}")
    cursor = facts["cursor"]
    if cursor is None or cursor[1] != "ok" or not cursor[0] > 0:
        failures.append(f"the cursor row reads {cursor}")
    return failures


def run_golden_path(device: Device, server_url: str) -> None:
    step_enrol(device, server_url)
    step_create(device)
    step_edit(device)
    step_format(device)
    step_label(device)
    step_back_to_list(device)
    record_id = check_content(device)
    step_restart(device)
    step_sync(device)
    delivered = check_sync(device, record_id)
    leave_sync_screen(device)
    step_delete(device)
    step_trash(device)
    check_trashed(device, record_id)
    step_sync(device)
    delivered_after = check_sync(device, record_id)
    require(
        delivered_after != delivered,
        "the note's delivered version did not move, so the delete never "
        "reached the server",
        device,
        "db_delete_not_synced",
    )
    ok("the delete synced: the note's delivered version moved")
    leave_sync_screen(device)


def main() -> int:
    sys.stdout.reconfigure(line_buffering=True)  # progress when piped
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--device", help="adb device serial (default: the only connected one)"
    )
    parser.add_argument(
        "--skip-build",
        action="store_true",
        help="reuse the last built APK instead of rebuilding",
    )
    parser.add_argument(
        "--server-url",
        default=DEFAULT_SERVER_URL,
        help="the server the app enrols on, as the device sees it "
        f"(default: {DEFAULT_SERVER_URL})",
    )
    args = parser.parse_args()

    device = Device(args.device)
    try:
        step("Checking what this run needs")
        require_device()
        require_server(args.server_url)
        build_and_install(device, args.skip_build)
        run_golden_path(device, args.server_url)
    except GoldenPathError as error:
        print(f"\nGOLDEN PATH FAILED: {error}", file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as error:
        print(
            f"\nGOLDEN PATH FAILED: command {error.cmd} exited "
            f"{error.returncode}",
            file=sys.stderr,
        )
        if error.stderr:
            print(error.stderr, file=sys.stderr)
        return 1

    print("\nGOLDEN PATH: ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
