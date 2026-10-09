import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';

/// Which pictures' bytes a transfer pass, or one tile's own download,
/// landed on this device.
///
/// It listens for the core's `AttachmentsArrived`, raised once per step
/// of a pass that downloaded something and once per drawing whose
/// download landed its bytes, naming exactly what landed, and hands each
/// hash on: a tile that tried its picture again in the editor turns the
/// card behind it too, whose own load failed. **It never moves a
/// mark**: an upload lands no bytes here, and what the account holds
/// rides on the card and the note that come back
/// (`mobile/doc/architecture/pictures.md`).
final class PictureArrivals {
  PictureArrivals(CoreClient core) {
    _listening = core.events.listen(_raised);
  }

  late final StreamSubscription<CoreEvent> _listening;
  final _arrived = StreamController<String>.broadcast();

  /// Every hash whose bytes arrived, one at a time.
  Stream<String> get hashes => _arrived.stream;

  void _raised(CoreEvent event) {
    if (event case CoreEvent_AttachmentsArrived(:final hashes)) {
      hashes.forEach(_arrived.add);
    }
  }

  /// Not awaited: `cancel()` unlinks at once, and the future it answers
  /// is not something a screen going away can wait for.
  void dispose() {
    unawaited(_listening.cancel());
    unawaited(_arrived.close());
  }
}

/// Draws [builder] afresh, from a load of its own, each time the bytes
/// of [image]'s picture arrive — unless the picture already drew here.
///
/// **Rebuilding is not enough, and neither is a new widget.** A failed
/// load stays in Flutter's `ImageCache` as a pending load that never
/// completes, so every `Image` resolving the same key is handed that
/// failure again. The key is evicted first, and what is drawn is keyed
/// afresh so it resolves again rather than keeping its stream.
///
/// The box never moves: only the pixels inside it change.
class RedrawnOnArrival extends StatefulWidget {
  const RedrawnOnArrival({
    required this.hash,
    required this.image,
    required this.arrivals,
    required this.builder,
    super.key,
  });

  final String hash;

  /// The provider [builder] draws, which is what is evicted.
  final ImageProvider<Object> image;

  /// Where arrivals are heard, or null where nothing will arrive.
  final PictureArrivals? arrivals;

  final WidgetBuilder builder;

  @override
  State<RedrawnOnArrival> createState() => _RedrawnOnArrivalState();
}

class _RedrawnOnArrivalState extends State<RedrawnOnArrival> {
  StreamSubscription<String>? _listening;

  /// Bumped per arrival, and the key of what is drawn: a new key is a
  /// new `Image` state, which resolves its provider again.
  var _drawing = 0;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(RedrawnOnArrival oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.arrivals == widget.arrivals &&
        oldWidget.hash == widget.hash) {
      return;
    }
    _stopListening();
    _listen();
  }

  @override
  void dispose() {
    _stopListening();
    super.dispose();
  }

  void _listen() {
    _listening = widget.arrivals?.hashes
        .where((hash) => hash == widget.hash)
        .listen((_) => unawaited(_drawAgain()));
  }

  void _stopListening() {
    final listening = _listening;
    if (listening != null) unawaited(listening.cancel());
    _listening = null;
  }

  Future<void> _drawAgain() async {
    if (await _alreadyDrawn()) return;
    await widget.image.evict();
    if (!mounted) return;
    setState(() => _drawing++);
  }

  /// Whether this picture's load is in the cache and done: its frame is
  /// on screen. Bytes landing again — a tile's own download and a pass
  /// fetching the same picture — would only send it back to the box for
  /// a moment. A failed or pending load is not done, and loads again.
  Future<bool> _alreadyDrawn() async {
    final key = await widget.image.obtainKey(
      createLocalImageConfiguration(context),
    );
    final status = PaintingBinding.instance.imageCache.statusForKey(key);
    return status.tracked && !status.pending;
  }

  @override
  Widget build(BuildContext context) =>
      KeyedSubtree(key: ValueKey(_drawing), child: widget.builder(context));
}
