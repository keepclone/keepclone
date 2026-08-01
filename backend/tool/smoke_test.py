#!/usr/bin/env python3
"""End-to-end smoke test for the keepclone sync backend, driven over HTTP the
same way the Flutter client drives it.

Exercises the whole loop against a running server: register an account -> log
in two devices -> push a whole-note snapshot from one -> pull it from the
other -> confirm the push ack reports a contiguous sequence range, which is
what lets a client skip its own writes -> confirm a cursor only returns what
is new -> confirm a replayed push is idempotent and consumes no sequence ->
purge a record and confirm the tombstone reaches the sibling -> fetch a record by id -> purge an old
version and confirm the newest is refused -> confirm a second account sees
none of it and that unauthenticated calls are rejected.

Deliberately uses nothing but the standard library, so it runs in CI or on a
fresh self-hosted box without installing anything.

Usage:
    docker compose up --build -d
    python3 tool/smoke_test.py [--base-url http://localhost:8080]

Exits 0 when every check passes, 1 otherwise.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.request
import uuid


class Api:
    """Minimal JSON client for the backend's HTTP API."""

    def __init__(self, base_url: str, timeout: float) -> None:
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout

    def post(self, path: str, body: dict, token: str | None = None) -> tuple[int, dict | None]:
        return self.request("POST", path, body, token)

    def request(
        self, method: str, path: str, body: dict | None, token: str | None = None
    ) -> tuple[int, dict | None]:
        request = urllib.request.Request(
            self.base_url + path,
            data=json.dumps(body).encode() if body is not None else None,
            headers={"Content-Type": "application/json"},
            method=method,
        )
        if token:
            request.add_header("Authorization", f"Bearer {token}")
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                raw = response.read().decode()
                return response.status, (json.loads(raw) if raw else None)
        except urllib.error.HTTPError as error:
            raw = error.read().decode()
            return error.code, (json.loads(raw) if raw else None)

    def wait_until_healthy(self, attempts: int = 30, delay: float = 2.0) -> bool:
        for _ in range(attempts):
            try:
                with urllib.request.urlopen(
                    self.base_url + "/actuator/health", timeout=self.timeout
                ) as response:
                    if response.status == 200:
                        return True
            except (urllib.error.URLError, TimeoutError):
                pass
            time.sleep(delay)
        return False


class Checks:
    """Collects results so one run reports every failure, not just the first."""

    def __init__(self) -> None:
        self.passed = 0
        self.failed = 0

    def __call__(self, label: str, ok: bool, detail: str = "") -> None:
        if ok:
            self.passed += 1
        else:
            self.failed += 1
        suffix = f" -- {detail}" if detail else ""
        print(f"  [{'PASS' if ok else 'FAIL'}] {label}{suffix}")


def push_payload(record_id: str, change_id: str, content: str) -> dict:
    """One whole-note snapshot, shaped like the client sends it."""
    return {
        "snapshots": [
            {
                "client_change_id": change_id,
                "record_id": record_id,
                "content_json": content,
            }
        ]
    }


def delete(api: Api, path: str, token: str) -> tuple[int, dict | None]:
    return api.request("DELETE", path, None, token)


def run(api: Api) -> Checks:
    check = Checks()
    stamp = int(time.time() * 1000)
    email = f"smoke-{stamp}@example.test"
    password = "correct horse battery"

    print("1. account and devices")
    status, registered = api.post("/auth/register", {"email": email, "password": password})
    check("register returns 201", status == 201, f"status={status}")
    if status != 201:
        return check
    account_id = registered["account_id"]

    status_a, a = api.post(
        "/auth/login",
        {"email": email, "password": password, "device_id": "dev-a", "device_name": "Device A"},
    )
    status_b, b = api.post(
        "/auth/login",
        {"email": email, "password": password, "device_id": "dev-b", "device_name": "Device B"},
    )
    check("two devices log in", status_a == 200 and status_b == 200)
    token_a, token_b = a["token"], b["token"]
    check("each device gets its own token", token_a != token_b)
    check("both logins report one account", a["account_id"] == b["account_id"] == account_id)

    print("2. push, then pull from the other device")
    record_id = str(uuid.uuid4())
    content = json.dumps({"v": "eins"})
    change_one = str(uuid.uuid4())
    status, ack = api.post("/sync/push", push_payload(record_id, change_one, content), token_a)
    check("push is accepted", status == 200, f"status={status}")
    seq_one = ack["seq_by_client_change_id"].get(change_one, 0)
    check("the ack carries a sequence for the pushed snapshot", seq_one > 0, json.dumps(ack))
    check(
        "the ack reports the range it occupied",
        ack.get("first_seq") == seq_one and ack.get("last_seq") == seq_one,
        json.dumps(ack),
    )
    check("each account starts its own sequence at 1", seq_one == 1, f"seq={seq_one}")

    status, pulled = api.post("/sync/pull", {"cursor": {"value": None}}, token_b)
    snapshots = pulled["snapshots"]
    check("device B receives device A's snapshot", len(snapshots) == 1, f"got {len(snapshots)}")
    check(
        "the note id survives the round trip",
        bool(snapshots) and snapshots[0]["record_id"] == record_id,
    )
    check(
        "content comes back byte for byte",
        bool(snapshots) and snapshots[0]["content_json"] == content,
        snapshots[0]["content_json"] if snapshots else "",
    )
    cursor_b = pulled["next_cursor"]["value"]

    print("3. echo suppression and cursors")
    # The log records no device, so a pull returns the caller's own writes.
    # Skipping them is the client's job, using the contiguity of the ack.
    status, own = api.post("/sync/pull", {"cursor": {"value": None}}, token_a)
    check("a pull includes the caller's own snapshot", len(own["snapshots"]) == 1)
    cursor_a = own["next_cursor"]["value"]

    third_note = str(uuid.uuid4())
    _, contiguous = api.post(
        "/sync/push", push_payload(third_note, str(uuid.uuid4()), json.dumps({"v": "drei"})), token_a
    )
    check(
        "a caught-up device's push starts exactly at its cursor",
        contiguous.get("first_seq") == int(cursor_a) + 1,
        f"cursor={cursor_a} first={contiguous.get('first_seq')}",
    )

    status, again = api.post("/sync/pull", {"cursor": {"value": cursor_b}}, token_b)
    check(
        "re-pulling at the cursor returns only what is new",
        [s["record_id"] for s in again["snapshots"]] == [third_note],
        json.dumps([s["record_id"] for s in again["snapshots"]]),
    )
    cursor_b = again["next_cursor"]["value"]

    print("4. idempotency")
    status, replayed = api.post("/sync/push", push_payload(record_id, change_one, content), token_a)
    check(
        "a replayed push returns the same sequence",
        replayed["seq_by_client_change_id"].get(change_one) == seq_one,
        json.dumps(replayed),
    )
    check(
        "a replay allocates nothing",
        replayed.get("first_seq") is None,
        json.dumps(replayed),
    )
    fourth_note = str(uuid.uuid4())
    _, after_replay = api.post(
        "/sync/push", push_payload(fourth_note, str(uuid.uuid4()), "{}"), token_a
    )
    check(
        "a replay leaves no hole in the sequence",
        after_replay.get("first_seq") == contiguous.get("first_seq") + 1,
        json.dumps(after_replay),
    )

    print("5. deletion")
    status, purged = api.request("DELETE", f"/sync/records/{record_id}", None, token_a)
    check("purging a note is accepted", status == 200, f"status={status}")
    check(
        "it reports the versions it removed",
        purged["purged_count"] == 1,
        json.dumps(purged),
    )

    status, seen = api.post("/sync/pull", {"cursor": {"value": cursor_b}}, token_b)
    tombstones = [s for s in seen["snapshots"] if s["deleted"]]
    check("the sibling learns the note is gone", len(tombstones) == 1, json.dumps(seen))
    check(
        "the tombstone names the note and carries no content",
        bool(tombstones)
        and tombstones[0]["record_id"] == record_id
        and "content_json" not in tombstones[0],
        json.dumps(tombstones),
    )

    status, again_purged = api.request("DELETE", f"/sync/records/{record_id}", None, token_a)
    check(
        "purging twice announces nothing further",
        again_purged["purged_count"] == 0,
        json.dumps(again_purged),
    )

    print("6. fetch by id")
    status, fetched = api.post(
        "/sync/records:fetch", {"record_ids": [third_note]}, token_b
    )
    check("a record can be fetched by id", status == 200, f"status={status}")
    check(
        "fetch returns just that record",
        [s["record_id"] for s in fetched["snapshots"]] == [third_note],
        json.dumps(fetched),
    )

    print("7. history cleanup")
    kept_note = str(uuid.uuid4())
    _, v1 = api.post("/sync/push", push_payload(kept_note, str(uuid.uuid4()), "{}"), token_a)
    _, v2 = api.post("/sync/push", push_payload(kept_note, str(uuid.uuid4()), "{}"), token_a)
    old_seq, newest_seq = v1["first_seq"], v2["first_seq"]

    status, dropped = api.post("/sync/snapshots:purge", {"seqs": [old_seq]}, token_a)
    check("an old version can be purged", dropped["purged_count"] == 1, json.dumps(dropped))

    status, refused = api.post("/sync/snapshots:purge", {"seqs": [newest_seq]}, token_a)
    check(
        "a note's newest version is refused",
        refused["purged_count"] == 0,
        json.dumps(refused),
    )

    print("8. isolation and authentication")
    other_email = f"smoke-other-{stamp}@example.test"
    api.post("/auth/register", {"email": other_email, "password": password})
    _, x = api.post(
        "/auth/login", {"email": other_email, "password": password, "device_id": "dev-x"}
    )
    _, stranger = api.post("/sync/pull", {"cursor": {"value": None}}, x["token"])
    check("another account sees none of this data", stranger["snapshots"] == [])

    status, _ = api.post("/sync/pull", {"cursor": {"value": None}})
    check("a call with no token is rejected", status == 401, f"status={status}")
    status, _ = api.post("/sync/pull", {"cursor": {"value": None}}, "not-a-real-token")
    check("an unknown token is rejected", status == 401, f"status={status}")
    status, _ = api.post("/auth/login", {"email": email, "password": "wrong", "device_id": "dev-a"})
    check("a wrong password is rejected", status == 401, f"status={status}")
    status, _ = api.post("/auth/register", {"email": email, "password": password})
    check("a duplicate registration is rejected", status == 409, f"status={status}")

    return check


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--base-url", default="http://localhost:8080", help="backend base URL")
    parser.add_argument("--timeout", type=float, default=15.0, help="per-request timeout, seconds")
    parser.add_argument(
        "--no-wait", action="store_true", help="fail immediately instead of waiting for health"
    )
    args = parser.parse_args()

    api = Api(args.base_url, args.timeout)
    if not args.no_wait and not api.wait_until_healthy():
        print(f"backend at {args.base_url} never became healthy", file=sys.stderr)
        return 1

    check = run(api)
    print()
    print(f"{check.passed}/{check.passed + check.failed} checks passed")
    return 0 if check.failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
