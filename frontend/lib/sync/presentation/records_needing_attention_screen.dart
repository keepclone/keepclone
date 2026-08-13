import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/record_attention.dart';
import '../domain/record_kind.dart';
import '../domain/sync_status.dart';
import '../sync_module.dart';
import 'record_attention_text.dart';

/// Which records are held or quarantined, why, and what clears them.
///
/// Where the ambient status leads. The app bar icon says whether anything
/// is outstanding and how loudly; this says *which record*, offers the
/// retry where one can work, and carries the sanitized detail beside it
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9,
/// `doc/adr/0028-outbox-gate.md` §5).
///
/// **It reads the status and loads nothing.** The rows ride on
/// `SyncStatus`, so this screen and the icon are one fact rendered twice
/// rather than two reads that can disagree — which is the defect `F001`
/// removed one layer down.
///
/// **It shows records, never note content.** A record is named by its kind
/// and the head of its id; which note that is, is answered by the marker on
/// the note's own card. Neither reportable type has a field that could
/// carry a payload, and that is what makes the detail safe to copy.
class RecordsNeedingAttentionScreen extends StatelessWidget {
  const RecordsNeedingAttentionScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('What is held')),
      body: ValueListenableBuilder<SyncStatus>(
        valueListenable: context.read<SyncModule>().status,
        builder: (context, status, _) {
          final records = recordsNeedingAttention(status);
          if (records.isEmpty) return const _NothingIsHeld();
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: records.length,
            itemBuilder: (context, index) =>
                _RecordCard(record: records[index]),
          );
        },
      ),
    );
  }
}

/// The settled state, said in full rather than as an empty list.
///
/// "Nothing is held" alone would read as a screen that failed to load, and
/// the second sentence is the one the user actually wants: their typing got
/// there.
class _NothingIsHeld extends StatelessWidget {
  const _NothingIsHeld();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Nothing is held. Everything this device has typed has reached the '
          'server.',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

/// One record: what is held about it, and what can be done.
class _RecordCard extends StatelessWidget {
  const _RecordCard({required this.record});

  final RecordAttention record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_titleFor(record), style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final row in record.held) Text(reasonForRow(row)),
            for (final version in record.quarantined)
              Text(reasonForVersion(version)),
            if (record.isSuperseded)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  supersededSentence,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            const SizedBox(height: 4),
            _RecordActions(record: record),
          ],
        ),
      ),
    );
  }

  /// The kind and the head of the record's id.
  ///
  /// Enough to tell two held records apart and to match one against a
  /// report, and never a title: a record id is not content, and a note's
  /// own card is where "which note is this" is answered.
  String _titleFor(RecordAttention record) {
    final id = record.recordId;
    final head = id.length <= 8 ? id : id.substring(0, 8);
    return '${kindLabelFor(record.kind)} · $head';
  }
}

/// Retry where it can work, and the detail always.
class _RecordActions extends StatelessWidget {
  const _RecordActions({required this.record});

  final RecordAttention record;

  @override
  Widget build(BuildContext context) {
    final kind = record.kind;
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        TextButton(
          onPressed: () => _copyDetail(context),
          child: const Text('Copy detail'),
        ),
        if (record.canRetry && kind != null)
          TextButton(
            onPressed: () => _retry(context, kind),
            child: const Text('Retry'),
          ),
      ],
    );
  }

  /// Drops what the record still owes and marks it dirty, so the next flush
  /// assembles it again from the domain tables
  /// (`doc/adr/0028-outbox-gate.md` §5).
  Future<void> _retry(BuildContext context, RecordKind kind) async {
    final messenger = ScaffoldMessenger.of(context);
    final sync = context.read<SyncModule>();
    await sync.retryHeldRecord(record.recordId, kind);
    // Now rather than at the next tick: this screen is what the user is
    // looking at, and the row it named has just gone.
    await sync.refreshStatus();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('This record goes out again with the next sync.'),
      ),
    );
  }

  Future<void> _copyDetail(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final detail = reportTextFor(record);
    await Clipboard.setData(ClipboardData(text: detail));
    messenger.showSnackBar(
      const SnackBar(content: Text('Detail copied, without any note text.')),
    );
  }
}
