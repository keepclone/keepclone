import 'package:flutter/foundation.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_sync.dart';
import '../core/status_presence.dart';

/// What every sync surface reads: the core's own [Status], and the
/// notices it has raised and nobody has acknowledged.
///
/// **It holds no rule.** The health, the loudness, the severity and the
/// remedy are all on [Status], already derived in the core (ADR-0032);
/// this keeps the last answer and says when it changed. Nothing here
/// latches an activity either — the one-second floor is the core's.
///
/// **It reads on mount and treats the stream as a refresh signal.**
/// `Command.Start` re-announces `StatusChanged` and every unacknowledged
/// `NoticeRaised`, and that replay is over before a `Phase.open` surface
/// exists (`mobile/doc/architecture/sync.md`).
///
/// **It outlives none of its reads.** The open phase can end while one
/// is in flight — a sign-out closes the account under it — and a
/// `ChangeNotifier` that notifies after it was disposed throws out of an
/// unawaited future, where nothing is waiting to catch it.
class SyncPresence extends ChangeNotifier implements StatusPresence {
  SyncPresence({required this.core, required this.syncNow});

  /// The seam the surfaces under this reach the core through. The copy
  /// review screen opens two notes of its own, which is a session and
  /// not a status.
  final CoreClient core;

  /// The pass a person asks for: *Sync now*, which sends `SyncNow`, so a
  /// full account's storage is read on it. It completes once the
  /// schedule says no record pass is in flight.
  ///
  /// It is the clock's and never `core.syncNow()` directly: the clock
  /// keeps one command of its own out at a time, and knows when the pass
  /// it asked for — or the one already running it joined — is over. It
  /// throws what the core refused of the command, so the surface that
  /// asked can say it; how the pass ended is the status's.
  final Future<void> Function() syncNow;

  Status? _status;
  var _raised = const <Notice>[];
  final _hidden = <String>{};
  var _gone = false;

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  /// Null until the first read answers. A surface draws what it knows,
  /// and before the first read it knows nothing — which is not a health
  /// value and must not be drawn as one.
  @override
  Status? get status => _status;

  /// The unacknowledged notices this run has not been told to hide.
  ///
  /// Hiding is local and deliberate: *Not now* must acknowledge nothing,
  /// because acknowledging destroys the only record that the copy is a
  /// copy (ADR-0027).
  List<Notice> get notices => [
    for (final notice in _raised)
      if (!_hidden.contains(notice.copyId)) notice,
  ];

  /// Both reads, for a surface mounting.
  Future<void> read() async {
    await readStatus();
    await readNotices();
  }

  /// Re-reads the status, keeping the last answer if the core will not
  /// give a new one.
  ///
  /// A read that throws is not reported here. Being unable to reach the
  /// server is what the status itself says. A core that will not answer
  /// at all is said, in `coreIsGone`'s words, by the screen whose own
  /// read or command meets it. Blanking a report because refreshing it
  /// failed would claim less than is known.
  Future<void> readStatus() async {
    final Status status;
    try {
      status = await core.status();
    } on Object {
      return;
    }
    if (_gone || status == _status) return;
    _status = status;
    notifyListeners();
  }

  /// The same, for the notices.
  Future<void> readNotices() async {
    final List<Notice> raised;
    try {
      raised = await core.notices();
    } on Object {
      return;
    }
    if (_gone) return;
    _raised = List.unmodifiable(raised);
    notifyListeners();
  }

  /// Takes the notice off this run's surfaces without telling the core.
  void hide(String copyId) {
    if (_gone || !_hidden.add(copyId)) return;
    notifyListeners();
  }

  /// Tells the core the copy has been seen, so no later `Start` raises
  /// it again. It throws what the core refused: the screen that asked
  /// is the one with somewhere to say it.
  ///
  /// It reads the notices again whatever the core answered: no event
  /// says a notice ended, so the banner learns it only by asking — and
  /// a `NoSuchNotice` says one ended elsewhere, which the banner must
  /// stop offering too.
  Future<void> acknowledge(String copyId) async {
    try {
      await core.acknowledgeNotice(copyId);
    } finally {
      await readNotices();
    }
  }

  /// Makes the copy's content the note's and ends the notice. It reads
  /// the notices again and throws what the core refused, as
  /// [acknowledge] does.
  Future<void> keepCopyContent(String copyId) async {
    try {
      await core.keepCopyContent(copyId);
    } finally {
      await readNotices();
    }
  }

  /// Trashes the copy and ends the notice, leaving the note. It reads
  /// the notices again and throws what the core refused, as
  /// [acknowledge] does.
  Future<void> keepNote(String copyId) async {
    try {
      await core.keepNote(copyId);
    } finally {
      await readNotices();
    }
  }
}
