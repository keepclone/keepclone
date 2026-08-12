import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../auth/presentation/account_screen.dart';
import '../../../auth/presentation/recovery_kit_banner.dart';
import '../../../sync/presentation/update_required_banner.dart';
import '../note_editor/note_editor_screen.dart';
import '../search/search_screen.dart';
import 'notes_list_cubit.dart';
import 'notes_list_state.dart';
import 'widgets/app_drawer.dart';
import 'widgets/note_card.dart';
import 'widgets/notes_search_bar.dart';
import 'widgets/sort_order_sheet.dart';

class NotesListScreen extends StatefulWidget {
  const NotesListScreen({super.key});

  @override
  State<NotesListScreen> createState() => _NotesListScreenState();
}

class _NotesListScreenState extends State<NotesListScreen> {
  StreamSubscription<String>? _conflictCopies;

  /// Says a conflict copy was kept, and offers to open it.
  ///
  /// A notice and never a modal: keep-both is automatic and already durable,
  /// so there is nothing to decide and nothing to interrupt
  /// (`doc/adr/0027-fork-detection-and-resolution.md`). Missing it costs
  /// nothing either — the copy is in the list, titled as one.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _conflictCopies ??= context.read<NotesListCubit>().conflictCopies.listen(
      _announceConflictCopy,
    );
  }

  void _announceConflictCopy(String noteId) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'This note was edited in two places. Both versions were kept.',
        ),
        action: SnackBarAction(
          label: 'Open copy',
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => NoteEditorScreen(noteId: noteId),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_conflictCopies?.cancel());
    super.dispose();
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
              IconButton(
                tooltip: state.pendingSyncCount == 0
                    ? 'Account'
                    : 'Account (${state.pendingSyncCount} unsynced)',
                // The pending count rides on the account icon so it stays
                // glanceable after the sync button left the header.
                icon: Badge(
                  isLabelVisible: state.pendingSyncCount > 0,
                  label: Text('${state.pendingSyncCount}'),
                  child: const Icon(Icons.account_circle_outlined),
                ),
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AccountScreen(),
                    ),
                  );
                  await cubit.refreshPendingCount();
                },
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
                  builder: (_) => NoteEditorScreen(noteId: note.id),
                ),
              );
              await cubit.refreshPendingCount();
            },
            child: const Icon(Icons.add),
          ),
        );
      },
    );
  }
}

/// The grid itself, or the empty state that replaces it.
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

    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: state.columnCount,
        mainAxisExtent: 220,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: state.notes.length,
      itemBuilder: (context, index) {
        final note = state.notes[index];
        return NoteCard(
          note: note,
          labelIndex: state.labelIndex,
          onTap: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => NoteEditorScreen(noteId: note.id),
              ),
            );
            await cubit.refreshPendingCount();
          },
          onTogglePinned: () => cubit.togglePinned(note.id),
          onToggleArchived: () => cubit.toggleArchived(note.id),
        );
      },
    );
  }
}
