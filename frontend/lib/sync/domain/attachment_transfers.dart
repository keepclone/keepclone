import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import 'blob_service.dart';
import 'record_gateway.dart';
import 'sync_activity.dart';

/// The default [AttachmentTransfers.onActivity]: a pass nobody is watching.
void _saysNothing(SyncActivity activity) {}

/// One session's attachment transfers: the uploads this device owes, then
/// the downloads something is waiting to draw.
///
/// **Beside the record flush, never inside it.** A note goes out as soon as
/// it is written and its bytes follow whenever this finishes, so an upload of
/// ten megabytes holds no edit back and a picture that cannot go up -- no
/// network, too large, a full account -- stops no note reaching another
/// device (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7). The
/// scheduler starts one of these beside each flush unless one is still
/// running.
///
/// It owns the order of a pass and none of the work: uploading, fetching and
/// what each answer means are [BlobService]'s. What it adds is which pending
/// blobs are worth sending -- the ones a record names -- and saying that
/// something is uploading.
///
/// **It never throws.** Offline, a timeout and a 5xx stop the stage they hit
/// and wait for the next pass; a refused session ends the pass, having
/// already been reported by `ApiClient`. None of it is a `SyncOutcome`, so a
/// transfer never changes what the shell says about sync's health.
class AttachmentTransfers {
  AttachmentTransfers({
    required BlobService blobs,
    required RecordGateway recordGateway,
    void Function(SyncActivity activity) onActivity = _saysNothing,
    Logger? logger,
  }) : _blobs = blobs,
       _gateway = recordGateway,
       _onActivity = onActivity,
       _logger = logger ?? Logger('AttachmentTransfers');

  final BlobService _blobs;
  final RecordGateway _gateway;

  /// Reports `uploading` once a pass has a named blob to send, and `idle`
  /// when its uploads end: the pulse the shell draws while bytes go up
  /// (`doc/adr/0032-what-the-app-says-about-sync.md` §4). Downloads report
  /// nothing, and neither does a pass with nothing to send, which is nearly
  /// every one.
  final void Function(SyncActivity activity) _onActivity;

  final Logger _logger;

  bool _cancelled = false;
  bool _uploading = false;

  /// Runs one pass: every pending blob a record names, then every wanted
  /// address whose time has come.
  ///
  /// **A pending blob no record names is skipped and stays pending.** The
  /// picker seals before it writes the entry, and a copy seals before the
  /// transaction that names its pictures, so a blob unnamed now is usually
  /// one about to be named, and a later pass sends it. One whose process died
  /// first is dropped at the next launch (`UnnamedBlobDrop`).
  Future<void> run() async {
    if (_cancelled) return;
    try {
      await _uploadNamed();
      await _blobs.fetchWanted(cancelled: () => _cancelled);
    } on SessionRejected {
      _logger.fine('the session was refused; the transfer pass ends');
    } on Object catch (error, stackTrace) {
      if (_cancelled) return;
      _logger.severe('a transfer pass failed', error, stackTrace);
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

  Future<void> _uploadNamed() async {
    final pending = await _blobs.pendingUploads();
    if (pending.isEmpty || _cancelled) return;
    final named = await _gateway.addressesNamedAmong(pending.toSet());
    final due = pending.where(named.contains).toList(growable: false);
    if (due.isEmpty || _cancelled) return;

    _report(SyncActivity.uploading);
    try {
      await _blobs.upload(due, cancelled: () => _cancelled);
    } finally {
      _report(SyncActivity.idle);
    }
  }

  /// Reports [activity] unless the pass was cancelled, which reported its
  /// own `idle`: a stack released and replaced must not have its successor's
  /// pulse cleared by a pass that is only finishing its request.
  void _report(SyncActivity activity) {
    if (_cancelled) return;
    _uploading = activity == SyncActivity.uploading;
    _onActivity(activity);
  }
}
