import 'package:flutter/material.dart';

import '../../../sync/domain/blob_service.dart';
import '../../domain/note_attachment.dart';
import 'attachment_watch.dart';
import 'blob_image.dart';
import 'upload_badge.dart';

/// One note's pictures, full screen, in the order the collage drew them.
///
/// **Look and delete, and nothing else.** No zoom, no share, no save: the
/// tile that opened this was a picture on a note, and the one thing a person
/// wants from it that the note cannot offer is getting rid of it.
///
/// **Deleting asks first, and cannot be undone.** A picture belongs to one
/// note, so taking it off deletes the blob, on this device and on the
/// account (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5).
/// Keep asks the same question at the same moment, "Delete this image?",
/// and offers no undo either.
///
/// It is handed the list rather than watching one, and the caller rebuilds it
/// from the note's own watch — so deleting the picture on screen shortens
/// what is here, and deleting the last one closes the screen. The same holds
/// for a picture the account says was deleted elsewhere, which the watch
/// leaves out.
class AttachmentViewer extends StatefulWidget {
  const AttachmentViewer({
    super.key,
    required this.attachments,
    required this.initialIndex,
    required this.blobService,
    this.watch,
    this.onRemove,
  });

  /// The pictures to swipe across, in the order the collage drew them
  /// (`attachment_grid_plan.dart`).
  final List<NoteAttachment> attachments;

  /// Which of them the tap was on.
  final int initialIndex;

  /// The account's attachment pipeline, asked when a picture loads.
  final BlobService? Function() blobService;

  /// What each picture watches about its blob -- the mark while it is not
  /// on the server, a fresh load when its bytes arrive -- or null where none
  /// does.
  final AttachmentWatch? watch;

  /// Takes the picture on screen off the note, which deletes it, or null on a
  /// note that refuses edits -- the trash, and a record the account cannot
  /// take. Only called once the user has confirmed.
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
        itemCount: count,
        onPageChanged: (index) => setState(() => _at = index),
        itemBuilder: (context, index) => _Picture(
          attachment: widget.attachments[index],
          blobService: widget.blobService,
          watch: widget.watch,
        ),
      ),
    );
  }

  /// Deletes the picture on screen, once the user says so.
  ///
  /// The picture is chosen before the question, so the answer is about the
  /// one the user was looking at when they tapped, whatever the list does
  /// while the dialog is up.
  ///
  /// What happens next arrives through the note's own watch rather than being
  /// applied here, which is what keeps this screen and the grid under it from
  /// disagreeing about what the note holds.
  Future<void> _remove(Future<void> Function(NoteAttachment) remove) async {
    if (_at >= widget.attachments.length) return;
    final shown = widget.attachments[_at];
    if (!await _confirmDeletion(context)) return;
    await remove(shown);
  }
}

/// What deleting a picture asks first: "Delete this image?", as Keep asks
/// it.
///
/// Two answers. Dismissing the dialog is "Cancel", so tapping outside it
/// deletes nothing -- the one outcome that cannot be taken back is never the
/// one a stray tap falls into.
Future<bool> _confirmDeletion(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete this image?'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// One picture, as large as the screen will take it.
///
/// `contain` rather than `cover`: this is the screen the picture came here to
/// be looked at on, so none of it is cut off.
class _Picture extends StatelessWidget {
  const _Picture({
    required this.attachment,
    required this.blobService,
    required this.watch,
  });

  /// How far the mark sits in from the screen's corner: the page is the
  /// tile here, and its corner is the one a tile's mark is in.
  static const double _badgeInset = 16;

  final NoteAttachment attachment;
  final BlobService? Function() blobService;
  final AttachmentWatch? watch;

  @override
  Widget build(BuildContext context) {
    final image = BlobImage(
      attachment.ciphertextHash,
      blobService: blobService,
    );
    final watch = this.watch;
    return Stack(
      fit: StackFit.expand,
      children: [
        RedrawnOnArrival(
          ciphertextHash: attachment.ciphertextHash,
          image: image,
          arrivals: watch?.arrivals,
          builder: (context) => Center(
            child: Image(
              image: image,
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
          ),
        ),
        if (watch != null)
          Positioned(
            right: _badgeInset,
            bottom: _badgeInset,
            child: SafeArea(
              child: UploadBadge(
                ciphertextHash: attachment.ciphertextHash,
                pendingUploads: watch.pendingUploads,
              ),
            ),
          ),
      ],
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

/// What the screen says for bytes that arrived and can never be drawn: they
/// are not the bytes the address names, or not a blob this build reads.
///
/// A sentence here and a glyph on the tile: there is room for one, and a
/// person who opened a picture deliberately is owed being told it is not
/// coming. It does not say why, because nothing the person can do follows
/// from either reason.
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
      ),
    );
  }
}
