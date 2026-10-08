import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart' as core;
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import 'act_on_selection.dart';
import 'open_notes_view.dart';

/// What the trash sends, and the guard around it: the account's window,
/// a card's restore and delete forever, and `Empty trash`.
///
/// The list holds one while the trash is showing and disposes it on
/// leaving, so a reply that lands afterwards changes nothing and says
/// nothing. It is given the list's own [OpenNotesView], the one open
/// under `ViewFilter.trash()`, and reads which notes the trash holds
/// from it and from nowhere else.
///
/// **The questions are the widgets'.** A delete forever and an
/// `Empty trash` are each handed the question to ask, and send nothing
/// but on a yes.
class TrashActions extends ChangeNotifier {
  TrashActions({
    required CoreClient core,
    required OpenNotesView view,
    required void Function(String sentence) say,
  }) : _core = core,
       _view = view,
       _say = say;

  final CoreClient _core;
  final OpenNotesView _view;
  final void Function(String sentence) _say;

  var _disposed = false;

  /// The account's window as `TrashWindow` answered it; null until it
  /// has, and while it could not be read.
  int? get windowDays => _windowDays;
  int? _windowDays;

  bool get windowUnread => _windowUnread;
  var _windowUnread = false;

  /// A restore, a delete forever or an `Empty trash` is out, from its
  /// first tap to its last reply. While it is, no other is offered: a
  /// second tap on a button whose command is in flight would send a
  /// second command for the same note.
  bool get busy => _busy;
  var _busy = false;

  Future<void> readWindow() async {
    final int days;
    try {
      days = await _core.trashWindow();
    } on Object {
      _set(() => _windowUnread = true);
      return;
    }
    _set(() => _windowDays = days);
  }

  /// Runs [action] unless another is out, and offers nothing else until
  /// it is done — the account screen's guard, one send per tap.
  Future<void> _once(Future<void> Function() action) async {
    if (_busy) return;
    _set(() => _busy = true);
    try {
      await action();
    } finally {
      _set(() => _busy = false);
    }
  }

  Future<void> restore(core.Card card) =>
      _once(() => _actOn(() => _core.restore(card.id), done: 'restored'));

  /// Asks [confirm], then deletes the note — if the trash still holds it.
  ///
  /// The core refuses `DeleteForever` of a note that is not in the
  /// trash, so a note restored while the question was up survives the
  /// confirm either way. Reading the view after the answer is what spares
  /// a card that has already left a round trip and a refusal.
  Future<void> deleteForever(
    core.Card card, {
    required Future<bool> Function() confirm,
  }) => _once(() async {
    final confirmed = await confirm();
    if (!confirmed || _disposed) return;
    if (!_view.cards.any((held) => held.id == card.id)) {
      _tell(_noLongerHere);
      return;
    }
    await _actOn(() => _core.deleteForever(card.id), done: 'deleted');
  });

  /// Sends one note's command and answers a refusal with a sentence.
  ///
  /// Nothing is patched on success: the card leaves because the view the
  /// core reprojected no longer holds it.
  Future<void> _actOn(
    Future<void> Function() act, {
    required String done,
  }) async {
    try {
      await act();
    } on CoreRefused catch (refused) {
      _tell(switch (refused.failure) {
        core.Failure_NoSuchNote() => _noLongerHere,
        core.Failure_NoteNotInTrash() => _restoredElsewhere,
        core.Failure_NoteHasUnreadChange() => _changedUnread,
        core.Failure_SignedOut() => _signedOut,
        _ => 'That note could not be $done. Try again.',
      });
    } on Object {
      _tell(_coreIsGone);
    }
  }

  /// Asks [confirm], naming how many notes go, then sends one
  /// `DeleteForever` per note the view holds once the question is
  /// answered, with the view paused for the run.
  ///
  /// The core has no command over the whole trash, so emptying it is
  /// one command per note, composed exactly as the list's batches are
  /// (`act_on_selection.dart`).
  ///
  /// **The ids are read after the answer, not before the question.** The
  /// view is live while the question is up, so the ids are the trash the
  /// person confirmed. A note restored after that read is the core's to
  /// refuse, with `NoteNotInTrash`: it stays, the rest go, and nothing is
  /// said about it — the person asked to empty the trash, and the trash
  /// is empty. A note refused with `NoteHasUnreadChange` stays too, and
  /// is said: it is still in the trash the person asked to empty.
  ///
  /// The resume is in a `finally` and runs whatever happened meanwhile:
  /// a destination chosen during the run is opened on this same view,
  /// and a pause left standing would keep it quiet for good.
  Future<void> emptyTrash({
    required Future<bool> Function(int count) confirm,
  }) => _once(() async {
    final confirmed = await confirm(_view.cards.length);
    if (!confirmed || _disposed) return;
    final noteIds = [for (final card in _view.cards) card.id];
    final BatchOutcome outcome;
    _view.pause();
    try {
      outcome = await actOnEach(noteIds, _core.deleteForever);
    } on Object {
      _tell(_coreIsGone);
      return;
    } finally {
      await _view.resume();
    }
    final refused = _worthSaying(outcome);
    if (refused.isNotEmpty) _tell(_sentenceForRefused(refused));
  });

  /// The refusals a sentence is owed: every one but a note restored
  /// since the ids were read, which stayed as the person last left it.
  static Map<String, core.Failure> _worthSaying(BatchOutcome outcome) => {
    for (final MapEntry(:key, :value) in outcome.refused.entries)
      if (value is! core.Failure_NoteNotInTrash) key: value,
  };

  static String _sentenceForRefused(Map<String, core.Failure> refused) {
    final failures = refused.values;
    if (failures.any((failure) => failure is core.Failure_SignedOut)) {
      return _signedOut;
    }
    final count = refused.length;
    final notes = count == 1 ? '1 note' : '$count notes';
    final were = count == 1 ? 'was' : 'were';
    if (failures.every((failure) => failure is core.Failure_NoSuchNote)) {
      return '$notes $were no longer in the trash.';
    }
    if (failures.every(
      (failure) => failure is core.Failure_NoteHasUnreadChange,
    )) {
      return count == 1
          ? '1 note was not deleted: another device changed it, and this '
                'device cannot read that change yet.'
          : '$count notes were not deleted: another device changed them, '
                'and this device cannot read those changes yet.';
    }
    return '$notes could not be deleted. Try again.';
  }

  /// One sentence per refusal, written here. Nothing the core answered
  /// is rendered, and a trash no longer showing says nothing.
  void _tell(String sentence) {
    if (!_disposed) _say(sentence);
  }

  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

const _coreIsGone = 'The app could not reach its own core. Try again.';

const _signedOut = 'This device is no longer signed in to the account.';

/// What a note that left the view before its command, or that another
/// device deleted, answers. The next redraw is the core's, and it no
/// longer holds the card.
const _noLongerHere = 'That note is no longer in the trash.';

/// What one card's Delete forever says when the core refused it as no
/// longer trashed: a restore that reached this device after the view was
/// read. The note is kept, and the card leaves on the next redraw.
const _restoredElsewhere = 'Restored on another device — not deleted.';

/// What one card's Delete forever says when the core refused it because
/// this device holds a change of the note it cannot read yet: that change
/// may be a restore. The note stays in the trash as this device last read
/// it. No remedy is named: it depends on the cause (a key arrives by
/// itself, a newer format needs an update), and the sync screen says it.
const _changedUnread =
    'Not deleted: another device changed this note, and this device cannot '
    'read that change yet.';
