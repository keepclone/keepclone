#!/usr/bin/env python3
"""End-to-end smoke test for the keepclone sync backend, driven over HTTP the
same way the core drives it.

Exercises the whole loop against a running server: register an account -> log
in two devices -> adopt the account by storing its wrapped key material,
confirm a second adoption is refused and read the first back unchanged from
the other device -> push a whole-note snapshot from one -> confirm an account
that has written can no longer be adopted, and that putting keys back cannot
overwrite keys it still has -> pull it from the
other -> confirm the push ack reports a contiguous sequence range, which is
what lets a client skip its own writes -> confirm a cursor only returns what
is new and never runs past what it handed over -> confirm a replayed push is
idempotent and consumes no sequence -> purge a record and confirm the
tombstone reaches the sibling and an edit pushed for it after is refused as
deleted, and that a purge naming a seq below another device's change is
refused and drops nothing -> fetch a record by id -> purge an old
version and confirm the newest is refused -> confirm a push naming a version
another device has replaced is refused by name and lands once it names the
one that won -> store an attachment under the address its ciphertext hashes to,
read it back byte for byte, delete it, and confirm the address it leaves
refuses a download and an upload alike -> ask what the account is storing and
confirm each figure moves by exactly what was pushed, uploaded, purged and
deleted -> confirm a fresh account is told the limit this stack
holds it to, and, on a stack started with a default, that a push and an
upload one byte past it are refused -> confirm a second
account sees none of it and that unauthenticated calls are rejected ->
confirm a pull from beyond the log's end is refused as a log restored from
an older backup, under a new identity the old one is refused by -> confirm
the API answers a browser's preflight from the app's origin and from
nowhere else.

Deliberately uses nothing but the standard library, so it runs in CI or on a
fresh self-hosted box without installing anything.

Usage:
    docker compose up --build -d
    python3 tool/smoke_test.py [--base-url http://localhost:8080]
                               [--web-url http://localhost:9090]
                               [--storage-default-bytes N]

--base-url is the API, which is what one `docker compose up` at the
repository root brings up (doc/architecture/deployment.md). --web-url is the
origin the API must allow, since that is what KEEPCLONE_WEB_URL names; the
browser's client is served there once F099 builds it, and nothing needs to
listen there for this check.

--storage-default-bytes names the default the stack was started with
(KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES). This script cannot reach the
database, so it cannot find out for itself; without the flag it checks
that a fresh account is told of no limit, which is what an unbounded stack
answers.

Exits 0 when every check passes, 1 otherwise.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
import urllib.error
import urllib.request
import uuid

# The client-server contract this script speaks, declared on every request the
# way the core declares it (doc/adr/0029-api-version-negotiation.md).
API_VERSION = 1
API_VERSION_HEADER = "Keepclone-Api-Version"


class Api:
    """Minimal JSON client for the backend's HTTP API."""

    def __init__(self, base_url: str, timeout: float, api_version: int | None = API_VERSION) -> None:
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.api_version = api_version

    def as_version(self, api_version: int | None) -> Api:
        """The same server, addressed by a client declaring something else."""
        return Api(self.base_url, self.timeout, api_version)

    def post(self, path: str, body: dict, token: str | None = None) -> tuple[int, dict | None]:
        return self.request("POST", path, body, token)

    def get(self, path: str, token: str | None = None) -> tuple[int, dict | list | None]:
        return self.request("GET", path, None, token)

    def put(self, path: str, body: dict, token: str | None = None) -> tuple[int, dict | None]:
        return self.request("PUT", path, body, token)

    def delete(self, path: str, token: str | None = None) -> tuple[int, dict | None]:
        return self.request("DELETE", path, None, token)

    def put_bytes(
        self, path: str, body: bytes, token: str | None = None
    ) -> tuple[int, dict | None]:
        """An attachment upload: a raw octet-stream body, never base64 JSON."""
        return self.raw("PUT", path, body, "application/octet-stream", token)

    def get_bytes(self, path: str, token: str | None = None) -> tuple[int, bytes | dict | None]:
        """A blob download, which answers with bytes rather than JSON."""
        request = urllib.request.Request(self.base_url + path, method="GET")
        return self.send(request, token, expect_json=False)

    def raw(
        self,
        method: str,
        path: str,
        body: bytes,
        content_type: str,
        token: str | None = None,
    ) -> tuple[int, dict | None]:
        request = urllib.request.Request(
            self.base_url + path,
            data=body,
            headers={"Content-Type": content_type},
            method=method,
        )
        return self.send(request, token)

    def preflight(
        self, path: str, origin: str, method: str, headers: str | None = None
    ) -> tuple[int, dict[str, str]]:
        """What a browser sends before it calls this API cross-origin: an
        OPTIONS carrying no token and no version header, which is why the
        answer has to come from ahead of both filters that would refuse it.
        """
        request = urllib.request.Request(self.base_url + path, method="OPTIONS")
        request.add_header("Origin", origin)
        request.add_header("Access-Control-Request-Method", method)
        if headers is not None:
            request.add_header("Access-Control-Request-Headers", headers)
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                return response.status, lower_keys(response.headers)
        except urllib.error.HTTPError as error:
            return error.code, lower_keys(error.headers)

    def request(
        self,
        method: str,
        path: str,
        body: dict | None,
        token: str | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, dict | list | None]:
        request = urllib.request.Request(
            self.base_url + path,
            data=json.dumps(body).encode() if body is not None else None,
            headers={"Content-Type": "application/json", **(headers or {})},
            method=method,
        )
        return self.send(request, token)

    def send(
        self, request: urllib.request.Request, token: str | None, expect_json: bool = True
    ) -> tuple[int, object]:
        """Declares the version, carries the token, and decodes the answer.

        A refusal is decoded as JSON whatever the call asked for: every error
        on this API is the same {"error": "..."} shape, including the ones
        answering a request whose success would have been raw bytes.
        """
        if self.api_version is not None:
            request.add_header(API_VERSION_HEADER, str(self.api_version))
        if token:
            request.add_header("Authorization", f"Bearer {token}")
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                raw = response.read()
                if not expect_json:
                    return response.status, raw
                text = raw.decode()
                return response.status, (json.loads(text) if text else None)
        except urllib.error.HTTPError as error:
            text = error.read().decode()
            return error.code, (json.loads(text) if text else None)

    def wait_until_healthy(self, attempts: int = 30, delay: float = 2.0) -> bool:
        for _ in range(attempts):
            try:
                with urllib.request.urlopen(
                    self.base_url + "/actuator/health", timeout=self.timeout
                ) as response:
                    if response.status == 200:
                        return True
            # ConnectionError as well as URLError: urllib wraps a failure to
            # send the request, but not one while reading the answer. A
            # container that has just been recreated accepts on the published
            # port before the backend listens, and the reset that follows
            # arrives raw -- which is still "not up yet", not a failed check.
            except (urllib.error.URLError, ConnectionError, TimeoutError):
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


def lower_keys(headers: object) -> dict[str, str]:
    """Header names as written are not what a check should have to match."""
    return {name.lower(): value for name, value in headers.items()}


def push_payload(
    record_id: str,
    change_id: str,
    content: str,
    pulled_through_seq: int | None = None,
    cuts_history: bool = False,
) -> dict:
    """One row, shaped like the client sends it: a delta, or a checkpoint
    when it names how far its writer had pulled. A checkpoint that cuts
    carries its record's state without the history behind it."""
    row = {
        "client_change_id": change_id,
        "record_id": record_id,
        "content_json": content,
        "kind": "delta" if pulled_through_seq is None else "checkpoint",
    }
    if pulled_through_seq is not None:
        row["pulled_through_seq"] = pulled_through_seq
    if cuts_history:
        row["cuts_history"] = True
    return {"snapshots": [row]}


def drained_cursor(api: Api, token: str) -> int:
    """Pulls until the log is drained and says where the cursor ended."""
    cursor = None
    while True:
        _, page = api.post("/sync/pull", {"cursor": {"value": cursor}}, token)
        cursor = page["next_cursor"]["value"]
        if not page["snapshots"]:
            return int(cursor)


def ciphertext(marker: str) -> bytes:
    """Stands in for a sealed attachment; the server never looks inside."""
    return marker.encode()


def blob_address(body: bytes) -> str:
    """The address a blob is stored under: the SHA-256 of its ciphertext."""
    return hashlib.sha256(body).hexdigest()


def blob_status(api: Api, address: str, token: str) -> int:
    """The status another account gets for a hash it does not hold."""
    status, _ = api.get_bytes(f"/attachment/blobs/{address}", token)
    return status


def delete(api: Api, path: str, token: str) -> tuple[int, dict | None]:
    return api.request("DELETE", path, None, token)


def run(api: Api, web_url: str, storage_default_bytes: int | None) -> Checks:
    check = Checks()

    print("1. account and devices")
    status, info = api.get("/server/info")
    check("server identifies itself without a token", status == 200 and info["service"] == "keepclone")
    # A device refuses a picture over this before sealing it; without it a
    # lowered cap is learnt only by losing a picture to a 413.
    check(
        "server info publishes the largest blob it stores",
        isinstance(info.get("max_blob_bytes"), int) and info["max_blob_bytes"] > 0,
        f"info={info}",
    )

    status, created = api.post("/accounts", {})
    check("creating an account returns 201", status == 201, f"status={status}")
    if status != 201:
        return check
    account_id = created["account_id"]
    api_key = created["api_key"]
    check("the key is tagged so a leak is recognisable", api_key.startswith("kc_"))

    status_a, a = api.post("/auth/enrol", {"api_key": api_key, "device_id": "dev-a"})
    status_b, b = api.post("/auth/enrol", {"api_key": api_key, "device_id": "dev-b"})
    check("one key enrols two devices", status_a == 200 and status_b == 200)
    token_a, token_b = a["token"], b["token"]
    check("each device gets its own token", token_a != token_b)
    check("both enrolments report one account", a["account_id"] == b["account_id"] == account_id)

    status, devices = api.get("/auth/devices", token_a)
    check("both devices are listed", status == 200 and len(devices) == 2)
    check(
        "the caller knows which row is its own",
        sum(1 for d in devices if d["current"]) == 1,
        json.dumps(devices),
    )
    check(
        "no device name reaches the server",
        all("device_name" not in d for d in devices),
        json.dumps(devices),
    )

    print("2. key material")
    status, _ = api.get("/account/key-material", token_a)
    check("a fresh account has no key material", status == 404, f"status={status}")

    # Shaped like a real wrapped keyring, and never parsed by the server --
    # the point of these checks is that it comes back exactly as it went in.
    wrapped_keyring = json.dumps(
        {
            "v": 1,
            "wraps": [
                {
                    "method": "recovery",
                    "kdf": {"alg": "hkdf-sha256"},
                    "nonce": "7Ll5sMoLtWJVvQ0Xw7Ry4hK2mN8pQ3sT",
                    "keyring": "8f_Zx1yA",
                }
            ],
        }
    )
    status, body = api.put(
        "/account/key-material", {"material_json": wrapped_keyring}, token_a
    )
    check(
        "a rewrap of an account with no keys is refused",
        status == 404 and body["error"] == "no_key_material",
        f"status={status} body={json.dumps(body)}",
    )
    status, _ = api.get("/account/key-material", token_a)
    check("the refused rewrap stored nothing", status == 404, f"status={status}")

    status, _ = api.post(
        "/account/key-material", {"material_json": wrapped_keyring}, token_a
    )
    check("adopting the account returns 204", status == 204, f"status={status}")

    status, material = api.get("/account/key-material", token_b)
    check("the sibling device reads the same key material", status == 200)
    check(
        "key material survives the round trip unchanged",
        material["material_json"] == wrapped_keyring,
        json.dumps(material),
    )

    # The losing side of two devices adopting one keyless account. The winner's
    # document has to survive it byte for byte, or the records it has already
    # sealed become unreadable to everyone (doc/encryption.md).
    status, body = api.post(
        "/account/key-material", {"material_json": "a second keyring"}, token_b
    )
    check(
        "a second adoption is refused",
        status == 409 and body["error"] == "key_material_exists",
        f"status={status} body={json.dumps(body)}",
    )
    _, material = api.get("/account/key-material", token_a)
    check(
        "the refused adoption left the first keyring alone",
        material["material_json"] == wrapped_keyring,
        json.dumps(material),
    )

    status, _ = api.put(
        "/account/key-material", {"material_json": "rewrapped"}, token_b
    )
    _, material = api.get("/account/key-material", token_a)
    check(
        "a rewrap replaces what was there",
        status == 204 and material["material_json"] == "rewrapped",
        json.dumps(material),
    )
    api.put("/account/key-material", {"material_json": wrapped_keyring}, token_a)

    print("3. push, then pull from the other device")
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
    # A device whose ack was lost recognises its own row by change id when
    # the pull brings it back.
    check(
        "a pulled version says which change it was pushed as",
        bool(snapshots) and snapshots[0].get("client_change_id") == change_one,
        snapshots[0].get("client_change_id", "absent") if snapshots else "",
    )
    cursor_b = pulled["next_cursor"]["value"]
    check(
        "the cursor stops at the last snapshot delivered",
        bool(snapshots) and cursor_b == str(snapshots[-1]["seq"]),
        f"cursor={cursor_b}",
    )

    # One row per version and no limit on versions, so the snapshot blob is
    # what decides whether the log can be used as free storage. The refusal
    # arrives inside a 200 because a push is atomic per record and part of one
    # can succeed (doc/adr/0028-outbox-gate.md).
    oversized = "x" * (1024 * 1024 + 1)
    oversized_change = str(uuid.uuid4())
    status, refused = api.post(
        "/sync/push",
        push_payload(str(uuid.uuid4()), oversized_change, oversized),
        token_a,
    )
    rejected = (refused or {}).get("rejected", [])
    check(
        "a snapshot over the size ceiling is refused by name",
        status == 200
        and [r["client_change_id"] for r in rejected] == [oversized_change]
        and rejected[0]["field"] == "contentJson",
        f"status={status} rejected={json.dumps(rejected)}",
    )

    # Now that the account has written, adoption is closed for good: fresh
    # keys would open none of what is already stored, and B009 makes a first
    # adoption permanent. The repair route is refused here for the other
    # reason -- this account still has its keys. A repair that succeeds needs
    # an account whose row is gone, which only an operator's restore produces
    # and no endpoint may (KeyMaterialApiTest covers it).
    status, body = api.post(
        "/account/key-material", {"material_json": "keys from a stranger"}, token_b
    )
    check(
        "an account that has written cannot be adopted",
        status == 409 and body["error"] == "account_has_records",
        f"status={status} body={json.dumps(body)}",
    )
    _, material = api.get("/account/key-material", token_a)
    check(
        "the refused adoption left the keyring alone",
        material["material_json"] == wrapped_keyring,
        json.dumps(material),
    )
    status, body = api.post(
        "/account/key-material:restore", {"material_json": "put back"}, token_b
    )
    check(
        "and putting keys back is refused while the account still has some",
        status == 409 and body["error"] == "key_material_exists",
        f"status={status} body={json.dumps(body)}",
    )
    _, material = api.get("/account/key-material", token_a)
    check(
        "the refused repair left the keyring alone too",
        material["material_json"] == wrapped_keyring,
        json.dumps(material),
    )

    print("4. echo suppression and cursors")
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

    print("5. idempotency")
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

    print("6. deletion")
    # A delete names the newest row of the record its device applied:
    # here device A's own, which nothing has changed since.
    record_path = f"/sync/records/{record_id}?applied_seq={seq_one}"
    status, purged = api.request("DELETE", record_path, None, token_a)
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

    status, again_purged = api.request("DELETE", record_path, None, token_a)
    check(
        "purging twice announces nothing further",
        again_purged["purged_count"] == 0,
        json.dumps(again_purged),
    )
    # The sibling had not pulled the tombstone when it typed: stored, the
    # edit would sit under the deleted id and be owed by nobody.
    _, late_edit = api.post(
        "/sync/push", push_payload(record_id, str(uuid.uuid4()), "{}"), token_b
    )
    check(
        "an edit pushed for the deleted note is refused as deleted",
        [r.get("reason") for r in late_edit.get("rejected", [])]
        == ["record_deleted"]
        and not late_edit.get("seq_by_client_change_id"),
        json.dumps(late_edit),
    )

    # Device B restores a note device A deleted before it pulled that:
    # A's delete names the row before the restore, and is refused.
    raced_note = str(uuid.uuid4())
    _, trashed = api.post(
        "/sync/push", push_payload(raced_note, str(uuid.uuid4()), "{}"), token_a
    )
    _, restored = api.post(
        "/sync/push", push_payload(raced_note, str(uuid.uuid4()), "{}"), token_b
    )
    raced_path = f"/sync/records/{raced_note}?applied_seq="
    status, refused = api.request(
        "DELETE", f"{raced_path}{trashed['first_seq']}", None, token_a
    )
    check(
        "a delete over a change its device never applied is refused",
        status == 409 and (refused or {}).get("error") == "record_changed",
        f"status={status} {json.dumps(refused)}",
    )
    status, taken = api.request(
        "DELETE", f"{raced_path}{restored['first_seq']}", None, token_a
    )
    check(
        "nothing was dropped, and the delete naming that change takes both",
        status == 200 and (taken or {}).get("purged_count") == 2,
        f"status={status} {json.dumps(taken)}",
    )
    status, unnamed = api.request(
        "DELETE", f"/sync/records/{raced_note}", None, token_a
    )
    check(
        "a delete naming no applied_seq is refused as invalid",
        status == 400 and (unnamed or {}).get("error") == "applied_seq_invalid",
        f"status={status} {json.dumps(unnamed)}",
    )

    print("7. fetch by id")
    status, fetched = api.post(
        "/sync/records:fetch", {"record_ids": [third_note]}, token_b
    )
    check("a record can be fetched by id", status == 200, f"status={status}")
    check(
        "fetch returns just that record",
        [s["record_id"] for s in fetched["snapshots"]] == [third_note],
        json.dumps(fetched),
    )
    figures = fetched.get("storage_by_record_id", {}).get(third_note, {})
    check(
        "and says what that record's history costs",
        figures.get("snapshot_count", 0) >= 1 and figures.get("content_bytes", 0) > 0,
        json.dumps(fetched.get("storage_by_record_id")),
    )
    # Absent from a pull rather than null: a pull page holds many versions of
    # one record and runs every few seconds on every device, so the figure
    # would be both expensive and -- under echo suppression -- stale.
    _, pulled_again = api.post("/sync/pull", {"cursor": {"value": None}}, token_b)
    check(
        "a pull carries no storage figures at all",
        "storage_by_record_id" not in pulled_again,
        json.dumps(list(pulled_again.keys())),
    )

    print("8. history cleanup")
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

    print("9. partial rejection")
    # A record the server will never accept must not take the batch with it:
    # before per-record atomicity, one such snapshot blocked every other
    # record's delivery for as long as the client kept retrying it.
    refused_record = str(uuid.uuid4())
    refused_change = str(uuid.uuid4())
    stored_record = str(uuid.uuid4())
    stored_change = str(uuid.uuid4())
    status, mixed = api.post(
        "/sync/push",
        {
            "snapshots": [
                {
                    "client_change_id": refused_change,
                    "record_id": refused_record,
                    "content_json": "x" * (1024 * 1024 + 1),
                    "kind": "delta",
                },
                {
                    "client_change_id": stored_change,
                    "record_id": stored_record,
                    "content_json": json.dumps({"v": "fuenf"}),
                    "kind": "delta",
                },
            ]
        },
        token_a,
    )
    mixed = mixed or {}
    check(
        "a refused record leaves the rest of the batch stored",
        status == 200 and stored_change in mixed.get("seq_by_client_change_id", {}),
        json.dumps(mixed.get("seq_by_client_change_id", {})),
    )
    check(
        "the ack names only the refused record",
        [r["client_change_id"] for r in mixed.get("rejected", [])] == [refused_change],
        json.dumps(mixed.get("rejected", [])),
    )
    status, after_partial = api.post(
        "/sync/records:fetch", {"record_ids": [refused_record, stored_record]}, token_b
    )
    check(
        "a sibling sees the stored record and not the refused one",
        [s["record_id"] for s in after_partial["snapshots"]] == [stored_record],
        json.dumps(after_partial),
    )

    print("9b. checkpoints and compaction")
    # A checkpoint push says how far its writer had pulled, and the server
    # deletes only the deltas that position reaches. A delta another device
    # pushed after that pull is behind the checkpoint in the log without
    # being in it, and must survive
    # (doc/adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md).
    compacted_record = str(uuid.uuid4())
    api.post(
        "/sync/push",
        push_payload(compacted_record, str(uuid.uuid4()), "delta a"),
        token_a,
    )
    _, pulled_by_a = api.post("/sync/pull", {"cursor": {"value": None}}, token_a)
    position = int(pulled_by_a["next_cursor"]["value"])
    api.post(
        "/sync/push",
        push_payload(compacted_record, str(uuid.uuid4()), "delta b"),
        token_b,
    )
    status, checkpointed = api.post(
        "/sync/push",
        push_payload(compacted_record, str(uuid.uuid4()), "checkpoint a", position),
        token_a,
    )
    check(
        "a checkpoint naming its writer's pull position is stored",
        status == 200 and not checkpointed.get("rejected"),
        f"status={status} ack={json.dumps(checkpointed)}",
    )
    _, record = api.post(
        "/sync/records:fetch", {"record_ids": [compacted_record]}, token_b
    )
    rows = [(s["content_json"], s.get("kind")) for s in record["snapshots"]]
    check(
        "the record is the delta pushed after that pull and the checkpoint",
        rows == [("delta b", "delta"), ("checkpoint a", "checkpoint")],
        json.dumps(rows),
    )
    check(
        "the delta the checkpoint holds was deleted",
        record["storage_by_record_id"][compacted_record]["snapshot_count"] == 2,
        json.dumps(record["storage_by_record_id"]),
    )
    check(
        "the position is not handed back",
        all("pulled_through_seq" not in s for s in record["snapshots"]),
        json.dumps(record["snapshots"]),
    )
    status, behind = api.post(
        "/sync/push",
        push_payload(compacted_record, str(uuid.uuid4()), "checkpoint b", position),
        token_b,
    )
    check(
        "a checkpoint whose writer missed the newest one is refused by name",
        status == 200
        and [r["reason"] for r in (behind or {}).get("rejected", [])]
        == ["pulled_through_seq_behind_checkpoint"],
        f"status={status} body={json.dumps(behind)}",
    )
    status, misplaced = api.post(
        "/sync/push",
        {
            "snapshots": [
                {
                    "client_change_id": str(uuid.uuid4()),
                    "record_id": str(uuid.uuid4()),
                    "content_json": "{}",
                    "kind": "delta",
                    "pulled_through_seq": 0,
                }
            ]
        },
        token_a,
    )
    check(
        "a delta carrying a position is refused by name",
        status == 200
        and [r["reason"] for r in (misplaced or {}).get("rejected", [])]
        == ["pulled_through_seq_unexpected"],
        f"status={status} body={json.dumps(misplaced)}",
    )
    # A checkpoint whose writer dropped the record's history says so, and
    # then the checkpoints the server keeps beside it hold nothing it lacks.
    status, cut = api.post(
        "/sync/push",
        push_payload(
            compacted_record,
            str(uuid.uuid4()),
            "checkpoint c",
            drained_cursor(api, token_a),
            cuts_history=True,
        ),
        token_a,
    )
    _, after_cut = api.post(
        "/sync/records:fetch", {"record_ids": [compacted_record]}, token_b
    )
    check(
        "a checkpoint that cuts history leaves its record that one row",
        status == 200
        and not (cut or {}).get("rejected")
        and after_cut["storage_by_record_id"][compacted_record]["snapshot_count"]
        == 1,
        f"status={status} storage={json.dumps(after_cut['storage_by_record_id'])}",
    )
    status, cutting_delta = api.post(
        "/sync/push",
        push_payload(str(uuid.uuid4()), str(uuid.uuid4()), "{}", cuts_history=True),
        token_a,
    )
    check(
        "a delta claiming to cut history is refused by name",
        status == 200
        and [r["reason"] for r in (cutting_delta or {}).get("rejected", [])]
        == ["cuts_history_unexpected"],
        f"status={status} body={json.dumps(cutting_delta)}",
    )

    print("9c. attachments")
    # The client names the address and the server verifies it. It knows the
    # hash before it uploads either way -- the note record points at it -- so a
    # PUT to a known URL is idempotent by construction, which is what a lost
    # ack needs (doc/adr/0014-attachments-as-content-addressed-blobs.md).
    blob = ciphertext("an encrypted attachment")
    address = blob_address(blob)
    status, stored = api.put_bytes(f"/attachment/blobs/{address}", blob, token_a)
    stored = stored or {}
    check(
        "a blob is stored under the address its bytes hash to",
        status == 201 and stored.get("ciphertext_hash") == address,
        f"status={status} body={json.dumps(stored)}",
    )
    status, again = api.put_bytes(f"/attachment/blobs/{address}", blob, token_a)
    again = again or {}
    # 200 rather than 201: the account already held these bytes, which is the
    # upload a device repeats after a lost ack. It writes nothing.
    check(
        "the same bytes uploaded twice are stored once",
        status == 200 and again.get("ciphertext_hash") == address,
        f"status={status} body={json.dumps(again)}",
    )

    status, fetched = api.get_bytes(f"/attachment/blobs/{address}", token_b)
    check(
        "a sibling device gets back exactly the bytes that went in",
        status == 200 and fetched == blob,
        f"status={status}",
    )

    # Hashing opaque bytes to check an address is a checksum over ciphertext,
    # not a read of content: it says whether the address is the one those
    # bytes have, and nothing else.
    wrong = ciphertext("bytes that are not what the url claims")
    status, refusal = api.put_bytes(f"/attachment/blobs/{address}", wrong, token_a)
    refusal = refusal or {}
    check(
        "an upload naming the wrong address is refused",
        status == 400 and refusal.get("error") == "hash_mismatch",
        f"status={status} body={json.dumps(refusal)}",
    )
    status, unchanged = api.get_bytes(f"/attachment/blobs/{address}", token_a)
    check(
        "and leaves the blob that was already there alone",
        status == 200 and unchanged == blob,
        f"status={status}",
    )

    absent = blob_address(ciphertext("never uploaded"))
    status, missing = api.get_bytes(f"/attachment/blobs/{absent}", token_a)
    missing = missing if isinstance(missing, dict) else {}
    # The code, not an empty body: a device has to tell an address nobody
    # stored anything at -- the bytes may still be on their way -- apart from
    # one a device deleted, which it stops asking for.
    check(
        "a hash the account never stored answers not found",
        status == 404 and missing.get("error") == "blob_not_found",
        f"status={status} body={json.dumps(missing)}",
    )

    # Deleting is the device's act: it removes a picture or forgets a note and
    # says which addresses go. The server deletes the bytes and keeps a marker
    # (doc/adr/0014-attachments-as-content-addressed-blobs.md §5).
    status, _ = api.delete(f"/attachment/blobs/{address}", token_a)
    check("a device deletes a blob", status == 204, f"status={status}")
    status, gone = api.get_bytes(f"/attachment/blobs/{address}", token_b)
    gone = gone if isinstance(gone, dict) else {}
    check(
        "and a sibling is told it is deleted, not that it was never there",
        status == 410 and gone.get("error") == "blob_deleted",
        f"status={status} body={json.dumps(gone)}",
    )
    # The only bytes that can arrive at a deleted address are the deleted ones,
    # from a device that has not heard of the delete yet.
    status, refused = api.put_bytes(f"/attachment/blobs/{address}", blob, token_b)
    refused = refused or {}
    check(
        "the deleted bytes uploaded again are refused",
        status == 410 and refused.get("error") == "blob_deleted",
        f"status={status} body={json.dumps(refused)}",
    )
    status, _ = api.get_bytes(f"/attachment/blobs/{address}", token_a)
    check("and nothing was stored", status == 410, f"status={status}")
    status, _ = api.delete(f"/attachment/blobs/{address}", token_b)
    check(
        "a second device forgetting the same note deletes again, harmlessly",
        status == 204,
        f"status={status}",
    )

    removed_early = ciphertext("a picture removed before its upload went out")
    early_address = blob_address(removed_early)
    status, _ = api.delete(f"/attachment/blobs/{early_address}", token_a)
    check(
        "an address never stored accepts a delete",
        status == 204,
        f"status={status}",
    )
    status, _ = api.put_bytes(
        f"/attachment/blobs/{early_address}", removed_early, token_a
    )
    check(
        "and refuses the upload that arrives after it",
        status == 410,
        f"status={status}",
    )

    # Nothing infers that a blob is unreferenced any more, so there is nothing
    # to enumerate. Not a 404 on a real server: an unmapped path is answered
    # through the error dispatch, which carries no session, so it comes back
    # 401 -- what matters is that no listing answers.
    status, _ = api.get("/attachment/blobs", token_a)
    check("no route lists an account's blobs", status != 200, f"status={status}")

    print("9d. storage figures")
    # Asserted as a delta rather than against a constant: everything above has
    # already stored things on this account, and what the endpoint promises is
    # that a figure moves by exactly what was stored -- not that a smoke run
    # can predict its own total.
    status, before = api.get("/account/storage", token_a)
    check("an account can ask what it is storing", status == 200, f"status={status}")
    check(
        "and is answered in snapshots, blobs and their sum",
        status == 200
        and before["total_bytes"]
        == before["snapshots"]["bytes"] + before["blobs"]["bytes"],
        json.dumps(before),
    )

    sized_note = str(uuid.uuid4())
    # ASCII, so its character count is its byte count -- which is the shape of
    # a real payload too (doc/encryption.md).
    payload = "a payload of a known size"
    _, sized_ack = api.post(
        "/sync/push", push_payload(sized_note, str(uuid.uuid4()), payload), token_a
    )
    _, after_push = api.get("/account/storage", token_a)
    check(
        "a push moves the snapshot figures by exactly its own size",
        after_push["snapshots"]["count"] == before["snapshots"]["count"] + 1
        and after_push["snapshots"]["bytes"]
        == before["snapshots"]["bytes"] + len(payload),
        f"before={json.dumps(before)} after={json.dumps(after_push)}",
    )

    sized_blob = ciphertext("an attachment of a known size")
    sized_address = blob_address(sized_blob)
    api.put_bytes(f"/attachment/blobs/{sized_address}", sized_blob, token_a)
    _, after_upload = api.get("/account/storage", token_a)
    check(
        "an upload moves the blob figures by exactly its own size",
        after_upload["blobs"]["count"] == after_push["blobs"]["count"] + 1
        and after_upload["blobs"]["bytes"]
        == after_push["blobs"]["bytes"] + len(sized_blob),
        f"before={json.dumps(after_push)} after={json.dumps(after_upload)}",
    )

    api.delete(f"/attachment/blobs/{sized_address}", token_a)
    _, after_delete = api.get("/account/storage", token_a)
    check(
        "a delete takes the blob figures back down, and its marker counts nothing",
        after_delete["blobs"] == after_push["blobs"],
        f"expected={json.dumps(after_push)} after={json.dumps(after_delete)}",
    )

    sized_seq = sized_ack["first_seq"]
    api.request(
        "DELETE", f"/sync/records/{sized_note}?applied_seq={sized_seq}", None, token_a
    )
    _, after_purge = api.get("/account/storage", token_a)
    check(
        "a purge takes the snapshot figures back down",
        after_purge["snapshots"]["count"] == before["snapshots"]["count"]
        and after_purge["snapshots"]["bytes"] == before["snapshots"]["bytes"],
        f"expected={json.dumps(before)} after={json.dumps(after_purge)}",
    )

    check_storage_limit(api, check, storage_default_bytes)

    print("10. keys, isolation and authentication")
    _, other = api.post("/accounts", {})
    _, x = api.post("/auth/enrol", {"api_key": other["api_key"], "device_id": "dev-x"})
    _, stranger = api.post("/sync/pull", {"cursor": {"value": None}}, x["token"])
    check("another account sees none of this data", stranger["snapshots"] == [])

    reached = blob_status(api, address, x["token"])
    check(
        "another account cannot reach a blob by naming its hash",
        reached == 404,
        f"status={reached}",
    )
    _, their_storage = api.get("/account/storage", x["token"])
    check(
        "and is told its own storage figures, which are nothing",
        their_storage["total_bytes"] == 0
        and their_storage["snapshots"]["count"] == 0
        and their_storage["blobs"]["count"] == 0,
        json.dumps(their_storage),
    )

    status, minted = api.post("/auth/keys", {}, token_a)
    check("a device can mint a key for another", status == 201, f"status={status}")
    status, _ = api.post(
        "/auth/enrol", {"api_key": minted["api_key"], "device_id": "dev-c"}
    )
    check("the minted key enrols", status == 200, f"status={status}")

    status, keys = api.get("/auth/keys", token_a)
    check(
        "the account's keys are listed",
        status == 200 and len(keys) == 2,
        f"status={status} keys={json.dumps(keys)}",
    )
    listed = next((k for k in keys if k["id"] == minted["id"]), None)
    check("the minted key is one of them", listed is not None, json.dumps(keys))
    # last_used_at is omitted rather than null on a key that never enrolled
    # anything, so presence is the assertion. dev-c just used this one.
    check(
        "a key that has enrolled a device says when",
        listed is not None and "created_at" in listed and "last_used_at" in listed,
        json.dumps(listed),
    )

    status, _ = api.delete(f"/auth/keys/{minted['id']}", token_a)
    check("revoking a key returns 204", status == 204, f"status={status}")
    status, _ = api.post(
        "/auth/enrol", {"api_key": minted["api_key"], "device_id": "dev-d"}
    )
    check("a revoked key no longer enrols", status == 401, f"status={status}")
    status, _ = api.post("/sync/pull", {"cursor": {"value": None}}, token_a)
    check("revoking a key does not sign out its devices", status == 200)

    # The 401 above proves the key stopped working; this proves the row is
    # gone from the resource the delete named.
    _, remaining = api.get("/auth/keys", token_a)
    survivors = [k["id"] for k in keys if k["id"] != minted["id"]]
    check(
        "the revoked key is gone from the list",
        [k["id"] for k in remaining] == survivors,
        json.dumps(remaining),
    )

    _, theirs = api.get("/auth/keys", x["token"])
    check(
        "an account sees only its own keys",
        len(theirs) == 1
        and not {k["id"] for k in theirs} & {k["id"] for k in keys},
        json.dumps(theirs),
    )

    _, devices = api.get("/auth/devices", token_a)
    row_b = next(d["id"] for d in devices if d["device_id"] == "dev-b")
    status, _ = api.delete(f"/auth/devices/{row_b}", token_a)
    check("revoking a device returns 204", status == 204, f"status={status}")
    status, _ = api.post("/sync/pull", {"cursor": {"value": None}}, token_b)
    check("a revoked device's token stops working", status == 401, f"status={status}")

    status, _ = api.delete(f"/auth/devices/{row_b}", x["token"])
    check("a stranger cannot revoke someone else's device", status == 404, f"status={status}")

    status, _ = api.post("/sync/pull", {"cursor": {"value": None}})
    check("a call with no token is rejected", status == 401, f"status={status}")
    status, _ = api.post("/sync/pull", {"cursor": {"value": None}}, "not-a-real-token")
    check("an unknown token is rejected", status == 401, f"status={status}")
    status, _ = api.post("/auth/enrol", {"api_key": "kc_nope", "device_id": "dev-a"})
    check("an unknown api key is rejected", status == 401, f"status={status}")

    # /auth is a mixed-authentication prefix: enrolling is anonymous, and the
    # two credential-management routes beside it must not be. A chain that
    # ever grew an /auth/** permitAll would pass every check above and fail
    # only these two.
    status, _ = api.get("/auth/keys", None)
    check("listing keys anonymously is refused", status == 401, f"status={status}")
    status, _ = api.get("/auth/devices", None)
    check("listing devices anonymously is refused", status == 401, f"status={status}")

    print("11. api version negotiation")
    status, info = api.get("/server/info")
    check(
        "server/info names what it speaks and what it requires",
        status == 200 and info["api_version"] >= 1 and info["min_api_version"] >= 1,
        f"status={status} info={info}",
    )

    # A client from before the header existed. It is below every floor by
    # definition, and has to be told so rather than failing mid-sync.
    old = api.as_version(None)
    status, body = old.post("/accounts", {})
    check(
        "a client declaring no version gets 426",
        status == 426,
        f"status={status}",
    )
    check(
        "the refusal names the floor and the server's own version",
        status == 426
        and body["error"] == "api_version_too_old"
        and "min_api_version" in body
        and "api_version" in body,
        f"body={body}",
    )

    # The endpoint carrying the explanation must stay reachable by exactly the
    # client that cannot reach anything else.
    status, info = old.get("/server/info")
    check(
        "server/info answers a client that is too old for everything else",
        status == 200 and info["service"] == "keepclone",
        f"status={status}",
    )

    check_restored_log(api, check)
    check_cross_origin(api, web_url, check)
    return check


def check_restored_log(api: Api, check: Checks) -> None:
    """What a device that read further than the log now reaches is told
    (doc/adr/0045-a-restored-log-is-found-by-its-identity.md).

    Nothing here restores a database: this script cannot reach one. A
    position the log never handed out stands in for one a restore took
    back -- to the server they are the same evidence -- on an account of
    its own, so the new identity it causes sends no other check's device
    round.
    """
    print("11b. a log restored from an older backup")
    _, created = api.post("/accounts", {})
    _, enrolled = api.post(
        "/auth/enrol", {"api_key": created["api_key"], "device_id": "dev-restore"}
    )
    token = enrolled["token"]
    api.post("/sync/push", push_payload(str(uuid.uuid4()), str(uuid.uuid4()), "r1"), token)
    _, page = api.post("/sync/pull", {"cursor": {"value": "0"}}, token)
    old_log = (page or {}).get("log_id")
    check("a pull names the log it was read from", bool(old_log), f"page={page}")

    status, refused = api.request(
        "POST",
        "/sync/pull",
        {"cursor": {"value": "5"}},
        token,
        {"Keepclone-Log-Id": old_log or "", "Keepclone-Log-Seen": "5"},
    )
    new_log = (refused or {}).get("log_id")
    check(
        "a pull from beyond the log's end is refused as a restarted log",
        status == 409
        and (refused or {}).get("error") == "log_restarted"
        and bool(new_log)
        and new_log != old_log,
        f"status={status} body={refused}",
    )

    status, again = api.request(
        "POST",
        "/sync/pull",
        {"cursor": {"value": "1"}},
        token,
        {"Keepclone-Log-Id": old_log or "", "Keepclone-Log-Seen": "1"},
    )
    check(
        "a call naming the old log afterwards is refused with the new one",
        status == 409 and (again or {}).get("log_id") == new_log,
        f"status={status} body={again}",
    )

    status, reread = api.request(
        "POST",
        "/sync/pull",
        {"cursor": {"value": "0"}},
        token,
        {"Keepclone-Log-Id": new_log or "", "Keepclone-Log-Seen": "0"},
    )
    check(
        "the log read again under the new one is answered",
        status == 200
        and new_log is not None
        and (reread or {}).get("log_id") == new_log,
        f"status={status}",
    )


def check_cross_origin(api: Api, web_url: str, check: Checks) -> None:
    """Whether a browser holding the app may call this API at all.

    The page and the API are two origins (doc/architecture/deployment.md),
    so every call a browser's client makes is preceded by a preflight, and
    the one origin the API allows is what KEEPCLONE_WEB_URL was set to --
    which is --web-url here. Nothing needs to be served there for the
    answer to be checked: the API gives it.
    """
    print("12. cross-origin calls from the app's origin")
    status, headers = api.preflight(
        "/sync/push",
        origin=web_url,
        method="POST",
        # Exactly what the client sends: a bearer token, the version every
        # request declares, the two content types, and the log every sync
        # call names.
        headers="authorization,content-type,keepclone-api-version,"
        "keepclone-log-id,keepclone-log-seen",
    )
    check(
        "a preflight from the app's origin is answered",
        status < 400,
        f"status={status}",
    )
    check(
        "and names that origin, not a wildcard",
        headers.get("access-control-allow-origin") == web_url,
        f"allow-origin={headers.get('access-control-allow-origin')!r}",
    )
    allowed = headers.get("access-control-allow-headers", "").lower()
    check(
        "the headers the client actually sends are allowed",
        all(
            name in allowed
            for name in (
                "authorization",
                "keepclone-api-version",
                "keepclone-log-id",
                "keepclone-log-seen",
            )
        ),
        f"allow-headers={allowed!r}",
    )

    status, headers = api.preflight(
        "/sync/push", origin="http://evil.example", method="POST"
    )
    check(
        "a preflight from any other origin is refused",
        status >= 400 and "access-control-allow-origin" not in headers,
        f"status={status} allow-origin="
        f"{headers.get('access-control-allow-origin')!r}",
    )


def check_storage_limit(api: Api, check: Checks, default_bytes: int | None) -> None:
    """What a fresh account is told of its limit, and on a bounded stack the
    two refusals of doc/adr/0035-an-accounts-storage-is-bounded.md."""
    print("9e. storage limit")
    _, created = api.post("/accounts", {})
    _, enrolled = api.post(
        "/auth/enrol", {"api_key": created["api_key"], "device_id": "dev-limit"}
    )
    token = enrolled["token"]

    _, storage = api.get("/account/storage", token)
    if default_bytes is None:
        check(
            "a fresh account on an unbounded stack is told of no limit",
            "limit_bytes" not in storage and "limit_until" not in storage,
            json.dumps(storage),
        )
        return
    # The default has no end, so a fresh account is told the number alone.
    check(
        "a fresh account is told the stack's default limit, without an end",
        storage.get("limit_bytes") == default_bytes and "limit_until" not in storage,
        json.dumps(storage),
    )

    # One byte past the limit on an empty account. ASCII, so its length is
    # its byte count.
    change = str(uuid.uuid4())
    status, ack = api.post(
        "/sync/push",
        push_payload(str(uuid.uuid4()), change, "x" * (default_bytes + 1)),
        token,
    )
    rejected = (ack or {}).get("rejected", [])
    check(
        "a push one byte past the limit is refused by name as account_full",
        status == 200
        and [r["client_change_id"] for r in rejected] == [change]
        and rejected[0]["reason"] == "account_full"
        and "field" not in rejected[0],
        f"status={status} body={json.dumps(ack)}",
    )

    blob = b"x" * (default_bytes + 1)
    status, refusal = api.put_bytes(f"/attachment/blobs/{blob_address(blob)}", blob, token)
    check(
        "an upload one byte past the limit answers 507 account_full",
        status == 507 and (refusal or {}).get("error") == "account_full",
        f"status={status} body={refusal}",
    )

    _, after = api.get("/account/storage", token)
    check(
        "and neither refusal stored anything",
        after["total_bytes"] == 0,
        json.dumps(after),
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--base-url", default="http://localhost:8080", help="backend base URL")
    parser.add_argument(
        "--web-url",
        default="http://localhost:9090",
        help="the origin the API must allow",
    )
    parser.add_argument("--timeout", type=float, default=15.0, help="per-request timeout, seconds")
    parser.add_argument(
        "--no-wait", action="store_true", help="fail immediately instead of waiting for health"
    )
    parser.add_argument(
        "--storage-default-bytes",
        type=int,
        default=None,
        metavar="N",
        help="the default storage limit the stack was started with, if any",
    )
    args = parser.parse_args()

    api = Api(args.base_url, args.timeout)
    if not args.no_wait and not api.wait_until_healthy():
        print(f"backend at {args.base_url} never became healthy", file=sys.stderr)
        return 1

    check = run(api, args.web_url, args.storage_default_bytes)
    print()
    print(f"{check.passed}/{check.passed + check.failed} checks passed")
    return 0 if check.failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
