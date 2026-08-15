import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../auth/presentation/account_screen.dart';
import '../../../auth/presentation/recovery_kit_banner.dart';
import '../../../sync/domain/sync_status.dart';
import '../../../sync/presentation/record_attention_text.dart';
import '../../../sync/presentation/sync_status_icon.dart';
import '../../../sync/presentation/systemic_hold_banner.dart';
import '../../../sync/presentation/update_required_banner.dart';
import '../../../sync/sync_module.dart';
import '../../domain/note_copy_notice.dart';
import '../note_editor/note_editor_screen.dart';
import '../search/search_screen.dart';
import 'notes_list_cubit.dart';
import 'notes_list_state.dart';
import 'widgets/app_drawer.dart';
import 'widgets/note_card.dart';
import 'widgets/notes_search_bar.dart';
import 'widgets/sort_order_sheet.dart';

/// The height every tile in the grid gets, whatever its card holds.
///
/// The tallest a [NoteCard] can be at the narrowest column this app lays out
/// — two columns on a small phone — measured in
/// `test/notes/note_card_test.dart` rather than guessed: the card's margin
/// and padding (32), one line of title (24), three of preview and their gap
/// (72), and a label strip of three chips that each took a row of their own,
/// with a gap between the rows (98).
///
/// One number for every note is the wrong shape for a notes list: a card
/// with a line of text and no labels is 80 pixels tall and gets this box
/// anyway. `F054` replaces it with a height computed per note and deletes
/// this constant; until then it holds because nothing a card draws can
/// exceed it.
const double noteCardTileExtent = 226;

class NotesListScreen extends StatefulWidget {
  const NotesListScreen({super.key});

  @override
  State<NotesListScreen> createState() => _NotesListScreenState();
}

class _NotesListScreenState extends State<NotesListScreen> {
  StreamSubscription<NoteCopyNotice>? _copyNotices;
  StreamSubscription<String>? _discards;

  /// Says copies were kept, and offers to open one when there is one.
  ///
  /// A notice and never a modal: both causes are automatic and already
  /// durable, so there is nothing to decide and nothing to interrupt
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). Missing it costs
  /// nothing either — the copies are in the list, titled as copies.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cubit = context.read<NotesListCubit>();
    _copyNotices ??= cubit.copyNotices.listen(_announceCopies);
    _discards ??= cubit.discardedNotes.listen(_announceDiscard);
  }

  /// Says an empty new note was thrown away, the way Keep does.
  ///
  /// Here rather than in the editor because the editor has already closed:
  /// this screen is what the user is looking at, and its `ScaffoldMessenger`
  /// is the one that can still show anything. No undo, also like Keep —
  /// nothing was written, so there is nothing to restore.
  void _announceDiscard(String noteId) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Empty note discarded')));
  }

  void _announceCopies(NoteCopyNotice notice) {
    if (!mounted) return;
    final copyId = notice.openableCopyId;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_sentenceFor(notice)),
        action: copyId == null
            ? null
            : SnackBarAction(
                label: 'Open copy',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => NoteEditorScreen(noteId: copyId),
                  ),
                ),
              ),
      ),
    );
  }

  /// What happened, in the user's terms rather than the protocol's.
  ///
  /// The deletion case names the count because a rejoining device settles
  /// every note it owes in one pass, and "another device" rather than "the
  /// account": what the user did elsewhere is what they will remember.
  String _sentenceFor(NoteCopyNotice notice) {
    switch (notice.cause) {
      case NoteCopyCause.editedInTwoPlaces:
        return 'This note was edited in two places. Both versions were kept.';
      case NoteCopyCause.deletedElsewhere:
        final notes = notice.count == 1 ? 'note' : 'notes';
        final were = notice.count == 1 ? 'was' : 'were';
        return '${notice.count} $notes you edited $were deleted on another '
            'device. Restored as new $notes.';
    }
  }

  @override
  void dispose() {
    unawaited(_copyNotices?.cancel());
    unawaited(_discards?.cancel());
    super.dispose();
  }

  /// The account screen, and a fresh read of the status on the way back.
  ///
  /// Both header buttons land here: the sync icon says what is outstanding,
  /// and the one thing to do about all of it -- sync now, sign out, look at
  /// the devices -- is on that screen.
  Future<void> _openAccount(BuildContext context, NotesListCubit cubit) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const AccountScreen()));
    await cubit.refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<NotesListCubit, NotesListState>(
      builder: (context, state) {
        final cubit = context.read<NotesListCubit>();

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: NotesSearchBar(
              columnCount: state.columnCount,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SearchScreen()),
              ),
              onToggleColumns: () =>
                  cubit.setColumnCount(state.columnCount == 1 ? 2 : 1),
              onSelectOrder: () async {
                final order = await showSortOrderSheet(
                  context,
                  selected: state.sortOrder,
                );
                if (order != null) cubit.setSortOrder(order);
              },
            ),
            actions: [
              // Beside the account, and opening it: the state it reports is
              // the account's, and everything it names a remedy for is
              // actioned there.
              SyncStatusIcon(onPressed: () => _openAccount(context, cubit)),
              IconButton(
                tooltip: 'Account',
                icon: const Icon(Icons.account_circle_outlined),
                onPressed: () => _openAccount(context, cubit),
              ),
              const SizedBox(width: 4),
            ],
          ),
          drawer: AppDrawer(
            view: state.view,
            labelFilterId: state.labelFilterId,
            labelIndex: state.labelIndex,
            onShowNotes: cubit.showActiveNotes,
            onShowArchive: cubit.showArchivedNotes,
            onShowLabel: cubit.showLabel,
          ),
          body: Column(
            children: [
              // First, because it is the one that explains why nothing is
              // reaching the server; the kit reminder can wait behind it.
              const UpdateRequiredBanner(),
              // Between the two on purpose: it explains less than "this app
              // is too old to sync at all" and more than a reminder to save
              // the recovery kit. It shows nothing while that first banner
              // is up.
              const SystemicHoldBanner(),
              const RecoveryKitBanner(),
              Expanded(
                child: _NotesBody(state: state, cubit: cubit),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton(
            onPressed: () async {
              final note = await cubit.createNote();
              if (!context.mounted) return;
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  // The one place that knows the note is new, and therefore
                  // the only one that can say it may be discarded again.
                  builder: (_) =>
                      NoteEditorScreen(noteId: note.id, justCreated: true),
                ),
              );
              await cubit.refreshStatus();
            },
            child: const Icon(Icons.add),
          ),
        );
      },
    );
  }
}

/// The grid itself, or the empty state that replaces it.
///
/// The grid is rebuilt on the sync status as well as on the notes,
/// because a card says whether its own record is held. The status is one
/// value compared by value, so the five-second republish rebuilds nothing
/// while nothing has moved.
class _NotesBody extends StatelessWidget {
  const _NotesBody({required this.state, required this.cubit});

  final NotesListState state;
  final NotesListCubit cubit;

  @override
  Widget build(BuildContext context) {
    if (state.notes.isEmpty) {
      return Center(
        child: Text(
          state.view == NotesView.active
              ? 'No notes yet'
              : 'Nothing in ${state.viewTitle}',
        ),
      );
    }

    return ValueListenableBuilder<SyncStatus>(
      valueListenable: context.read<SyncModule>().status,
      builder: (context, status, _) {
        final messages = attentionMessagesFor(status);
        return GridView.builder(
          padding: const EdgeInsets.all(12),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: state.columnCount,
            mainAxisExtent: noteCardTileExtent,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemCount: state.notes.length,
          itemBuilder: (context, index) {
            final item = state.notes[index];
            final note = item.note;
            return NoteCard(
              item: item,
              labelIndex: state.labelIndex,
              // A note is its own record, so its id is the record's
              // (`doc/adr/0018-records-on-the-wire.md`). Absent for a note
              // whose only hold is its own editor's, which is not a fault.
              attentionMessage: messages[note.id],
              onTap: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => NoteEditorScreen(noteId: note.id),
                  ),
                );
                await cubit.refreshStatus();
              },
            );
          },
        );
      },
    );
  }
}
