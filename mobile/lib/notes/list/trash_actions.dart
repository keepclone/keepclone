import 'package:flutter/foundation.dart';

import '../../core/core_bindings.dart' as core;
import '../../core/core_client.dart';
import '../../core/core_notes.dart';
import '../../shared/shared_words.dart';
import 'open_notes_view.dart';

/// What the trash sends, and the guard around it: the trash's days as
/// the core answers them, a card's restore and delete forever, and
/// `Empty trash`.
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

  /// The trash's days as `TrashWindow` answered them; null until it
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
        core.Failure_NoteHasUnreadChange() => notDeletedOverAnUnreadChange,
        core.Failure_SignedOut() => signedOut,
        _ => 'That note could not be $done. Try again.',
      });
    } on Object {
      _tell(coreIsGone);
    }
  }

  /// Asks [confirm], naming how many notes the trash shows, then sends
  /// one `EmptyTrash`.
  ///
  /// **The core empties what stands in the trash when it runs**, and no
  /// ids are read here: a note restored while the question was up stays
  /// and is not mentioned, and one trashed meanwhile goes too, as Keep's
  /// *Empty Trash* does. A note the core kept over a change this device
  /// cannot read yet (`NoteHasUnreadChange`) is said: it is still in the
  /// trash the person asked to empty. An emptying refused whole deleted
  /// nothing, and says so for every note the question named.
  Future<void> emptyTrash({
    required Future<bool> Function(int count) confirm,
  }) => _once(() async {
    final asked = _view.cards.length;
    final confirmed = await confirm(asked);
    if (!confirmed || _disposed) return;
    final BatchOutcome outcome;
    try {
      outcome = await _core.emptyTrash();
    } on CoreRefused catch (refused) {
      _tell(_sentenceForRefused([refused.failure], count: asked));
      return;
    } on Object {
      _tell(coreIsGone);
      return;
    }
    if (outcome.isClean) return;
    final kept = outcome.refused.values;
    _tell(_sentenceForRefused(kept, count: kept.length));
  });

  static String _sentenceForRefused(
    Iterable<core.Failure> failures, {
    required int count,
  }) {
    if (failures.any((failure) => failure is core.Failure_SignedOut)) {
      return signedOut;
    }
    final notes = count == 1 ? '1 note' : '$count notes';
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

  /// One sentence per refusal, chosen here. Nothing the core answered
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

/// What a note that left the view before its command, or that another
/// device deleted, answers. The next redraw is the core's, and it no
/// longer holds the card.
const _noLongerHere = 'That note is no longer in the trash.';

/// What one card's Delete forever says when the core refused it as no
/// longer trashed: a restore that reached this device after the view was
/// read. The note is kept, and the card leaves on the next redraw.
const _restoredElsewhere = 'Restored on another device — not deleted.';
