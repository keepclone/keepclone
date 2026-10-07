import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import 'blob_image.dart';
import 'delivery_mark.dart';
import 'picture_arrivals.dart';
import 'picture_source.dart';

/// One note's pictures, full screen, in the order the collage drew
/// them: swipe between them, pinch to zoom one, delete the one on
/// screen. No share and no save.
///
/// It is handed the list rather than reading one, and whoever pushed it
/// rebuilds it from the note: deleting the picture on screen shortens
/// what is here, and deleting the last one closes the screen. A
/// [PictureSource] has to be mounted over it by the push.
class AttachmentViewer extends StatefulWidget {
  const AttachmentViewer({
    required this.attachments,
    required this.initialIndex,
    this.onRemove,
    super.key,
  });

  /// The pictures, in collage order (`picturesInCollageOrder`).
  final List<CardAttachment> attachments;

  /// Which of them the tap was on.
  final int initialIndex;

  /// Takes the picture off the note, once the person said so; null on a
  /// note that takes no edits, which offers no deletion.
  final Future<void> Function(CardAttachment attachment)? onRemove;

  @override
  State<AttachmentViewer> createState() => _AttachmentViewerState();
}

class _AttachmentViewerState extends State<AttachmentViewer> {
  late final _pages = PageController(initialPage: widget.initialIndex);

  /// Which picture the bar is about.
  late int _at = widget.initialIndex;

  /// Whether the page on screen is zoomed in. The pager holds still
  /// then, so a drag pans the picture instead of turning the page.
  var _zoomed = false;

  @override
  void initState() {
    super.initState();
    _closeIfThereIsNothingToLookAt();
  }

  /// Follows the picture on screen, not its position: a picture added
  /// or gone before it moves its index, and the person is still looking
  /// at it. Only when it went itself does the one in its place show.
  @override
  void didUpdateWidget(AttachmentViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_closeIfThereIsNothingToLookAt()) return;
    final shown = _at < oldWidget.attachments.length
        ? oldWidget.attachments[_at].hash
        : null;
    final now = _indexOfHash(shown);
    if (now != null) {
      _showPage(now);
      return;
    }
    // The picture on screen went: the one in its place shows, or the one
    // last now when it was last, rather than an index that names nothing.
    _showPage(_at.clamp(0, widget.attachments.length - 1));
    // The page that went took its zoom with it, and the one standing in
    // its place starts unzoomed: a pager still held for it would never
    // turn again.
    _zoomed = false;
  }

  /// Where [hash] is in the list now; null once it is not in it.
  int? _indexOfHash(String? hash) {
    final index = widget.attachments.indexWhere((each) => each.hash == hash);
    return index < 0 ? null : index;
  }

  /// Moves the pager to [index] without a turn of its own. Only when the
  /// index changed: a jump ends the drag of a swipe in progress.
  void _showPage(int index) {
    if (index == _at) return;
    _at = index;
    if (_pages.hasClients) _pages.jumpToPage(index);
  }

  /// A page the person turned to. The pager reports the viewer's own
  /// jump here too, which is no turn: the picture, and its zoom, stayed.
  void _turned(int index) {
    if (index == _at) return;
    setState(() {
      _at = index;
      _zoomed = false;
    });
  }

  /// Pops once the note has nothing left to look at, after the frame,
  /// because both callers run inside one.
  bool _closeIfThereIsNothingToLookAt() {
    if (widget.attachments.isNotEmpty) return false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
    return true;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remove = widget.onRemove;
    final count = widget.attachments.length;
    return Scaffold(
      // Its own dark ground whatever the app's brightness: a picture is
      // judged against what is around it.
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(count <= 1 ? 'Image' : 'Image ${_at + 1} of $count'),
        actions: [
          if (remove != null && count > 0)
            IconButton(
              tooltip: 'Delete',
              onPressed: () => _remove(remove),
              icon: const Icon(
                Icons.delete_outline,
                semanticLabel: 'Delete this image',
              ),
            ),
        ],
      ),
      body: PageView.builder(
        controller: _pages,
        physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
        itemCount: count,
        onPageChanged: _turned,
        // Matches a page to its picture by key, not by index, so a page
        // whose picture moved keeps its state, and with it its zoom.
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? _indexOfHash(key.value) : null,
        itemBuilder: (context, index) => _Page(
          key: ValueKey(widget.attachments[index].hash),
          attachment: widget.attachments[index],
          onZoomed: (zoomed) {
            if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
          },
        ),
      ),
    );
  }

  /// Deletes the picture on screen, once the person says so.
  ///
  /// The picture is chosen before the question, so the answer is about
  /// the one on screen at the tap, whatever the list does meanwhile.
  Future<void> _remove(
    Future<void> Function(CardAttachment attachment) remove,
  ) async {
    if (_at >= widget.attachments.length) return;
    final shown = widget.attachments[_at];
    if (!await _confirmDeletion(context)) return;
    await remove(shown);
  }
}

/// "Delete this image?", as Keep asks it, and that the delete is final:
/// the core frees the picture's bytes with it, so no Undo brings the
/// picture back (ADR-0014 §5). Dismissing the dialog is Cancel: a delete
/// is never the outcome a stray tap falls into.
Future<bool> _confirmDeletion(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: const Text('Delete this image?'),
      content: const Text('This cannot be undone.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// One picture, as large as the screen takes it, zoomable, with its
/// mark in the corner and its caption at the foot.
class _Page extends StatefulWidget {
  const _Page({required this.attachment, required this.onZoomed, super.key});

  final CardAttachment attachment;
  final ValueChanged<bool> onZoomed;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  /// How far the mark and the caption sit in from the screen's edges.
  static const _inset = 16.0;

  /// What the mark in the corner takes across, which the caption
  /// leaves it.
  static const _badgeRoom = 24.0;

  final _zoom = TransformationController();
  var _zoomed = false;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(_zoomMoved);
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _zoomMoved() {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomed(zoomed);
  }

  @override
  Widget build(BuildContext context) {
    final source = PictureSource.maybeOf(context);
    final delivery = widget.attachment.delivery;
    return Stack(
      fit: StackFit.expand,
      children: [
        InteractiveViewer(
          transformationController: _zoom,
          // Panning only once zoomed in, so an unzoomed drag is the
          // pager's and turns the page.
          panEnabled: _zoomed,
          maxScale: 5,
          child: Center(
            child: source == null
                ? const _Waiting()
                : _Picture(hash: widget.attachment.hash, source: source),
          ),
        ),
        if (source != null) ...[
          Positioned(
            left: _inset,
            right: _inset * 2 + _badgeRoom,
            bottom: _inset,
            child: SafeArea(child: DeliveryCaption(delivery: delivery)),
          ),
          Positioned(
            right: _inset,
            bottom: _inset,
            child: SafeArea(child: DeliveryBadge(delivery: delivery)),
          ),
        ],
      ],
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({required this.hash, required this.source});

  final String hash;
  final PictureSource source;

  @override
  Widget build(BuildContext context) {
    final image = BlobImage(hash, core: source.core);
    return RedrawnOnArrival(
      hash: hash,
      image: image,
      arrivals: source.arrivals,
      builder: (context) => Image(
        image: image,
        // Contain: this is the screen the picture came to be looked at
        // on, so none of it is cut off.
        fit: BoxFit.contain,
        semanticLabel: 'Image',
        frameBuilder: (context, child, frame, _) =>
            frame == null ? const _Waiting() : child,
        errorBuilder: (context, error, _) {
          reportBroken(error);
          return drawsBroken(error) ? const _Broken() : const _Waiting();
        },
      ),
    );
  }
}

/// What fills the page while the bytes are still coming: flat, and
/// never a spinner, for the tile's reason.
class _Waiting extends StatelessWidget {
  const _Waiting();

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.black);
}

/// Bytes that will never draw, because they are not the picture the
/// address names. A sentence here, where there is room for one: a person
/// who opened a picture is owed being told it is not coming. A picture
/// the account deleted says nothing: the core leaves it out of the list,
/// and the viewer steps to the one in its place.
class _Broken extends StatelessWidget {
  const _Broken();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.broken_image_outlined,
            size: 48,
            color: Colors.white70,
            semanticLabel: 'This image cannot be displayed',
          ),
          SizedBox(height: 12),
          Text(
            'This image cannot be displayed.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white70),
          ),
        ],
      ),
    );
  }
}
