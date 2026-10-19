---
id: ADR-0044
kind: decision
title: A credential goes to a plain http:// server only once the person has confirmed the risk
area: auth
status: accepted
built: full
decided: 2026-10-10
revised: [2026-10-19]
rationale:
  - id: r1
    kind: preference
    owner: user
    claim: >-
      The app explains a risk and the person decides; it does not refuse
      what they asked for. A person who types an http:// address and has
      read what that exposes may join over it, whatever the address is.
  - id: r2
    kind: logical
    claim: >-
      A line drawn by the kind of network cannot be predicted by the
      person it applies to: the same http:// address joins on one network
      and is refused on another, for a reason they cannot see, and the
      line ("private") is hard to draw even for those who build it. The
      roaming and same-LAN cases stay open under a rule that looks like
      it protects. A line drawn by the scheme is one rule anyone can
      hold: https:// never asks, http:// always does.
  - id: r3
    kind: logical
    claim: >-
      "A credential goes to an http:// address only after the person
      confirmed" is the same rule on every platform, so it is the core's
      (P001): the commands that send or receive a credential take the
      confirmation and refuse http:// without it, before any request.
      The checkbox and its words are the shell's.
  - id: r4
    kind: logical
    claim: >-
      The checkbox is not the "trust this certificate anyway" waiver
      ADR-0042 refuses. That warning fires exactly when an attacker
      stands in the middle of an https:// connection and cannot be told
      apart from the person's own certificate. This one fires on a
      choice the person made by typing http:// themselves, with a risk
      that is the same every time and written beside the box. It holds
      only while the core never moves an https:// request to http://.
  - id: r5
    kind: empirical
    claim: >-
      The core's HTTP client follows a redirect from https:// to http://
      today: `client_with` leaves reqwest 0.13.5 on its default redirect
      policy, which follows the move, drops the `Authorization` header
      but replays the body on a 307 or 308, and `POST /auth/enrol`
      carries the API key in its body. So r4 needs the client to refuse
      that redirect.
    evidence: ../../core/crates/keepclone-sync/src/http/native.rs
  - id: r6
    kind: logical
    claim: >-
      Over plain http:// a listener reads the device token, the API key
      and the wrapped keyring, and with the token or the key can delete
      every note on every device for good. Note content stays sealed
      (ADR-0001), so what is at stake is the account's credentials, and
      through the wrapped keyring a weak passphrase, not the notes'
      confidentiality as such.
alternatives:
  - name: https:// only, with no way past
    rejected_because: >-
      The stack `docker compose up` brings up is plain http:// and could
      not be used from a release phone until a TLS proxy and its
      certificate authority were set up; WireGuard and Tailscale users,
      whose link is already encrypted, would have to add TLS anyway; and
      the old client allowed http://, which this would take away.
  - name: http:// everywhere, with a caution under the field that says what is at stake
    rejected_because: >-
      A line under a field is the only thing between the person and a
      permanent loss, and http:// to a server on the internet sends
      every credential across it in clear every few seconds.
  - name: http:// only to a private address, refused to a public one
    rejected_because: >-
      r2: a person cannot predict when it works, and the roaming and
      same-LAN cases stay open under a rule that looks like it protects.
      It also needs the core to judge the address a name resolves to,
      which the browser's `fetch` never exposes.
  - name: The confirmation checked by the shell alone
    rejected_because: >-
      A rule in a shell (P001): every shell repeats it, and a shell that
      forgets the checkbox sends an API key in clear instead of failing
      its first test.
refines:
  - ADR-0042
derives_from:
  - ADR-0001
  - P001
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0044
binds:
  - core/crates/keepclone-core/src/enrolment.rs
  - core/crates/keepclone-core/src/application/messages.rs
  - core/crates/keepclone-sync/src/http/native.rs
  - mobile/lib/auth/connect_screen.dart
  - doc/security.md
detail:
  - doc/security.md
---

# ADR-0044: A credential goes to a plain http:// server only once the person has confirmed the risk

An `https://` server address joins with no warning. A plain `http://`
address joins too, whatever it points at, but only after the person
ticks a box beside a warning that says what a listener on the network
could then do. The core enforces it; the shell asks.

## The rule

| The address the person typed | What happens |
|---|---|
| `https://…` | it joins; nothing is shown |
| `http://…`, any host | a warning is always shown; the join stays disabled until the box is ticked |

The confirmation is given once, at the join, for the address the
person typed. It covers that saved address afterwards, so sync goes on
over it without asking again. The core does not store the confirmation:
the saved base URL's scheme already says whether the link is encrypted,
for any later screen that wants to show it.

**The core holds the rule.** The three commands that send a credential
or receive one — `CreateAccount`, `Enrol` and `RestoreKeysAndEnrol` —
take the person's confirmation as an argument. Given an `http://` base
URL without it, they refuse before any request is made, with an
enrolment error of its own. An `https://` base URL needs none.
`ServerInfo` sends no credential and needs none. A shell built right
never sees the refusal; a shell that forgets the checkbox fails its
first test instead of sending a key in clear.

**The core's client never follows a redirect from `https://` to
`http://`.** Without that, a person who typed `https://` could be moved
to `http://` by whoever answers the first request, and the API key would
cross in clear with no box ticked (r5).

## What the words must carry

The confirmation is only informed if the words beside it say what is
at stake. So the shell's text is part of the decision, not left to
taste:

```yaml
warning:  always visible, never only behind the (i): the link is not
          encrypted, and someone on the network could delete every note
          on every device, for good
checkbox: names that consequence. "I accept the risk" is not enough
(i):      in plain words, no technical detail —
  - what a listener reads: the device token and the API key
  - what they can do: delete every note, sign every device out, stop
    the recovery code from joining a new device
  - what they cannot do: read a note, unless they guess a weak
    passphrase from the wrapped keyring
  - when http:// is still reasonable: inside WireGuard or Tailscale, or
    on a network only you control; not over the internet, not on café,
    office or hotel Wi-Fi
  - how to get https:// at home: a certificate you make yourself, with
    its CA installed on the phone once (ADR-0042); or a Let's Encrypt
    certificate by DNS challenge for a name under a domain you own,
    which need not be on public DNS
```

## What crosses an http:// link

The server never reads note content
([ADR-0001](0001-server-never-reads-note-content.md)), so a cleartext
link does not expose the notes as such. It exposes what lets someone
act as the account:

```yaml
a listener reads:
  - the device token, on every request, every few seconds
  - the API key, at every join and in the answer that creates an
    account; a key joins any device until it is revoked
  - the account id, and the wrapped keyring at every join
  - the metadata every request carries: when, how large, which account
with the token or the key, they can:
  - purge every record: every note on every device, gone for good
  - delete pictures, and push junk until the account is full
  - sign every device out, revoke keys, mint a key for themselves
  - replace the wrapped keyring, so the recovery code no longer joins
    a new device
  - fetch the wrapped keyring and guess a weak passphrase offline
    (doc/encryption.md: "a passphrase is guessable"); with it they
    read every note. The recovery-code wrap cannot be guessed
by changing traffic, they can:
  - withhold, roll back or reorder rows
  - at a join, answer that the account has no keys (inferred from
    enrolment.rs, not tested)
they cannot:
  - read a note, a label, a device name, a setting or a picture,
    short of the passphrase above
  - change a record unnoticed: the record id is bound into the seal
  - learn the recovery code or the passphrase from the wire
```

Over `https://` the request stops at the handshake, before the token
is sent.

## Why the person decides, and not the kind of network

The app's aim is that a person owns their notes. It explains a risk and
leaves the choice to them; it does not refuse what they asked for (r1).

The other place to draw the line was the kind of network: `http://` to
a private address, refused to a public one. A person cannot predict that
rule. The same `http://` name — `nas.lan`, a split-DNS name — joins at
home and is refused elsewhere, for a reason they cannot see, and
"private" is hard to define even for the people who build it. It does
not close what it seems to close either: a phone with
`http://192.168.1.10` saved still sends its token to whatever machine
holds that address on a café's Wi-Fi, and anyone on the same LAN still
reads it. A rule by scheme is one anyone can hold: `https://` never
asks, `http://` always does (r2).

## Why the checkbox is not the waiver ADR-0042 refuses

[ADR-0042](0042-the-phones-tls-is-rustls-on-ring.md) refuses an in-app
"trust this certificate anyway": that warning fires exactly when an
attacker stands in the middle of an `https://` connection, and it cannot
be told apart from the person's own certificate. A waiver there would
serve whoever wants to read the traffic more than the person who owns
the notes.

This checkbox fires on something else: an address the person typed as
`http://` themselves. The risk is the same every time, and it is
written beside the box. It never applies to an `https://` address. That
difference holds only while the core never moves an `https://` request
to `http://`, which is why the redirect refusal is part of this
decision and not a detail of building it (r4, r5).

## Why the core holds it

P001's test is whether a rule would be the same on every platform. "A
credential goes to an `http://` address only after the person
confirmed" is, so it is the core's (r3). Left in the shell, every shell
would repeat it and the core would send whatever it was given. The
rule reads only the typed scheme, which every shell has, so no shell
needs the address a name resolves to, which the browser's `fetch`
never exposes.

The connect screen's own notion of a "private" address goes away: this
rule has none.

## What this costs

- **A person who ticks the box sends every credential in clear**, every
  few seconds, across the internet if the server is there.
- **The roaming and same-LAN cases stay open.** A phone carried to
  another network sends its token to whatever answers at the saved
  address there; anyone on the server's own LAN can read it. Both are
  written down in [`doc/security.md`](../security.md).
- **Past the connect screen nothing reminds the person** that the link
  is unencrypted.
- **The checkbox is only as good as the words beside it**, which is
  why they are part of this record.
- **More to build than a caution alone**: one argument on three core
  commands, one refusal case and a redirect policy, beside the shell's
  warning, checkbox and explanation.

## Keep offers no precedent

Google Keep has no server setting: every request goes to Google over
TLS, and a Keep user is never asked about a server. The behaviour here
is argued from this project's own threat model, not copied.

## To change

Nothing has shipped, so no saved address needs migrating. Refusing
`http://` outright (https:// only) is a refusal where the confirmation
is already checked. Dropping the confirmation removes the argument and
the checkbox. Drawing the line by the kind of network instead adds a
resolver check where the connection is made, a new failure type on the
`Http` port, and an answer for the browser, which cannot see the
resolved address.

## Relations

Refines [ADR-0042](0042-the-phones-tls-is-rustls-on-ring.md), whose
paragraph on plain `http://`, under "What a person can connect to",
measured that a release build reaches an
`http://` server, because Android's cleartext policy does not see the
core's sockets, and left whether the product offers one to a separate
decision. This is that decision, and it adds one requirement to the
client that record chose: no redirect from `https://` to `http://`.

Derives from [ADR-0001](0001-server-never-reads-note-content.md): note
content is sealed either way, which is why the question is about the
credentials and the passphrase, not about the notes being read on the
wire.

Derives from [P001](../principles/P001-one-core-and-a-shell-per-platform.md):
the rule is the same on every platform, so the core enforces it and a
shell only asks.

## Where the evidence is

The question, its four options, two rounds of user and engineering
reviews and the maintainer's answer (option d, 2026-10-10) are `RFC014`
in the roadmap store; `roady rfc path RFC014` locates it. The list of
what this decision must include is its "What option d must include".
The release-build measurement behind ADR-0042's paragraph on plain
`http://` was taken in `F106`.

## Revisions

- **2026-10-19** — **The rule holds for the Android picture upload job
  too** (`F157`, RFC028). The job sends a picture with the platform's
  own HTTP stack after the person leaves the app, carrying the device
  token beside the core's client. It sends only to the address the core
  put in the order and refuses every redirect itself, answering the 3xx
  to the core, so no request of the job moves from `https://` to
  `http://` either, and r4 stands.
