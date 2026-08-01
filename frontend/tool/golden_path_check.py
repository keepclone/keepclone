#!/usr/bin/env python3
"""Golden-path regression check for keepclone, driven end-to-end on a real
Android device/emulator via adb (uiautomator dumps + input taps), the same
way this was verified manually.

Exercises: create note -> type title/document body -> pin -> add label ->
back to list -> force-stop + relaunch (persistence) -> inspect the on-device
SQLite database directly to confirm the mock sync queue drained and
sync_metadata recorded a server ack.

Elements are located dynamically from the accessibility tree (by hint text,
content-desc, or structural role) rather than hardcoded pixel coordinates,
so this survives layout/resolution changes better than a coordinate replay.
It knows the app's AppBar action order (undo, redo, pin, archive) from the
source in note_editor_screen.dart -- if that order changes, update
PIN_BUTTON_INDEX/ARCHIVE_BUTTON_INDEX below.

Usage:
    fvm flutter pub get   # once, if dependencies changed
    python3 tool/golden_path_check.py [--device SERIAL] [--skip-build]

Requires a connected/booted device or emulator (`adb devices`).
"""

from __future__ import annotations

import argparse
import subprocess
import sys
import sqlite3
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path

APP_ID = "dev.keepclone.keepclone"
ACTIVITY = f"{APP_ID}/.MainActivity"
PROJECT_DIR = Path(__file__).resolve().parent.parent

# Short, single, non-dictionary words: real words with spaces risk the
# on-screen keyboard's autocorrect mangling them mid-entry, and longer
# strings raise the odds of `adb shell input text` dropping a character.
TITLE_TEXT = "GpTitle"
BODY_TEXT = "GpBody"
LABEL_TEXT = "gplabel"

# AppBar actions in note_editor_screen.dart, left to right after Back:
# undo, redo, pin, archive. Indexed from the end rather than the start
# because undo/redo are only "clickable" once there's history to act on --
# whether they show up as clickable nodes at all can vary (observed:
# adb-injected `input text` doesn't always register as undoable the same
# way real typing does) -- but pin/archive are always the last two,
# always-enabled buttons in that row regardless.
PIN_BUTTON_INDEX = -2
ARCHIVE_BUTTON_INDEX = -1

DEBUG_DIR = Path(tempfile.gettempdir()) / "keepclone_golden_path_debug"


class GoldenPathError(RuntimeError):
    pass


def step(msg: str) -> None:
    print(f"\n== {msg}")


def ok(msg: str) -> None:
    print(f"   [ok] {msg}")


class Device:
    def __init__(self, serial: str | None):
        self.serial = serial
        self._last_tree: ET.ElementTree | None = None

    def _adb(self, *args: str, binary: bool = False) -> subprocess.CompletedProcess:
        cmd = ["adb"] + (["-s", self.serial] if self.serial else []) + list(args)
        return subprocess.run(cmd, check=True, capture_output=True, text=not binary)

    def shell(self, *args: str, binary: bool = False) -> subprocess.CompletedProcess:
        return self._adb("shell", *args, binary=binary)

    def tap(self, x: int, y: int) -> None:
        self.shell("input", "tap", str(x), str(y))

    def type_text(self, text: str) -> None:
        self.shell("input", "text", text)

    def key_event(self, code: int | str) -> None:
        self.shell("input", "keyevent", str(code))

    def dump_ui(self, retries: int = 3, retry_delay: float = 1.0) -> ET.ElementTree:
        # uiautomator dump occasionally races with in-flight UI transitions
        # (the file isn't there yet for the immediate pull); retry rather
        # than fail the whole run over a one-off timing hiccup.
        last_error: Exception | None = None
        for attempt in range(retries):
            try:
                self.shell("uiautomator", "dump", "/sdcard/gp_dump.xml")
                with tempfile.TemporaryDirectory() as d:
                    local = Path(d) / "dump.xml"
                    self._adb("pull", "/sdcard/gp_dump.xml", str(local))
                    tree = ET.parse(local)
                self._last_tree = tree
                return tree
            except (subprocess.CalledProcessError, ET.ParseError) as e:
                last_error = e
                time.sleep(retry_delay)
        raise last_error

    def screenshot(self, path: Path) -> None:
        result = self._adb("exec-out", "screencap", "-p", binary=True)
        path.write_bytes(result.stdout)

    def pull_database(self, dest: Path) -> None:
        result = self._adb(
            "shell", "run-as", APP_ID, "cat", "files/keepclone.sqlite", binary=True
        )
        dest.write_bytes(result.stdout)

    def save_debug_snapshot(self, label: str) -> None:
        DEBUG_DIR.mkdir(parents=True, exist_ok=True)
        try:
            self.screenshot(DEBUG_DIR / f"{label}.png")
        except Exception:
            pass
        if self._last_tree is not None:
            self._last_tree.write(DEBUG_DIR / f"{label}.xml")


def parse_bounds(bounds: str) -> tuple[int, int, int, int]:
    # bounds look like "[x1,y1][x2,y2]"
    left, right = bounds.replace("][", "|").strip("[]").split("|")
    x1, y1 = (int(v) for v in left.split(","))
    x2, y2 = (int(v) for v in right.split(","))
    return x1, y1, x2, y2


def center(bounds: str) -> tuple[int, int]:
    x1, y1, x2, y2 = parse_bounds(bounds)
    return (x1 + x2) // 2, (y1 + y2) // 2


def all_nodes(tree: ET.ElementTree):
    return tree.iter("node")


def find_by_hint(tree: ET.ElementTree, hint: str):
    for n in all_nodes(tree):
        if n.get("hint") == hint:
            return n
    return None


def find_by_content_desc(tree: ET.ElementTree, desc: str):
    for n in all_nodes(tree):
        if n.get("content-desc") == desc:
            return n
    return None


def find_fab(tree: ET.ElementTree):
    buttons = [
        n
        for n in all_nodes(tree)
        if n.get("class") == "android.widget.Button" and n.get("clickable") == "true"
    ]
    if not buttons:
        return None
    # The FAB is the bottom-most Button on screen.
    return max(buttons, key=lambda n: parse_bounds(n.get("bounds"))[1])


def find_editor(tree: ET.ElementTree):
    for n in all_nodes(tree):
        if (
            n.get("clickable") == "true"
            and n.get("scrollable") == "true"
            and n.get("long-clickable") == "true"
        ):
            return n
    return None


def find_appbar_buttons(tree: ET.ElementTree):
    """AppBar action buttons (excluding Back), left to right."""
    buttons = []
    for n in all_nodes(tree):
        if n.get("class") != "android.widget.Button" or n.get("clickable") != "true":
            continue
        if n.get("content-desc") == "Back":
            continue
        _, _, _, y2 = parse_bounds(n.get("bounds"))
        if y2 < 320:  # top app-bar row only
            buttons.append(n)
    buttons.sort(key=lambda n: parse_bounds(n.get("bounds"))[0])
    return buttons


def visible_text(tree: ET.ElementTree) -> str:
    parts = []
    for n in all_nodes(tree):
        parts.append(n.get("text") or "")
        parts.append(n.get("content-desc") or "")
    return " ".join(p for p in parts if p)


def require(condition: bool, message: str, device: Device, label: str) -> None:
    if not condition:
        device.save_debug_snapshot(label)
        raise GoldenPathError(f"{message} (debug snapshot saved: {DEBUG_DIR / label}.*)")


def wait_for_ui(
    device: Device,
    predicate,
    timeout: float = 8.0,
    interval: float = 1.0,
) -> ET.ElementTree:
    """Polls dump_ui() until predicate(tree) is truthy. Screen transitions
    (navigation, async note creation) don't complete on a fixed schedule, so
    polling is far less flaky than a single sleep-then-check.

    Returns the last tree either way; callers should still assert on it via
    require() so a timeout produces a clear failure message and debug dump.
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

    The native launch splash can cover the screen (and swallow touches) for
    a variable, sometimes 10+ second, stretch even after the Flutter
    semantics tree underneath already reflects real content -- there is no
    fixed delay that reliably outlasts it. Retapping is idempotent here (the
    target re-located fresh each time is the same widget until the screen
    actually changes) and self-corrects regardless of how long the splash
    lingers, unlike a single guessed sleep.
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


def run_golden_path(device: Device) -> None:
    step("Clearing app data for a clean, deterministic run")
    device.shell("pm", "clear", APP_ID)
    ok("cleared")

    step("Launching app")
    device.shell("am", "start", "-n", ACTIVITY)
    time.sleep(2)

    step("Tapping the FAB to create a note (retrying past the launch splash)")
    # The native launch splash can cover the screen -- and swallow touches --
    # for a variable stretch (observed anywhere from a couple seconds to 10+)
    # even after the Flutter semantics tree underneath already reflects real
    # content, so a single guessed sleep-then-tap is inherently unreliable.
    # Re-tap the FAB (re-located fresh each time) until the editor screen
    # actually opens.
    tree = tap_until(
        device,
        locate=find_fab,
        predicate=lambda t: find_by_hint(t, "Title") is not None,
    )
    require(
        find_by_hint(tree, "Title") is not None,
        "note editor never opened after repeatedly tapping the FAB "
        "(launch splash may be lingering longer than the retry budget)",
        device,
        "fab_tap_never_landed",
    )

    step("Verifying the note editor screen opened")
    title_field = find_by_hint(tree, "Title")
    label_field = find_by_hint(tree, "Add label")
    editor = find_editor(tree)
    require(title_field is not None, "title field not found", device, "no_title_field")
    require(label_field is not None, "label field not found", device, "no_label_field")
    require(editor is not None, "document editor not found", device, "no_editor")
    ok("title field, label field, and document editor all present")

    step("Typing the title")
    device.tap(*center(title_field.get("bounds")))
    time.sleep(1)
    device.type_text(TITLE_TEXT)
    time.sleep(1)
    device.key_event(111)  # dismiss keyboard/predictive suggestions
    time.sleep(1)

    step("Typing the document body")
    tree = device.dump_ui()
    editor = find_editor(tree)
    require(editor is not None, "document editor not found after typing title", device, "no_editor_2")
    device.tap(*center(editor.get("bounds")))
    time.sleep(1)
    device.type_text(BODY_TEXT)
    time.sleep(1)
    device.key_event(111)
    time.sleep(1)

    step("Pinning the note")
    tree = device.dump_ui()
    appbar_buttons = find_appbar_buttons(tree)
    require(
        len(appbar_buttons) >= 2,
        f"expected at least 2 AppBar action buttons (pin, archive), found {len(appbar_buttons)}",
        device,
        "no_pin_button",
    )
    device.tap(*center(appbar_buttons[PIN_BUTTON_INDEX].get("bounds")))
    time.sleep(1)

    step("Adding a label")
    tree = device.dump_ui()
    label_field = find_by_hint(tree, "Add label")
    require(label_field is not None, "label field not found (2nd lookup)", device, "no_label_field_2")
    device.tap(*center(label_field.get("bounds")))
    time.sleep(1)
    device.type_text(LABEL_TEXT)
    device.key_event(66)  # Enter submits the label
    time.sleep(1)

    step("Verifying the label chip appeared")
    tree = device.dump_ui()
    require(
        LABEL_TEXT in visible_text(tree),
        "label chip not visible after adding it",
        device,
        "no_label_chip",
    )
    ok("label chip present")

    step("Navigating back to the notes list")
    tree = device.dump_ui()
    back_button = find_by_content_desc(tree, "Back")
    require(back_button is not None, "back button not found", device, "no_back_button")
    device.tap(*center(back_button.get("bounds")))

    step("Verifying the note card shows title/body/label")
    tree = wait_for_ui(device, lambda t: TITLE_TEXT in visible_text(t))
    text = visible_text(tree)
    for expected in (TITLE_TEXT, BODY_TEXT, LABEL_TEXT):
        require(expected in text, f"expected {expected!r} on notes list, not found", device, "list_missing_content")
    ok("note card content verified")

    step("Force-stopping and relaunching the app (persistence check)")
    device.shell("am", "force-stop", APP_ID)
    time.sleep(2)
    device.shell("am", "start", "-n", ACTIVITY)

    step("Verifying the note survived a full cold restart")
    tree = wait_for_ui(device, lambda t: TITLE_TEXT in visible_text(t), timeout=12.0)
    text = visible_text(tree)
    for expected in (TITLE_TEXT, BODY_TEXT, LABEL_TEXT):
        require(
            expected in text,
            f"expected {expected!r} after restart, not found -- persistence broke",
            device,
            "restart_missing_content",
        )
    ok("note persisted across a full app restart")

    step("Inspecting the on-device database for sync behavior")
    with tempfile.TemporaryDirectory() as d:
        db_path = Path(d) / "keepclone.sqlite"
        device.pull_database(db_path)
        con = sqlite3.connect(db_path)
        cur = con.cursor()

        cur.execute(
            "SELECT title, pinned, labels_json FROM notes WHERE title LIKE ?",
            (f"%{TITLE_TEXT}%",),
        )
        row = cur.fetchone()
        require(row is not None, "note row not found in database", device, "db_no_note")
        title, pinned, labels_json = row
        require(bool(pinned), f"note is not pinned in DB (pinned={pinned})", device, "db_not_pinned")
        require(LABEL_TEXT in labels_json, f"label missing in DB: {labels_json}", device, "db_no_label")
        ok(f"note row correct: title={title!r} pinned={pinned} labels={labels_json}")

        cur.execute("SELECT COUNT(*) FROM note_changes WHERE synced = 0")
        unsynced_notes = cur.fetchone()[0]
        cur.execute("SELECT COUNT(*) FROM document_changes WHERE synced = 0")
        unsynced_docs = cur.fetchone()[0]
        require(
            unsynced_notes == 0 and unsynced_docs == 0,
            f"sync queue did not drain: {unsynced_notes} unsynced note change(s), "
            f"{unsynced_docs} unsynced document change(s) -- SyncEngine/MockSyncTransport may be broken",
            device,
            "db_unsynced",
        )
        ok("all note and document changes marked synced")

        cur.execute("SELECT COUNT(*) FROM sync_metadata_entries")
        require(
            cur.fetchone()[0] > 0,
            "sync_metadata_entries is empty -- SyncEngine never recorded a server ack",
            device,
            "db_no_sync_metadata",
        )
        ok("sync_metadata populated with a server ack")
        con.close()


def main() -> int:
    sys.stdout.reconfigure(line_buffering=True)  # visible progress when piped/redirected
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--device", help="adb device serial (default: the only connected device)")
    parser.add_argument("--skip-build", action="store_true", help="reuse the last built APK instead of rebuilding")
    args = parser.parse_args()

    device = Device(args.device)
    try:
        devices_out = subprocess.run(["adb", "devices"], check=True, capture_output=True, text=True).stdout
        connected = [l for l in devices_out.splitlines()[1:] if l.strip().endswith("device")]
        if not connected:
            print("No adb device/emulator connected. Start one and try again.", file=sys.stderr)
            return 1

        build_and_install(device, args.skip_build)
        run_golden_path(device)
    except GoldenPathError as e:
        print(f"\nGOLDEN PATH FAILED: {e}", file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as e:
        print(f"\nGOLDEN PATH FAILED: command {e.cmd} exited {e.returncode}", file=sys.stderr)
        if e.stderr:
            print(e.stderr, file=sys.stderr)
        return 1

    print("\nGOLDEN PATH: ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
