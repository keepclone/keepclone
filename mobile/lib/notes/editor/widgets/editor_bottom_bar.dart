import 'package:flutter/material.dart';

import '../../../shared/not_built_yet.dart';
import '../../../shared/relative_time.dart';
import 'say_why_disabled.dart';

/// A note's last edit and its trash stamp, each null while the note has
/// none — or has not been read.
typedef NoteStamps = ({DateTime? updatedTime, DateTime? trashedTime});

/// The strip under the note: add, colour, formatting, undo, redo, more.
///
/// It is not a `BottomAppBar` — that brings 80dp of its own and a
/// surface this strip does not want. It is a padded row, as tall as its
/// buttons, and the screen is what lifts it over the keyboard.
class EditorBottomBar extends StatelessWidget {
  const EditorBottomBar({
    required this.controlSurface,
    required this.canUndo,
    required this.canRedo,
    required this.canFormat,
    required this.readOnly,
    required this.trashed,
    this.finishing = false,
    required this.locked,
    required this.readStamps,
    required this.now,
    required this.showsCheckboxes,
    required this.onShowCheckboxes,
    required this.onColour,
    required this.onTakePhoto,
    required this.onAddImage,
    required this.onFormatting,
    required this.onUndo,
    required this.onRedo,
    required this.onDelete,
    required this.onRestore,
    required this.onDeleteForever,
    required this.onLabels,
    required this.onDisabledTap,
    super.key,
  });

  /// Every circle's fill over a coloured note, or null on Default. The
  /// strip itself paints nothing: the note's colour runs under it.
  final Color? controlSurface;

  final bool canUndo;
  final bool canRedo;

  /// Whether the caret is in the body. Formatting with the caret in the
  /// title has nothing to act on.
  final bool canFormat;

  /// Whether the writing controls are greyed: the note is in the trash,
  /// has not been read yet, or is being left.
  final bool readOnly;

  /// Whether the screen is on its way out, back held while a pick
  /// finishes: the more sheet is not offered either, since its Delete,
  /// Restore and Labels would act on a note the screen has let go of.
  final bool finishing;

  /// Whether the drawn note is locked because the core no longer reads
  /// it or would not store a write. More is greyed with the writing
  /// controls then, and its heading's read is not sent: every entry on
  /// its sheet would only say the lock again.
  final bool locked;

  /// Whether the note is in the trash, which makes the more sheet the
  /// trash's: Restore and Delete forever.
  final bool trashed;

  /// The note's stamps as the core has them, read each time the more
  /// sheet opens: the note last drawn does not move with every
  /// keystroke. The sheet is headed with the one its branch has
  /// something to say about: a trashed note by how long it has been in
  /// the trash, which is what decides whether it is about to go on its
  /// own. Null when that read locked the editor: the lock has just said
  /// why, so no sheet opens over its sentence.
  final Future<NoteStamps?> Function() readStamps;

  /// The clock the heading is said against, read when the sheet opens.
  /// Nothing redraws it while the sheet is up: the words are coarse and
  /// the sheet is gone in a tap.
  final DateTime Function() now;

  /// Whether the note already shows its checkboxes, which takes the add
  /// sheet's `Checkboxes` row away: from there on the mode is managed,
  /// and switched off, from the menu beside the title (V4).
  final bool showsCheckboxes;
  final VoidCallback onShowCheckboxes;

  /// Opens the palette over the note. Greyed with the writing controls:
  /// a trashed note's colour is read, not changed.
  final VoidCallback onColour;

  /// The add sheet's two picture rows: the camera, and the gallery.
  final VoidCallback onTakePhoto;
  final VoidCallback onAddImage;

  final VoidCallback onFormatting;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final VoidCallback onDelete;
  final VoidCallback onRestore;
  final VoidCallback onDeleteForever;

  /// The more sheet's `Labels`, offered only on a note that takes
  /// edits: a trashed note's labels are read, not changed.
  final VoidCallback onLabels;

  /// What a greyed control answers a tap with. Nothing to say on a note
  /// that is merely not formattable yet.
  final VoidCallback? onDisabledTap;

  @override
  Widget build(BuildContext context) {
    // The pair appears together or not at all: making each control
    // appear on its own would shift the whole row on every undo.
    final rewinding = !readOnly && (canUndo || canRedo);
    return _Strip(
      children: [
        _Circle(
          icon: Icons.add_box_outlined,
          name: 'Add',
          surface: controlSurface,
          onPressed: readOnly ? null : () => _openAddSheet(context),
          onDisabledTap: onDisabledTap,
        ),
        _Circle(
          icon: Icons.palette_outlined,
          name: 'Colour',
          surface: controlSurface,
          onPressed: readOnly ? null : onColour,
          onDisabledTap: onDisabledTap,
        ),
        _Circle(
          icon: Icons.text_format,
          name: 'Formatting',
          surface: controlSurface,
          onPressed: readOnly || !canFormat ? null : onFormatting,
          onDisabledTap: onDisabledTap,
        ),
        if (rewinding) ...[
          _Circle(
            icon: Icons.undo,
            name: 'Undo',
            surface: controlSurface,
            onPressed: canUndo ? onUndo : null,
            onDisabledTap: null,
          ),
          _Circle(
            icon: Icons.redo,
            name: 'Redo',
            surface: controlSurface,
            onPressed: canRedo ? onRedo : null,
            onDisabledTap: null,
          ),
        ],
        const Spacer(),
        _Circle(
          icon: Icons.more_vert,
          name: 'More',
          surface: controlSurface,
          onPressed: finishing || locked ? null : () => _openMoreSheet(context),
          onDisabledTap: locked ? onDisabledTap : null,
        ),
      ],
    );
  }

  Future<void> _openAddSheet(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Take photo'),
              onTap: () {
                Navigator.of(sheet).pop();
                onTakePhoto();
              },
            ),
            ListTile(
              title: const Text('Add image'),
              onTap: () {
                Navigator.of(sheet).pop();
                onAddImage();
              },
            ),
            // The drawing and the recording belong to nothing yet.
            for (final what in const ['Drawing', 'Recording'])
              ListTile(
                title: Text(what),
                onTap: () {
                  Navigator.of(sheet).pop();
                  sayItIsNotBuiltYet(context, what);
                },
              ),
            if (!showsCheckboxes)
              ListTile(
                title: const Text('Checkboxes'),
                onTap: () {
                  Navigator.of(sheet).pop();
                  onShowCheckboxes();
                },
              ),
          ],
        ),
      ),
    );
  }

  /// "Deleted …" on a trashed note, "Edited …" on a live one, or
  /// nothing while the stamp its branch reads is missing: a note never
  /// edited is not said to have been edited just now.
  String? _heading(NoteStamps stamps, DateTime now) {
    final stamp = trashed ? stamps.trashedTime : stamps.updatedTime;
    if (stamp == null) return null;
    final when = relativeTime(stamp, now);
    return trashed ? 'Deleted $when' : 'Edited $when';
  }

  /// The sheet opens only over its own route while that is still the
  /// top one: the open phase ending pops the editor while the stamps
  /// are read, and the route stays mounted through its exit animation,
  /// so `mounted` alone would open the sheet over the connect screen.
  Future<void> _openMoreSheet(BuildContext context) async {
    final route = ModalRoute.of(context);
    final stamps = await readStamps();
    if (stamps == null || !context.mounted) {
      return;
    }
    if (route != null && !route.isCurrent) {
      return;
    }
    final heading = _heading(stamps, now());
    return showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (heading != null) _SheetHeading(heading),
            ...trashed
                ? [
                    ListTile(
                      title: const Text('Restore'),
                      onTap: () {
                        Navigator.of(sheet).pop();
                        onRestore();
                      },
                    ),
                    ListTile(
                      title: const Text('Delete forever'),
                      onTap: () {
                        Navigator.of(sheet).pop();
                        onDeleteForever();
                      },
                    ),
                  ]
                : [
                    ListTile(
                      title: const Text('Delete'),
                      onTap: () {
                        Navigator.of(sheet).pop();
                        onDelete();
                      },
                    ),
                    for (final what in const ['Search in note', 'Copy', 'Send'])
                      ListTile(
                        title: Text(what),
                        onTap: () {
                          Navigator.of(sheet).pop();
                          sayItIsNotBuiltYet(context, what);
                        },
                      ),
                    ListTile(
                      title: const Text('Labels'),
                      onTap: () {
                        Navigator.of(sheet).pop();
                        onLabels();
                      },
                    ),
                  ],
          ],
        ),
      ),
    );
  }
}

/// The more sheet's first line, above its entries, in the old client's
/// style.
class _SheetHeading extends StatelessWidget {
  const _SheetHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
  }
}

/// The padding both strips share, so the swap keeps one shape.
class _Strip extends StatelessWidget {
  const _Strip({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: children),
      ),
    );
  }
}

/// One filled circle while enabled, named for the accessibility tree as
/// well as for the tooltip — a tooltip does not reach it. Greyed, it
/// draws no fill: the SDK's greyed background is transparent.
class _Circle extends StatelessWidget {
  const _Circle({
    required this.icon,
    required this.name,
    required this.surface,
    required this.onPressed,
    required this.onDisabledTap,
  });

  final IconData icon;
  final String name;

  /// The fill over a coloured note, or null for the scheme's step.
  ///
  /// On it the icon is `onSurface`, the pair the colour test holds and
  /// the step is sized for; the SDK's `onSurfaceVariant` falls short of
  /// 4.5:1 there. Only while enabled: greyed, the SDK's faded ink stays.
  final Color? surface;
  final VoidCallback? onPressed;
  final VoidCallback? onDisabledTap;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return SayWhyDisabled(
      when: onPressed == null && onDisabledTap != null,
      say: onDisabledTap ?? () {},
      child: IconButton(
        onPressed: onPressed,
        tooltip: name,
        style: IconButton.styleFrom(
          backgroundColor: surface ?? colours.surfaceContainerHighest,
          foregroundColor: surface == null ? null : colours.onSurface,
          shape: const CircleBorder(),
        ),
        icon: Icon(icon, semanticLabel: name),
      ),
    );
  }
}
