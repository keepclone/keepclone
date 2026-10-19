import 'dart:convert';
import 'dart:io';

import 'package:keepclone/core/core_bindings.dart';

import 'theme_fixture.dart';

/// One walk of the golden path, read from the file the core's own test
/// replays.
///
/// `core/crates/keepclone-core/fixtures/golden-path/` holds one file per
/// walk, and each is shared: `core/crates/keepclone-core/tests/
/// golden_path.rs` drives every step through a real `Session` and
/// asserts the file is what the core answers, and [FakeCoreClient]
/// answers from it here. So a screen written against the fake is written
/// against what the core does, and a vocabulary change that moves a
/// reply fails in Rust rather than silently leaving the fake behind.
///
/// A test takes a walk two ways: replayed in its order, which is
/// `FakeCoreClient.replaying`, or one reply at a time by the name the
/// file gives its step ([reply]), for a screen that sends its commands in
/// an order of its own.
///
/// The walks hold no secret and no encoded bytes, and no enrolment — the
/// typing walk's file says why. Another device's actions are not steps:
/// the Rust replay runs them before the step that names them, and this
/// side reads the field naming them not at all.
final class GoldenPath {
  const GoldenPath(this.steps);

  /// From `mobile/`, which is where `fvm flutter test` starts.
  static const directory = '../core/crates/keepclone-core/fixtures/golden-path';

  /// The walk the file `<walk>.json` in [directory] holds. Every step is
  /// decoded here, so a message this reader lacks throws now.
  factory GoldenPath.read(String walk) {
    final file = File('$directory/$walk.json');
    if (!file.existsSync()) {
      throw StateError('no walk $walk in $directory');
    }
    final document =
        jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    final steps = (document['steps']! as List<Object?>)
        .map((step) => GoldenStep._from(step! as Map<String, Object?>))
        .toList(growable: false);
    return GoldenPath(steps);
  }

  /// Every walk in [directory], by name, in name order.
  static List<String> walks() {
    final folder = Directory(directory);
    if (!folder.existsSync()) {
      throw StateError('no walks at $directory');
    }
    final names = [
      for (final entry in folder.listSync())
        if (entry is File && entry.path.endsWith('.json'))
          entry.uri.pathSegments.last.replaceFirst(RegExp(r'\.json$'), ''),
    ]..sort();
    return names;
  }

  final List<GoldenStep> steps;

  /// The step the file names [name]. Throws a [StateError] naming it
  /// where no step of this walk is called that.
  GoldenStep step(String name) => steps.firstWhere(
    (step) => step.name == name,
    orElse: () => throw StateError('no step named $name in this walk'),
  );

  /// What the core answered to the step named [name], for a test that
  /// answers one command with it. Throws as [step] does.
  Reply reply(String name) => step(name).reply;
}

/// One command, what it answers, what it raises before it answers, and
/// what the pass it started raises after.
final class GoldenStep {
  const GoldenStep({
    required this.what,
    required this.command,
    required this.reply,
    required this.events,
    this.eventsAfterReply = const [],
    this.name,
  });

  factory GoldenStep._from(Map<String, Object?> step) => GoldenStep(
    what: step['what']! as String,
    name: step['name'] as String?,
    command: _command(step['command']! as Map<String, Object?>),
    reply: _reply(step['reply']! as Map<String, Object?>),
    events: _events(step['events']! as List<Object?>),
    eventsAfterReply: _events(
      step['eventsAfterReply'] as List<Object?>? ?? const [],
    ),
  );

  final String what;

  /// What a test asks [GoldenPath.reply] for; most steps have none.
  final String? name;
  final Command command;
  final Reply reply;

  /// What the command raised, which the binding sends before the reply.
  final List<CoreEvent> events;

  /// What the calls of the pass the command started raised, up to the
  /// pass's end, which the binding sends after the reply. Empty for a
  /// command that starts no pass.
  final List<CoreEvent> eventsAfterReply;
}

List<CoreEvent> _events(List<Object?> events) => events
    .map((event) => _event(event! as Map<String, Object?>))
    .toList(growable: false);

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
    throw UnimplementedError('$kind.$tag is in a walk and not here');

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
  'marksOn' => Command.marksOn(
    noteId: _string(it, 'noteId'),
    at: _int(it, 'at'),
    end: _int(it, 'end'),
    view: _int(it, 'view'),
  ),
  'trash' => Command.trash(noteId: _string(it, 'noteId')),
  'restore' => Command.restore(noteId: _string(it, 'noteId')),
  'actOnNotes' => Command.actOnNotes(
    noteIds: _strings(it, 'noteIds').map(_hole).toList(growable: false),
    action: _noteAction(it['action']! as Map<String, Object?>),
  ),
  'emptyTrash' => const Command.emptyTrash(),
  'addLabel' => Command.addLabel(
    noteId: _string(it, 'noteId'),
    labelId: _string(it, 'labelId'),
  ),
  'labels' => const Command.labels(),
  'createLabel' => Command.createLabel(name: it['name']! as String),
  'renameLabel' => Command.renameLabel(
    labelId: _string(it, 'labelId'),
    name: it['name']! as String,
  ),
  'syncPass' => const Command.syncPass(),
  'transferPass' => const Command.transferPass(),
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
  'actedOnNotes' => Reply.actedOnNotes(
    applied: _strings(it, 'applied').map(_hole).toList(growable: false),
    refused: _objects(it, 'refused').map(_noteRefusal).toList(growable: false),
  ),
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
  'marksOn' => Reply.marksOn(
    bold: _bool(it, 'bold'),
    italic: _bool(it, 'italic'),
    underline: _bool(it, 'underline'),
  ),
  'accepted' => const Reply.accepted(),
  'labels' => Reply.labels(
    labels: _objects(it, 'labels').map(_label).toList(growable: false),
  ),
  'labelCreated' => Reply.labelCreated(labelId: _string(it, 'labelId')),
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
  'attachmentsArrived' => CoreEvent.attachmentsArrived(
    hashes: _strings(it, 'hashes').map(_hole).toList(growable: false),
  ),
  'passFinished' => CoreEvent.passFinished(
    commandId: _int(it, 'commandId'),
    ended: _passEnded(it['ended']! as Map<String, Object?>),
  ),
  'labelsChanged' => const CoreEvent.labelsChanged(),
  'logged' => CoreEvent.logged(
    level: _logLevel(it['level']! as Map<String, Object?>),
    line: it['line']! as String,
  ),
  final tag => _unknown('CoreEvent', tag),
};

LogLevel _logLevel(Map<String, Object?> it) => switch (_tag(it)) {
  'debug' => LogLevel.debug,
  'info' => LogLevel.info,
  'warning' => LogLevel.warning,
  'error' => LogLevel.error,
  final tag => _unknown('LogLevel', tag),
};

PassEnded _passEnded(Map<String, Object?> it) => switch (_tag(it)) {
  'record' => PassEnded.record(
    outcome: _passOutcome(it['outcome']! as Map<String, Object?>),
  ),
  'transfer' => PassEnded.transfer(
    transfer: _transfer(it['transfer']! as Map<String, Object?>),
  ),
  'cancelled' => const PassEnded.cancelled(),
  final tag => _unknown('PassEnded', tag),
};

PassOutcome _passOutcome(Map<String, Object?> it) => switch (_tag(it)) {
  'completed' => const PassOutcome.completed(),
  'unreachable' => const PassOutcome.unreachable(),
  'serverUnavailable' => PassOutcome.serverUnavailable(
    status: _int(it, 'status'),
  ),
  'upgradeRequired' => const PassOutcome.upgradeRequired(),
  'signedOut' => const PassOutcome.signedOut(),
  final tag => _unknown('PassOutcome', tag),
};

Transfer _transfer(Map<String, Object?> it) => Transfer(
  uploaded: _int(it, 'uploaded'),
  downloaded: _int(it, 'downloaded'),
  freed: _int(it, 'freed'),
  outcome: _passOutcome(it['outcome']! as Map<String, Object?>),
);

Label _label(Map<String, Object?> it) => Label(
  id: _string(it, 'id'),
  name: it['name']! as String,
  trashed: _bool(it, 'trashed'),
  aliases: _strings(it, 'aliases').map(_hole).toList(growable: false),
);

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
  'splitLine' => Operation.splitLine(at: _int(it, 'at')),
  'toggleMark' => Operation.toggleMark(
    at: _int(it, 'at'),
    end: _int(it, 'end'),
    mark: _mark(it['mark']! as Map<String, Object?>),
  ),
  'showCheckboxes' => const Operation.showCheckboxes(),
  'setChecked' => Operation.setChecked(
    line: _int(it, 'line'),
    checked: _bool(it, 'checked'),
  ),
  'indent' => Operation.indent(line: _int(it, 'line')),
  final tag => _unknown('Operation', tag),
};

NoteAction _noteAction(Map<String, Object?> it) => switch (_tag(it)) {
  'trash' => const NoteAction.trash(),
  final tag => _unknown('NoteAction', tag),
};

/// No walk refuses a note of a batch yet, so no `Failure` is read here.
NoteRefusal _noteRefusal(Map<String, Object?> it) =>
    throw UnimplementedError('a NoteRefusal is in a walk and not here');

Mark _mark(Map<String, Object?> it) => switch (_tag(it)) {
  'bold' => Mark.bold,
  'italic' => Mark.italic,
  'underline' => Mark.underline,
  final tag => _unknown('Mark', tag),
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
  colour: noteColourFrom(it['colour']),
  updatedAt: _maybeInt(it, 'updatedAt'),
  canUndo: _bool(it, 'canUndo'),
  canRedo: _bool(it, 'canRedo'),
  copyNotice: _copyNotice(it['copyNotice']),
);

CopyNotice? _copyNotice(Object? it) => switch (it) {
  null => null,
  final Object notice => CopyNotice(
    cause: _noticeCause(
      (notice as Map<String, Object?>)['cause']! as Map<String, Object?>,
    ),
    noteId: _maybeString(notice, 'noteId'),
  ),
};

NoticeCause _noticeCause(Map<String, Object?> it) => switch (_tag(it)) {
  'horizon' => NoticeCause.horizon,
  'deletedElsewhere' => NoticeCause.deletedElsewhere,
  final tag => _unknown('NoticeCause', tag),
};

CardCopyNotice? _cardCopyNotice(Object? it) => switch (it) {
  null => null,
  final Object notice => switch (_tag(notice as Map<String, Object?>)) {
    'keptCopy' => CardCopyNotice.keptCopy,
    'hasKeptCopy' => CardCopyNotice.hasKeptCopy,
    final tag => _unknown('CardCopyNotice', tag),
  },
};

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
  colour: noteColourFrom(it['colour']),
  labels: _strings(it, 'labels'),
  showsCheckboxes: _bool(it, 'showsCheckboxes'),
  attachments: _objects(
    it,
    'attachments',
  ).map(_attachment).toList(growable: false),
  copyNotice: _cardCopyNotice(it['copyNotice']),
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
