import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../note_editor/note_editor_screen.dart';
import 'notes_list_cubit.dart';
import 'notes_list_state.dart';
import 'widgets/note_card.dart';

class NotesListScreen extends StatelessWidget {
  const NotesListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notes'),
        actions: [
          BlocBuilder<NotesListCubit, NotesListState>(
            buildWhen: (previous, current) =>
                previous.pendingSyncCount != current.pendingSyncCount,
            builder: (context, state) {
              return IconButton(
                tooltip: state.pendingSyncCount == 0
                    ? 'Sync now'
                    : 'Sync now (${state.pendingSyncCount} pending)',
                onPressed: () => context.read<NotesListCubit>().syncNow(),
                icon: Badge(
                  isLabelVisible: state.pendingSyncCount > 0,
                  label: Text('${state.pendingSyncCount}'),
                  child: const Icon(Icons.sync),
                ),
              );
            },
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: BlocBuilder<NotesListCubit, NotesListState>(
            buildWhen: (previous, current) =>
                previous.showArchived != current.showArchived,
            builder: (context, state) {
              return SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Active')),
                  ButtonSegment(value: true, label: Text('Archived')),
                ],
                selected: {state.showArchived},
                onSelectionChanged: (selection) {
                  final cubit = context.read<NotesListCubit>();
                  if (selection.contains(true)) {
                    cubit.showArchivedNotes();
                  } else {
                    cubit.showActiveNotes();
                  }
                },
              );
            },
          ),
        ),
      ),
      body: BlocBuilder<NotesListCubit, NotesListState>(
        buildWhen: (previous, current) => previous.notes != current.notes,
        builder: (context, state) {
          if (state.notes.isEmpty) {
            return const Center(child: Text('No notes yet'));
          }
          return GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 320,
              mainAxisExtent: 220,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: state.notes.length,
            itemBuilder: (context, index) {
              final note = state.notes[index];
              final cubit = context.read<NotesListCubit>();
              return NoteCard(
                note: note,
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
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          final cubit = context.read<NotesListCubit>();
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
  }
}
