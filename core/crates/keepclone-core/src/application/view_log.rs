//! What an open note absorbed that the shell has not drawn, and the
//! transform that lands an operation where it was typed.
//!
//! **The shell's view is the note it last drew plus every operation it
//! has sent since**; the core's document is that plus the changes the
//! shell has not seen, which landed interleaved with those operations.
//! That is the server side of Jupiter, and this module is both halves of
//! it: an arriving operation is transformed through the unseen changes,
//! and each unseen change is transformed against the operation as it
//! passes, so the log goes on being read in the coordinates the shell is
//! still computing in.
//!
//! An operation that names the view the core holds, with nothing unseen,
//! takes no transform at all: the keystroke path costs one comparison.

use std::collections::VecDeque;
use std::ops::Range;

use keepclone_document::{TextChange, TextEdit, TextField};

use crate::account::NoteOperation;

/// How many unseen changes one open note keeps. Past it the oldest goes
/// and anything naming it is refused, which is a memory bound that says
/// so rather than rebasing from a log it dropped.
///
/// **An entry is one per import or commit per text, not one per remote
/// change.** Loro applies an import as one diff however many commits its
/// bytes carry, and a pass imports into an open note once, so a pass
/// adds at most three: the body, the title and a repair the session
/// writes on its own. Reaching the bound takes at least 22 passes that
/// each moved this note's text with the shell drawing none of them —
/// near two minutes of foreground passes, and 65 passes when only the
/// body moves — while a shell reads the note again in the first gap
/// between keystrokes.
///
/// A refusal costs more than the keystroke refused: every operation
/// after it names the same view and is refused too, and the read that
/// follows repaints the field, so everything typed from the first
/// refusal to that read is gone. Nothing wrong is written.
const KEPT: usize = 64;

/// Which text a position holds on to when characters land exactly on it.
///
/// A *typed* insertion and a held caret are tied the caret's way
/// (`Application::caret_tie`): before text another device put exactly
/// there, so the character lands where the caret is drawn and stays on
/// the word being typed — except on a line's start in the document,
/// which keeps to the text after it. A return holds on to the text that
/// followed it, so what the other device appended stays on its line and
/// the new row is empty, as a return at the end of a Keep list item
/// makes a new item after it. The start of a range and a forward
/// delete's caret hold forward too, and the end of a range and a
/// backspace's caret backward: either way text nobody saw is never
/// deleted.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Anchoring {
    Forward,
    Backward,
}

/// The unseen changes one open note has absorbed, newest last.
///
/// `view` counts them. Entry `i` is the change that took the view from
/// `oldest + i` to `oldest + i + 1`, so the entries after a named view
/// are exactly what an operation computed against it has to pass
/// through.
///
/// A log starts at the view it is given, with nothing kept: the facade
/// hands it one past every view a log it dropped for any note had
/// reached (`Editors`' floor), so no number is issued twice for a note
/// in a process and a view drawn before a close or a reset never holds
/// again.
#[derive(Default)]
pub(super) struct ViewLog {
    view: u32,
    entries: VecDeque<TextChange>,
}

impl ViewLog {
    /// A log with nothing unseen, whose first view is `view`.
    pub(super) fn starting_at(view: u32) -> Self {
        Self {
            view,
            entries: VecDeque::new(),
        }
    }

    /// The count the core holds: what a [`Note`] answers and what an
    /// operation has to name to take no refusal.
    ///
    /// [`Note`]: super::messages::Note
    pub(super) fn view(&self) -> u32 {
        self.view
    }

    /// The oldest view the log can still rebase from.
    fn oldest(&self) -> u32 {
        self.view - u32::try_from(self.entries.len()).unwrap_or(u32::MAX)
    }

    /// Whether the log reaches `view`: not pruned past, and not a number
    /// the core never issued.
    pub(super) fn holds(&self, view: u32) -> bool {
        self.oldest() <= view && view <= self.view
    }

    /// Whether `view` is what the core holds, so nothing moved since.
    pub(super) fn is_current(&self, view: u32) -> bool {
        view == self.view
    }

    /// Writes down changes the shell did not make, in the order they
    /// were applied, and drops the oldest past the cap.
    pub(super) fn absorb(
        &mut self,
        changes: impl IntoIterator<Item = TextChange>,
    ) {
        for change in changes {
            self.entries.push_back(change);
            self.view += 1;
        }
        while self.entries.len() > KEPT {
            self.entries.pop_front();
        }
    }

    /// Forgets what `view` has already seen.
    ///
    /// Every operation still in flight was computed against the same
    /// view — the shell reconciles only with nothing in flight — so an
    /// entry older than the one just named is an entry nothing can ask
    /// for again. Dropping it is also what keeps the entries that remain
    /// in one coordinate frame, which is what [`ViewLog::rebase`]
    /// needs.
    pub(super) fn forget_before(&mut self, view: u32) {
        while self.oldest() < view && !self.entries.is_empty() {
            self.entries.pop_front();
        }
    }

    /// Transforms every kept entry of `field` against `delta`, an
    /// operation counted in the coordinates of the view it named and now
    /// applied, with `tie` the anchoring its insertion point was mapped
    /// with ([`rebase_operation`]).
    ///
    /// Jupiter's other half: without it a second operation named against
    /// the same view would pass through an entry that no longer
    /// describes the text it is being read against, and the shell's own
    /// in-flight work would be counted twice.
    pub(super) fn rebase(
        &mut self,
        field: TextField,
        delta: &[TextEdit],
        tie: Anchoring,
    ) {
        // **Both calls give the tie to the same side, the one the
        // mapping gave it to.** They are the two halves of one
        // transform, and a tie the two answer differently is a pair that
        // does not compose: the operation would be carried to the next
        // entry one insertion off, and that entry read against a
        // position nothing stands at. Forward put the operation after
        // the entry's text, so the entry goes first; Backward put it
        // before, so the operation does.
        let (entry_side, operation_side) = match tie {
            Anchoring::Forward => (First::Left, First::Right),
            Anchoring::Backward => (First::Right, First::Left),
        };
        let mut operation = delta.to_vec();
        for entry in self.entries.iter_mut().filter(|e| e.field == field) {
            let rebased = transform(&entry.delta, &operation, entry_side);
            operation = transform(&operation, &entry.delta, operation_side);
            entry.delta = rebased;
        }
    }

    /// Where an offset computed against `view` stands in the document.
    pub(super) fn map_offset(
        &self,
        view: u32,
        field: TextField,
        at: usize,
        anchoring: Anchoring,
    ) -> usize {
        self.after(view, field)
            .fold(at, |at, delta| map_offset(delta, at, anchoring))
    }

    /// Which spans of the document a range computed against `view` now
    /// covers: one ordinarily, and one more for every insertion the
    /// shell had not seen that the range was drawn around.
    ///
    /// Those insertions are **not** among them, which is what keeps a
    /// delete from taking text the person never saw (D2).
    pub(super) fn map_range(
        &self,
        view: u32,
        field: TextField,
        range: Range<usize>,
    ) -> Vec<Range<usize>> {
        self.after(view, field).fold(vec![range], |spans, delta| {
            joined(spans.iter().flat_map(|span| map_range(delta, span)))
        })
    }

    /// Whether the body changed after `view`, which is what may have moved
    /// a line an operation names by its number.
    fn body_changed_after(&self, view: u32) -> bool {
        self.after(view, TextField::Body).next().is_some()
    }

    /// The deltas of `field` an operation computed against `view` has to
    /// pass through, oldest first.
    fn after(
        &self,
        view: u32,
        field: TextField,
    ) -> impl Iterator<Item = &[TextEdit]> {
        let seen = usize::try_from(view.saturating_sub(self.oldest()))
            .unwrap_or(usize::MAX);
        self.entries
            .iter()
            .skip(seen)
            .filter(move |entry| entry.field == field)
            .map(|entry| &entry.delta[..])
    }
}

/// Where one position stands after `delta` was applied.
fn map_offset(delta: &[TextEdit], at: usize, anchoring: Anchoring) -> usize {
    let mut old = 0;
    let mut new = 0;
    for step in delta {
        match *step {
            TextEdit::Retain(length) => {
                if at < old + length {
                    return new + (at - old);
                }
                old += length;
                new += length;
            }
            TextEdit::Insert(length) => {
                if at == old && anchoring == Anchoring::Backward {
                    return new;
                }
                new += length;
            }
            TextEdit::Delete(length) => {
                // A position whose character is gone falls back to where
                // the deleted span stood.
                if at < old + length {
                    return new;
                }
                old += length;
            }
        }
    }
    new + at.saturating_sub(old)
}

/// The operation with its offsets read in the document rather than in
/// the view it named, and the tie its insertion point was mapped with,
/// for [`ViewLog::rebase`] to transform the kept entries by.
///
/// `typed` is the tie of a typed insertion, which the caller decides
/// because it needs the document ([`Anchoring`]); a return and every
/// other position keep their own.
///
/// **An operation indexed by a line or a gap is refused when the body
/// changed after `view`** (D1): the core holds no copy of the text the
/// shell drew, so a line number computed against it cannot be rebased,
/// and ticking the wrong row silently is the anomaly this exists to
/// remove. A change to the title alone moves no line, so it lets the
/// operation through untouched. The backspace at a checklist row's start
/// is one of these, the one keystroke that can meet the refusal.
pub(super) fn rebase_operation(
    log: &ViewLog,
    view: u32,
    operation: NoteOperation,
    typed: Anchoring,
) -> Result<(NoteOperation, Anchoring), ViewIsStale> {
    use NoteOperation as Op;
    let body =
        |at, anchoring| log.map_offset(view, TextField::Body, at, anchoring);
    let title =
        |at, anchoring| log.map_offset(view, TextField::Title, at, anchoring);
    let tie = tie_of(&operation, typed);
    let rebased = match operation {
        Op::InsertText { at, text } => Op::InsertText {
            at: body(at, tie),
            text,
        },
        Op::DeleteText { spans } => Op::DeleteText {
            spans: moved(&spans, |span| {
                log.map_range(view, TextField::Body, span)
            }),
        },
        Op::Backspace { caret } => Op::Backspace {
            caret: body(caret, Anchoring::Backward),
        },
        Op::DeleteForward { caret } => Op::DeleteForward {
            caret: body(caret, Anchoring::Forward),
        },
        Op::SplitLine { at } => Op::SplitLine { at: body(at, tie) },
        Op::ToggleMark { range, mark } => Op::ToggleMark {
            range: over(range, &body),
            mark,
        },
        Op::ClearMarks { range } => Op::ClearMarks {
            range: over(range, &body),
        },
        Op::TitleInsert { at, text } => Op::TitleInsert {
            at: title(at, tie),
            text,
        },
        Op::TitleDelete { spans } => Op::TitleDelete {
            spans: moved(&spans, |span| {
                log.map_range(view, TextField::Title, span)
            }),
        },
        Op::JoinWithPrevious { .. }
        | Op::SetHeading { .. }
        | Op::SetChecked { .. }
        | Op::Indent { .. }
        | Op::Outdent { .. }
        | Op::Drag { .. }
        | Op::DeleteLine { .. }
            if log.body_changed_after(view) =>
        {
            return Err(ViewIsStale);
        }
        // An operation naming no position, and a line operation no body
        // change stands between.
        untouched => untouched,
    };
    Ok((rebased, tie))
}

/// The tie an operation's insertion point is mapped with: `typed` for
/// the two that type text, forward for the rest. A return is forward so
/// that the other device's text stays on its line ([`Anchoring`]); for
/// an operation that inserts nothing the answer moves nothing, since
/// only an insertion meeting an insertion is a tie.
fn tie_of(operation: &NoteOperation, typed: Anchoring) -> Anchoring {
    match operation {
        NoteOperation::InsertText { .. }
        | NoteOperation::TitleInsert { .. } => typed,
        _ => Anchoring::Forward,
    }
}

/// A view the log cannot read the operation against.
pub(super) struct ViewIsStale;

/// A mark's range, whose two ends hold on opposite ways (V3) and which
/// is one range whatever it was drawn around: a mark is two anchors, and
/// text inserted between them is inside it.
pub(super) fn over(
    range: Range<usize>,
    at: &impl Fn(usize, Anchoring) -> usize,
) -> Range<usize> {
    at(range.start, Anchoring::Forward)..at(range.end, Anchoring::Backward)
}

fn moved(
    spans: &[Range<usize>],
    through: impl Fn(Range<usize>) -> Vec<Range<usize>>,
) -> Vec<Range<usize>> {
    spans.iter().cloned().flat_map(through).collect()
}

/// What an operation writes, counted in the view it named.
///
/// `None` for one whose effect is not the one its offsets describe — a
/// list command, an undo, a backspace taking an automatic edit back.
/// What those wrote is read back from the document instead and written
/// down as unseen, which is what the shell does with them anyway.
pub(super) fn written_by(
    operation: &NoteOperation,
) -> Option<(TextField, Vec<TextEdit>)> {
    use NoteOperation as Op;
    let body = |delta| Some((TextField::Body, delta));
    match operation {
        Op::InsertText { at, text } => {
            body(steps(*at, TextEdit::Insert(text.chars().count())))
        }
        Op::SplitLine { at } => body(steps(*at, TextEdit::Insert(1))),
        Op::DeleteText { spans } => body(deletions(spans)),
        Op::Backspace { caret } => match caret {
            0 => body(Vec::new()),
            caret => body(steps(caret - 1, TextEdit::Delete(1))),
        },
        Op::DeleteForward { caret } => body(steps(*caret, TextEdit::Delete(1))),
        Op::TitleInsert { at, text } => Some((
            TextField::Title,
            steps(*at, TextEdit::Insert(text.chars().count())),
        )),
        Op::TitleDelete { spans } => Some((TextField::Title, deletions(spans))),
        // Marks, the registers, the two sets and the caret move: an
        // operation that writes no text moves no offset.
        Op::ToggleMark { .. }
        | Op::ClearMarks { .. }
        | Op::CaretMoved
        | Op::WriteField { .. }
        | Op::AddLabel { .. }
        | Op::RemoveLabel { .. } => body(Vec::new()),
        _ => None,
    }
}

fn steps(at: usize, step: TextEdit) -> Vec<TextEdit> {
    let mut delta = Vec::new();
    push(&mut delta, TextEdit::Retain(at));
    push(&mut delta, step);
    delta
}

fn deletions(spans: &[Range<usize>]) -> Vec<TextEdit> {
    let mut delta = Vec::new();
    let mut at = 0;
    for span in spans {
        push(&mut delta, TextEdit::Retain(span.start.saturating_sub(at)));
        push(&mut delta, TextEdit::Delete(span.end - span.start));
        at = span.end;
    }
    delta
}

/// Which spans of the new text the characters of `range` became. Empty
/// when every one of them was deleted.
fn map_range(delta: &[TextEdit], range: &Range<usize>) -> Vec<Range<usize>> {
    let mut spans = Vec::new();
    let mut old = 0;
    let mut new = 0;
    for step in delta {
        match *step {
            TextEdit::Retain(length) => {
                let start = range.start.max(old);
                let end = range.end.min(old + length);
                if start < end {
                    spans.push(new + (start - old)..new + (end - old));
                }
                old += length;
                new += length;
            }
            TextEdit::Insert(length) => new += length,
            TextEdit::Delete(length) => old += length,
        }
    }
    // Whatever the delta passed over without naming is retained.
    let start = range.start.max(old);
    if start < range.end {
        spans.push(new + (start - old)..new + (range.end - old));
    }
    joined(spans)
}

/// Spans that touch are one span: a delete drawn around nothing is one
/// range, whatever the delta's shape.
fn joined(spans: impl IntoIterator<Item = Range<usize>>) -> Vec<Range<usize>> {
    let mut joined: Vec<Range<usize>> = Vec::new();
    for span in spans {
        match joined.last_mut() {
            Some(last) if last.end == span.start => last.end = span.end,
            _ => joined.push(span),
        }
    }
    joined
}

/// The same delta with nothing said twice: steps of one kind beside
/// each other merged, a step reaching nothing dropped, and the trailing
/// retain — which says only that the rest of the text is untouched —
/// left off.
///
/// Two deltas that move every position alike are one delta, and the
/// document is free to spell what it did either way: it reports a
/// deletion made in two calls as two steps where the same deletion made
/// in one is a single step. Comparing what an operation wrote with what
/// it said it would write has to read through that.
pub(super) fn normalised(delta: &[TextEdit]) -> Vec<TextEdit> {
    let mut out = Vec::new();
    for step in delta {
        push(&mut out, *step);
    }
    while out.last().is_some_and(|s| matches!(s, TextEdit::Retain(_))) {
        out.pop();
    }
    out
}

/// Whose text goes first where both sides insert at one position.
///
/// The caller says, because the two halves of one transform have to
/// agree: the side that goes first has to be the same side in both, or
/// the pair does not compose.
#[derive(Clone, Copy, PartialEq, Eq)]
enum First {
    Left,
    Right,
}

/// `left` counted in the text `right` left behind, both having been
/// computed against the same text and `right` already applied.
///
/// Only an insertion meeting an insertion is a tie. A deletion never
/// takes out text the other side wrote and never takes out a second
/// time what the other side already took, whichever way round the pair
/// is asked, so `first` decides nothing for it.
fn transform(
    left: &[TextEdit],
    right: &[TextEdit],
    first: First,
) -> Vec<TextEdit> {
    let mut out = Vec::new();
    let mut left = Steps::over(left);
    let mut right = Steps::over(right);
    loop {
        if first == First::Right
            && let Some(length) = right.taking_insert()
        {
            push(&mut out, TextEdit::Retain(length));
            continue;
        }
        if let Some(length) = left.taking_insert() {
            push(&mut out, TextEdit::Insert(length));
            continue;
        }
        if let Some(length) = right.taking_insert() {
            push(&mut out, TextEdit::Retain(length));
            continue;
        }
        let (Some(here), Some(there)) = (left.peek(), right.peek()) else {
            break;
        };
        let length = here.length.min(there.length);
        match (here.deletes, there.deletes) {
            // What `right` took out is not `left`'s to pass over or to
            // take out a second time.
            (_, true) => {}
            (true, false) => push(&mut out, TextEdit::Delete(length)),
            (false, false) => push(&mut out, TextEdit::Retain(length)),
        }
        left.take(length);
        right.take(length);
    }
    // Whatever `left` says nothing about is text it retains, and a
    // trailing retain says nothing at all.
    while let Some(step) = left.next_step() {
        push(&mut out, step);
    }
    while let Some(length) = right.remaining_retained() {
        push(&mut out, TextEdit::Retain(length));
    }
    while out.last().is_some_and(|s| matches!(s, TextEdit::Retain(_))) {
        out.pop();
    }
    out
}

/// One base step of a delta: how far it reaches, and whether it takes
/// the characters out.
struct Base {
    length: usize,
    deletes: bool,
}

/// A delta being walked, a partial step at a time.
struct Steps<'a> {
    steps: &'a [TextEdit],
    taken: usize,
}

impl<'a> Steps<'a> {
    fn over(steps: &'a [TextEdit]) -> Self {
        Self { steps, taken: 0 }
    }

    fn head(&self) -> Option<TextEdit> {
        self.steps.first().copied()
    }

    /// The insert at the front, consumed.
    fn taking_insert(&mut self) -> Option<usize> {
        let TextEdit::Insert(length) = self.head()? else {
            return None;
        };
        self.steps = &self.steps[1..];
        Some(length)
    }

    /// The base step at the front, with what has been taken of it
    /// already left out.
    fn peek(&self) -> Option<Base> {
        match self.head()? {
            TextEdit::Retain(length) => Some(Base {
                length: length - self.taken,
                deletes: false,
            }),
            TextEdit::Delete(length) => Some(Base {
                length: length - self.taken,
                deletes: true,
            }),
            TextEdit::Insert(_) => None,
        }
    }

    fn take(&mut self, length: usize) {
        let Some(head) = self.head() else { return };
        let whole = match head {
            TextEdit::Retain(whole) | TextEdit::Delete(whole) => whole,
            TextEdit::Insert(whole) => whole,
        };
        self.taken += length;
        if self.taken >= whole {
            self.steps = &self.steps[1..];
            self.taken = 0;
        }
    }

    /// The step at the front, whole or what is left of it, consumed.
    fn next_step(&mut self) -> Option<TextEdit> {
        let head = self.head()?;
        let step = match head {
            TextEdit::Retain(length) => TextEdit::Retain(length - self.taken),
            TextEdit::Delete(length) => TextEdit::Delete(length - self.taken),
            TextEdit::Insert(length) => TextEdit::Insert(length),
        };
        self.steps = &self.steps[1..];
        self.taken = 0;
        Some(step)
    }

    /// The next step's length when it leaves the text where it is, and
    /// nothing for one that takes characters out.
    fn remaining_retained(&mut self) -> Option<usize> {
        let step = self.next_step()?;
        match step {
            TextEdit::Delete(_) => Some(0),
            TextEdit::Retain(length) | TextEdit::Insert(length) => Some(length),
        }
    }
}

/// Appends a step, merging it into the one before it where they are the
/// same kind, and dropping one that reaches nothing.
fn push(out: &mut Vec<TextEdit>, step: TextEdit) {
    let length = match step {
        TextEdit::Retain(length)
        | TextEdit::Insert(length)
        | TextEdit::Delete(length) => length,
    };
    if length == 0 {
        return;
    }
    match (out.last_mut(), step) {
        (Some(TextEdit::Retain(held)), TextEdit::Retain(length))
        | (Some(TextEdit::Insert(held)), TextEdit::Insert(length))
        | (Some(TextEdit::Delete(held)), TextEdit::Delete(length)) => {
            *held += length;
        }
        _ => out.push(step),
    }
}

#[cfg(test)]
mod tests {
    use super::TextEdit::{Delete, Insert, Retain};
    use super::*;

    /// The half no session test names directly: one unseen change read
    /// in the text an operation left behind.
    #[test]
    fn an_entry_moves_past_text_the_operation_wrote_before_it() {
        let entry = [Retain(5), Insert(3)];
        let operation = [Retain(2), Insert(1)];

        let rebased = transform(&entry, &operation, First::Left);

        assert_eq!(rebased, [Retain(6), Insert(3)]);
    }

    #[test]
    fn an_entry_before_the_operation_stays_where_it_is() {
        let rebased =
            transform(&[Insert(2)], &[Retain(5), Insert(1)], First::Left);

        assert_eq!(rebased, [Insert(2)]);
    }

    /// Both inserting at one position, the entry's text first — what a
    /// return's forward tie asks for — and the entry's whichever way
    /// round the pair is asked, which is what makes the two halves
    /// compose.
    #[test]
    fn two_insertions_at_one_position_put_the_entrys_text_first() {
        let entry = [Retain(2), Insert(1)];
        let operation = [Retain(2), Insert(4)];

        let rebased = transform(&entry, &operation, First::Left);
        let carried = transform(&operation, &entry, First::Right);

        assert_eq!(rebased, [Retain(2), Insert(1)]);
        assert_eq!(carried, [Retain(3), Insert(4)]);
    }

    /// The same pair with the operation's text first — what a typed
    /// character's backward tie asks for — agreed on by both halves.
    #[test]
    fn two_insertions_at_one_position_can_put_the_operations_text_first() {
        let entry = [Retain(2), Insert(1)];
        let operation = [Retain(2), Insert(4)];

        let rebased = transform(&entry, &operation, First::Right);
        let carried = transform(&operation, &entry, First::Left);

        assert_eq!(rebased, [Retain(6), Insert(1)]);
        assert_eq!(carried, [Retain(2), Insert(4)]);
    }

    /// The log's own rebase gives the tie to the side the mapping gave
    /// it to: after a backward operation, the entry stands past the
    /// operation's text.
    #[test]
    fn a_backward_rebase_moves_the_entry_past_the_operations_text() {
        let mut log = ViewLog::default();
        log.absorb([TextChange {
            field: TextField::Body,
            delta: vec![Retain(2), Insert(1)],
        }]);

        log.rebase(
            TextField::Body,
            &[Retain(2), Insert(4)],
            Anchoring::Backward,
        );

        assert_eq!(log.entries[0].delta, [Retain(6), Insert(1)]);
    }

    /// The operation carried past the first entry is what the second is
    /// read against, so it has to stand where the tie put it — before
    /// the first entry's text. Carried to after it, the second entry,
    /// which deletes that text, would be read one insertion off and
    /// take the operation's character instead.
    #[test]
    fn a_backward_rebase_carries_the_operation_to_the_next_entry_before_it() {
        let mut log = ViewLog::default();
        log.absorb([
            TextChange {
                field: TextField::Body,
                delta: vec![Retain(1), Insert(2)],
            },
            TextChange {
                field: TextField::Body,
                delta: vec![Retain(1), Delete(2)],
            },
        ]);

        log.rebase(
            TextField::Body,
            &[Retain(1), Insert(1)],
            Anchoring::Backward,
        );

        assert_eq!(log.entries[0].delta, [Retain(2), Insert(2)]);
        assert_eq!(log.entries[1].delta, [Retain(2), Delete(2)]);
    }

    #[test]
    fn an_entry_is_not_deleted_twice() {
        let rebased = transform(
            &[Retain(1), Delete(3)],
            &[Retain(2), Delete(1)],
            First::Left,
        );

        assert_eq!(rebased, [Retain(1), Delete(2)]);
    }

    /// The document spells a deletion made in two calls as two steps
    /// where the same deletion made in one is a single step, and an
    /// operation held to what it said it would write has to read
    /// through the difference — or its own effect is taken for a change
    /// the shell did not make, and every offset after it moves.
    #[test]
    fn a_delta_spelled_in_two_steps_is_the_delta_spelled_in_one() {
        let reported = [Retain(1), Delete(2), Delete(1), Retain(4)];
        let asked = [Retain(1), Delete(3)];

        assert_eq!(normalised(&reported), normalised(&asked));
    }

    /// A delete the operation cut in two comes back as two spans, which
    /// is what keeps a later operation reading the text it can see.
    #[test]
    fn an_entrys_delete_splits_around_text_the_operation_wrote_inside_it() {
        let rebased = transform(
            &[Retain(3), Delete(2)],
            &[Retain(4), Insert(1)],
            First::Left,
        );

        assert_eq!(rebased, [Retain(3), Delete(1), Retain(1), Delete(1)]);
    }
}
