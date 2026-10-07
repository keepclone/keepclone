# Rules for decisions and principles

How `doc/adr/` and `doc/principles/` are kept. Read this before writing a
record down or changing one — not before reading one.

```yaml
the_record_schema:  doc/adr/schema.yml
the_area_vocabulary: doc/areas.yml
the_decisions:      doc/adr/README.md
the_principles:     doc/principles/README.md
unsettled_thinking: doc/design-notes/00-RULES.md
this_file:          how the above are allowed to change
```

A **decision** settles one question at a stated cost. A **principle** is
the frame many decisions fall out of. They share one schema and one query,
and they keep separate directories, because the ADR index answers *what
binds you right now* and a frame is a different question.

---

## Never change a record in isolation

Decisions rest on each other: one record's reasoning routinely assumes what
another one settled, whatever their numbers are. Before editing, re-read
the index, name every record whose reasoning the change affects, and update
those in the same pass.

The edges make this checkable rather than remembered — `refines`,
`depends_on` and `derives_from` are the paths a change travels along.

## Talk it through before writing it down

A record documents a decision that was argued, not one that was assumed.
Bring the trade-offs and a recommendation, and settle them before editing
files. An `alternatives:` list with nothing in it, on a record whose prose
argues against something, is the tell that this step was skipped.

## Superseding is bi-directional in prose, one-directional in data

The new record carries `supersedes:` and the old one moves to
`status: superseded`. **The old record names no successor as data** — that
is the reverse edge, and it is computed.

The prose still points both ways: the old record keeps its reasoning, since
the record of why something was abandoned is the point, and says in a
sentence what replaced it. Either file leads to the other.

## Update the architecture docs in the same pass

Records say what was decided; `doc/architecture.md` and the component docs
describe what was built. When a decision changes, the description of the
thing it decided changes with it.

---

## The shape

One markdown file per record: YAML frontmatter, then the reasoning in
prose. `doc/adr/schema.yml` is the field list and what each field means.
The prose is the record; the fields exist so that a program can narrow 35
records to the four that bind a path.

A record may have a sibling directory of the same name for detail and
evidence. It is optional, it holds no metadata, and the file beside it
stays the only record.

Two fields are worth saying twice:

```yaml
status: "whether the decision stands -- accepted | superseded"
built:  "whether the code does it yet -- full | partial | none"
```

They are orthogonal. A decision can be accepted and unbuilt, and a
superseded one may well have shipped. `built: partial` always names the
missing part in `built_note`; "partly built" without saying which part is
what the prose status line used to do badly.

---

## There are exactly four edges

```yaml
refines:      "this record adds reasoning that has to be read with the other"
depends_on:   "this record's reasoning fails if the other is reversed"
supersedes:   "this record replaces the other"
derives_from: "this record follows from a principle, or from a decision
               general enough to act as one"
```

An edge value may name one claim inside its target — `depends_on:
[ADR-0001#r1]`. The suffix is optional: with it the edge rests on that
claim alone, without it on the whole record. `cairn adr rests-on
ADR-0001#r1` is what makes the narrow form worth writing, because
invalidating a measurement then finds everything built on it.

`refines` is deliberately the wide one. Eight relation words were in use
before this — `Refines`, `Refined by`, `Depends on`, `Supersedes`,
`Revises`, `Mirrors`, `Constrains`, `Relates to` — and most were applied
once. `relates_to` is a junk drawer, `revises` overlaps `refines`, and
mirroring and constraining are *shapes* of addition rather than different
relationships.

So the shape moves into a **`## Relations`** paragraph at the end of the
record's own argument, where a reader gets it in a sentence: *"mirrors
ADR-0024 for a different reason", "settles what its §5 left open"*. Only
records whose relationship carries such a nuance have one.

**A fifth edge kind needs a stated reason**, the same way an `area` value
does. Two edges nobody applies consistently are worse than one edge plus a
sentence.

## Reverse edges are never written

Each edge is recorded once, in one direction, on the record that argues it.
`refined_by`, `superseded_by` and `derives` never appear as data —
`cairn adr graph <id>` computes the reverse from the forward edges.

Every record's frontmatter carries two comment lines above `binds:`
saying so and naming that command, so a reader who opens the file
instead of asking does not conclude that nothing points at it:

```yaml
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0018
```

`cairn adr check` reports a record that lost them.

This is why a principle no longer lists the tasks it produced. The task
carries `derives_from: [P00N]` in its `00-meta.yml`, which is the end that
actually changes — and `adr graph P001` reads that end, so the question
the old field answered is still answerable.

## An edge exists only where a sentence in the record shows it

The sentence may be one already in the body or one written in the same
pass, and **it may only state a relationship the record already argues**.
An edge that would need new reasoning is left out and reported.

This departs from `doc/design-notes/2026-08-17-agent-workflow.md`, which
rejected backfilling `derives_from` outright on the grounds that *"a
derivation invented afterwards is not auditable, which is the whole value
of the field"*. The objection is right and the required sentence answers
it: an edge whose support a reviewer can read in the record is auditable,
and one that has none is exactly what the rule refuses. The note itself is
not edited — it is dated, and records what was thought then.

---

## What an agent may change

Authority follows from the claims, not from a field declaring it. Read the
record's `rationale`, first match wins:

```yaml
any preference claim:  escalate to the maintainer
else any empirical:    re-measure before proposing a change
else:                  re-derive and propose, with the reasoning
```

So typing a claim wrong changes what agents are allowed to do with it. A
maintainer's product call recorded as `logical` invites an agent to
re-derive it; a measurement recorded as `logical` invites it to argue
against a number nobody re-took.

**Only the maintainer adds an `area` value.** An agent that finds no
fitting value takes the closest, says so in its result, and proposes the
one it wanted.

## What goes here, and what does not

```yaml
decision_that_outlives_its_task: doc/adr/
frame_many_decisions_fall_out_of: doc/principles/
thinking_that_has_not_settled:   doc/design-notes/
what_was_built:                  doc/architecture.md and the component docs
the_work:                        the roadmap store (`roady roadmap store`)
```

A decision argued inside a task and left in its description is invisible
the moment the task is archived. If it outlives the task, it becomes a
record here — that is `task-execute`'s rule, and this is where it lands.
