/// What a row saying how many of a note's items are ticked reads.
///
/// Singular for one, which is what Google Keep says too. Two screens say it
/// now — the editor's checked-section header and a checklist card's count row
/// (`preview/note_preview_plan.dart`) — so it is one sentence in one place
/// rather than two that agree.
String checkedItemsLabel(int count) =>
    count == 1 ? '1 checked item' : '$count checked items';
