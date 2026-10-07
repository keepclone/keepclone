import 'dart:convert';
import 'dart:io';

import 'package:keepclone/core/core_bindings.dart';

/// The golden path, read from the file the core's own test replays.
///
/// `core/crates/keepclone-core/fixtures/golden-path.json` is shared:
/// `core/crates/keepclone-core/tests/golden_path.rs` drives every step
/// through a real `Session` and asserts the file is what the core
/// answers, and [FakeCoreClient] answers from it here. So a screen
/// written against the fake is written against what the core does, and a
/// vocabulary change that moves a reply fails in Rust rather than
/// silently leaving the fake behind.
///
/// The file holds no secret and no encoded bytes, and its enrolment is
/// not in it — the file says why.
final class GoldenPath {
  const GoldenPath(this.steps);

  /// From `mobile/`, which is where `fvm flutter test` starts.
  static const fixture =
      '../core/crates/keepclone-core/fixtures/golden-path.json';

  factory GoldenPath.read([String path = fixture]) {
    final file = File(path);
    if (!file.existsSync()) {
      throw StateError('no golden path at $path');
    }
    final document =
        jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    final steps = (document['steps']! as List<Object?>)
        .map((step) => GoldenStep._from(step! as Map<String, Object?>))
        .toList(growable: false);
    return GoldenPath(steps);
  }

  final List<GoldenStep> steps;
}

/// One command, what it answers, and what it raises before it answers.
final class GoldenStep {
  const GoldenStep({
    required this.what,
    required this.command,
    required this.reply,
    required this.events,
  });

  factory GoldenStep._from(Map<String, Object?> step) => GoldenStep(
    what: step['what']! as String,
    command: _command(step['command']! as Map<String, Object?>),
    reply: _reply(step['reply']! as Map<String, Object?>),
    events: (step['events']! as List<Object?>)
        .map((event) => _event(event! as Map<String, Object?>))
        .toList(growable: false),
  );

  final String what;
  final Command command;
  final Reply reply;
  final List<CoreEvent> events;
}

/// A value the core mints, written `$name` in the file.
///
/// The Rust replay binds one to whatever the real core answered and
/// substitutes it into every later command. Here there is no core, so
/// the name itself is the value — what matters on this side is only that
/// the same string comes back everywhere the file spells it.
String _hole(String text) => text.startsWith(r'$') ? text.substring(1) : text;

String _string(Map<String, Object?> fields, String name) =>
    _hole(fields[name]! as String);

String? _maybeString(Map<String, Object?> fields, String name) {
  final value = fields[name];
  return value == null ? null : _hole(value as String);
}

int _int(Map<String, Object?> fields, String name) => fields[name]! as int;

int? _maybeInt(Map<String, Object?> fields, String name) =>
    fields[name] as int?;

bool _bool(Map<String, Object?> fields, String name) => fields[name]! as bool;

List<Map<String, Object?>> _objects(Map<String, Object?> fields, String name) =>
    (fields[name]! as List<Object?>).cast<Map<String, Object?>>().toList(
      growable: false,
    );

List<String> _strings(Map<String, Object?> fields, String name) =>
    (fields[name]! as List<Object?>).cast<String>().toList(growable: false);

/// What the file's tag says this is.
String _tag(Map<String, Object?> fields) => fields['type']! as String;

Never _unknown(String kind, String tag) =>
    throw UnimplementedError('$kind.$tag is in the fixture and not here');

Command _command(Map<String, Object?> it) => switch (_tag(it)) {
  'openView' => Command.openView(
    sort: _viewSort(it['sort']! as Map<String, Object?>),
    filter: _viewFilter(it['filter']! as Map<String, Object?>),
  ),
  'closeView' => Command.closeView(viewId: _string(it, 'viewId')),
  'viewCount' => Command.viewCount(viewId: _string(it, 'viewId')),
  'viewWindow' => Command.viewWindow(
    viewId: _string(it, 'viewId'),
    offset: _int(it, 'offset'),
    count: _int(it, 'count'),
  ),
  'createNote' => const Command.createNote(),
  'openNote' => Command.openNote(noteId: _string(it, 'noteId')),
  'closeNote' => Command.closeNote(noteId: _string(it, 'noteId')),
  'note' => Command.note(noteId: _string(it, 'noteId')),
  'edit' => Command.edit(
    noteId: _string(it, 'noteId'),
    operation: _operation(it['operation']! as Map<String, Object?>),
    view: _int(it, 'view'),
  ),
  final tag => _unknown('Command', tag),
};

Reply _reply(Map<String, Object?> it) => switch (_tag(it)) {
  'done' => const Reply.done(),
  'viewOpened' => Reply.viewOpened(viewId: _string(it, 'viewId')),
  'viewClosed' => const Reply.viewClosed(),
  'counted' => Reply.counted(
    count: _int(it, 'count'),
    pinnedCount: _int(it, 'pinnedCount'),
    archivedCount: _int(it, 'archivedCount'),
  ),
  'window' => Reply.window(
    cards: _objects(it, 'cards').map(_card).toList(growable: false),
  ),
  'noteCreated' => Reply.noteCreated(noteId: _string(it, 'noteId')),
  'noteRead' => Reply.noteRead(
    note: _note(it['note']! as Map<String, Object?>),
  ),
  'edited' => Reply.edited(
    changed: _bool(it, 'changed'),
    automatic: _bool(it, 'automatic'),
    caret: _maybeInt(it, 'caret'),
    anchorId: _maybeInt(it, 'anchorId'),
    canUndo: _bool(it, 'canUndo'),
    canRedo: _bool(it, 'canRedo'),
  ),
  final tag => _unknown('Reply', tag),
};

CoreEvent _event(Map<String, Object?> it) => switch (_tag(it)) {
  'viewChanged' => CoreEvent.viewChanged(
    viewId: _string(it, 'viewId'),
    from: _int(it, 'from'),
    to: _int(it, 'to'),
    origin: _origin(it['origin']! as Map<String, Object?>),
  ),
  'noteChanged' => CoreEvent.noteChanged(
    noteId: _string(it, 'noteId'),
    origin: _origin(it['origin']! as Map<String, Object?>),
  ),
  'statusChanged' => const CoreEvent.statusChanged(),
  final tag => _unknown('CoreEvent', tag),
};

Origin _origin(Map<String, Object?> it) => switch (_tag(it)) {
  'local' => Origin.local(commandId: _int(it, 'commandId')),
  'remote' => const Origin.remote(),
  final tag => _unknown('Origin', tag),
};

Operation _operation(Map<String, Object?> it) => switch (_tag(it)) {
  'insertText' => Operation.insertText(
    at: _int(it, 'at'),
    text: it['text']! as String,
  ),
  'titleInsert' => Operation.titleInsert(
    at: _int(it, 'at'),
    text: it['text']! as String,
  ),
  final tag => _unknown('Operation', tag),
};

ViewSort _viewSort(Map<String, Object?> it) => switch (_tag(it)) {
  'manual' => const ViewSort.manual(),
  'lastEdited' => ViewSort.lastEdited(oldestFirst: _bool(it, 'oldestFirst')),
  'dateCreated' => ViewSort.dateCreated(oldestFirst: _bool(it, 'oldestFirst')),
  'title' => ViewSort.title(zToA: _bool(it, 'zToA')),
  final tag => _unknown('ViewSort', tag),
};

ViewFilter _viewFilter(Map<String, Object?> it) => switch (_tag(it)) {
  'notes' => const ViewFilter.notes(),
  'archive' => const ViewFilter.archive(),
  'trash' => const ViewFilter.trash(),
  'label' => ViewFilter.label(labelId: _string(it, 'labelId')),
  final tag => _unknown('ViewFilter', tag),
};

Heading _heading(Map<String, Object?> it) => switch (_tag(it)) {
  'none' => Heading.none,
  'one' => Heading.one,
  'two' => Heading.two,
  final tag => _unknown('Heading', tag),
};

Note _note(Map<String, Object?> it) => Note(
  view: _int(it, 'view'),
  title: it['title']! as String,
  lines: _objects(it, 'lines').map(_line).toList(growable: false),
  labels: _strings(it, 'labels'),
  attachments: _objects(
    it,
    'attachments',
  ).map(_attachment).toList(growable: false),
  showsCheckboxes: _bool(it, 'showsCheckboxes'),
  uncheckedRows: _objects(
    it,
    'uncheckedRows',
  ).map(_checklistRow).toList(growable: false),
  checkedRows: _objects(
    it,
    'checkedRows',
  ).map(_checklistRow).toList(growable: false),
  pinned: _bool(it, 'pinned'),
  archived: _bool(it, 'archived'),
  trashedAt: _maybeInt(it, 'trashedAt'),
  colour: _maybeString(it, 'colour'),
  updatedAt: _maybeInt(it, 'updatedAt'),
  canUndo: _bool(it, 'canUndo'),
  canRedo: _bool(it, 'canRedo'),
);

ChecklistRow _checklistRow(Map<String, Object?> it) => ChecklistRow(
  line: _int(it, 'line'),
  id: _string(it, 'id'),
  parent: _maybeInt(it, 'parent'),
  context: _bool(it, 'context'),
);

Line _line(Map<String, Object?> it) => Line(
  spans: _objects(it, 'spans').map(_span).toList(growable: false),
  heading: _heading(it['heading']! as Map<String, Object?>),
  checked: _bool(it, 'checked'),
  indented: _bool(it, 'indented'),
);

Span _span(Map<String, Object?> it) => Span(
  text: it['text']! as String,
  bold: _bool(it, 'bold'),
  italic: _bool(it, 'italic'),
  underline: _bool(it, 'underline'),
);

Card _card(Map<String, Object?> it) => Card(
  id: _string(it, 'id'),
  title: it['title']! as String,
  preview: _preview(it['preview']! as Map<String, Object?>),
  pinned: _bool(it, 'pinned'),
  archived: _bool(it, 'archived'),
  colour: _maybeString(it, 'colour'),
  labels: _strings(it, 'labels'),
  showsCheckboxes: _bool(it, 'showsCheckboxes'),
  attachments: _objects(
    it,
    'attachments',
  ).map(_attachment).toList(growable: false),
);

CardPreview _preview(Map<String, Object?> it) => CardPreview(
  lines: _objects(it, 'lines').map(_previewLine).toList(growable: false),
  tickedCount: _int(it, 'tickedCount'),
  truncated: _bool(it, 'truncated'),
);

PreviewLine _previewLine(Map<String, Object?> it) => PreviewLine(
  runs: _objects(it, 'runs').map(_previewRun).toList(growable: false),
  heading: _heading(it['heading']! as Map<String, Object?>),
  indented: _bool(it, 'indented'),
);

PreviewRun _previewRun(Map<String, Object?> it) => PreviewRun(
  text: it['text']! as String,
  bold: _bool(it, 'bold'),
  italic: _bool(it, 'italic'),
  underline: _bool(it, 'underline'),
);

CardAttachment _attachment(Map<String, Object?> it) => CardAttachment(
  hash: _string(it, 'hash'),
  mime: it['mime']! as String,
  isImage: _bool(it, 'isImage'),
  width: _maybeInt(it, 'width'),
  height: _maybeInt(it, 'height'),
  delivery: _delivery(it['delivery']! as Map<String, Object?>),
);

Delivery _delivery(Map<String, Object?> it) => switch (_tag(it)) {
  'delivered' => Delivery.delivered,
  'owed' => Delivery.owed,
  'tooLarge' => Delivery.tooLarge,
  final tag => _unknown('Delivery', tag),
};
