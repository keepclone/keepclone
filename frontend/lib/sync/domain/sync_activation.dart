import 'account_storage.dart';
import 'attachment_transfers.dart';
import 'sync_engine.dart';

/// Whether sync may run at all, as one value rather than a poll.
///
/// The scheduler subscribes to a stream of these rather than polling for a
/// session and a keyring, so a suspension stops its loop entirely and the
/// next activation starts it again. Two of the periodic flush's four
/// preconditions live here; the other two ("no flush already running" and
/// "not disposed") are the scheduler's own state.
///
/// This type is also the seam `F031` widens. A biometric lock drops the
/// keyring while keeping the session, and pulling stays safe without it —
/// only sealing needs keys. That becomes a third activation permitting pull
/// and not push, and neither `app.dart` nor any caller of
/// `SyncModule.syncNow` learns about it. Nothing outside `SyncModule` and
/// `SyncScheduler` may assume one keyring answer covers a whole flush.
sealed class SyncActivation {
  const SyncActivation();
}

/// A session and a keyring exist, so [engine] and [transfers] may run.
final class SyncActive extends SyncActivation {
  const SyncActive({
    required this.engine,
    required this.transfers,
    required this.storage,
    required this.release,
    required this.closeBlobs,
  });

  final SyncEngine engine;

  /// The session's attachment transfers, run beside [engine]'s flush rather
  /// than inside it.
  final AttachmentTransfers transfers;

  /// Whether the session's account is full, which [engine] and [transfers]
  /// both ask before they add bytes. Here so "Sync now" can try once.
  final AccountStorage storage;

  /// Releases the stack behind [engine] — closing its `ApiClient`.
  ///
  /// Handed along with the engine deliberately. The client must not close
  /// while a flush is in flight, and the scheduler is the only component
  /// that knows when that is; the assembler that built the stack does not.
  /// Passing the hook with the thing it tears down removes a cross-component
  /// ordering there is otherwise no way to get right.
  ///
  /// A transfer pass is not waited for: the scheduler cancels it first, and
  /// closing the client is what aborts the request it may still be making.
  final Future<void> Function() release;

  /// Makes the stack's `BlobService` keep nothing more that a drawing
  /// fetches, and completes once a store already under way has finished
  /// (`BlobService.close`).
  ///
  /// For a cut-off only. A drawing fetches outside the flush and the pass,
  /// so neither cancelling nor waiting for those stops it, and a download
  /// already answered when the client closes would otherwise be stored after
  /// signing out has emptied the database.
  final Future<void> Function() closeBlobs;
}

/// No session, or no keyring: nothing may run.
final class SyncSuspended extends SyncActivation {
  const SyncSuspended();
}
