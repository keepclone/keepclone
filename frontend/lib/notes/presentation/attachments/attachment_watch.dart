import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// What a drawn picture watches about its blob, beside its bytes: whether it
/// is still on its way to the server, whether the server refused it, whether
/// the account has room for it, and when its bytes turn up.
///
/// Handed down by the screen rather than read from the context by each tile,
/// for the reason a tile takes its image provider: a tile is a drawing of a
/// box, and a test can draw one without a sync module behind it. Where there
/// is none, a picture wears no mark and waits for nothing
/// (`frontend/doc/architecture/attachment-grid.md`).
class AttachmentWatch {
  const AttachmentWatch({
    required this.pendingUploads,
    required this.tooLarge,
    required this.accountFull,
    required this.arrivals,
  });

  /// The blobs this device sealed that the server has not confirmed
  /// (`SyncModule.pendingUploads`).
  final ValueListenable<Set<String>> pendingUploads;

  /// The pending blobs the server refused as past its per-blob limit, which
  /// are not sent again on their own (`SyncModule.tooLargeUploads`).
  final ValueListenable<Set<String>> tooLarge;

  /// Whether the account is full, so a pending blob waits for space rather
  /// than for its turn (`SyncModule.accountFull`).
  final ValueListenable<bool> accountFull;

  /// Each address whose bytes arrived after something drew it as not there
  /// yet (`SyncModule.blobArrivals`).
  final Stream<String> arrivals;
}

/// Draws [builder] afresh, from a load of its own, each time the bytes of
/// [image]'s blob arrive.
///
/// **Rebuilding is not enough, and neither is a new widget.** A failed image
/// load stays in Flutter's `ImageCache` as a pending load that never
/// completes, so every `Image` resolving the same key -- a rebuild, a
/// remount, another screen -- is handed that failure again. The key is
/// evicted first, and the picture below is keyed afresh so it resolves again
/// rather than keeping its stream.
///
/// The box never moves: whatever [builder] draws is drawn in the same place,
/// and only the pixels change.
class RedrawnOnArrival extends StatefulWidget {
  const RedrawnOnArrival({
    super.key,
    required this.ciphertextHash,
    required this.image,
    required this.arrivals,
    required this.builder,
  });

  final String ciphertextHash;

  /// The provider [builder] draws, which is what is evicted.
  final ImageProvider<Object> image;

  /// Where arrivals are heard, or null where nothing will arrive.
  final Stream<String>? arrivals;

  final WidgetBuilder builder;

  @override
  State<RedrawnOnArrival> createState() => _RedrawnOnArrivalState();
}

class _RedrawnOnArrivalState extends State<RedrawnOnArrival> {
  StreamSubscription<String>? _arrivals;

  /// Bumped per arrival, and the key of what is drawn: a new key is a new
  /// `Image` state, which resolves its provider again.
  int _drawing = 0;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(RedrawnOnArrival oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Equality rather than identity: a controller hands out a new stream
    // object per read, and each of them is equal to the last.
    if (oldWidget.arrivals == widget.arrivals) return;
    _stopListening();
    _listen();
  }

  @override
  void dispose() {
    _stopListening();
    super.dispose();
  }

  void _listen() {
    _arrivals = widget.arrivals
        ?.where((ciphertextHash) => ciphertextHash == widget.ciphertextHash)
        .listen((_) => unawaited(_drawAgain()));
  }

  /// Not awaited, for the reason `SyncScheduler._tearDown` documents:
  /// `cancel()` unlinks synchronously but returns a root-zone future that
  /// never resumes under a fake clock.
  void _stopListening() {
    final arrivals = _arrivals;
    if (arrivals != null) unawaited(arrivals.cancel());
    _arrivals = null;
  }

  Future<void> _drawAgain() async {
    await widget.image.evict();
    if (!mounted) return;
    setState(() => _drawing++);
  }

  @override
  Widget build(BuildContext context) =>
      KeyedSubtree(key: ValueKey(_drawing), child: widget.builder(context));
}
