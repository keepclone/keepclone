import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../auth/presentation/account_screen.dart';
import '../../../auth/presentation/recovery_kit_banner.dart';
import '../note_editor/note_editor_screen.dart';
import '../search/search_screen.dart';
import 'notes_list_cubit.dart';
import 'notes_list_state.dart';
import 'widgets/app_drawer.dart';
import 'widgets/note_card.dart';
import 'widgets/notes_search_bar.dart';
import 'widgets/sort_order_sheet.dart';

class NotesListScreen extends StatelessWidget {
  const NotesListScreen({super.key});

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
