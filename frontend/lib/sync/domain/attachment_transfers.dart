import 'dart:collection';

import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import 'account_storage.dart';
import 'blob_service.dart';
import 'record_gateway.dart';
import 'sync_activity.dart';
import 'unnamed_blob_free.dart';

/// The default [AttachmentTransfers.onActivity]: a pass nobody is watching.
void _saysNothing(SyncActivity activity) {}

/// The default [AttachmentTransfers.onNotOnDevice]: a count nobody reads.
void _countsNothing(int count) {}

/// One session's attachment transfers: letting go of the blobs no note names,
/// the uploads this device owes, the downloads something is waiting to draw,
/// and -- where this build keeps every attachment -- every other picture a
/// note names that this device does not hold.
///
/// **Beside the record flush, never inside it.** A note goes out as soon as
/// it is written and its bytes follow whenever this finishes, so an upload of
/// ten megabytes holds no edit back and a picture that cannot go up -- no
/// network, too large, a full account -- stops no note reaching another
/// device (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7). The
/// scheduler starts one of these beside each flush unless one is still
/// running.
///
/// It owns the order of a pass and none of the work: freeing is
/// [UnnamedBlobFree]'s, and uploading, fetching and what each answer means
/// are [BlobService]'s. What it adds is which blob is worth moving next, and
/// saying that something is uploading.
///
/// **It never throws.** Offline, a timeout and a 5xx end what they hit and
/// wait for the next pass; a refused session ends the pass, having already
/// been reported by `ApiClient`. None of it is a `SyncOutcome`, so a transfer
/// never changes what the shell says about sync's health.
class AttachmentTransfers {
  /// [keepsEveryAttachment] is the composition root's answer to whether this
  /// build downloads what nothing drew, which the web build does not
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` r13).
  /// [notesPulled] answers whether this session's pull has read the account's
  /// log to its end, and [now] is the clock the backlog's slice is measured
  /// on.
  AttachmentTransfers({
    required BlobService blobs,
    required RecordGateway recordGateway,
    required UnnamedBlobFree free,
    required AccountStorage accountStorage,
    required bool keepsEveryAttachment,
    required bool Function() notesPulled,
    void Function(SyncActivity activity) onActivity = _saysNothing,
    void Function(int count) onNotOnDevice = _countsNothing,
    DateTime Function() now = DateTime.now,
    Logger? logger,
  }) : _blobs = blobs,
       _gateway = recordGateway,
       _free = free,
       _storage = accountStorage,
       _keepsEveryAttachment = keepsEveryAttachment,
       _notesPulled = notesPulled,
       _onActivity = onActivity,
       _onNotOnDevice = onNotOnDevice,
       _now = now,
       _logger = logger ?? Logger('AttachmentTransfers');

  /// How long one pass downloads what nobody asked for before it ends, and
  /// the next tick's pass reads what the notes name again.
  ///
  /// Long enough to get through a good many pictures, short enough that a
  /// picture a sibling removed is not downloaded for the first hour of a
  /// first sync, and that the free runs again soon after its edit arrives.
  static const Duration backlogSlice = Duration(minutes: 1);

  final BlobService _blobs;
  final RecordGateway _gateway;
  final UnnamedBlobFree _free;

  /// Whether the account has room for an upload, shared with the session's
  /// engine: a full account found by either pauses both.
  final AccountStorage _storage;

  final bool _keepsEveryAttachment;
  final bool Function() _notesPulled;

  /// Reports `uploading` once a pass has a named blob to send, and `idle`
  /// when its uploads end: the pulse the shell draws while bytes go up
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §4). Downloads report
  /// nothing, and neither does a pass with nothing to send, which is nearly
  /// every one: a first sync downloading for an hour would pulse for an
  /// hour, and the count says it without the noise.
  final void Function(SyncActivity activity) _onActivity;

  /// Told how many pictures a note names that this device holds no bytes
  /// for: once each pass has read the names, and again each time a download
  /// lowers it. Never told where [_keepsEveryAttachment] is false.
  final void Function(int count) _onNotOnDevice;

  final DateTime Function() _now;
  final Logger _logger;

  bool _cancelled = false;
  bool _uploading = false;

  /// Set by [retryTooLargeOnce] and taken by the next pass to start.
  bool _retryTooLarge = false;

  /// Runs one pass: the free, then one blob at a time, picking again before
  /// each, until nothing is due or the backlog's slice is spent.
  ///
  /// ```yaml
  /// 1. a pending blob a record names:        the only copy is here
  /// 2. a wanted address whose wait is over:  something drew it, or a
  ///                                          download before this one did
  ///                                          not get it
  /// 3. the backlog:                          what the notes name and this
  ///                                          device does not hold, newest
  ///                                          note first; only once this
  ///                                          session's pull reached the end
  ///                                          of the log, and only for
  ///                                          [backlogSlice]
  /// ```
  ///
  /// **Asking again before each blob is what lets recent work outrank the
  /// backlog**: a picture attached, or one a tile is waiting on, goes before
  /// the next download nobody asked for. The names the backlog is read from
  /// are read once per pass, so they are at most a slice stale; a picture
  /// somebody is looking at does not wait on that, because its tile fetches
  /// it or makes it wanted.
  ///
  /// **A pending blob no record names is skipped and stays pending.** The
  /// picker seals before it writes the entry, and a copy seals before the
  /// transaction that names its pictures, so a blob unnamed now is usually
  /// one about to be named, and a later pass sends it. One whose process died
  /// first is dropped at the next launch (`UnnamedBlobDrop`).
  ///
  /// **Neither is one the server refused as too large**, which waits for
  /// [retryTooLargeOnce], nor anything while the account is full
  /// ([AccountStorage.mayAddBytes]). Downloads carry on regardless.
  Future<void> run() async {
    if (_cancelled) return;
    try {
      await _takeTheRetry();
      await _free.run(cancelled: () => _cancelled);
      final pass = await _startPass();
      while (!_cancelled && await _transferNext(pass)) {}
    } on SessionRejected {
      _logger.fine('the session was refused; the transfer pass ends');
    } on Object catch (error, stackTrace) {
      if (!_cancelled) {
        _logger.severe('a transfer pass failed', error, stackTrace);
      }
    } finally {
      _report(SyncActivity.idle);
    }
  }

  /// Stops this pass and every later one, without waiting for anything.
  ///
  /// For a stack being released. What is in flight is left to the client
  /// closing under it: nothing more is written, an interrupted upload stays
  /// pending, and an abort is not reported as a failure.
  void cancel() {
    if (_uploading) _onActivity(SyncActivity.idle);
    _cancelled = true;
  }

  /// Makes every wanted address due on the next pass, for "Sync now".
  void askForEveryWantedNow() => _blobs.askForEveryWantedNow();

  /// Lets the next pass to start send every picture the server refused as
  /// too large once more, for "Sync now".
  ///
  /// **Once per call, and never on a pass's own account.** A server whose
  /// per-blob limit an admin raised takes the picture; one that still refuses
  /// marks it again, and no tick's pass and no launch sends it after that.
  /// One refused upload per tap, never a loop.
  void retryTooLargeOnce() => _retryTooLarge = true;

  Future<void> _takeTheRetry() async {
    if (!_retryTooLarge) return;
    _retryTooLarge = false;
    await _blobs.retryTooLarge();
  }

  /// What this pass may download unasked, read once, and the count it
  /// publishes; nothing of either where this build does not keep every
  /// attachment.
  Future<_Pass> _startPass() async {
    if (!_keepsEveryAttachment) return _Pass(const []);
    final named = await _gateway.addressesNamed();
    final notHeld = await _blobs.notHeldAmong(named);
    _publishNotOnDevice(notHeld.length);
    return _Pass(notHeld);
  }

  /// Moves the one blob most worth it now, and answers whether there may be
  /// another.
  Future<bool> _transferNext(_Pass pass) async {
    final upload = await _nextUpload(pass);
    if (upload != null) return _upload(upload, pass);
    _report(SyncActivity.idle);
    final download = _nextWanted(pass) ?? _nextUnasked(pass);
    if (download == null) return false;
    return _fetch(download, pass);
  }

  /// The oldest pending blob a record names that this pass has not tried and
  /// the server did not refuse as too large, or null while the account has
  /// no room.
  ///
  /// The candidates come from [BlobService.deliverableUploads], which is the
  /// same query a closing browser tab asks whether anything is left in
  /// (`SyncStatus.undeliveredAttachmentBytes`): the tab must not hold a user
  /// for a picture this would never send.
  ///
  /// A full account ends this pass's uploads, as a server that did not take
  /// one does; the next tick's pass asks again.
  Future<String?> _nextUpload(_Pass pass) async {
    if (pass.uploadsStopped) return null;
    final pending = [
      for (final ciphertextHash in await _blobs.deliverableUploads())
        if (!pass.tried.contains(ciphertextHash)) ciphertextHash,
    ];
    if (pending.isEmpty) return null;
    final named = await _gateway.addressesNamedAmong(pending.toSet());
    final next = pending.where(named.contains).firstOrNull;
    if (next == null) return null;
    if (await _storage.mayAddBytes()) return next;
    pass.uploadsStopped = true;
    return null;
  }

  /// Sends one blob. A server that did not take it ends this pass's uploads
  /// and leaves the downloads their turn, as a pass of uploads and then
  /// downloads did; a full account is told to the storage both passes share.
  Future<bool> _upload(String ciphertextHash, _Pass pass) async {
    pass.tried.add(ciphertextHash);
    _report(SyncActivity.uploading);
    final delivered = await _blobs.upload(
      [ciphertextHash],
      cancelled: () => _cancelled,
      onAccountFull: _storage.refused,
    );
    if (!delivered) pass.uploadsStopped = true;
    return !_cancelled;
  }

  String? _nextWanted(_Pass pass) => _blobs
      .wantedDue()
      .where((ciphertextHash) => !pass.tried.contains(ciphertextHash))
      .firstOrNull;

  /// The next address from the backlog worth downloading, or null when the
  /// notes have not all arrived, the slice is spent, or nothing is left.
  String? _nextUnasked(_Pass pass) {
    if (!_notesPulled() || pass.sliceSpentAt(_now())) return null;
    while (pass.backlog.isNotEmpty) {
      final ciphertextHash = pass.backlog.removeFirst();
      if (pass.tried.contains(ciphertextHash)) continue;
      if (!_blobs.mayFetchUnasked(ciphertextHash)) continue;
      pass.startSlice(_now());
      return ciphertextHash;
    }
    return null;
  }

  Future<bool> _fetch(String ciphertextHash, _Pass pass) async {
    pass.tried.add(ciphertextHash);
    final outcome = await _blobs.fetch(
      ciphertextHash,
      cancelled: () => _cancelled,
    );
    if (outcome == FetchOutcome.resolved &&
        pass.notOnDevice.remove(ciphertextHash)) {
      _publishNotOnDevice(pass.notOnDevice.length);
    }
    return outcome != FetchOutcome.stopped;
  }

  void _publishNotOnDevice(int count) {
    if (_cancelled || !_keepsEveryAttachment) return;
    _onNotOnDevice(count);
  }

  /// Reports [activity] when it changes, unless the pass was cancelled,
  /// which reported its own `idle`: a stack released and replaced must not
  /// have its successor's pulse cleared by a pass that is only finishing its
  /// request.
  void _report(SyncActivity activity) {
    final uploading = activity == SyncActivity.uploading;
    if (_cancelled || uploading == _uploading) return;
    _uploading = uploading;
    _onActivity(activity);
  }
}

/// What one pass has tried, and what it may still download unasked.
class _Pass {
  _Pass(List<String> notHeld)
    : backlog = Queue.of(notHeld),
      notOnDevice = notHeld.toSet();

  /// What the notes name and this device did not hold when the pass read
  /// them, newest note first, less what the pass has taken off the front.
  final Queue<String> backlog;

  /// The same addresses, less those that arrived or turned out deleted.
  final Set<String> notOnDevice;

  /// Every address this pass has uploaded or downloaded, or tried to. A blob
  /// is moved at most once a pass, whatever came back.
  final Set<String> tried = {};

  bool uploadsStopped = false;

  DateTime? _backlogEndsAt;

  /// Starts the backlog's slice, unless it is already running.
  void startSlice(DateTime now) =>
      _backlogEndsAt ??= now.add(AttachmentTransfers.backlogSlice);

  bool sliceSpentAt(DateTime now) {
    final endsAt = _backlogEndsAt;
    return endsAt != null && !now.isBefore(endsAt);
  }
}
