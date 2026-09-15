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
/// queue and the same remembered answers. It is also what lets it serialise
/// a store and a removal of the same address, which come from a drawing, the
/// transfer pass, the launch and the flush alike ([_exclusively]).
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

  /// Addresses whose bytes arrived and did not hash to them, since this
  /// process started.
  ///
  /// **In memory, for the reason [_deletedOnAccount] is.** Whatever answered
  /// with them -- a proxy, a broken server -- may be fixed by the next
  /// launch, which asks once more.
  final Set<String> _refused = {};

  /// Addresses the account did not hand bytes back for yet, each with when
  /// to ask again: something drew one and the account held nothing there,
  /// or the transfer pass asked for one and did not get it.
  ///
  /// **In memory, deliberately.** An upload carries no sequence a device
  /// could wait for, so there is nothing to wait on but time, and a launch
  /// starting every address over at the first interval is the reset the
  /// back-off wants anyway
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §6).
  final Map<String, _AskAgain> _wanted = {};

  final StreamController<String> _arrivals =
      StreamController<String>.broadcast();

  /// The store or removal of each address that is running now, which the
  /// next one for that address waits for.
  final Map<String, Completer<void>> _busy = {};

  /// Keeps a blob this device sealed, pending upload.
  ///
  /// Until the server confirms it, this device holds the only copy -- which
  /// is why the row goes in with no `uploadedAt` and every transfer pass
  /// tries again (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
  Future<void> storeAttached({
    required String ciphertextHash,
    required List<int> bytes,
  }) => _store(ciphertextHash: ciphertextHash, bytes: bytes, uploadedAt: null);

  /// Keeps a blob the server just handed back, already confirmed, and stops
  /// wanting it.
  ///
  /// The server holding it is what the download proved, so it never enters
  /// the pending set.
  Future<void> storeFetched({
    required String ciphertextHash,
    required List<int> bytes,
  }) async {
    await _store(
      ciphertextHash: ciphertextHash,
      bytes: bytes,
      uploadedAt: DateTime.now(),
    );
    _wanted.remove(ciphertextHash);
  }

  Future<List<int>?> bytesOf(String ciphertextHash) =>
      _bytes.read(ciphertextHash);

  /// Every blob the server has not confirmed, oldest first.
  Future<List<String>> pendingUploads() => _repository.pendingUploads();

  /// Every pending blob the server has not refused as too large, oldest
  /// first: what an upload would send if it could.
  ///
  /// The one definition both the transfer pass and the closing browser tab
  /// read ([BlobRepository.deliverableUploads]). A blob refused as too large
  /// is out of it because staying would not deliver it, which is the rule a
  /// permanently rejected outbox row already follows
  /// (`frontend/doc/architecture/outbox.md`).
  Future<List<String>> deliverableUploads() => _repository.deliverableUploads();

  /// Every blob the server has not confirmed, and again each time that
  /// changes: what a picture's "not on the server yet" mark is drawn from.
  Stream<Set<String>> watchPendingUploads() =>
      _repository.watchPendingUploads();

  /// Records that the server refused [ciphertextHash] as past its per-blob
  /// limit.
  ///
  /// **The blob stays pending**: this device still holds the only copy. The
  /// mark only keeps the transfer pass from sending it again on its own --
  /// on every pass, and after every launch, which is what makes it durable
  /// rather than a set in memory.
  Future<void> markTooLarge(String ciphertextHash) =>
      _repository.setRefusedTooLargeAt(ciphertextHash, _now());

  /// Forgets every refusal as too large, so the next upload of each is tried.
  ///
  /// What "Sync now" does, once per tap: a server whose limit an admin raised
  /// takes the picture, and one that still refuses marks it again.
  Future<void> clearTooLarge() => _repository.clearRefusedTooLarge();

  /// Every pending blob the server refused as too large.
  Future<Set<String>> tooLargeAddresses() => _repository.tooLargeAddresses();

  /// Every pending blob the server refused as too large, and again each time
  /// that changes: what a picture's "too large" mark is drawn from.
  Stream<Set<String>> watchTooLarge() => _repository.watchTooLarge();

  /// Every blob this device holds that is not pending: the ones a free may
  /// take once no record names them (`UnnamedBlobFree`).
  Future<Set<String>> confirmedAddresses() => _repository.confirmedAddresses();

  /// Every blob this device holds a row for, pending or not: what the
  /// transfer pass has no reason to download.
  Future<Set<String>> heldAddresses() => _repository.heldAddresses();

  /// Records that the server holds a blob, taking it out of the pending set.
  Future<void> confirmUploaded(String ciphertextHash) =>
      _repository.setUploadedAt(ciphertextHash, DateTime.now());

  /// Stops owing the server a blob it refused as deleted, and remembers the
  /// answer.
  ///
  /// **The row stays, out of the pending set**, and so do the bytes: a note
  /// on this device still names the picture until the edit that removed it
  /// arrives, and then the transfer pass frees them as it frees any blob no
  /// note names (`UnnamedBlobFree`). Forgetting the row instead would leave
  /// bytes nothing ever finds again.
  Future<void> settleDeletedUpload(String ciphertextHash) async {
    await _repository.setUploadedAt(ciphertextHash, DateTime.now());
    rememberDeletedOnAccount(ciphertextHash);
  }

  /// Stops owing the server the upload of [ciphertextHash], and keeps its
  /// bytes.
  ///
  /// Rows only, so it runs inside a caller's transaction: the launch dropping
  /// a blob nothing names, which removes the bytes itself once its
  /// transaction has committed ([removeBytes]).
  Future<void> forgetPending(String ciphertextHash) =>
      _repository.forget(ciphertextHash);

  /// Forgets the row of a blob the server holds, leaves a pending one alone,
  /// and keeps the bytes.
  ///
  /// Rows only, so it runs inside a caller's transaction: the free, which
  /// removes the bytes once its transaction has committed ([removeBytes]).
  Future<void> forgetConfirmed(String ciphertextHash) =>
      _repository.forgetConfirmed(ciphertextHash);

  /// Removes the bytes at [ciphertextHash], for a caller that has already
  /// forgotten the row naming them -- unless a row names them again by now.
  ///
  /// After the row, never before it: a row whose bytes are absent is an index
  /// that lies ([_store]). **Serialised with every store of the address, and
  /// checked under it.** A drawing can store the address between the
  /// caller's commit and this call, and a store writes the bytes before the
  /// row: removing on the caller's word alone would leave that row naming
  /// nothing, which reads as held, is never downloaded again, and never opens
  /// offline. Never call it inside a transaction, which a store waiting on
  /// the lock may be waiting for.
  Future<void> removeBytes(String ciphertextHash) => _exclusively(
    ciphertextHash,
    () => _removeBytesUnlessRowed(ciphertextHash),
  );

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
  /// removed. The bytes go as [removeBytes] removes them, so a download
  /// storing the address between the two keeps both.
  Future<void> removeHeld(String ciphertextHash) async {
    await _repository.forget(ciphertextHash);
    await removeBytes(ciphertextHash);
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

  /// Remembers that bytes which arrived for [ciphertextHash] did not hash to
  /// it, so the transfer pass does not ask for them again in this process.
  void refuse(String ciphertextHash) {
    _wanted.remove(ciphertextHash);
    _refused.add(ciphertextHash);
  }

  /// Whether bytes that arrived for [ciphertextHash] did not hash to it.
  bool isRefused(String ciphertextHash) => _refused.contains(ciphertextHash);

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

  /// Whether [ciphertextHash] waits to be asked for again, due or not.
  bool isWanted(String ciphertextHash) => _wanted.containsKey(ciphertextHash);

  /// The wanted addresses whose time to be asked for again has come.
  List<String> wantedDue() {
    final now = _now();
    return [
      for (final entry in _wanted.entries)
        if (!entry.value.at.isAfter(now)) entry.key,
    ];
  }

  /// Puts [ciphertextHash] off: twice as long as last time and never longer
  /// than [longestAskAgain], or [firstAskAgain] when it was not wanted yet.
  ///
  /// For an asking that did not get the bytes -- the account still holds
  /// nothing there, or answered with a failure about that blob -- whether
  /// a drawing or the transfer pass put the address in the set.
  void askAgainLater(String ciphertextHash) {
    final wanted = _wanted[ciphertextHash];
    if (wanted == null) {
      want(ciphertextHash);
      return;
    }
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

  /// Stops asking for [ciphertextHash] and tells whatever draws it to look
  /// again ([arrivals]).
  void announceArrival(String ciphertextHash) {
    _wanted.remove(ciphertextHash);
    _arrivals.add(ciphertextHash);
  }

  /// Each address the transfer pass fetched bytes for, kept or refused.
  ///
  /// A drawing that hears its own address looks again, and finds either the
  /// picture or the reason it cannot be drawn: bytes that hash to their
  /// address are kept whether or not a key here opens them, so it reads them
  /// from this device, and bytes that did not are fetched again by the
  /// drawing and refused there.
  Stream<String> get arrivals => _arrivals.stream;

  /// **The bytes go in before the row.** An orphaned byte string is harmless
  /// -- nothing reads it and the next store at that address overwrites it --
  /// where a row whose bytes are absent is an index that lies, and every
  /// reader downstream trusts the row. Serialised with every removal of the
  /// address ([removeBytes]), which could otherwise fall between the two.
  Future<void> _store({
    required String ciphertextHash,
    required List<int> bytes,
    required DateTime? uploadedAt,
  }) => _exclusively(ciphertextHash, () async {
    await _bytes.write(ciphertextHash, bytes);
    await _repository.upsert(
      ciphertextHash: ciphertextHash,
      sizeBytes: bytes.length,
      storedAt: DateTime.now(),
      uploadedAt: uploadedAt,
    );
  });

  Future<void> _removeBytesUnlessRowed(String ciphertextHash) async {
    if (await _repository.find(ciphertextHash) != null) return;
    await _bytes.remove(ciphertextHash);
  }

  /// Runs [work] once no other store or removal of [ciphertextHash] is
  /// running, and keeps the next one waiting until it ends, thrown or not.
  ///
  /// In memory, which is enough because this store is one for the whole app.
  /// Never waits when nothing is running: a pre-completed future's
  /// continuation belongs to the root zone and never runs under a widget
  /// test's clock (`frontend/doc/architecture/testing.md`).
  Future<void> _exclusively(
    String ciphertextHash,
    Future<void> Function() work,
  ) async {
    final before = _busy[ciphertextHash];
    final mine = Completer<void>();
    _busy[ciphertextHash] = mine;
    try {
      if (before != null) await before.future;
      await work();
    } finally {
      if (identical(_busy[ciphertextHash], mine)) _busy.remove(ciphertextHash);
      mine.complete();
    }
  }
}

/// When a wanted address is asked for next, and how long the wait before
/// that was.
class _AskAgain {
  const _AskAgain({required this.at, required this.after});

  final DateTime at;
  final Duration after;
}
