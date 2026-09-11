import 'package:flutter/material.dart';

import '../../../sync/domain/blob_service.dart';
import '../../domain/note_attachment.dart';
import 'blob_image.dart';

/// One note's pictures, full screen, in the order the collage drew them.
///
/// **Look and remove, and nothing else.** No zoom, no share, no save: the
/// tile that opened this was a picture on a note, and the one thing a person
/// wants from it that the note cannot offer is taking it off again.
///
/// **It never removes a blob.** The bar drops the note's *reference*; the
/// bytes stay, because another note may hold the same content-addressed blob
/// and deciding that nothing references one is an account-wide sweep
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
///
/// It is handed the list rather than watching one, and the caller rebuilds it
/// from the note's own watch — so removing the picture on screen shortens
/// what is here, and removing the last one closes the screen.
class AttachmentViewer extends StatefulWidget {
  const AttachmentViewer({
    super.key,
    required this.attachments,
    required this.initialIndex,
    required this.blobService,
    this.onRemove,
  });

  /// The pictures to swipe across, in the order the collage drew them
  /// (`attachment_grid_plan.dart`).
  final List<NoteAttachment> attachments;

  /// Which of them the tap was on.
  final int initialIndex;

  /// The account's attachment pipeline, asked when a picture loads.
  final BlobService? Function() blobService;

  /// Takes the picture on screen off the note, or null on a note that
  /// refuses edits -- the trash, and a record the account cannot take.
  final Future<void> Function(NoteAttachment attachment)? onRemove;

  @override
  State<AttachmentViewer> createState() => _AttachmentViewerState();
}

class _AttachmentViewerState extends State<AttachmentViewer> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );

  /// Which picture the bar is about.
  late int _at = widget.initialIndex;

  @override
  void initState() {
    super.initState();
    _closeIfThereIsNothingToLookAt();
  }

  @override
  void didUpdateWidget(AttachmentViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_closeIfThereIsNothingToLookAt()) return;
    if (_at < widget.attachments.length) return;
    // The newest was removed and the list shortened under the page: show
    // what is now last rather than an index that no longer names anything.
    _at = widget.attachments.length - 1;
    if (_pages.hasClients) _pages.jumpToPage(_at);
  }

  /// Closes the screen when the note has no pictures left, and says whether
  /// it did.
  ///
  /// Asked on the way in as well as on every rebuild: the ordinary way here
  /// is removing the last one, and the other is a caller that opened this
  /// over a note that had already lost them.
  ///
  /// Popped after the frame, because both callers run inside one.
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
      // Its own dark surface whatever the app's brightness: a picture is
      // judged against what is around it, and a white page changes what the
      // picture looks like.
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(count == 1 ? 'Image' : 'Image ${_at + 1} of $count'),
        actions: [
          if (remove != null)
            IconButton(
              tooltip: 'Remove',
              onPressed: () => _remove(remove),
              icon: const Icon(
                Icons.delete_outline,
                semanticLabel: 'Remove this image from the note',
              ),
            ),
        ],
      ),
      body: PageView.builder(
        controller: _pages,
        itemCount: count,
        onPageChanged: (index) => setState(() => _at = index),
        itemBuilder: (context, index) => _Picture(
          attachment: widget.attachments[index],
          blobService: widget.blobService,
        ),
      ),
    );
  }

  /// Drops the reference to the picture on screen.
  ///
  /// What happens next arrives through the note's own watch rather than being
  /// applied here, which is what keeps this screen and the grid under it from
  /// disagreeing about what the note holds.
  Future<void> _remove(Future<void> Function(NoteAttachment) remove) async {
    if (_at >= widget.attachments.length) return;
    await remove(widget.attachments[_at]);
  }
}

/// One picture, as large as the screen will take it.
///
/// `contain` rather than `cover`: this is the screen the picture came here to
/// be looked at on, so none of it is cut off.
class _Picture extends StatelessWidget {
  const _Picture({required this.attachment, required this.blobService});

  final NoteAttachment attachment;
  final BlobService? Function() blobService;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Image(
        image: BlobImage(attachment.ciphertextHash, blobService: blobService),
        fit: BoxFit.contain,
        semanticLabel: 'Image',
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
            frame == null ? const _Waiting() : child,
        errorBuilder: (context, error, stackTrace) {
          reportIfTheServerIsWrong(error);
          return blobCanStillArrive(error)
              ? const _Waiting()
              : const _Missing();
        },
      ),
    );
  }
}

/// What fills the screen while the bytes are still coming.
///
/// **Flat, and not a spinner.** The same answer a tile gives, for the same
/// reason: a blob is fetched from this device first and the wait is usually
/// no wait at all, so a spinner would mostly be a flash. It also keeps this
/// screen settleable — a widget that animates forever makes `pumpAndSettle`
/// time out on every test that reaches it
/// (`frontend/doc/architecture/testing.md`).
class _Waiting extends StatelessWidget {
  const _Waiting();

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Colors.black);
}

/// What the screen says for a blob the account no longer holds.
///
/// A sentence here and a glyph on the tile: there is room for one, and a
/// person who opened a picture deliberately is owed the reason it is not
/// there.
class _Missing extends StatelessWidget {
  const _Missing();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 48,
              color: Colors.white70,
              semanticLabel: 'This image is no longer on the account',
            ),
            SizedBox(height: 12),
            Text(
              'This image is no longer on the account.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }
}
