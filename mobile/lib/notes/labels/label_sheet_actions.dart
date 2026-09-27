import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import '../../core/core_notes.dart';

/// Sends `act` once per note in `noteIds`, every note attempted, and
/// answers the ones the core refused with the reason it gave. Throws
/// when the core answered nothing at all.
///
/// The host supplies it, because a run is the host's to shape: the
/// notes list pauses its view around it, so the writes redraw once.
typedef RunOverNotes =
    Future<Map<String, Failure>> Function(
      List<String> noteIds,
      Future<void> Function(String noteId) act,
    );

/// What a tap or a create left: the marks to draw, the sentence to say,
/// and whether what was typed is spent.
@immutable
final class LabelSheetAnswer {
  const LabelSheetAnswer({this.labels, this.sentence, this.created = false});

  /// The core's answer after the write, or null when it was not read
  /// again — the last marks stand.
  final List<CarriedLabel>? labels;

  /// Null when there is nothing to say.
  final String? sentence;

  /// The typed name became a label, so the field clears.
  final bool created;
}

/// What the label sheet does over a set of notes: read which labels
/// they carry, put one on all of them or take it off all of them, and
/// create one on the spot.
///
/// **It acts on the ids it was made with**, whatever any of them
/// answered before: a note that refused one tap is asked again on the
/// next. Nothing here counts a mark, compares a name or keeps a label
/// set: every mark is `LabelsCarried`'s, read again after each write.
final class LabelSheetActions {
  LabelSheetActions({
    required CoreClient core,
    required List<String> noteIds,
    required RunOverNotes run,
  }) : _core = core,
       noteIds = List.unmodifiable(noteIds),
       _run = run;

  final CoreClient _core;
  final RunOverNotes _run;

  final List<String> noteIds;

  /// Which labels [noteIds] carry. Throws as the seam does.
  Future<List<CarriedLabel>> read() => _core.labelsCarried(noteIds);

  /// The ids of the active labels whose name contains [query] by the
  /// core's fold — `zurich` finds "Zürich". Throws as the seam does.
  Future<Set<String>> matching(String query) async {
    final labels = await _core.labelsMatching(query);
    return {for (final label in labels) label.id};
  }

  /// Takes [label] off every note when all carry it, and puts it on
  /// every note otherwise — Keep's tri-state, and the old client's.
  Future<LabelSheetAnswer> apply(CarriedLabel label) {
    final removing = label.coverage == LabelCoverage.all;
    return _labelEach(
      label.id,
      removing: removing,
      done: removing ? 'unlabelled' : 'labelled',
    );
  }

  /// Creates a label named [typed], exactly as typed, and puts it on
  /// every note. A trashed label of that name comes back under its own
  /// id — the core's `CreateLabel` does that.
  Future<LabelSheetAnswer> create(String typed) async {
    final String labelId;
    try {
      labelId = await _core.createLabel(typed);
    } on CoreRefused catch (refused) {
      return LabelSheetAnswer(sentence: _createRefused(refused.failure, typed));
    } on Object {
      return const LabelSheetAnswer(sentence: _coreIsGone);
    }
    final answer = await _labelEach(labelId, removing: false, done: 'labelled');
    return LabelSheetAnswer(
      labels: answer.labels,
      sentence: answer.sentence,
      created: true,
    );
  }

  Future<LabelSheetAnswer> _labelEach(
    String labelId, {
    required bool removing,
    required String done,
  }) async {
    final Map<String, Failure> refused;
    try {
      refused = await _run(
        noteIds,
        (noteId) => removing
            ? _core.removeLabel(noteId: noteId, labelId: labelId)
            : _core.addLabel(noteId: noteId, labelId: labelId),
      );
    } on Object {
      return const LabelSheetAnswer(sentence: _coreIsGone);
    }
    return _reread(refused.isEmpty ? null : _runRefused(refused, done: done));
  }

  /// The marks as the core answers them after a write. A read that
  /// fails keeps the last ones and says so, unless a refusal is already
  /// being said.
  Future<LabelSheetAnswer> _reread(String? sentence) async {
    try {
      return LabelSheetAnswer(labels: await read(), sentence: sentence);
    } on Object {
      return LabelSheetAnswer(sentence: sentence ?? couldNotRead);
    }
  }

  /// How many notes a tap could not change. The two refusals a person
  /// can act on get their own sentence; the rest are counted.
  static String _runRefused(
    Map<String, Failure> refused, {
    required String done,
  }) {
    final failures = refused.values;
    if (failures.any((failure) => failure is Failure_SignedOut)) {
      return _signedOut;
    }
    if (failures.any((failure) => failure is Failure_AccountFull)) {
      return _accountFull;
    }
    final count = refused.length;
    return '$count ${count == 1 ? 'note' : 'notes'} could not be $done. '
        'Try again.';
  }

  /// The labels screen's sentences for a create: the name in the in-use
  /// one is what was typed, never anything the `Failure` carried.
  static String _createRefused(Failure failure, String typed) =>
      switch (failure) {
        Failure_LabelNameEmpty() => 'A label needs a name.',
        Failure_LabelNameInUse() => '"$typed" already exists',
        Failure_SignedOut() => _signedOut,
        _ => 'Your labels could not be changed. Try again.',
      };

  /// What the sheet says when `LabelsCarried` would not answer.
  static String readRefused(Object error) => switch (error) {
    CoreRefused(failure: Failure_SignedOut()) => _signedOut,
    CoreRefused() => couldNotRead,
    _ => _coreIsGone,
  };

  static const couldNotRead = 'The labels could not be read. Try again.';
}

const _coreIsGone = 'The app could not reach its own core. Try again.';

const _signedOut = 'This device is no longer signed in to the account.';

const _accountFull =
    'This account is full. Empty the trash, or remove some pictures.';
