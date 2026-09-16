# Principles

The frames decisions fall out of: few, binding, and this project's own.

| # | Principle | Area |
|---|---|---|
| [P001](P001-one-core-and-a-shell-per-platform.md) | The client is one core and a shell per platform; only pixels and input are written twice | Client |

The four that were here before — a tool narrows and an agent argues,
four kinds of content, an instruction violated twice becomes a guard,
structure is the problem and not storage — were about how work is run
rather than about keepclone, and they went with the tools that enforce
them. They are in `../../cairn/doc/principles/`.

A principle here is about the product: something every decision about
notes, sync or keys falls out of. The format is the same as a decision's
([`../adr/schema.yml`](../adr/schema.yml)), the rules for changing one are
in [`../adr/00-RULES.md`](../adr/00-RULES.md), and `cairn adr check`
reads this directory.
