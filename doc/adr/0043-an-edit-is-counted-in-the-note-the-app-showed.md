---
id: ADR-0043
kind: decision
title: An edit is counted in the note as the app showed it, and the app keeps a caret only as a marker the core holds
area: client
status: accepted
built: partial
built_note: >-
  The caret an edit answers is a bare offset with no marker behind it,
  so a remote edit landing before the app reads the note back moves it
  (B111).
decided: 2026-10-03
rationale:
  - id: r1
    kind: logical
    claim: >-
      An app is handed a whole note, never the changes since it last
      drew one; only the core sees what arrived from another device.
      So moving an edit past those changes is the core's job, done once
      for every app.
  - id: r2
    kind: logical
    claim: >-
      Every offset an edit or a caret request carries is counted in the
      view it names: the note as the app last drew it, plus every edit
      the app has sent since. The core moves the offset past every
      change the app has not seen, then applies it.
  - id: r3
    kind: logical
    claim: >-
      When the core cannot move an edit, it refuses it with
      ViewOutOfDate and writes nothing: the view is no longer held, or
      the edit names a line and a change may have moved that line. A
      guess writes one person's words into another person's text; a
      refusal loses only what the app cannot send again.
  - id: r4
    kind: logical
    claim: >-
      A view number is never given out twice for a note while the app
      runs. Closing the note, a restart of the session or a fork reset
      drops the changes the core kept for it, and an old number given
      out again would be taken as current and applied unmoved.
  - id: r5
    kind: logical
    claim: >-
      An offset the core answers is counted in the note as that edit
      left it, not in the app's view. A position the app has to keep
      while another device's edit can land is a marker the core holds;
      the app gets a number it can only hand back, and the core answers
      where the marker is now.
  - id: r6
    kind: preference
    owner: user
    claim: >-
      A character a person typed is never silently lost. Typing refused
      because the core no longer held its view is kept by the app and
      sent again once, against the note read back, when that note's
      text is exactly the text it was typed in; otherwise the app says
      so and offers the typed text to copy.
  - id: r7
    kind: logical
    claim: >-
      The check behind r6 is each app's. It compares the app's own text
      field, which the core never sees, with the note read back; so
      every app carries it, written to the same condition.
alternatives:
  - name: The app moves its own edits past remote changes
    rejected_because: >-
      It is handed a whole note, not the changes, so it has nothing to
      move them by; and every app would carry the rule a second time.
  - name: An edit names a version of the document, and the core maps from it
    rejected_because: >-
      The document library can only place a position in the note as it
      is now, so every keystroke would build a copy of the old version;
      a position cannot be placed on a character another device
      deleted, which is the case a refusal exists for; and a deletion's
      two ends need opposite rules, which one position cannot carry
      (B041).
  - name: The core keeps a copy of the text the app drew, and moves line numbers too
    rejected_because: >-
      A second copy of the note that can drift from the real one
      without anybody noticing; a deletion arrives without its text, so
      the old text would have to be captured as well. It would save one
      tap in a window of milliseconds.
  - name: Apply an edit at its offsets as sent
    rejected_because: >-
      A letter typed at the end of "Oat milk" landed inside the "oat "
      another device had just inserted. Nothing tells the person.
  - name: Refuse every edit counted in an older view
    rejected_because: >-
      Every remote change would cost the typing in flight, many times
      an hour while two devices edit one note.
  - name: The app keeps the answered caret against its own view
    rejected_because: >-
      The answer already counts a remote change that arrived before the
      edit, so the app would move the caret past that change a second
      time; it breaks the case that works today (B111).
  - name: The core answers the caret in the app's view, and the app keeps it there
    rejected_because: >-
      It needs a mapping from the note back to the app's view, which is
      ambiguous exactly where a return or a join puts the caret; the
      bugs where a typed letter landed on the wrong side of another
      device's text (B094, B115, B129) came from this kind of mapping.
  - name: The core sends refused typing again itself
    rejected_because: >-
      The core would need proof of the text the typing was counted in,
      a fingerprint on every keystroke, for a rare case; and the app
      would still compute it, so the rule would not leave the app.
refines:
  - ADR-0038
depends_on:
  - ADR-0039#r7
derives_from:
  - P001
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0043
binds:
  - core/crates/keepclone-core/src/application/view_log.rs
  - core/crates/keepclone-core/src/application/editor.rs
  - core/crates/keepclone-core/src/application/messages.rs
  - core/doc/architecture/application-api.md
  - mobile/lib/notes/editor/open_note_editor.dart
  - mobile/doc/architecture/editor.md
detail:
  - core/doc/architecture/application-api.md
  - mobile/doc/architecture/editor.md
---

# ADR-0043: An edit is counted in the note as the app showed it, and the app keeps a caret only as a marker the core holds

## What a person sees

Someone types into a note on the phone while an edit from their laptop
arrives in the same note. Their letters land where they typed them, and
the laptop's words stay whole. When they press return in a checklist,
the caret goes to the new row, wherever the laptop's edit landed. When
something the app cannot recover from happens under their typing, they
are told, and they can copy what they typed.

Every app over the core, the phone's and the browser's, has to follow
the same rules for this, or typing lands in the wrong place or is lost.
This record is those rules.

## The rules

```text
SD  one edit, and the caret it answers

 app (shows view n)                       core (the note + the changes
                                                the app has not seen)
  Edit(offsets counted in view n) ─────▶ n current: apply as sent
                                          n older, still held: move the
                                            offsets past the unseen
                                            changes, apply
                                          n not held, or the edit names a
                                            line that may have moved:
       ◀────────────────────────────────── ViewOutOfDate, nothing written
       ◀────────────────────────────────── Edited { caret, marker }
                                            caret counted in the note as
                                            the edit left it
  read the note back ──────────────────▶
  where is the marker? ────────────────▶ the caret, moved with the text
```

```yaml
offsets sent:      counted in the view the edit names (r2)
moving them:       the core's, once for every app (r1)
a line number:     never moved; refused when a change may have moved its
                   line (r3)
a refusal:         writes nothing; the app reads the note again (r3)
view numbers:      never given out twice for a note while the app runs (r4)
offsets answered:  counted in the note as the edit left it (r5)
a kept position:   a marker the core holds, never a bare offset (r5)
refused typing:    the app sends it again once, over unchanged text (r6, r7)
```

## Why the core moves the edit

The app draws a note and is handed the next one whole. Between the two,
another device's change may have reached the core, and the app's next
keystroke is still counted in the text it drew. Only the core knows what
changed in between, so only the core can move the keystroke past it. It
does that once, for every app, which is what P001 asks of any rule that
would be the same on every platform.

## Why a refusal and not a guess

Some edits cannot be moved. The core drops the changes it kept for a
note when the note is closed, the session restarts or a fork replaces
the document, and it keeps at most a bounded number. A line number
cannot be moved at all: the core holds no copy of the lines the app
drew. In each case a guess would tick the wrong item or put the
person's words inside someone else's. A refusal writes nothing, and the
app reads the note again.

How wide "may have moved" is belongs to the core. Today any unseen
change refuses a line-numbered edit; a change to the title alone could
be let through without breaking this rule.

## Why a number is never given out twice

An app that has only typed since its last read still holds the number
of that read, often 0. If the core started counting again after
dropping a note's changes, it would reach that number again and take
the stale edit as current, applying it unmoved into text that moved. So
every view drawn before such a drop is refused, whatever its number.

## What comes back out

An offset the core answers, such as where a return puts the caret, is
counted in the note as that edit left it. The app reads the note back
one round trip later, and another device's edit can land in between, so
the bare number may already be wrong. A position the app keeps across
that gap is therefore a marker the core holds: the core places it on a
character, moves it with the text, and answers where it is when asked.
The app only ever holds the marker's number.

## Typing that was refused

When the core no longer holds the view, every keystroke sent until the
next read is refused, and that read would draw the note without them.
The app's field is then the only place the typing exists. Google Keep
never takes back a character a person typed, and neither does this app:
the app compares the note it read back with the text the typing was
counted in. If they are equal, nothing moved under the typing, and it
sends the refused edits again, once, in order. If not, it draws the
note, says the typing could not be placed, and offers it to copy.

This check is written in every app. It reads the app's own text field,
which the core never sees, so it is part of the input layer that
ADR-0039 leaves to each app; a core that did it would need the app to
prove what its field held on every keystroke.

## What this record does not settle

The details live on `core/doc/architecture/application-api.md`, "An
offset is counted in the view the operation names": which changes
count as unseen, how many are kept, how a deletion around another
device's insertion is split, and on which side of another device's text
a typed letter or a return lands. They can change without this record.

## Relations

Refines ADR-0038, which gives the core the rules of editing; this
record is what that means for the offsets crossing between the core and
an app. Depends on ADR-0039's r7: the resend in r6 sits in the app only
because the input layer is the app's.
