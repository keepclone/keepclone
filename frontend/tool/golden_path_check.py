#!/usr/bin/env python3
"""Golden-path check for keepclone, driven end to end on a real Android
device or emulator through adb.

It walks the v1 golden path in the order a new user meets it -- enrol,
create, edit, format, label, delete, sync -- against a real server, and it is
the only check that exercises the app as shipped. Everything else stubs out
either the device or the network.

**Two kinds of assertion, deliberately kept apart.** The screens are read
from the accessibility tree (uiautomator dumps), because that is what the
user can see. Everything the screens cannot show is read straight out of the
on-device SQLite file: the heading node the formatting produced, the
`note_labels` row the picker created, the `trashed_at` stamp a delete leaves,
and the outbox draining. Neither stands in for the other -- a card can say
"gplabel" while nothing was ever written, and a row can be right while the
list never redraws.

**Most controls are found by the name they publish, but icon-only buttons
have none to publish.** Flutter maps an `IconButton`'s tooltip to Android's
`setTooltipText`, which `uiautomator dump` does not record at all, so pin,
formatting, more and close come out of the tree as anonymous buttons. The
sync icon is the near miss: it publishes a semantics label, but the label is
whatever sync is saying at that moment, so it cannot be looked up by a fixed
name either. All of them are located by their place in a row instead -- and
the row is anchored on a button that *is* named (the app bar's back or
drawer button) or on the lowest button on screen, so none of this is a pixel
coordinate and none of it breaks when the keyboard moves a bar. What it does
depend on is the order of the actions in the bar, which is why each index
below names the bar it counts along.

**It needs a running backend**, because enrolment is against a real server:
there is no mock transport in the app. Start it first, or this fails before
it touches the device.

Usage:
    cd ../backend && docker compose up --build -d   # the server it enrols on
    cd ../frontend
    fvm flutter pub get      # once, if dependencies changed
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

# Where `getApplicationSupportDirectory()` puts the database on Android,
# relative to the app's private directory (`lib/database/app_database.dart`).
DATABASE_ON_DEVICE = "files/keepclone.sqlite"

# The address typed into the login screen, which is the *device's* view of
# the server: 10.0.2.2 is the emulator's alias for the host's loopback, where
# `docker compose up` in ../backend puts it. A physical device needs
# --server-url with the host's address on the LAN instead.
DEFAULT_SERVER_URL = "http://10.0.2.2:8080"
EMULATOR_HOST_ALIAS = "10.0.2.2"

# Short, single, non-dictionary words: real words with spaces risk the
# on-screen keyboard's autocorrect mangling them mid-entry, and longer
# strings raise the odds of `adb shell input text` dropping a character.
TITLE_TEXT = "GpTitle"
BODY_TEXT = "GpBody"
LABEL_TEXT = "gplabel"

# Controls that publish a name: a widget's own text, which Flutter hands to
# Android as the content description. Grouped here because a renamed button
# is the likeliest reason this check ever breaks, and one list is a one-line
# repair.
TEST_CONNECTION = "Test connection"
CREATE_ACCOUNT = "Create a new account instead"
KIT_SAVED = "I have saved this"
KIT_BANNER_POSTPONE = "Not now"
HEADING_1 = "H1"
CREATE_LABEL = f'Create "{LABEL_TEXT}"'
DELETE = "Delete"
# The dialog that stands between the sheet's Delete and the trash. Its own
# action is called "Delete" too, but the sheet is gone by the time it is up,
# so the second tap needs no disambiguation -- only something to wait for.
TRASH_QUESTION = "Delete note?"
TRASH = "Trash"
SYNC_NOW = "Sync now"
BACK = "Back"
OPEN_DRAWER = "Open navigation menu"

# Controls that publish nothing, by their place in a row (see the module
# docstring). Each index counts along the bar its comment names.
#
# App bar of the editor, after the back button: pin, archive
# (`note_editor_screen.dart`).
PIN_ACTION = 0
# App bar of the notes list, after the drawer button: columns, sort order,
# sync status, account (`notes_list_screen.dart`). The sync icon is the only
# way in to what sync is doing -- the account screen says nothing about it
# (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
SYNC_ACTION = -2
# Bottom bar of the editor: add, colour, markup, [undo, redo], more
# (`editor_bottom_bar.dart`). Undo and redo come and go with the history,
# which is why markup is counted from the left and more from the right.
MARKUP_BUTTON = 2
MORE_BUTTON = -1
# Markup strip: H1, H2, Aa, bold, italic, underline, clear, then the close
# button pinned outside the scrolling row (`markup_toolbar.dart`).
CLOSE_FORMATTING_BUTTON = -1

# Sentences the app itself writes, asserted rather than tapped.
EVERYTHING_SYNCED = "Everything is synced"
TRASH_NOTICE = "Note moved to trash"

KEY_BACK = 4
KEY_SPACE = 62
KEY_MOVE_END = 123
KEY_DELETE = 67
KEY_ESCAPE = 111

# Long enough that the IME keeps up. `input text` drops characters when it is
# handed a whole word while the keyboard is still settling after a tap --
# "GpTitle" arriving as "Gtle" is the failure mode -- and typing a hashtag
# needs the per-keystroke pause anyway, since the label picker recomputes
# what is under the caret every time the selection moves.
KEYSTROKE_DELAY = 0.15

DEBUG_DIR = Path(tempfile.gettempdir()) / "keepclone_golden_path_debug"


class GoldenPathError(RuntimeError):
    pass


def step(message: str) -> None:
    print(f"\n== {message}")


def ok(message: str) -> None:
    print(f"   [ok] {message}")


class Device:
    """One connected device, and the four things this check does to it: look
    at the screen, touch it, type at it, and read its files."""

    def __init__(self, serial: str | None):
        self.serial = serial
        self._last_tree: ET.ElementTree | None = None

    def _adb(
        self,
        *args: str,
        binary: bool = False,
        check: bool = True,
    ) -> subprocess.CompletedProcess:
        cmd = ["adb"] + (["-s", self.serial] if self.serial else []) + list(args)
        return subprocess.run(
            cmd, check=check, capture_output=True, text=not binary
        )

    def shell(self, *args: str) -> subprocess.CompletedProcess:
        return self._adb("shell", *args)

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

        `mInputShown` and not `mIsInputViewShown` beside it: the second one
        was observed still reading true on a screen with no text field on it
        at all, and acting on that walks the app out of itself one back press
        at a time.
        """
        output = self.shell("dumpsys", "input_method").stdout
        return "mInputShown=true" in output

    def hide_keyboard(self) -> None:
        """Closes the soft keyboard, and does nothing when it is already shut.

        **The editor's bottom bar sits behind the keyboard, not above it**,
        and `uiautomator dump` reports it at its unshifted place all the
        same -- so a tap aimed at the markup or more button from a dump taken
        while typing lands on a letter key instead. This is what a user does
        about that too: put the keyboard away, then reach for the bar.

        The back key rather than escape, because AppFlowy binds escape to
        clearing the selection (`hashtag_label_picker.dart` leans on that),
        and a block style applies to the paragraph the caret is in -- so
        escape would put the keyboard away and take the formatting with it.

        Asked before it is pressed, because back on a screen with no keyboard
        up is "leave this screen" -- and twice, not until it works, so a
        reading that never changes costs one wrong press rather than walking
        the app out to the home screen.
        """
        for _ in range(2):
            if not self.keyboard_is_up():
                return
            self.key_event(KEY_BACK)
            time.sleep(1.5)

    def dump_ui(self, retries: int = 3, retry_delay: float = 1.0) -> ET.ElementTree:
        # uiautomator dump occasionally races with in-flight UI transitions
        # (the file isn't there yet for the immediate pull); retry rather
        # than fail the whole run over a one-off timing hiccup.
        last_error: Exception | None = None
        for _ in range(retries):
            try:
                self.shell("uiautomator", "dump", "/sdcard/gp_dump.xml")
                with tempfile.TemporaryDirectory() as directory:
                    local = Path(directory) / "dump.xml"
                    self._adb("pull", "/sdcard/gp_dump.xml", str(local))
                    tree = ET.parse(local)
                self._last_tree = tree
                return tree
            except (subprocess.CalledProcessError, ET.ParseError) as error:
                last_error = error
                time.sleep(retry_delay)
        raise last_error

    def screenshot(self, path: Path) -> None:
        result = self._adb("exec-out", "screencap", "-p", binary=True)
        path.write_bytes(result.stdout)

    def pull_database(self, destination: Path) -> None:
        """Copies the app's SQLite file off the device, with its sidecars.

        The `-wal` file is the reason this is not one `cat`: SQLite keeps
        recent commits there until a checkpoint, so a copy of the main file
        alone can be missing the last thing the user did -- which here is
        precisely the thing being checked. A sidecar that will not read is
        skipped rather than fatal; the main file is not.
        """
        main = self._read_app_file(DATABASE_ON_DEVICE)
        if not main:
            raise GoldenPathError(
                f"could not read {DATABASE_ON_DEVICE} from {APP_ID} -- is this "
                "a debug build? `run-as` only works on debuggable packages"
            )
        destination.write_bytes(main)
        for suffix in ("-wal", "-shm"):
            sidecar = self._read_app_file(f"{DATABASE_ON_DEVICE}{suffix}")
            if sidecar:
                destination.with_name(destination.name + suffix).write_bytes(
                    sidecar
                )

    def _read_app_file(self, path: str) -> bytes | None:
        result = self._adb(
            "shell", "run-as", APP_ID, "cat", path, binary=True, check=False
        )
        return result.stdout if result.returncode == 0 else None

    def save_debug_snapshot(self, label: str) -> None:
        DEBUG_DIR.mkdir(parents=True, exist_ok=True)
        try:
            self.screenshot(DEBUG_DIR / f"{label}.png")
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


def center(bounds: str) -> tuple[int, int]:
    x1, y1, x2, y2 = parse_bounds(bounds)
    return (x1 + x2) // 2, (y1 + y2) // 2


def all_nodes(tree: ET.ElementTree):
    return tree.iter("node")


def labels_of(node) -> tuple[str, str]:
    """What a node answers to: its text, and its content description.

    Flutter puts a field's contents in the first and everything else's
    visible text in the second, and which of the two carries a given control
    is not worth a caller knowing.
    """
    return node.get("text") or "", node.get("content-desc") or ""


def find_labelled(tree: ET.ElementTree, label: str):
    """The node a user would tap for [label], preferring a clickable one.

    A list tile publishes one merged node that is both named and clickable,
    but a control whose name comes from a child publishes two -- and it is
    the clickable ancestor whose bounds are worth tapping.
    """
    matches = [node for node in all_nodes(tree) if label in labels_of(node)]
    for node in matches:
        if node.get("clickable") == "true":
            return node
    return matches[0] if matches else None


def find_containing(tree: ET.ElementTree, text: str):
    """The clickable node whose name *contains* [text].

    For the things Flutter merges into one node: a note's card publishes its
    title and its preview as a single description, so nothing on the list can
    be found by an exact name.
    """
    for node in all_nodes(tree):
        if node.get("clickable") != "true":
            continue
        if any(text in label for label in labels_of(node)):
            return node
    return None


def editor_is_open(tree: ET.ElementTree) -> bool:
    """Whether a note's editor is the screen on top.

    A back button and a field, rather than the title field's hint: a hint is
    published only while the field is empty, so a check that waited for one
    would wait forever on the second visit to a note that has a title. The
    other screens reached from the list carry a back button but no field.
    """
    return (
        find_labelled(tree, BACK) is not None and len(find_text_fields(tree)) > 0
    )


def find_exact_text(tree: ET.ElementTree, text: str):
    """A node named exactly [text], and nothing more.

    What separates a label chip from a body that merely mentions the same
    word -- `visible_text` cannot, and that difference is the whole point of
    the label assertion.
    """
    for node in all_nodes(tree):
        if text in labels_of(node):
            return node
    return None


def all_buttons(tree: ET.ElementTree) -> list:
    return [
        node
        for node in all_nodes(tree)
        if node.get("class") == "android.widget.Button"
    ]


def _centre_y(node) -> int:
    _, top, _, bottom = parse_bounds(node.get("bounds"))
    return (top + bottom) // 2


def buttons_beside(tree: ET.ElementTree, anchor) -> list:
    """Every button on [anchor]'s row, left to right."""
    _, top, _, bottom = parse_bounds(anchor.get("bounds"))
    middle = (top + bottom) // 2
    tolerance = max(1, (bottom - top) // 2)
    row = [
        button
        for button in all_buttons(tree)
        if abs(_centre_y(button) - middle) <= tolerance
    ]
    row.sort(key=lambda node: parse_bounds(node.get("bounds"))[0])
    return row


def app_bar_actions(tree: ET.ElementTree) -> list:
    """The app bar's action buttons, left to right.

    Anchored on the leading button -- back on a pushed route, the drawer on
    the list -- because that is the one button up there Flutter names, and
    the actions are simply the rest of its row.
    """
    # Tested against None rather than for truth: an ElementTree element with
    # no children is falsy, so `a or b` here would throw away every node it
    # was meant to find.
    leading = find_labelled(tree, BACK)
    if leading is None:
        leading = find_labelled(tree, OPEN_DRAWER)
    if leading is None:
        return []
    return buttons_beside(tree, leading)[1:]


def bottom_bar_buttons(tree: ET.ElementTree) -> list:
    """The bottom bar's buttons, left to right.

    Anchored on the lowest button on screen so it follows the bar when the
    keyboard pushes it up. Only meaningful on a screen whose bottom bar is
    the lowest thing on it, which the editor's is and the notes list's --
    with its floating action button -- is not.
    """
    buttons = all_buttons(tree)
    if not buttons:
        return []
    return buttons_beside(tree, max(buttons, key=_centre_y))


def find_fab(tree: ET.ElementTree):
    buttons = [
        button for button in all_buttons(tree) if button.get("clickable") == "true"
    ]
    if not buttons:
        return None
    # The FAB publishes no name either, so it is found by shape: it is the
    # bottom-most button on the list screen.
    return max(buttons, key=lambda node: parse_bounds(node.get("bounds"))[1])


def find_text_fields(tree: ET.ElementTree) -> list:
    """Every editable field on screen, top to bottom.

    Flutter publishes a `TextField` as an `EditText`, and reading them by
    position is what lets the login screen's address field be found before
    anything has been typed into it -- its label is decoration, drawn as a
    node of its own.
    """
    fields = [
        node
        for node in all_nodes(tree)
        if node.get("class") == "android.widget.EditText"
    ]
    fields.sort(key=lambda node: parse_bounds(node.get("bounds"))[1])
    return fields


def visible_text(tree: ET.ElementTree) -> str:
    parts = []
    for node in all_nodes(tree):
        parts.extend(labels_of(node))
    return " ".join(part for part in parts if part)


def body_tap_point(tree: ET.ElementTree) -> tuple[int, int] | None:
    """Where to tap to put the caret in the note's first line.

    Just under the title field, and not in the middle of the editor: the
    title rides *inside* the editor's own header (`note_editor_screen.dart`),
    so the middle of the editor's bounds is blank space below the document,
    where a tap lands on no block at all and leaves the caret nowhere.

    Half the title field's own height below it, rather than a pixel count,
    so the offset scales with the device's density.

    **Dump the tree after the title has been typed, not before.** The title
    wraps over as many lines as it needs (`B017`), so the field's height --
    and with it where the body starts -- depends on what is in it. Read off
    an empty field, this point lands inside a title that has since grown.
    """
    fields = find_text_fields(tree)
    if not fields:
        return None
    x1, top, x2, bottom = parse_bounds(fields[0].get("bounds"))
    return (x1 + x2) // 2, bottom + (bottom - top) // 2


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
    """Polls dump_ui() until predicate(tree) is truthy. Screen transitions
    (navigation, async note creation, a sync in flight) don't complete on a
    fixed schedule, so polling is far less flaky than a single sleep.

    Returns the last tree either way; callers should still assert on it via
    require() so a timeout produces a clear failure and a debug dump.
    """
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
    """Re-taps whatever locate(tree) finds until predicate(tree) is true.

    The native launch splash can cover the screen (and swallow touches) for a
    variable, sometimes 10+ second, stretch even after the Flutter semantics
    tree underneath already reflects real content -- there is no fixed delay
    that reliably outlasts it. Retapping is idempotent here (the target,
    re-located fresh each time, is the same widget until the screen actually
    changes) and self-corrects however long the splash lingers.

    It is also what drives a sync: "sync now" is safe to press again, and
    pressing it until the status settles is what a user does.
    """
    tree = device.dump_ui()
    for _ in range(attempts):
        if predicate(tree):
            return tree
        target = locate(tree)
        if target is not None:
            device.tap(*center(target.get("bounds")))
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
    device.tap(*center(node.get("bounds")))


def tap_if_present(device: Device, label: str, timeout: float = 5.0) -> bool:
    """Taps [label] if it turns up, and says whether it did.

    For the controls whose presence is a state rather than a step -- the
    standing recovery-kit prompt is up when nobody has answered it, and the
    check is not the thing that decides that.
    """
    tree = wait_for_ui(
        device, lambda t: find_labelled(t, label) is not None, timeout=timeout
    )
    node = find_labelled(tree, label)
    if node is None:
        return False
    device.tap(*center(node.get("bounds")))
    return True


def tap_in_bar(device: Device, bar: list, index: int, what: str) -> None:
    """Taps the button at [index] of [bar], an icon-only control."""
    require(
        -len(bar) <= index < len(bar),
        f"no {what}: wanted button {index} of a bar holding {len(bar)}",
        device,
        f"no_{_slug(what)}",
    )
    device.tap(*center(bar[index].get("bounds")))


def button_at(bar: list, index: int):
    return bar[index] if -len(bar) <= index < len(bar) else None


def tap_bar_until(
    device: Device,
    bar_of,
    index: int,
    predicate,
    what: str,
) -> ET.ElementTree:
    """Taps the button at [index] of a bar until [predicate] holds.

    Icon-only buttons are located by geometry, and geometry moves: a bar
    slides while the keyboard opens or closes, so a tap aimed from a dump
    taken a moment earlier can land on the screen behind it. Re-locating the
    bar in a fresh tree and pressing again is what makes that self-correct,
    and every one of these presses is idempotent -- the button is the same
    button until the screen it is on changes.
    """
    tree = tap_until(
        device,
        locate=lambda t: button_at(bar_of(t), index),
        predicate=predicate,
        attempts=6,
        interval=2.0,
    )
    require(predicate(tree), f"the {what} did nothing", device, _slug(what))
    return tree


def tap_card(device: Device, node) -> None:
    """Taps a note's card without hitting the controls it carries.

    A quarter of the way across rather than in the middle: a card publishes
    itself as one node, and its own pin and archive buttons sit inside those
    bounds on the right.
    """
    x1, y1, x2, y2 = parse_bounds(node.get("bounds"))
    device.tap(x1 + (x2 - x1) // 4, (y1 + y2) // 2)


def require_visible(
    device: Device,
    text: str,
    why: str,
    timeout: float = 8.0,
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
        line for line in listing.splitlines()[1:] if line.strip().endswith("device")
    ]
    if not connected:
        raise GoldenPathError(
            "no adb device or emulator connected -- start one and try again"
        )


def require_server(server_url: str) -> None:
    """Fails here rather than as a login screen that will not connect.

    The app enrols on a real server, so a missing backend is the single most
    likely reason this check cannot run at all, and "connection refused" said
    now beats a screenshot of a stuck button three minutes into a build.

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
            f"no keepclone server answered at {url} ({error}) -- start it with "
            "`cd ../backend && docker compose up --build -d`"
        ) from error
    if not info.get("registration_open"):
        raise GoldenPathError(
            f"the server at {url} has registration closed, and this check "
            "enrols by creating an account"
        )
    ok(f"server at {url} is up, api version {info.get('api_version')}")


ABI_TO_TARGET_PLATFORM = {
    "x86_64": "android-x64",
    "x86": "android-x86",
    "arm64-v8a": "android-arm64",
    "armeabi-v7a": "android-arm",
}


def build_and_install(device: Device, skip_build: bool) -> None:
    if not skip_build:
        step("Building debug APK")
        # Restrict to the connected device's ABI: `flutter build apk` builds
        # all 4 ABIs by default, which is much slower than `flutter run`'s
        # single-ABI build for no benefit when installing to one device.
        abi = device.shell("getprop", "ro.product.cpu.abi").stdout.strip()
        target_platform = ABI_TO_TARGET_PLATFORM.get(abi)
        build_args = ["fvm", "flutter", "build", "apk", "--debug"]
        if target_platform:
            build_args += ["--target-platform", target_platform]
        else:
            print(f"   [warn] unrecognized ABI {abi!r}, building for all platforms")
        subprocess.run(build_args, cwd=PROJECT_DIR, check=True)
        ok("build succeeded")

    step("Installing on device")
    apk = PROJECT_DIR / "build/app/outputs/flutter-apk/app-debug.apk"
    require(apk.exists(), f"APK not found at {apk}", device, "no_apk")
    device._adb("install", "-r", str(apk))
    ok("installed")


# --------------------------------------------------------------------------
# The golden path, one step at a time
# --------------------------------------------------------------------------


def step_enrol(device: Device, server_url: str) -> None:
    """Connects this device to the server by creating an account on it.

    The other half of enrolment -- joining an existing account with its
    recovery kit -- is deliberately not driven here: it needs a kit from
    somewhere, and what this check is for is the path a first device takes.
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
        "the sign-in gate never appeared",
        device,
        "no_login_screen",
    )
    ok("sign-in gate is up")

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
        f"the server at {server_url} never answered the connection test, or "
        "answered with registration closed",
        device,
        "server_never_answered",
    )
    ok("server answered and offers to create an account")

    step("Creating an account")
    tap_labelled(device, CREATE_ACCOUNT)
    tree = wait_for_ui(
        device, lambda t: find_labelled(t, KIT_SAVED) is not None, timeout=20.0
    )
    require(
        find_labelled(tree, KIT_SAVED) is not None,
        "no recovery kit was shown, so the account was never created",
        device,
        "no_recovery_kit",
    )
    tap_labelled(device, KIT_SAVED)
    ok("account created and this device enrolled")

    # Answered rather than left standing, so the list underneath keeps the
    # geometry the rest of the run taps against. It is up because creating an
    # account does not record that the kit was saved -- only the reminder
    # dialog does.
    if tap_if_present(device, KIT_BANNER_POSTPONE):
        ok("standing recovery-kit prompt postponed")


def _set_server_url(device: Device, tree: ET.ElementTree, server_url: str) -> None:
    """Puts [server_url] in the address field, typing only if it has to.

    The field opens on the emulator's address, which is what most runs want,
    so the common case types nothing at all. When it does have to, it clears
    the field one keystroke per character it can see rather than by a
    select-all the platform spells differently per release.
    """
    fields = find_text_fields(tree)
    require(
        len(fields) >= 1,
        "no address field on the sign-in gate",
        device,
        "no_address_field",
    )
    field = fields[0]
    current = field.get("text") or ""
    if current == server_url:
        ok(f"address field already reads {server_url}")
        return

    device.tap(*center(field.get("bounds")))
    time.sleep(2)
    device.key_event(KEY_MOVE_END)
    for _ in range(len(current)):
        device.key_event(KEY_DELETE)
    device.type_text(server_url)
    device.key_event(KEY_ESCAPE)
    time.sleep(1)
    ok(f"typed {server_url}")


def step_create(device: Device) -> None:
    step("Tapping the FAB to create a note")
    tree = tap_until(device, locate=find_fab, predicate=editor_is_open)
    require(
        editor_is_open(tree),
        "the note editor never opened after repeatedly tapping the FAB",
        device,
        "editor_never_opened",
    )
    ok("note created and its editor opened")


def step_edit(device: Device) -> tuple[int, int]:
    """Types a title and a body, and pins the note.

    Returns where the body's first line is, which every later step that types
    into the note needs: the caret goes wherever the last tap put it, and
    only a tap can bring the keyboard back.
    """
    tree = device.dump_ui()
    fields = find_text_fields(tree)
    require(len(fields) > 0, "no title field", device, "no_title_field")

    step("Typing the title")
    _type_into_title(device, fields[0])

    step("Typing the body")
    body_point = body_tap_point(device.dump_ui())
    require(body_point is not None, "no body to tap into", device, "no_body")
    device.tap(*body_point)
    time.sleep(2)
    device.type_text(BODY_TEXT)
    require_visible(
        device,
        BODY_TEXT,
        f"typed {BODY_TEXT!r} into the body and it did not appear -- either "
        "the caret was never placed, or the keyboard dropped characters",
    )
    ok("title and body typed")

    step("Pinning the note")
    tree = device.dump_ui()
    tap_in_bar(device, app_bar_actions(tree), PIN_ACTION, "pin button")
    time.sleep(1)
    ok("pinned")
    return body_point


def _type_into_title(device: Device, title) -> None:
    """Types the title, and makes sure that is what landed.

    Read back rather than assumed: the title field is the one place a
    dropped character would go unnoticed until the database assertion at the
    far end of the run, and re-reading it is cheap. Cleared and retyped once
    before giving up, because a second attempt into a settled keyboard
    usually lands.
    """
    for attempt in range(2):
        device.tap(*center(title.get("bounds")))
        time.sleep(2)
        device.type_text(TITLE_TEXT)
        time.sleep(1)

        fields = find_text_fields(device.dump_ui())
        typed = fields[0].get("text") if fields else None
        if typed == TITLE_TEXT:
            return
        print(f"   [warn] title reads {typed!r}, not {TITLE_TEXT!r}; retyping")
        device.key_event(KEY_MOVE_END)
        for _ in range(len(typed or "")):
            device.key_event(KEY_DELETE)
    require(False, f"the title would not take {TITLE_TEXT!r}", device, "bad_title")


def step_format(device: Device) -> None:
    """Makes the body a heading, through the markup strip.

    H1 rather than bold, because a block style acts on the paragraph the
    caret is in while a character style needs a selected run -- and selecting
    a run over adb means long-pressing and dragging two handles, which is the
    least reproducible gesture there is.
    """
    step("Putting the keyboard away to reach the bottom bar")
    device.hide_keyboard()

    step("Opening the markup strip")
    tap_bar_until(
        device,
        bottom_bar_buttons,
        MARKUP_BUTTON,
        lambda t: find_labelled(t, HEADING_1) is not None,
        "markup button",
    )

    step("Making the body a heading")
    # The editor keeps its selection across this tap: AppFlowy holds it on
    # the EditorState rather than deriving it from Flutter's focus, which is
    # what makes the strip act on the text the user left the caret in.
    #
    # Waited on rather than assumed: the H1 button lights up when the
    # paragraph under the caret *is* a heading, so that is the app's own
    # answer to whether the press did anything.
    tree = tap_until(
        device,
        locate=lambda t: find_labelled(t, HEADING_1),
        predicate=_heading_applied,
        attempts=6,
    )
    require(
        _heading_applied(tree),
        "the H1 button never lit up, so the caret was not in the body when "
        "the markup strip opened",
        device,
        "heading_not_applied",
    )

    step("Closing the markup strip")
    tap_bar_until(
        device,
        bottom_bar_buttons,
        CLOSE_FORMATTING_BUTTON,
        lambda t: find_labelled(t, HEADING_1) is None,
        "close-formatting button",
    )
    ok("body formatted as Heading 1")


def _heading_applied(tree: ET.ElementTree) -> bool:
    heading = find_labelled(tree, HEADING_1)
    return heading is not None and heading.get("selected") == "true"


def step_label(device: Device, body_point: tuple[int, int]) -> None:
    """Adds a label by typing `#gplabel` and accepting the offer to create it.

    The in-editor picker rather than the label-selection screen, because that
    screen can only tick existing labels on and off -- creating one there
    means a detour through the drawer.
    """
    step("Typing a hashtag in the body")
    device.tap(*body_point)
    time.sleep(2)
    # A space first: a `#` is only a hashtag at the start of a word, which is
    # `hashtagUnderCaret`'s rule and not an accident of this check.
    device.key_event(KEY_SPACE)
    device.type_text(f"#{LABEL_TEXT}")
    time.sleep(1)

    step("Accepting the offer to create the label")
    tap_labelled(device, CREATE_LABEL, timeout=10.0)
    time.sleep(2)

    tree = device.dump_ui()
    require(
        find_exact_text(tree, LABEL_TEXT) is not None,
        f"no {LABEL_TEXT!r} chip under the note after completing the hashtag",
        device,
        "no_label_chip",
    )
    ok(f"label {LABEL_TEXT!r} created and attached")


def step_back_to_list(device: Device) -> None:
    step("Going back to the notes list")
    tap_labelled(device, BACK)
    tree = require_visible(
        device,
        TITLE_TEXT,
        "the note's card never appeared on the list",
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
    """Asks for a sync from the sync screen and waits for it to settle.

    Pressing the button more than once is not impatience: an edit is
    debounced before it becomes a queue row (`SnapshotQueue`), so the first
    press can honestly have nothing to send yet.
    """
    step("Syncing from the sync screen")
    tap_bar_until(
        device,
        app_bar_actions,
        SYNC_ACTION,
        lambda t: find_labelled(t, SYNC_NOW) is not None,
        "sync icon",
    )

    def settled(tree: ET.ElementTree) -> bool:
        # Both halves matter: the sentence also rides on the notes list's own
        # status icon, so "everything is synced" alone would be satisfied by
        # a screen that never opened.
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
        "still queued, held or quarantined",
        device,
        "never_synced",
    )
    ok(f"sync screen says {EVERYTHING_SYNCED!r}")
    tap_labelled(device, BACK)
    time.sleep(2)


def step_delete(device: Device) -> None:
    """Opens the note and moves it to the trash from the more sheet, through
    the question the editor asks first."""
    step("Opening the note again")
    tree = require_visible(
        device, TITLE_TEXT, "the note is not on the list to reopen", timeout=12.0
    )
    card = find_containing(tree, TITLE_TEXT)
    require(card is not None, "the note's card is not tappable", device, "no_card")
    tap_card(device, card)
    tree = wait_for_ui(device, editor_is_open, timeout=12.0)
    require(
        editor_is_open(tree),
        "the editor never reopened on the note",
        device,
        "editor_never_reopened",
    )

    step("Deleting it to the trash")
    device.hide_keyboard()
    tap_bar_until(
        device,
        bottom_bar_buttons,
        MORE_BUTTON,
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
    require_visible(
        device,
        TRASH_NOTICE,
        f"no {TRASH_NOTICE!r} notice after deleting",
        timeout=12.0,
    )
    ok("the note was moved to the trash, with an undo offered")

    tree = wait_for_ui(
        device, lambda t: TITLE_TEXT not in visible_text(t), timeout=12.0
    )
    require(
        TITLE_TEXT not in visible_text(tree),
        "the deleted note is still on the notes list",
        device,
        "still_on_list",
    )
    ok("and it left the notes list")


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
    tap_labelled(device, BACK)
    time.sleep(2)


# --------------------------------------------------------------------------
# Reading what the app actually wrote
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


def document_blocks(content_json: str) -> list[tuple[str, object, str]]:
    """Every block in an AppFlowy document as (type, heading level, text).

    The stored document is `Document.toJson()`
    (`notes/data/documents_table.dart`), so this is the one place the check
    knows that shape -- flattened here rather than matched as a substring,
    because "the body is a heading" and "the word heading appears in the
    JSON" are not the same claim.
    """
    blocks: list[tuple[str, object, str]] = []

    def walk(node: dict) -> None:
        data = node.get("data") or {}
        delta = data.get("delta") or []
        text = "".join(str(operation.get("insert") or "") for operation in delta)
        blocks.append((node.get("type"), data.get("level"), text))
        for child in node.get("children") or []:
            walk(child)

    walk(json.loads(content_json)["document"])
    return blocks


def check_note(cursor, device: Device, *, trashed: bool) -> str:
    """Asserts the note row, and answers with the note's id.

    That id is also the id of its record: a note syncs as one snapshot of its
    own (`doc/adr/0011-one-snapshot-per-note.md`), which is what lets the
    sync checks below look the note up in `record_heads`.
    """
    cursor.execute(
        "SELECT id, title, pinned, rank, trashed_at FROM notes WHERE title = ?",
        (TITLE_TEXT,),
    )
    rows = cursor.fetchall()
    require(
        len(rows) == 1,
        f"expected one {TITLE_TEXT!r} note, found {len(rows)}",
        device,
        "db_note_count",
    )
    note_id, title, pinned, rank, trashed_at = rows[0]
    require(
        bool(pinned), "the note is not pinned in the database", device,
        "db_not_pinned",
    )
    # Every note carries a place in the user's own order, minted when it was
    # created (`doc/adr/0015-ordering-via-rank-strings.md`). The column is NOT
    # NULL, so a missing one would have failed the insert -- what this catches
    # is minting that ran and produced nothing.
    require(
        bool(rank), "the note was created without a rank", device,
        "db_no_rank",
    )
    if trashed:
        require(
            trashed_at is not None,
            "the note has no trashed_at stamp, so the delete never reached "
            "the row",
            device,
            "db_not_trashed",
        )
    else:
        require(
            trashed_at is None,
            "the note is already trashed before anything deleted it",
            device,
            "db_trashed_early",
        )
    ok(
        f"note row: id={note_id} title={title!r} pinned={pinned} "
        f"trashed_at={trashed_at}"
    )
    return note_id


def check_document(cursor, device: Device, note_id: str) -> None:
    cursor.execute(
        "SELECT content_json, preview FROM documents WHERE note_id = ?",
        (note_id,),
    )
    row = cursor.fetchone()
    require(
        row is not None, "the note has no document row", device, "db_no_document"
    )
    # The preview is derived by the same write that stores the content
    # (`notes/data/document_repository.dart`), and the notes list renders it
    # straight out of this column. An empty one here is a list of blank cards
    # on the next launch, with nothing else looking wrong.
    require(
        BODY_TEXT in (row[1] or ""),
        f"the stored preview does not carry {BODY_TEXT!r}: {row[1]!r}",
        device,
        "db_no_preview",
    )
    ok(f"preview: {row[1]!r}")
    blocks = document_blocks(row[0])
    headings = [
        block
        for block in blocks
        if block[0] == "heading" and block[1] == 1 and BODY_TEXT in block[2]
    ]
    require(
        len(headings) == 1,
        f"expected one level-1 heading holding {BODY_TEXT!r}, found "
        f"{len(headings)} among {blocks}",
        device,
        "db_no_heading",
    )
    ok(f"document: {headings[0][2]!r} stored as a level-1 heading")


def check_label(cursor, device: Device, note_id: str) -> None:
    cursor.execute(
        "SELECT labels.id, labels.name, labels.state "
        "FROM labels JOIN note_labels ON note_labels.label_id = labels.id "
        "WHERE note_labels.note_id = ?",
        (note_id,),
    )
    rows = cursor.fetchall()
    require(
        len(rows) == 1,
        f"expected the note to carry one label, found {len(rows)}",
        device,
        "db_label_count",
    )
    label_id, name, state = rows[0]
    require(
        name == LABEL_TEXT,
        f"the note's label is {name!r}, not {LABEL_TEXT!r}",
        device,
        "db_wrong_label",
    )
    require(
        state == "active",
        f"the label is {state!r}, not active",
        device,
        "db_label_not_active",
    )
    ok(f"label: id={label_id} name={name!r} state={state}")


def check_sync(cursor, device: Device, note_id: str) -> int:
    """Asserts that nothing is outstanding, and answers with the note's seq.

    There is no "synced" column to read: a delivered outbox row is *deleted*
    (`sync/data/record_snapshots_table.dart`), and where a record got to is
    `record_heads`. So the two halves of "it synced" are an empty outbox and
    a head for this note -- and the caller compares that seq across a later
    edit to watch the edit itself reach the server.
    """
    cursor.execute("SELECT COUNT(*) FROM record_snapshots")
    queued = cursor.fetchone()[0]
    require(
        queued == 0,
        f"{queued} record(s) still in the outbox after a sync the account "
        "screen called finished",
        device,
        "db_outbox_not_drained",
    )

    cursor.execute("SELECT COUNT(*) FROM quarantined_records")
    quarantined = cursor.fetchone()[0]
    require(
        quarantined == 0,
        f"{quarantined} version(s) arrived and could not be applied",
        device,
        "db_quarantined",
    )

    cursor.execute(
        "SELECT seq FROM record_heads WHERE record_id = ? AND kind = 'note'",
        (note_id,),
    )
    head = cursor.fetchone()
    require(
        head is not None,
        "the note has no record head, so the server never acked a version of "
        "it",
        device,
        "db_no_note_head",
    )

    cursor.execute("SELECT COUNT(*) FROM record_heads WHERE kind = 'labels'")
    require(
        cursor.fetchone()[0] == 1,
        "the labels record has no head, so the label never reached the server",
        device,
        "db_no_labels_head",
    )
    ok(
        f"outbox drained, nothing quarantined, note at seq {head[0]} and the "
        "labels record acked"
    )
    return head[0]


def check_after_editing(device: Device) -> tuple[str, int]:
    step("Reading the database the app wrote")
    with on_device_database(device) as cursor:
        note_id = check_note(cursor, device, trashed=False)
        check_document(cursor, device, note_id)
        check_label(cursor, device, note_id)
        seq = check_sync(cursor, device, note_id)
    return note_id, seq


def check_after_deleting(device: Device, note_id: str, seq_before: int) -> None:
    step("Reading the database again, after the delete")
    with on_device_database(device) as cursor:
        check_note(cursor, device, trashed=True)
        seq = check_sync(cursor, device, note_id)
        require(
            seq > seq_before,
            f"the note's record is still at seq {seq}, so the delete never "
            "reached the server",
            device,
            "db_delete_not_synced",
        )
        ok(f"the delete synced: seq moved {seq_before} -> {seq}")


def run_golden_path(device: Device, server_url: str) -> None:
    step_enrol(device, server_url)
    step_create(device)
    body_point = step_edit(device)
    step_format(device)
    step_label(device, body_point)
    step_back_to_list(device)
    step_restart(device)
    step_sync(device)
    note_id, seq = check_after_editing(device)
    step_delete(device)
    step_trash(device)
    step_sync(device)
    check_after_deleting(device, note_id, seq)


def main() -> int:
    sys.stdout.reconfigure(line_buffering=True)  # visible progress when piped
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
