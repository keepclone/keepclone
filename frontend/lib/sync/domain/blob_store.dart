import 'dart:async';
import 'dart:math' as math;

import '../data/blob_repository.dart';
import 'blob_bytes.dart';

/// What this device holds: an attachment's bytes, the row that says the
/// device holds them, and the deletes it owes the server.
///
/// It is the only writer of the pair, which is what lets the ordering between
/// them be a property rather than a convention. It knows nothing about
/// sealing and nothing about the server: what arrives here is already a byte
/// string at an address.
///
/// **One for the whole app, never one per session.** A picture removed on
/// this device queues its delete here whether or not anybody is signed in,
/// and the notes domain and the sync stack have to be talking about the same
/// queue and the same remembered answers.
class BlobStore {
  BlobStore({
    required BlobRepository repository,
    required BlobBytes bytes,
    DateTime Function() now = DateTime.now,
  }) : _repository = repository,
       _bytes = bytes,
       _now = now;

  /// How long after the account first said it holds nothing at an address
  /// the address is asked for again.
  static const Duration firstAskAgain = Duration(seconds: 5);

  /// The longest a wanted address waits between two askings, however often
  /// the answer was "not yet".
  static const Duration longestAskAgain = Duration(minutes: 5);

  final BlobRepository _repository;
  final BlobBytes _bytes;
  final DateTime Function() _now;

  /// Addresses the account has said are deleted, since this process started.
  ///
  /// **In memory, and it never shrinks.** A deleted address stays refused on
  /// the server, so an answer once given is never wrong later, and a durable
  /// table would need a rule for when a row may go. A restart asks once more
  /// per picture and is told again.
  final Set<String> _deletedOnAccount = {};

  final StreamController<void> _deletedOnAccountGrew =
      StreamController<void>.broadcast();

  /// Addresses something drew and the account held nothing at yet, each with
  /// when to ask again.
  ///
  /// **In memory, deliberately.** An upload carries no sequence a device
  /// could wait for, so there is nothing to wait on but time, and a launch
  /// starting every address over at the first interval is the reset the
  /// back-off wants anyway
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §6).
  final Map<String, _AskAgain> _wanted = {};

  final StreamController<String> _arrivals =
      StreamController<String>.broadcast();

  /// Keeps a blob this device sealed, pending upload.
  ///
  /// Until the server confirms it, this device holds the only copy -- which
  /// is why the row goes in with no `uploadedAt` and every transfer pass
  /// tries again (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  Future<void> storeAttached({
    required String ciphertextHash,
    required List<int> bytes,
  }) => _store(ciphertextHash: ciphertextHash, bytes: bytes, uploadedAt: null);

  /// Keeps a blob the server just handed back, already confirmed.
  ///
  /// The server holding it is what the download proved, so it never enters
  /// the pending set.
  Future<void> storeFetched({
    required String ciphertextHash,
    required List<int> bytes,
  }) => _store(
    ciphertextHash: ciphertextHash,
    bytes: bytes,
    uploadedAt: DateTime.now(),
  );

  Future<List<int>?> bytesOf(String ciphertextHash) =>
      _bytes.read(ciphertextHash);

  /// Every blob the server has not confirmed, oldest first.
  Future<List<String>> pendingUploads() => _repository.pendingUploads();

  /// Every blob the server has not confirmed, and again each time that
  /// changes: what a picture's "not on the server yet" mark is drawn from.
  Stream<Set<String>> watchPendingUploads() =>
      _repository.watchPendingUploads();

  /// Records that the server holds a blob, taking it out of the pending set.
  Future<void> confirmUploaded(String ciphertextHash) =>
      _repository.setUploadedAt(ciphertextHash, DateTime.now());

  /// Stops owing the server the upload of [ciphertextHash], and keeps its
  /// bytes.
  ///
  /// Rows only, so it runs inside a caller's transaction. Two callers: an
  /// upload the account refused because a device deleted the address, whose
  /// bytes are a later task's to free; and the launch dropping a blob nothing
  /// names, which removes the bytes itself once its transaction has
  /// committed ([removeBytes]).
  Future<void> forgetPending(String ciphertextHash) =>
      _repository.forget(ciphertextHash);

  /// Removes the bytes at [ciphertextHash], for a caller that has already
  /// forgotten the row naming them.
  ///
  /// After the row, never before it: a row whose bytes are absent is an index
  /// that lies ([_store]).
  Future<void> removeBytes(String ciphertextHash) =>
      _bytes.remove(ciphertextHash);

  /// Owes the server a delete of [ciphertextHash], and stops holding it.
  ///
  /// **Runs in the caller's transaction**, which is the one that took the
  /// last entry naming the address off its note: the drop and the debt it
  /// creates commit together, or neither does. It writes rows and nothing
  /// else. The bytes and the network belong to the flush's delete pass
  /// ([removeHeld]), because neither is something a database transaction
  /// should wait on.
  ///
  /// The row goes now. A picture removed before it was delivered therefore
  /// leaves the pending set in the same commit, so its bytes are never
  /// uploaded.
  Future<void> queueDelete(String ciphertextHash) async {
    await _repository.queueDelete(ciphertextHash);
    await _repository.forget(ciphertextHash);
  }

  /// Every address this device owes the server a delete of.
  Future<List<String>> queuedDeletes() => _repository.queuedDeletes();

  /// How many deletes this device owes the server.
  Future<int> queuedDeleteCount() => _repository.queuedDeleteCount();

  /// Removes what this device holds at [ciphertextHash]: the row, then the
  /// bytes.
  ///
  /// **The row goes before the bytes**, the mirror of [_store]: a row whose
  /// bytes are absent is an index that lies, and an orphaned byte string is
  /// harmless. The row is normally gone already ([queueDelete]); forgetting
  /// it again covers a download that stored the picture after it was
  /// removed.
  Future<void> removeHeld(String ciphertextHash) async {
    await _repository.forget(ciphertextHash);
    await _bytes.remove(ciphertextHash);
  }

  /// Settles a queued delete, once the server has answered for it.
  Future<void> settleDelete(String ciphertextHash) =>
      _repository.forgetQueuedDelete(ciphertextHash);

  /// Remembers that the account said [ciphertextHash] is deleted.
  ///
  /// A deleted address is never asked for again, so it leaves the wanted set
  /// too.
  void rememberDeletedOnAccount(String ciphertextHash) {
    _wanted.remove(ciphertextHash);
    if (!_deletedOnAccount.add(ciphertextHash)) return;
    _deletedOnAccountGrew.add(null);
  }

  /// Whether the account has said [ciphertextHash] is deleted.
  bool isDeletedOnAccount(String ciphertextHash) =>
      _deletedOnAccount.contains(ciphertextHash);

  /// Fires each time the account says another address is deleted, and
  /// carries nothing: a listener asks [isDeletedOnAccount] when it hears,
  /// which is never older than the news that woke it.
  Stream<void> get deletedOnAccountGrew => _deletedOnAccountGrew.stream;

  /// Asks for [ciphertextHash] again later, because something drew it and
  /// the account held nothing there yet.
  ///
  /// An address already wanted keeps its place: every redraw of a grey box
  /// asks this, and a redraw is not a reason to start the back-off over.
  void want(String ciphertextHash) {
    _wanted.putIfAbsent(
      ciphertextHash,
      () => _AskAgain(at: _now().add(firstAskAgain), after: firstAskAgain),
    );
  }

  /// The wanted addresses whose time to be asked for again has come.
  List<String> wantedDue() {
    final now = _now();
    return [
      for (final entry in _wanted.entries)
        if (!entry.value.at.isAfter(now)) entry.key,
    ];
  }

  /// Puts [ciphertextHash] off again, twice as long as last time and never
  /// longer than [longestAskAgain], because the account still holds nothing
  /// there.
  void askAgainLater(String ciphertextHash) {
    final wanted = _wanted[ciphertextHash];
    if (wanted == null) return;
    final after = Duration(
      microseconds: math.min(
        wanted.after.inMicroseconds * 2,
        longestAskAgain.inMicroseconds,
      ),
    );
    _wanted[ciphertextHash] = _AskAgain(at: _now().add(after), after: after);
  }

  /// Makes every wanted address due now, and starts each back-off over.
  ///
  /// What "Sync now" does to the wait: the user asked for everything, and a
  /// picture five minutes from its next asking is the one they are looking
  /// at.
  void askForEveryWantedNow() {
    final now = _now();
    for (final ciphertextHash in _wanted.keys) {
      _wanted[ciphertextHash] = _AskAgain(at: now, after: firstAskAgain);
    }
  }

  /// Stops asking for [ciphertextHash], saying nothing to anybody.
  ///
  /// For bytes that arrived and no key on this device opens: the account has
  /// them, so asking again changes nothing, and what is drawn is already
  /// right.
  void forgetWanted(String ciphertextHash) => _wanted.remove(ciphertextHash);

  /// Stops asking for [ciphertextHash] and tells whatever draws it to look
  /// again ([arrivals]).
  void announceArrival(String ciphertextHash) {
    _wanted.remove(ciphertextHash);
    _arrivals.add(ciphertextHash);
  }

  /// Each address the account handed bytes back for after something drew it
  /// as not there yet.
  ///
  /// A drawing that hears its own address looks again, and finds either the
  /// picture or the reason it cannot be drawn: the bytes are stored only
  /// once they have hashed and opened, so bytes that did not are fetched
  /// again by the drawing and refused there.
  Stream<String> get arrivals => _arrivals.stream;

  /// **The bytes go in before the row.** An orphaned byte string is harmless
  /// -- nothing reads it and the next store at that address overwrites it --
  /// where a row whose bytes are absent is an index that lies, and every
  /// reader downstream trusts the row.
  Future<void> _store({
    required String ciphertextHash,
    required List<int> bytes,
    required DateTime? uploadedAt,
  }) async {
    await _bytes.write(ciphertextHash, bytes);
    await _repository.upsert(
      ciphertextHash: ciphertextHash,
      sizeBytes: bytes.length,
      storedAt: DateTime.now(),
      uploadedAt: uploadedAt,
    );
  }
}

/// When a wanted address is asked for next, and how long the wait before
/// that was.
class _AskAgain {
  const _AskAgain({required this.at, required this.after});

  final DateTime at;
  final Duration after;
}
