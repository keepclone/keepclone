import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
// For `kTouchSlop`, which is what separates a tap on a trashed note from a
// scroll of one.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';

import '../../../settings/domain/settings_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/note_palette.dart';
import '../../../sync/domain/record_attention.dart';
import '../../../sync/domain/sync_status.dart';
import '../../../sync/presentation/record_attention_text.dart';
import '../../../sync/sync_module.dart';
import '../../domain/checklist_view.dart';
import '../../domain/editor_session.dart';
import '../../domain/label_entry.dart';
import '../../domain/label_service.dart';
import '../../domain/note_attachment.dart';
import '../../domain/note_copy_mark.dart';
import '../../domain/note_image_source.dart';
import '../../domain/note_service.dart';
import '../attachments/attachment_grid_plan.dart';
import '../attachments/attachment_grid_view.dart';
import '../attachments/attachment_viewer.dart';
import '../attachments/attachment_watch.dart';
import '../attachments/blob_image.dart';
import '../conflict_review/conflict_review_screen.dart';
import '../conflict_review/note_copy_text.dart';
import '../labels/labels_screen.dart';
import '../trash/widgets/trash_confirmations.dart';
import 'attach_pictures.dart';
import 'checked_section.dart';
import 'line_reorder_controller.dart';
import 'marker_typing.dart';
import 'note_editor_style.dart';
import 'widgets/add_to_note_sheet.dart';
import 'widgets/checklist_menu.dart';
import 'widgets/drawn_rows.dart';
import 'widgets/editor_bottom_bar.dart';
import 'widgets/hashtag_label_picker.dart';
import 'widgets/markup_toolbar.dart';
import 'widgets/not_yet_implemented_dialog.dart';
import 'widgets/note_label_chips.dart';
import 'widgets/note_selection_toolbar.dart';
import 'widgets/raise_keyboard_on_tap.dart';
import 'widgets/read_only_selection.dart';
import 'widgets/say_why_disabled.dart';
import 'widgets/selection_actions.dart';

/// Whether the keyboard on this platform is one that takes up the screen.
///
/// Asked of [defaultTargetPlatform] rather than of `PlatformExtension`, which
/// resolves through `dart:io` and cannot be overridden in a test
/// (`frontend/doc/architecture/testing.md`).
bool get _hasASoftKeyboard =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// Whether this platform can take a photograph at all.
///
/// The same two platforms as [_hasASoftKeyboard] and a different question:
/// a camera and an on-screen keyboard are separate facts that happen to
/// agree on the four targets this app ships to, and folding them into one
/// getter would name neither.
///
/// [defaultTargetPlatform] reports the *host* on web, which is the answer
/// that matches what a browser actually does: a phone browser opens the
/// camera for a capture and a desktop browser quietly offers a file chooser
/// instead. So the entry stays on a phone and goes on a desktop, which is
/// also where Linux lands: the picker has no camera there and throws rather
/// than answering null, which is written up in
/// `frontend/doc/architecture/attachments.md`.
bool get _hasACamera =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

final _logger = Logger('NoteEditorScreen');

/// Hosts one [EditorSession] for the lifetime of this screen. The session
/// is opened in [initState] and disposed in [dispose], which is what gives
/// undo/redo a fresh history every time a note is opened
/// (`frontend/doc/architecture/editor.md`).
///
/// **A note this device may not write opens read-only**, and says so rather
/// than being hidden or silently swallowing edits
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md`, "What the user
/// sees"). Read-only means every writing path at once — title, body,
/// labels, pin, archive — because they all assemble the same snapshot, so a
/// pin that quietly queued a row the gate would hold makes "read-only" a
/// lie.
///
/// **A note in the trash answers wherever it is tapped** — body, title, or
/// any of the controls the trash greys out — with one notice and its way out
/// of the state. A note frozen by sync does not: it says why once, in the
/// strip above the note, and there is nothing the user could do about it that
/// a notice could offer.
///
/// A note whose version its own *domain* is holding is **not** one of those
/// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). That hold is
/// this editor's own, it clears when the screen closes, and this is the one
/// surface that mentions it at all.
///
/// The app bar carries what acts on the note as a record — pin and archive —
/// and nothing else; everything else is [EditorBottomBar]'s, including the
/// entries whose features are not built yet. The menu that manages the
/// checkboxes ([ChecklistMenu]) is neither: it acts on the note's content,
/// so it stands at the title's own corner beside what it acts on.
///
/// **Deleting is this screen's, though the control is the bar's.** It is the
/// one action that ends the screen, and the bar has neither the route to pop
/// nor a messenger to offer the undo on.
///
/// **The bottom strip holds one of two rows**, and this screen is what
/// chooses: the action bar, or the [MarkupToolbar] its underlined-A button
/// asks for. The choice lives here because the other half of it already
/// does — a note this device may not write gets the action bar whatever was
/// showing, so a note frozen by sync mid-edit falls back rather than leaving
/// live formatting controls over a document that would refuse them.
///
/// **Formatting is a body control, and the strip says so wherever the caret
/// is.** The title taking focus takes the note's one caret with it, which
/// closes the strip and greys the button that opens it; the button is live
/// again the moment the body has the caret back, without the strip reopening,
/// because the user closed nothing and asked for nothing.
class NoteEditorScreen extends StatefulWidget {
  const NoteEditorScreen({
    super.key,
    required this.noteId,
    this.justCreated = false,
  });

  final String noteId;

  /// Whether this screen was opened on a note created for it.
  ///
  /// Set by whoever created the note, because it is the only thing that
  /// knows: backing out of such a note with nothing written in it discards
  /// it, while an existing note the user emptied is an edit and stays. The
  /// note itself cannot say which it is.
  ///
  /// It decides where the screen opens for the same reason: a note created
  /// here opens with the caret in its body, an existing one opens as
  /// something to read.
  final bool justCreated;

  @override
  State<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends State<NoteEditorScreen> {
  late final Future<EditorSession> _sessionFuture;
  EditorSession? _session;
  // Created here rather than when the session arrives: opening a note is
  // asynchronous and the screen can be popped before it finishes, and a
  // controller that always exists is one dispose() cannot get wrong.
  final TextEditingController _titleController = TextEditingController();

  /// The title's focus, and the whole answer to which of the screen's two
  /// fields the note's one caret is in.
  ///
  /// **The editor's own focus node cannot answer that.** The title rides in
  /// the editor's `header`, so its field is a descendant of that node, and
  /// `hasFocus` is true for a node *or any descendant* — the editor goes on
  /// reporting focus while the caret sits in the title
  /// (`frontend/doc/architecture/editor-screen.md`).
  ///
  /// **It is one answer and not half of one**, because the two directions
  /// are both kept: [_onTitleFocusChanged] takes the body's caret when this
  /// node gains focus, and [_onBodyCaretChanged] gives this node up when the
  /// body takes the caret back. Nothing on the screen has to ask a second
  /// object where the caret is.
  ///
  /// Read and never driven. Nothing here asks it for focus, so none of what
  /// the editor's own `autoFocus` gives is rebuilt by hand.
  final FocusNode _titleFocus = FocusNode();

  /// The `EditorState` [_onBodyCaretChanged] is registered against.
  ///
  /// Held because it is replaced: a version arriving from the account swaps
  /// the session's whole state, and a listener left on the old notifier is a
  /// leak one way and a silent regression the other
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  EditorState? _watchedForTheCaret;

  /// The drag of one checklist line, for as long as this screen is open.
  ///
  /// Here rather than inside the editor because the block builders are built
  /// per frame and a drag has to outlive that: what the lines listen to has
  /// to be the same object from the grab to the drop
  /// (`line_reorder_controller.dart`).
  final LineReorderController _reorder = LineReorderController();

  /// Whether the checked lines are folded away, for as long as this screen is
  /// open — and the signal every line's wrapper redraws on
  /// (`checked_section.dart`).
  final CheckedSection _checkedSection = CheckedSection();

  /// The list marker's automatic edits, and the one pending edit a backspace
  /// takes back.
  ///
  /// Here rather than inside the editor for the reason [_reorder] is: the
  /// shortcut events are built per frame and what they arm has to outlive
  /// that (`marker_typing.dart`).
  final MarkerTyping _markerTyping = MarkerTyping();

  bool _formatting = false;

  /// Whether any of the note is still below the bottom strip.
  ///
  /// The strip paints a surface exactly while this is true, which is the
  /// bottom half of the rule Material already gives a top app bar. Both
  /// halves are read from the same scroll view — the note is one column from
  /// its header to its label chips — so the two bars cannot disagree about
  /// where the note ends.
  bool _noteRunsUnderStrip = false;

  @override
  void initState() {
    super.initState();
    _titleFocus.addListener(_onTitleFocusChanged);
    // The module, not the pipeline it currently holds: that one belongs to a
    // session of the account and is rebuilt when that changes, and this
    // context is gone by the time a seal started on the way out finishes.
    final syncModule = context.read<SyncModule>();
    _sessionFuture = EditorSession.open(
      noteId: widget.noteId,
      noteService: context.read<NoteService>(),
      labelService: context.read<LabelService>(),
      blobService: () => syncModule.blobService,
      justCreated: widget.justCreated,
    ).then(_adoptSession);
  }

  /// Takes ownership of a freshly opened [session], or disposes it.
  ///
  /// Opening cannot be cancelled, so a session can still arrive after the
  /// screen is gone. Nothing else holds it at that point, so this is the
  /// only place its subscription can be closed and its pending document
  /// write flushed.
  EditorSession _adoptSession(EditorSession session) {
    if (!mounted) {
      session.dispose();
      return session;
    }
    _titleController.text = session.note.title;
    _session = session;
    _followTheCaret(session.editorState);
    _checkedSection.follow(session.editorState);
    _markerTyping.follow(session.editorState);
    session.addListener(_onSessionChanged);
    return session;
  }

  /// Watches [editorState] for the note's caret instead of whatever it was
  /// watching, the way `follow` does for the rest of the screen's parts.
  void _followTheCaret(EditorState editorState) {
    if (identical(editorState, _watchedForTheCaret)) return;
    _watchedForTheCaret?.selectionNotifier.removeListener(_onBodyCaretChanged);
    _watchedForTheCaret = editorState;
    editorState.selectionNotifier.addListener(_onBodyCaretChanged);
  }

  void _onSessionChanged() {
    if (!mounted) return;
    // A version the account moved on to replaces the whole `EditorState`, and
    // a drag in flight is holding nodes out of the document that went with it
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
    final editorState = _session?.editorState;
    if (editorState != null) {
      _reorder.endUnlessOn(editorState);
      _followTheCaret(editorState);
      _checkedSection.follow(editorState);
      _markerTyping.follow(editorState);
    }
    final title = _session?.note.title ?? '';
    if (_titleController.text != title) {
      _titleController.text = title;
    }
    setState(() {});
  }

  /// Takes the note's caret with the title when the title is tapped into,
  /// and closes the markup strip behind it.
  ///
  /// **A note has one caret**, and this is one of the two directions that
  /// keep it so ([_onBodyCaretChanged] is the other). A second one left
  /// sitting in the body while the title is being typed into is what made
  /// formatting-from-the-title a defect rather than only the button that
  /// acted on it: the strip's buttons act on `editorState.selection`, which
  /// AppFlowy keeps on the state rather than deriving from focus, so they
  /// would format a run of the body the user is no longer looking at.
  ///
  /// Losing focus does nothing. The caret went wherever the tap put it, and
  /// this has no business placing one.
  ///
  /// The caret is cleared through `selectionExtraInfo` rather than plainly:
  /// that key is what makes the keyboard service's `_onSelectionChanged`
  /// return before it reaches `textInputService.close()`, so clearing the
  /// body's caret does not close the IME the title is at that moment
  /// attaching its own.
  void _onTitleFocusChanged() {
    if (!_titleFocus.hasFocus) return;
    if (_formatting) setState(() => _formatting = false);
    final editorState = _session?.editorState;
    if (editorState == null || editorState.selection == null) return;
    editorState.selectionExtraInfo = {
      selectionExtraInfoDoNotAttachTextService: true,
    };
    editorState.selection = null;
  }

  /// Gives the title's focus up when the body takes the note's caret, so the
  /// screen never draws two.
  ///
  /// **AppFlowy moves focus for one class of caret move and not the rest.**
  /// Its keyboard service requests focus for its own node only when the
  /// selection arrived with `SelectionUpdateReason.uiEvent`
  /// (`keyboard_service_widget.dart`), so a caret placed with the plain
  /// setter — [_addAChecklistLine]'s restore is the screen's own — leaves
  /// Flutter's focus in the title, painting a cursor beside the one the body
  /// now carries.
  ///
  /// **Focus is handed *to* the editor, never taken *from* the title.**
  /// `_titleFocus.unfocus()` would give focus to the enclosing `FocusScope`,
  /// which is an ancestor of the editor's own node rather than a descendant
  /// of it — so the keyboard service would see itself unfocused and close
  /// its text input service, dropping the keyboard under a reader in the
  /// middle of moving the caret.
  ///
  /// **The IME goes with the focus.** The title is giving up both, and the
  /// service's own attach is not guaranteed to run for this selection: a
  /// `selectionExtraInfo` left standing by an earlier caret move makes it
  /// return before it attaches anything
  /// (`frontend/doc/architecture/editor-screen.md`).
  ///
  /// The guard is what makes this inert everywhere else, and what makes a
  /// loop impossible: once focus has moved, the title no longer holds it.
  void _onBodyCaretChanged() {
    if (!_titleFocus.hasFocus) return;
    final editorState = _watchedForTheCaret;
    final caret = editorState?.selection;
    if (editorState == null || caret == null) return;
    final keyboard = editorState.service.keyboardService;
    keyboard?.enable();
    keyboard?.enableKeyBoard(caret);
  }

  @override
  void dispose() {
    _watchedForTheCaret?.selectionNotifier.removeListener(_onBodyCaretChanged);
    _session?.removeListener(_onSessionChanged);
    _session?.dispose();
    _titleController.dispose();
    _titleFocus.dispose();
    _reorder.dispose();
    _checkedSection.dispose();
    _markerTyping.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        // Resolved once, here, rather than asked again by each control: the
        // whole screen has to agree about whether this note may be written.
        final attention = attentionFor(status, widget.noteId);
        return _buildScreen(context, attention);
      },
    );
  }

  Widget _buildScreen(BuildContext context, RecordAttention? attention) {
    return FutureBuilder<EditorSession>(
      future: _sessionFuture,
      builder: (context, snapshot) {
        final session = snapshot.data;
        if (session == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        // Two reasons a note refuses an edit, resolved together because every
        // writing control asks the same question. Which one it is only shows
        // up at the bottom of the screen, where the trash offers a way out of
        // its own state and sync does not.
        final trashedAt = session.note.trashedAt;
        final readOnly = (attention?.isFrozen ?? false) || trashedAt != null;
        final colours = Theme.of(context).colorScheme;
        // The whole screen wears the note's colour, the way Keep does:
        // resolved once here so the body, the app bar and the strip cannot
        // disagree about it. Null is Default, and every one of the three
        // falls back to its scheme role.
        final noteColour = NotePalette.surfaceOf(
          session.note.colour,
          colours.brightness,
        );
        return Scaffold(
          backgroundColor: noteColour,
          appBar: AppBar(
            // Nothing at rest, and a surface once the note runs under it.
            // Material decides *when*; this decides which colour, so that the
            // strip at the other end of the note can wear the same one. On a
            // coloured note it is nothing in either state, and what shows
            // through is the `Scaffold` behind it wearing the note.
            backgroundColor: AppTheme.editorAppBarBackground(
              colours,
              noteColour: noteColour,
            ),
            // The third ruler down this screen. The body is inset 16 and the
            // bottom strip pays the same by another route -- 12, plus the 4
            // an M3 `IconButton` leaves between its 48dp box and its 40dp
            // fill -- while `actionsPadding` defaults to `EdgeInsets.zero`,
            // which ran the trailing action off the side. Directional, so a
            // right-to-left layout insets the end it actually ends on.
            actionsPadding: const EdgeInsetsDirectional.only(end: 12),
            // Without this the two bars wear the same role and still do not
            // match: `AppBar` raises itself to elevation 3 once the note is
            // under it, and `Material` blends `surfaceTintColor` in at that
            // elevation, so the top would paint a tinted `barSurface` and the
            // bottom the plain one. The statement here is the colour, and a
            // second one underneath it only muddies it.
            scrolledUnderElevation: 0,
            // Pin and archive, and nothing else: undo, redo and labels are
            // the bottom bar's, and one screen offering two controls for one
            // action is worse than either of them alone. The checkbox menu
            // is not here either — it acts on the note's content rather than
            // on the note as a record, so it stands at the title's corner
            // with the content it acts on.
            actions: [
              _PinAndArchive(
                session: session,
                readOnly: readOnly,
                onDisabledTap: trashedAt == null ? null : _sayItCannotBeEdited,
                noteColour: noteColour,
              ),
            ],
          ),
          body: _NoteScroll(
            onMetrics: _readScrollExtent,
            // Outside the popup host below it, so its listener is registered
            // first and a read-only note's caret is gone before that host is
            // asked what to show.
            child: ReadOnlySelection(
              editorState: session.editorState,
              titleController: _titleController,
              titleFocus: _titleFocus,
              enabled: readOnly,
              // Both of these sit outside the overlay below them, and hear
              // the note's scroll before it reaches this listener.
              child: SelectionActions(
                editorState: session.editorState,
                // The touch host only. On desktop and web AppFlowy's own
                // selection service raises the same widget from
                // `contextMenuBuilder` below, and two hosts would answer one
                // selection with two popups.
                enabled: _hasASoftKeyboard,
                readOnly: readOnly,
                // The picker is outside the overlay below it on purpose, and
                // the overlay is outside the note's inset for a reason of its
                // own: a line lifted for a drag is carried on a surface that
                // runs the full width of the note, and an overlay inside the
                // inset could not reach either edge.
                child: HashtagLabelPicker(
                  editorState: session.editorState,
                  labels: session.labelIndex,
                  enabled: !readOnly,
                  onChosen: session.completeHashtag,
                  child: _UnderTheBars(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _TapNotice(
                        enabled: trashedAt != null,
                        onTap: _sayItCannotBeEdited,
                        child: RaiseKeyboardOnTap(
                          enabled: !readOnly,
                          onTouchWhileClosed: () =>
                              _dropKeyboardConnection(session),
                          child: AppFlowyEditor(
                            editorState: session.editorState,
                            editorStyle: noteEditorStyle(
                              Theme.of(context),
                              // Picks `EditorStyle.mobile()`, which is what
                              // gives a note visible drag handles and a
                              // magnifier at all — `.desktop()` hardcodes
                              // every mobile field to zero.
                              softKeyboard: _hasASoftKeyboard,
                              readOnly: readOnly,
                            ),
                            blockComponentBuilders: noteBlockComponentBuilders(
                              Theme.of(context),
                              reorder: _reorder,
                              // What a lifted line is painted on, so it covers the
                              // lines it is dragged over rather than showing them
                              // through itself. Null is Default, and what the note
                              // is actually painted in then is what the `Scaffold`
                              // above falls back to.
                              noteColour:
                                  noteColour ??
                                  Theme.of(context).scaffoldBackgroundColor,
                            ),
                            // Keep's set rather than AppFlowy's, and named one
                            // by one: return, and the marker's own two automatic
                            // edits.
                            characterShortcutEvents:
                                noteCharacterShortcutEvents(_markerTyping),
                            // Without this the editor falls back to AppFlowy's
                            // whole standard list, which is where the todo
                            // toggle, the link menu, the table commands and
                            // indent used to reach a note.
                            commandShortcutEvents: noteCommandShortcutEvents(
                              _markerTyping,
                            ),
                            // The section's header, the copy of a parent whose
                            // child has sunk away from it, the inset a nested
                            // line reads at, and the dim over a ticked one: what
                            // is around a line rather than in it.
                            blockWrapper: noteLineWrapper(
                              section: _checkedSection,
                            ),
                            // The desktop and web host for the same popup
                            // `SelectionActions` raises by touch. The package
                            // consults this only on the selection service it
                            // picks for itself, so passing it always is what
                            // keeps the two hosts from overlapping.
                            contextMenuBuilder:
                                (context, position, editorState, dismiss) =>
                                    NoteSelectionMenu(
                                      editorState: editorState,
                                      // The package hands a global offset and
                                      // owns the overlay it is measured in, so
                                      // the menu is placed at the pointer with
                                      // no second anchor to fall back to.
                                      anchors: TextSelectionToolbarAnchors(
                                        primaryAnchor: position,
                                      ),
                                      readOnly: readOnly,
                                      onDismiss: dismiss,
                                    ),
                            // This takes no selection away, and neither does
                            // it leave one alone: what a note the user may
                            // read and not write still holds is a range, and
                            // `ReadOnlySelection` above is what draws that
                            // line.
                            editable: !readOnly,
                            // `editable: false` does not keep the keyboard down:
                            // the editor's keyboard service attaches the IME on
                            // any selection, and a long-press range on a
                            // read-only note is one. Dropping the service is the
                            // only lever, and it costs the hardware copy
                            // shortcuts — so it is spent only where there is a
                            // keyboard to keep down.
                            disableKeyboardService:
                                readOnly && _hasASoftKeyboard,
                            // A note created for this screen is one the user asked
                            // to write, so the caret starts in its body and the
                            // keyboard comes with it; an existing note is something
                            // to read until it is tapped. A note that refuses edits
                            // has nothing to type into either way.
                            autoFocus: widget.justCreated && !readOnly,
                            header: _Header(
                              attention: attention,
                              copyMark: session.copyMark,
                              attachments: session.attachments,
                              onOpenAttachment: (index) =>
                                  _openAttachment(session, index, readOnly),
                              editorState: session.editorState,
                              titleController: _titleController,
                              titleFocus: _titleFocus,
                              onTitleChanged: session.updateTitle,
                              onMoveToBody: readOnly
                                  ? null
                                  : () => unawaited(
                                      _handOffToTheBody(session.editorState),
                                    ),
                              readOnly: readOnly,
                              onDisabledTap: trashedAt == null
                                  ? null
                                  : _sayItCannotBeEdited,
                              noteColour: noteColour,
                            ),
                            footer: _NoteFooter(
                              editorState: session.editorState,
                              labels: session.labels,
                              onAddLine: () =>
                                  unawaited(_addAChecklistLine(session)),
                              onOpenLabels: () => openLabelSelection(
                                context,
                                noteIds: [widget.noteId],
                              ),
                              readOnly: readOnly,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          bottomNavigationBar: _AboveTheKeyboard(
            child: _StripSurface(
              painted: _noteRunsUnderStrip,
              noteColour: noteColour,
              // Rebuilt from both of the things the row is read from. The
              // document's own root, because what the add sheet offers
              // depends on it: the `Checkboxes` entry is gone while the mode
              // is on, and back the moment it is hidden — the note's row says
              // so too, but several awaits later. And the selection, because
              // the formatting button is live exactly while the note's caret
              // is in the body, so the bar has to redraw in the frame that
              // caret moves. `document.root` already fires on every
              // keystroke, so the second listenable adds no new cost class.
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  session.editorState.document.root,
                  session.editorState.selectionNotifier,
                ]),
                builder: (context, _) => _bottomStrip(
                  session,
                  readOnly: readOnly,
                  trashedAt: trashedAt,
                  noteColour: noteColour,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Records whether the note still runs below the strip.
  ///
  /// Taken from the metrics the notification carries rather than from a
  /// controller, because the note's scroll view is a
  /// `ScrollablePositionedList` inside `appflowy_editor` and it owns its
  /// controller privately. `extentAfter` is exact at the ends — which is the
  /// only place this is read — even though the list's total extent between
  /// them is an estimate.
  ///
  /// Two notifications, not one, and the second is the load-bearing half:
  /// `ScrollMetricsNotification` is what fires when the metrics change
  /// *without* a scroll — the keyboard opening, or a note growing a line
  /// under the caret — which is exactly when the strip matters most and
  /// exactly what a scroll-only signal goes stale through.
  bool _readScrollExtent(ScrollMetrics metrics) {
    final runsUnder = metrics.extentAfter > 0;
    if (runsUnder != _noteRunsUnderStrip) {
      setState(() => _noteRunsUnderStrip = runsUnder);
    }
    return false;
  }

  /// Drops the editor's IME connection, so the attach its own tap handling
  /// performs a moment later is the one that raises the keyboard
  /// ([RaiseKeyboardOnTap]).
  ///
  /// The service is resolved through a `GlobalKey` and is null until the
  /// editor has been laid out, so the call is guarded rather than asserted.
  void _dropKeyboardConnection(EditorSession session) {
    final keyboard = session.editorState.service.keyboardService;
    keyboard?.closeKeyboard();
  }

  /// Asks, then moves the note to the trash, leaves the editor, and offers
  /// the undo.
  ///
  /// **Asked first, though trashing is reversible**, because what it reverses
  /// is only reversible here and only until the account's window elapses —
  /// and in the meantime the note is gone from every device. The question
  /// names that window, read from settings rather than assumed to be seven
  /// days.
  ///
  /// **The undo survives the question**, because the two catch different
  /// mistakes: the dialog catches a tap the user did not mean, the snackbar
  /// catches a decision they change once the note is already out of the list.
  /// The undo is also the only one of the two that reaches a trash which has
  /// already gone out — it is a `restore` that clears the stamp and queues a
  /// snapshot of its own.
  ///
  /// Nothing waits for the server: trashing syncs as an ordinary snapshot
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`), and the note leaves
  /// the list on its own, since the list watches for trashed notes leaving it.
  ///
  /// **The question also says what the delete costs the copies that forked
  /// off this note**, when any live note's past is stored under it
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §4). That count is a
  /// read, so it is the one thing here that has to be awaited before the
  /// dialog — hence the `mounted` check, which the reads below it do not
  /// need.
  ///
  /// The window, the navigator and the messenger are all read before that
  /// `await`, because they are found through a context whose route is about
  /// to be gone. The messenger is the app's rather than this screen's, so the
  /// notice outlives the pop and lands over the list — where the user is by
  /// the time they decide they did not mean it.
  Future<void> _trashNote() async {
    final notes = context.read<NoteService>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final window = context.read<SettingsService>().current.trashWindow;
    final dependents = await notes.countHistoryDependentsOf([widget.noteId]);
    if (!mounted) return;
    final confirmed = await confirmTrashNote(
      context,
      window: window,
      historyDependents: dependents,
    );
    if (!confirmed) return;
    await notes.trash(widget.noteId);
    navigator.pop();
    final notice = SnackBar(
      content: const Text('Note moved to trash'),
      persist: false,
      // A restore rather than an unwind: it clears the stamp and queues a
      // snapshot of its own, which is what makes the undo reach the other
      // devices too.
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => notes.restore(widget.noteId),
      ),
    );
    messenger.showSnackBar(notice);
  }

  /// Puts the note back and leaves, which is the more sheet's restore.
  ///
  /// The navigator is read before the write, because it is found through a
  /// context whose route is about to be gone. No notice is shown: the trash
  /// the user lands back on no longer holds the note, which says it plainly
  /// enough.
  Future<void> _restoreAndLeave() async {
    final notes = context.read<NoteService>();
    final navigator = Navigator.of(context);
    await notes.restore(widget.noteId);
    navigator.pop();
  }

  /// Asks the account to drop the note now, and leaves.
  ///
  /// Confirmed first, because it is the one thing this screen does that
  /// cannot be undone anywhere — the same question the label trash asks
  /// before its own purge. Nothing waits for the server: the delete goes out
  /// on the next flush and is owed until it does
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// The question names what goes with the note, which for a note copies
  /// forked off is more than the note
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  Future<void> _deleteForever() async {
    final notes = context.read<NoteService>();
    final navigator = Navigator.of(context);
    final dependents = await notes.countHistoryDependentsOf([widget.noteId]);
    if (!mounted) return;
    final confirmed = await confirmDeleteForever(
      context,
      historyDependents: dependents,
    );
    if (!confirmed) return;
    await notes.deleteForever(widget.noteId);
    navigator.pop();
  }

  /// Appends a checklist line from the row the footer draws, and leaves the
  /// caret in it ([ChecklistView.addItem]).
  ///
  /// **A touch in the editor's footer drops the note's caret a frame later.**
  /// The packaged wrapper the page puts around a footer schedules that drop
  /// from the pointer-down, so a caret placed by the tap that follows does
  /// not survive it (`frontend/doc/architecture/editor-screen.md`). Putting
  /// it back from a callback registered after theirs is what makes the line
  /// the row adds one the reader can type in straight away.
  ///
  /// **It lives on the screen and not on the row**, because the row does not
  /// live long enough to do it: the note gaining its first line moves the
  /// footer one slot down the page's item list, which builds its items by
  /// index — so the row's own element is gone by the time that frame ends.
  Future<void> _addAChecklistLine(EditorSession session) async {
    final editorState = session.editorState;
    await ChecklistView(editorState).addItem();
    final caret = editorState.selection;
    if (caret == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Identity, not just `mounted`: a version arriving from the account
      // replaces the session's whole state, and the caret belongs to the one
      // the line was added to.
      if (mounted && identical(_session?.editorState, editorState)) {
        editorState.selection = caret;
      }
    });
  }

  /// Says why the tap did nothing, and offers the way out of it.
  ///
  /// The current notice is removed first: tapping around a note that will not
  /// take an edit is the ordinary thing to do here, and a queue of identical
  /// snackbars would answer the last tap several taps later.
  ///
  /// Restoring from here does **not** leave the screen, unlike the more
  /// sheet's: the user tapped the note in order to edit it, and it is now a
  /// note they may edit — the editor takes that from the row it watches
  /// without being told. The service is captured rather than looked up when
  /// the action runs, because a notice outlives the frame that raised it.
  /// Opens the viewer on the picture at [index] of the drawn order.
  ///
  /// The route is rebuilt from [session] rather than handed a snapshot of the
  /// list: deleting the picture on screen has to shorten what the viewer is
  /// swiping across, and so does the account saying one is deleted
  /// elsewhere; losing the last one has to close it.
  ///
  /// A note that refuses edits offers no removal -- the trash, and a record
  /// the account cannot take -- which is the same rule every other control on
  /// this screen follows.
  void _openAttachment(EditorSession session, int index, bool readOnly) {
    final syncModule = context.read<SyncModule>();
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ListenableBuilder(
            listenable: session,
            builder: (context, _) => AttachmentViewer(
              attachments: attachmentsInCollageOrder(session.attachments),
              initialIndex: index,
              blobService: () => syncModule.blobService,
              watch: AttachmentWatch(
                pendingUploads: syncModule.pendingUploads,
                tooLarge: syncModule.tooLargeUploads,
                accountFull: syncModule.accountFull,
                arrivals: syncModule.blobArrivals,
              ),
              onRemove: readOnly
                  ? null
                  : (attachment) =>
                        session.detachBlob(attachment.ciphertextHash),
            ),
          ),
        ),
      ),
    );
  }

  void _sayItCannotBeEdited() {
    final notes = context.read<NoteService>();
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Notes in Trash cannot be edited.'),
          persist: false,
          action: SnackBarAction(
            label: 'Restore',
            onPressed: () => notes.restore(widget.noteId),
          ),
        ),
      );
  }

  /// Answers what the add sheet was asked for.
  ///
  /// Three of the five are built, and each belongs here rather than to the
  /// bar that reported the tap: turning the checkbox mode on is a transaction
  /// on the note, and a picture is a write against the session the screen
  /// holds.
  ///
  /// Exhaustive on purpose, the way the more button's switch is: the task
  /// that builds one of the other two is told by the compiler where its entry
  /// is wired.
  Future<void> _addToNote(EditorSession session, NoteAddition chosen) async {
    switch (chosen) {
      case NoteAddition.checkboxes:
        await ChecklistView(session.editorState).show();
      case NoteAddition.takePhoto:
      case NoteAddition.addImage:
        await _attachPictures(session, chosen);
      case NoteAddition.drawing:
      case NoteAddition.recording:
        await showNotYetImplementedDialog(context, feature: chosen.label);
    }
  }

  /// Puts pictures on the note, from the camera or from the gallery.
  ///
  /// **Picking and attaching fail differently**, so they are reported
  /// differently. The device refusing to open its camera at all is one
  /// sentence about the pick; a picture this client will not take is a
  /// sentence about that picture, and the ones beside it still land.
  ///
  /// Coming back with nothing is neither: a user who opens the gallery and
  /// changes their mind has done an ordinary thing, and the screen says
  /// nothing about it.
  Future<void> _attachPictures(
    EditorSession session,
    NoteAddition chosen,
  ) async {
    final fromTheCamera = chosen == NoteAddition.takePhoto;
    final source = context.read<NoteImageSource>();
    final List<Uint8List> pictures;
    try {
      pictures = fromTheCamera
          ? await _onePhotograph(source)
          : await source.pickFromGallery();
    } on ImageSourceDenied {
      _sayAboutPictures(
        fromTheCamera
            ? 'Camera access was declined.'
            : 'Access to your pictures was declined.',
      );
      return;
    } on Object catch (error, stackTrace) {
      _logger.severe('could not ask for a picture', error, stackTrace);
      _sayAboutPictures(
        fromTheCamera
            ? 'The camera could not be opened.'
            : 'Your pictures could not be opened.',
      );
      return;
    }
    // The whole pick, and not each picture in turn: the session has to wait
    // for all of it before it settles the note, and between two pictures
    // there is a moment when no write is outstanding at all.
    final picking = attachPictures(pictures, session.attachImage);
    session.settleBehind(picking);
    final refusal = await picking;
    if (refusal != null) _sayAboutPictures(refusal);
  }

  /// The camera's one photograph as a list, or an empty one for a user who
  /// came back without taking it.
  Future<List<Uint8List>> _onePhotograph(NoteImageSource source) async {
    final taken = await source.takePhoto();
    return taken == null ? const [] : [taken];
  }

  /// Says [sentence] over the note, unless the screen has already gone.
  ///
  /// A pick outlives the frame that opened it — the user can leave the note
  /// while the camera is in front of them — so the messenger is reached only
  /// after checking there is still a screen to reach it through.
  void _sayAboutPictures(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sentence)));
  }

  Widget _bottomStrip(
    EditorSession session, {
    required bool readOnly,
    required DateTime? trashedAt,
    required Color? noteColour,
  }) {
    if (_formatting && !readOnly) {
      return MarkupToolbar(
        editorState: session.editorState,
        onClose: () => setState(() => _formatting = false),
        noteColour: noteColour,
      );
    }
    return EditorBottomBar(
      noteId: widget.noteId,
      noteColour: noteColour,
      lastEditedAt: session.note.updatedAt,
      colour: session.note.colour,
      onColourChosen: session.setColour,
      onAddition: (chosen) => unawaited(_addToNote(session, chosen)),
      // Absent rather than greyed, and the two are not interchangeable:
      // greying says "not on this note", and there is no note on a Linux
      // desktop that has a camera.
      omittedAdditions: {
        if (ChecklistView(session.editorState).isShowing)
          NoteAddition.checkboxes,
        if (!_hasACamera) NoteAddition.takePhoto,
      },
      canUndo: session.canUndo,
      canRedo: session.canRedo,
      onUndo: session.undo,
      onRedo: session.redo,
      onMarkup: () => setState(() => _formatting = true),
      // Formatting acts on the body's selection, so it is offered exactly
      // while the note's one caret is there. With the title's focus clearing
      // that selection, this reads "the caret is in the body" — and a note
      // just opened to be read, which has no caret anywhere, is greyed until
      // the body is tapped.
      canFormat: session.editorState.selection != null,
      onDelete: _trashNote,
      readOnly: readOnly,
      trash: trashedAt == null
          ? null
          : TrashActions(
              trashedAt: trashedAt,
              onRestore: _restoreAndLeave,
              onDeleteForever: _deleteForever,
              onDisabledTap: _sayItCannotBeEdited,
            ),
    );
  }
}

/// Everything the note's own scrolling is surfaced through: a scrollbar
/// while it moves, and a report of how much of it is left below.
///
/// One widget for both because they are one question asked twice — how far
/// through the note the reader is — and because the note's scroll view is not
/// something either of them can hold. It is a `ScrollablePositionedList`
/// inside `appflowy_editor`, which owns its `ScrollController` privately, so
/// there is nothing here to attach to and both halves read the metrics off
/// the notifications instead. The scrollbar is the plain fading one: it says
/// where the reader is while they move and then leaves.
///
/// **`ScrollMetricsNotification` is the half that is easy to leave out.** A
/// scroll notification only fires when something scrolls; the note also
/// changes length while it is typed into and changes viewport when the
/// keyboard opens, and both move where the note ends without a scroll ever
/// happening.
/// The overlay a dragged line is lifted into: the note's own, not the route's.
///
/// `OverlayPortal` targets the nearest overlay above it, and without one here
/// that is the `Navigator`'s, which covers the whole `Scaffold` — so a lifted
/// line is drawn *over* the app bar and over the bottom strip, and a row
/// sliding across the chrome reads as one that has got loose. A `Scaffold`
/// paints its body before either bar, so an overlay inside the body puts the
/// lifted line above every other line of the note and under both surfaces,
/// and clips it at the note's own edges on the way there.
///
/// Scoped as tightly as it can be. [HashtagLabelPicker] stays outside it and
/// keeps the route's overlay, because its card is placed in screen
/// coordinates and belongs over the chrome rather than under it; everything
/// `appflowy_editor` puts up — its toolbars, its menus — asks for the root
/// overlay by name and is unaffected either way.
class _UnderTheBars extends StatelessWidget {
  const _UnderTheBars({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Overlay.wrap(child: child);
}

class _NoteScroll extends StatelessWidget {
  const _NoteScroll({required this.onMetrics, required this.child});

  /// Called with the note's metrics whenever they change. Returns false, so
  /// the notification carries on to anything else listening.
  final bool Function(ScrollMetrics metrics) onMetrics;

  final Widget child;

  /// Only the note's own scroll view, never one nested inside it.
  bool _report(Notification notification, ScrollMetrics metrics, int depth) {
    if (depth != 0) return false;
    return onMetrics(metrics);
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _report(n, n.metrics, n.depth),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _report(n, n.metrics, n.depth),
        child: Scrollbar(child: child),
      ),
    );
  }
}

/// The surface the bottom strip paints while the note still runs under it.
///
/// The other half of what Material already gives a top app bar, and the
/// reason it has to be written by hand: `AppBar` resolves
/// `WidgetState.scrolledUnder` for itself, and there is no equivalent for a
/// bar at the other end of the scroll view. Painted here rather than inside
/// either row, because the surface belongs to the strip and the two rows
/// swap in and out of it.
///
/// It wraps the rows *outside* their `SafeArea`, so the colour reaches the
/// screen edge and the gesture inset is coloured with the strip rather than
/// left as a bare band under it.
class _StripSurface extends StatelessWidget {
  const _StripSurface({
    required this.painted,
    required this.noteColour,
    required this.child,
  });

  final bool painted;

  /// What the note itself is painting, or null when it has no colour. A
  /// colour takes the strip out of the statement altogether -- the step over
  /// the note is the controls' rather than the bar's (`B025`).
  final Color? noteColour;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    // Nothing at all on a coloured note, in either state: the note runs on
    // under here without a band, and what shows through is the `Scaffold`
    // wearing the colour -- or, later, an image the strip must not cover.
    final surface = noteColour != null
        ? Colors.transparent
        : painted
        ? AppTheme.barSurface(colours)
        : colours.surface;
    return AnimatedContainer(
      // The same duration a theme change takes, which is what the app bar's
      // own scrolled-under transition runs on: the two ends of the note have
      // to arrive together or the eye reads them as unrelated.
      duration: kThemeChangeDuration,
      color: surface,
      child: child,
    );
  }
}

/// The app bar's two actions, on the chrome the editor gives an action.
///
/// One theme node over both rather than one each, because the pair is one
/// decision: a filled rounded rectangle in the app bar marks a hit area, and
/// the circles on the bottom strip do the same job in the shape that belongs
/// there. `IconButtonTheme` beats the `IconTheme` an `AppBar` installs
/// (`material/icon_button.dart`, `themeStyleOf`), so the explicit foreground
/// survives being inside one.
///
/// **Neither takes `isSelected`.** Both are toggles, and a fill three inches
/// below them means "on" — but the glyph already flips, `push_pin` against
/// `push_pin_outlined`, and the tooltip flips with it, so the state is said
/// twice before any fill is involved. A third signal would buy nothing and
/// would put the app's accent in the app bar, where the accent means nothing
/// at all (`F048`).
class _PinAndArchive extends StatelessWidget {
  const _PinAndArchive({
    required this.session,
    required this.readOnly,
    required this.onDisabledTap,
    required this.noteColour,
  });

  final EditorSession session;
  final bool readOnly;

  /// What the note is painting, or null when it has no colour. The chrome on
  /// these two is a step off it, so a green note does not carry two grey
  /// pills in its app bar.
  final Color? noteColour;

  /// Says why a tap on either of these did nothing, or null when there is
  /// nothing to say. Non-null only in the trash, which is the one read-only
  /// state that offers a way out of itself.
  final VoidCallback? onDisabledTap;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final chrome = AppTheme.roundedActions(colours, noteColour: noteColour);
    final note = session.note;
    return IconButtonTheme(
      data: chrome,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SayWhyDisabled(
            onTap: onDisabledTap,
            child: IconButton(
              tooltip: note.pinned ? 'Unpin' : 'Pin',
              icon: Icon(
                note.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                semanticLabel: note.pinned ? 'Unpin' : 'Pin',
              ),
              onPressed: readOnly ? null : session.togglePinned,
            ),
          ),
          SayWhyDisabled(
            onTap: onDisabledTap,
            child: IconButton(
              tooltip: note.archived ? 'Unarchive' : 'Archive',
              icon: Icon(
                note.archived ? Icons.unarchive : Icons.archive_outlined,
                semanticLabel: note.archived ? 'Unarchive' : 'Archive',
              ),
              onPressed: readOnly ? null : session.toggleArchived,
            ),
          ),
        ],
      ),
    );
  }
}

/// Reports a tap on its child without taking the tap away from it.
///
/// **A [Listener] rather than a `GestureDetector`, and the difference is the
/// point.** A read-only `AppFlowyEditor` still handles taps to move the caret
/// and to select text, and a gesture detector wrapped around it would lose
/// the arena to the editor's own recognisers — while absorbing the pointer
/// instead would win the tap and take scrolling and selection with it. A
/// listener never enters the arena at all, so both happen: the editor behaves
/// as it would, and the note still says why it will not take an edit.
///
/// A drag is not a tap. The pointer has to come up near where it went down,
/// or scrolling a long note would announce itself on every flick.
class _TapNotice extends StatefulWidget {
  const _TapNotice({
    required this.enabled,
    required this.onTap,
    required this.child,
  });

  /// Whether taps are worth reporting. False leaves the child untouched
  /// rather than wrapped, so a live note carries none of this.
  final bool enabled;

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_TapNotice> createState() => _TapNoticeState();
}

class _TapNoticeState extends State<_TapNotice> {
  Offset? _pressedAt;

  void _onPointerUp(PointerUpEvent event) {
    final pressedAt = _pressedAt;
    _pressedAt = null;
    if (pressedAt == null) return;
    if ((event.position - pressedAt).distance > kTouchSlop) return;
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Listener(
      onPointerDown: (event) => _pressedAt = event.position,
      onPointerUp: _onPointerUp,
      onPointerCancel: (_) => _pressedAt = null,
      child: widget.child,
    );
  }
}

/// Moves the caret out of the title and into the body, behind everything the
/// body already holds.
///
/// **One of the two places on this screen that move focus by hand**
/// (`frontend/doc/architecture/editor-screen.md`), and like
/// `_onBodyCaretChanged` it lands on the editor's own node rather than on one
/// of the screen's, so it costs none of what the editor's `autoFocus` gives.
/// `SelectionUpdateReason.uiEvent` is the branch the keyboard service reads
/// to take focus and attach the IME, so the keyboard follows without being
/// asked for; and a selection is not a transaction, so a new note handed off
/// to and then backed out of is still empty and is still discarded (`F006`).
///
/// **Placing a caret is not showing it.** Nothing here reveals a selection it
/// did not place from a gesture, so on a long note the caret would land below
/// the fold with the keyboard over it. The scroll goes to the column's
/// maximum extent rather than to the caret: that needs no arithmetic about
/// where the caret ended up and no test of what was already visible, because
/// a note too short to scroll has a maximum extent of zero and does not move.
Future<void> _handOffToTheBody(EditorState editorState) async {
  final last = editorState.getLastSelectable();
  if (last == null) return;
  final (node, selectable) = last;
  final endOfBody = selectable.end(node);
  await editorState.updateSelectionWithReason(
    Selection.collapsed(endOfBody),
    reason: SelectionUpdateReason.uiEvent,
  );
  final scroll = editorState.scrollableState?.position;
  if (scroll == null || !scroll.hasContentDimensions) return;
  final bottom = scroll.maxScrollExtent;
  scroll.jumpTo(bottom);
}

/// Everything below the body: the row that adds a checklist line where the
/// note has been cleared to nothing, and the labels on it.
///
/// **The row rides here in that one case only.** A note that still holds a
/// line draws it inside that line's wrapper — after the last unticked item
/// and above the checked section, which is where Google Keep puts it and
/// where the labels are not (`widgets/drawn_rows.dart`). With no line there
/// is no wrapper to ride, and the editor's footer is the last thing left
/// inside the note.
///
/// It watches the document's own root, because whether the note has a line
/// at all is what decides this: the clear that empties a note has to leave
/// the row that puts one back on screen in the same frame.
class _NoteFooter extends StatelessWidget {
  const _NoteFooter({
    required this.editorState,
    required this.labels,
    required this.onAddLine,
    required this.onOpenLabels,
    required this.readOnly,
  });

  final EditorState editorState;
  final List<ActiveLabel> labels;

  /// Appends a checklist line and leaves the caret in it. It belongs to the
  /// screen and not to this row, because the caret it places has to survive
  /// a frame this widget does not — see [_NoteEditorScreenState].
  final VoidCallback onAddLine;

  final VoidCallback onOpenLabels;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListenableBuilder(
          listenable: editorState.document.root,
          builder: (context, _) =>
              _addsALine ? AddListItemRow(onTap: onAddLine) : _nothing,
        ),
        NoteLabelChips(
          labels: labels,
          onOpenLabels: onOpenLabels,
          enabled: !readOnly,
        ),
      ],
    );
  }

  static const _nothing = SizedBox.shrink();

  /// Whether the note has been cleared to nothing and is still showing its
  /// boxes, which is the one state with no line for the row to follow.
  bool get _addsALine =>
      !readOnly &&
      ChecklistView(editorState).isShowing &&
      editorState.document.root.children.isEmpty;
}

/// Everything above the body: what is outstanding about the note, and its
/// title.
///
/// It rides in the editor's `header` for the same reason the labels ride in
/// its `footer` — with the labels inside the editor's scroll container there
/// is nothing left outside it, and a title pinned over a body that scrolled
/// under it would be a note in two pieces. Keep scrolls the title away too.
class _Header extends StatelessWidget {
  const _Header({
    required this.attention,
    required this.copyMark,
    required this.attachments,
    required this.onOpenAttachment,
    required this.editorState,
    required this.titleController,
    required this.titleFocus,
    required this.onTitleChanged,
    required this.onMoveToBody,
    required this.readOnly,
    required this.onDisabledTap,
    required this.noteColour,
  });

  final RecordAttention? attention;

  /// The conflict this note is one side of, or null when it is not one.
  final NoteCopyMark? copyMark;

  /// The blobs the note holds, in the record's own order. The grid draws them
  /// newest first, which is the packer's rule
  /// (`../attachments/attachment_grid_plan.dart`).
  final List<NoteAttachment> attachments;

  /// Opens the viewer on the tile at that place in the drawn order.
  final void Function(int index) onOpenAttachment;

  /// Passed through to the title, whose menu is about the checkbox mode the
  /// document root carries.
  final EditorState editorState;

  final TextEditingController titleController;

  /// The screen's own node, so that somebody outside this field can tell
  /// when the note's caret came here. Supplied rather than left to the
  /// `TextField` to make: a field that mints its own is one nothing can read.
  final FocusNode titleFocus;

  final ValueChanged<String> onTitleChanged;

  /// What the keyboard's `next` key does, or null on a note that refuses
  /// edits.
  ///
  /// The field is given an `onEditingComplete` either way, rather than none
  /// when there is nothing to do: that callback is what *replaces* Flutter's
  /// own handling of the action, whose default for `next` is `nextFocus()` —
  /// a walk of the focus tree that lands wherever the tree says. A read-only
  /// field still holds an input connection on web and on macOS, so the action
  /// can still arrive on a note that refuses edits.
  final VoidCallback? onMoveToBody;

  final bool readOnly;

  /// Says why a tap on a greyed control over the title did nothing, or null
  /// when there is nothing to say. Non-null only in the trash.
  final VoidCallback? onDisabledTap;

  /// What the note is painting, or null when it has no colour.
  final Color? noteColour;

  @override
  Widget build(BuildContext context) {
    final record = attention;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (record != null) _AttentionStrip(record: record, readOnly: readOnly),
        // Under sync's strip where a note has both, in the order the card's
        // one marker is chosen in: a record the account will not take is the
        // more urgent thing to read first.
        if (copyMark case final mark?) _CopyStrip(mark: mark),
        // Above the title and never interleaved with the body, which is where
        // Keep puts them and what keeps AppFlowy out of this entirely
        // (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
        if (attachments.isNotEmpty)
          _AttachmentGrid(attachments: attachments, onOpen: onOpenAttachment),
        _Title(
          editorState: editorState,
          controller: titleController,
          focusNode: titleFocus,
          onChanged: onTitleChanged,
          onMoveToBody: onMoveToBody,
          readOnly: readOnly,
          onDisabledTap: onDisabledTap,
          noteColour: noteColour,
        ),
      ],
    );
  }
}

/// The note's pictures, above the title, at whatever width the editor has.
///
/// The one place the collage is measured against something other than a
/// card's column: the editor draws **every** row, so a note of twenty
/// pictures is a tall header rather than a truncated one, and the width comes
/// from the box the header is actually given.
class _AttachmentGrid extends StatelessWidget {
  const _AttachmentGrid({required this.attachments, required this.onOpen});

  final List<NoteAttachment> attachments;
  final void Function(int index) onOpen;

  @override
  Widget build(BuildContext context) {
    // The module and not the service it currently holds: the pipeline belongs
    // to one session and is rebuilt when that changes
    // (`../attachments/blob_image.dart`).
    final syncModule = context.read<SyncModule>();
    return LayoutBuilder(
      builder: (context, constraints) {
        final plan = AttachmentGridPlan.measure(
          attachments,
          width: constraints.maxWidth,
        );
        if (plan.rows.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: _attachmentGridGap),
          child: AttachmentGridView(
            plan: plan,
            imageFor: (index) => BlobImage(
              plan.tiles[index].attachment.ciphertextHash,
              blobService: () => syncModule.blobService,
            ),
            watch: AttachmentWatch(
              pendingUploads: syncModule.pendingUploads,
              tooLarge: syncModule.tooLargeUploads,
              accountFull: syncModule.accountFull,
              arrivals: syncModule.blobArrivals,
            ),
            onOpen: onOpen,
          ),
        );
      },
    );
  }
}

/// Between the collage and the title, which is the editor's own number: a
/// card's is `NoteCardGeometry.attachmentGridGap`, and neither surface is
/// laid out by the other.
const _attachmentGridGap = 12.0;

/// The note's title, and the two controls that act on it: the checkbox menu
/// at its top-right corner and the button that empties it.
///
/// **The title wraps, and its keyboard key moves on to the body. That is one
/// decision, not two.** `TextField` derives the keyboard type from `maxLines`
/// and `EditableText` derives the action from the keyboard type, so simply
/// letting a long title wrap would trade today's checkmark for an Enter key —
/// the other half of what a title should not offer. All four properties are
/// therefore stated. `TextInputType.text` is the one that keeps Android's
/// multi-line flag off the field, on which its IME draws its own return key
/// whatever action was requested.
///
/// There is no line cap, because the header scrolls with the body rather than
/// competing with it for a box of fixed height.
///
/// **Both controls are drawn over the field, and neither is laid out beside
/// it.** In Keep the title's text runs under them rather than reflowing
/// around them, so the field keeps no permanent right inset: one always-lost
/// column on every line of every title costs more than the occasional
/// overlap on a last line that runs to the edge.
///
/// **Each is anchored to an edge the field reports, never to its height.**
/// A title wraps to any number of lines, so a `Stack` whose only unpositioned
/// child is the field is what turns "the first line box" and "the last" into
/// `top` and `bottom` — the menu takes the first and the clear button the
/// last, whatever the title measures.
class _Title extends StatelessWidget {
  const _Title({
    required this.editorState,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onMoveToBody,
    required this.readOnly,
    required this.onDisabledTap,
    required this.noteColour,
  });

  final EditorState editorState;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback? onMoveToBody;
  final bool readOnly;
  final VoidCallback? onDisabledTap;
  final Color? noteColour;

  /// What stands between the app bar and the title.
  ///
  /// Google Keep's, read off a Galaxy S23 frame where 3px is exactly 1dp.
  /// It is paid by the field rather than by the header's `Column`, so a note
  /// carrying an attention or a copy strip keeps that strip's own rhythm
  /// instead of gaining 45dp above it.
  static const _spaceAboveTheTitle = 45.0;

  /// What stands between the title and the body's first line box.
  ///
  /// Keep's again. The 8 it replaces was `InputDecoration`'s default content
  /// padding, which is a figure about a form field and not about a note.
  static const _spaceBelowTheTitle = 24.0;

  /// The title's own pitch, as a multiple of its font size.
  ///
  /// Keep's title is 24sp in a 30.3dp line box — the same 1.25 the body is
  /// laid out at ([noteBodyLineHeightRatio]), which is what makes a title
  /// that wraps read as part of the same note rather than as a heading in a
  /// document. `headlineSmall` carries Material's 1.33.
  static const _titleLineHeightRatio = noteBodyLineHeightRatio;

  /// The fill an M3 `IconButton` paints, inside whatever touch target it
  /// stands in (`_IconButtonDefaultsM3.minimumSize`).
  static const _controlFill = 40.0;

  /// The touch target a control here stands in, which is the platform's own:
  /// 48dp where a finger is the pointer and the fill itself where a mouse is
  /// ([ThemeData.materialTapTargetSize]). Read rather than assumed, since
  /// both figures below are measured off it.
  static double _controlBox(ThemeData theme) =>
      theme.materialTapTargetSize == MaterialTapTargetSize.padded
      ? kMinInteractiveDimension
      : _controlFill;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.headlineSmall?.copyWith(
      height: _titleLineHeightRatio,
    );
    final lineBox = (style?.fontSize ?? 0) * _titleLineHeightRatio;
    final box = _controlBox(theme);
    // A control centred on a line box overhangs it by the same amount at each
    // end, and a child that overhangs its `Stack` is not merely clipped: no
    // tap reaches it either, because `RenderBox.hitTest` refuses a position
    // outside its own size whatever the clip behaviour says. So the overhang
    // is *inside* the stack and comes out of the space around the title
    // rather than being added to it — the field still stands
    // [_spaceAboveTheTitle] below the app bar.
    final overhang = ((box - lineBox) / 2).clamp(0.0, _spaceBelowTheTitle);
    // What an M3 icon button leaves between its touch target and its fill.
    // The anchor gives it back, so that the *fill* ends on the note's own
    // ruler — the line the app bar's trailing action already ends on.
    final edge = (box - _controlFill) / 2;
    return Padding(
      padding: EdgeInsets.only(
        top: _spaceAboveTheTitle - overhang,
        bottom: _spaceBelowTheTitle - overhang,
      ),
      child: ListenableBuilder(
        // The root is what carries the checkbox mode, so the clear button
        // steps in and out in the same frame the menu appears and leaves in,
        // rather than a rebuild later.
        listenable: editorState.document.root,
        builder: (context, field) => Stack(
          // Only the transparent edge of a touch target reaches past the
          // field, and clipping it would cost a layer to hide nothing.
          clipBehavior: Clip.none,
          children: [
            field!,
            PositionedDirectional(
              top: 0,
              end: -edge,
              child: ChecklistMenu(
                editorState: editorState,
                readOnly: readOnly,
                onDisabledTap: onDisabledTap,
              ),
            ),
            PositionedDirectional(
              bottom: 0,
              // One control in while the menu is showing, whatever the title
              // wrapped to: the two are fills on line boxes 30dp apart, so
              // pinning both to the same edge stands them on top of each
              // other on any title of one or two lines, which is most
              // titles. One rule that needs no measurement and can never
              // collide beats a threshold in dp somebody has to defend.
              end: ChecklistView(editorState).isShowing ? box - edge : -edge,
              child: _ClearTitle(
                controller: controller,
                focusNode: focusNode,
                onCleared: onChanged,
                readOnly: readOnly,
                onDisabledTap: onDisabledTap,
                noteColour: noteColour,
              ),
            ),
          ],
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: overhang),
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            readOnly: readOnly,
            style: style,
            cursorColor: AppTheme.noteCaret(theme.colorScheme),
            cursorWidth: noteCaretWidth,
            // Collapsed rather than borderless: an ordinary decoration
            // supplies `vertical: 8` and floors its container at
            // `kMinInteractiveDimension`, so a one-line title stood 48dp
            // tall whatever its text measured and the space under it was
            // Material's 8 rather than a figure anybody chose. Collapsing
            // zeroes both and keeps the hint.
            decoration: const InputDecoration.collapsed(hintText: 'Title'),
            maxLines: null,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.next,
            onChanged: onChanged,
            onEditingComplete: () {
              // Supplying this replaces the whole of Flutter's default,
              // `clearComposing` included, and losing focus does not clear a
              // composing region either.
              controller.clearComposing();
              onMoveToBody?.call();
            },
          ),
        ),
      ),
    );
  }
}

/// Empties the title in one tap, at the end of its last line.
///
/// **On screen only while the title has the caret and something in it.**
/// Keep draws it on a focused title, and a note being read carries no
/// controls over its text. Both conditions are read off objects the screen
/// already owns, so there is no state here to keep in step with the field.
///
/// **The title's focus node is the whole answer to which field holds the
/// caret.** The screen keeps that node honest in both directions — the title
/// taking focus clears the body's selection, and the body taking the caret
/// gives the title's focus up — so this asks one object and not two.
///
/// **It wears the pill every other action wears**, unlike the bare menu
/// above it: it is drawn over live text, and an opaque fill is the only
/// thing that keeps its glyph and the letters under it from colliding. A
/// last line that runs to the right edge loses its tail behind the pill, and
/// that is what the fill is for.
///
/// **Clearing is not undoable, and that is not a gap**: the title is one
/// plain string on the record and not part of the editor's document, so the
/// strip's undo never saw it. Keep offers no undo on this either.
class _ClearTitle extends StatelessWidget {
  const _ClearTitle({
    required this.controller,
    required this.focusNode,
    required this.onCleared,
    required this.readOnly,
    required this.onDisabledTap,
    required this.noteColour,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// Told what the title now says, which is nothing.
  ///
  /// **A controller written to in code never reaches `onChanged`.**
  /// `EditableText` fires that from `_formatAndSetValue`, which the IME and
  /// the field's own actions reach and a programmatic write does not — so
  /// clearing has to report the edit itself, or the note keeps the old title
  /// on the record while showing an empty field.
  final ValueChanged<String> onCleared;

  final bool readOnly;
  final VoidCallback? onDisabledTap;
  final Color? noteColour;

  void _clear() {
    controller.clear();
    onCleared('');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      builder: (context, _) {
        if (!focusNode.hasFocus || controller.text.isEmpty) {
          return const SizedBox.shrink();
        }
        // Without this the button is a tap *outside* the field, which on
        // every desktop platform and for every mouse takes the title's focus
        // on pointer-down -- so the control would rebuild away under the
        // finger and the press would never land. A `TextFieldTapRegion`
        // counts as part of the field it is drawn over, which is what
        // Flutter's own suffix icons ride in.
        return TextFieldTapRegion(
          child: IconButtonTheme(
            data: AppTheme.roundedActions(
              Theme.of(context).colorScheme,
              noteColour: noteColour,
            ),
            child: SayWhyDisabled(
              onTap: onDisabledTap,
              child: IconButton(
                onPressed: readOnly ? null : _clear,
                tooltip: 'Clear title',
                icon: const Icon(Icons.close, semanticLabel: 'Clear title'),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Holds the bottom strip clear of the soft keyboard.
///
/// **A `Scaffold` never lifts its `bottomNavigationBar` over the keyboard.**
/// It positions that slot against its own bottom edge and reads the keyboard
/// inset only for the body and the floating action button, so the strip
/// renders behind the keyboard — which, on a screen the user is by
/// definition typing on, means it is unreachable the whole time it matters.
///
/// The padding is load-bearing twice, and that is the part worth knowing
/// before touching it. The Scaffold measures the *padded* child, so the same
/// value both drops the strip's top edge to the top of the keyboard and
/// grows the height the body has to give up — leaving the body ending
/// exactly where the strip begins instead of running on behind it. Remove
/// the padding and the caret goes back under the strip with it.
///
/// This only works while the strip is in the `Scaffold`'s slot: that is the
/// one place `viewInsets` survives, because the body's own `MediaQuery` has
/// the bottom inset removed from it.
///
/// No `AnimatedPadding`: the inset arrives as a stream of values while the
/// IME animates, so the strip already rides the keyboard, and a second
/// animation over the platform's own would only lag it.
class _AboveTheKeyboard extends StatelessWidget {
  const _AboveTheKeyboard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: child,
    );
  }
}

/// Says this note is one side of a conflict, and leads to the review.
///
/// The same sentence the card's marker carries, in the slot the editor
/// already has for what is outstanding about a note. Deliberately not part of
/// [_AttentionStrip]: that vocabulary is sync's and is documented as unable
/// to name note content, while a copy's cause is the notes domain's own
/// (`notes/presentation/conflict_review/note_copy_text.dart`).
///
/// Quiet rather than coloured as a fault: nothing is wrong, and both sides of
/// the note are safe. It is offered even on a note that refuses edits —
/// reading the two versions is not writing either of them.
class _CopyStrip extends StatelessWidget {
  const _CopyStrip({required this.mark});

  final NoteCopyMark mark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colours.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            copyMarkSentenceFor(mark),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colours.onSurfaceVariant,
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: () => unawaited(openConflictReview(context, mark)),
              child: Text(copyReviewTitleFor(mark)),
            ),
          ),
        ],
      ),
    );
  }
}

/// What is outstanding about this note, above the note itself.
///
/// Two shapes in one widget because they are one fact seen from different
/// distances: a record this device may not write is a fault and is coloured
/// as one, while an edit that has not gone out yet is ordinary — being
/// offline is an expected state here, not an error — and says so quietly.
class _AttentionStrip extends StatelessWidget {
  const _AttentionStrip({required this.record, required this.readOnly});

  final RecordAttention record;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colours = theme.colorScheme;
    final lines = editorNoticeFor(record);
    if (lines.isEmpty) return const SizedBox.shrink();
    final foreground = readOnly
        ? colours.onErrorContainer
        : colours.onSurfaceVariant;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: readOnly
            ? colours.errorContainer
            : colours.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final line in lines)
            Text(
              line,
              style: theme.textTheme.bodySmall?.copyWith(color: foreground),
            ),
        ],
      ),
    );
  }
}
