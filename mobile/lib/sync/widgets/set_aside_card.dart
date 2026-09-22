import 'dart:async';

import 'package:flutter/material.dart';

// `Card` is Material's here; the core's `Card` is a note's card and
// no surface in this slice draws one.
import '../../core/core_bindings.dart' hide Card;
import '../../core/core_client.dart';
import '../../core/core_sync.dart';
import '../sync_words.dart';

/// The sync screen's last section: every row of this device's that is
/// not being sent, and every version from the account this device could
/// not apply (ADR-0024 §9, ADR-0028 §5).
///
/// Read when the screen opens and again after every retry, because a
/// retry that worked takes its row off the list and a list that still
/// showed it would be claiming the retry did nothing.
///
/// **A list the core will not give is said, not left blank.** Drawing
/// nothing here reads as "nothing is set aside", which is the one answer
/// this section must not give when it does not have it.
class SetAsideSection extends StatefulWidget {
  const SetAsideSection({required this.core, super.key});

  final CoreClient core;

  @override
  State<SetAsideSection> createState() => _SetAsideSectionState();
}

class _SetAsideSectionState extends State<SetAsideSection> {
  var _held = const <HeldRow>[];
  var _quarantined = const <QuarantinedRow>[];
  var _read = false;
  String? _trouble;

  /// Which read is the newest, so an older one answering last is
  /// dropped.
  var _reads = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reread());
  }

  Future<void> _reread() async {
    final read = ++_reads;
    final Reply_HeldRows rows;
    try {
      rows = await widget.core.heldRows();
    } on CoreRefused catch (refused) {
      _say(read, refusalSentenceFor(refused.failure));
      return;
    } on Object {
      _say(read, coreIsGone);
      return;
    }
    if (!mounted || read != _reads) return;
    setState(() {
      _held = rows.held;
      _quarantined = rows.quarantined;
      _trouble = null;
      _read = true;
    });
  }

  /// Why the section has no list, in its own words.
  void _say(int read, String trouble) {
    if (!mounted || read != _reads) return;
    setState(() {
      _trouble = trouble;
      _read = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_read) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final trouble = _trouble;
    if (trouble != null) return _Said(trouble);
    if (_held.isEmpty && _quarantined.isEmpty) {
      return const _Said(nothingIsSetAside);
    }
    return SliverList.builder(
      itemCount: _held.length + _quarantined.length,
      itemBuilder: (context, index) => index < _held.length
          ? HeldRowCard(
              row: _held[index],
              core: widget.core,
              onRetried: _reread,
            )
          : QuarantinedRowCard(row: _quarantined[index - _held.length]),
    );
  }
}

/// The whole section as one sentence: nothing is set aside, or nobody
/// would say what is.
class _Said extends StatelessWidget {
  const _Said(this.sentence);

  final String sentence;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Text(sentence),
    ),
  );
}

/// One row of this device's that is not going out, and the one thing
/// there may be to do about it.
///
/// **Retry is offered only where `can_retry` says it would do
/// something.** A row held behind a quarantined version, or one waiting
/// for a newer writer, clears when the fact behind it does — a button
/// that could not help would look as though it had.
class HeldRowCard extends StatelessWidget {
  const HeldRowCard({
    required this.row,
    required this.core,
    required this.onRetried,
    super.key,
  });

  final HeldRow row;
  final CoreClient core;
  final Future<void> Function() onRetried;

  @override
  Widget build(BuildContext context) {
    return _RowCard(
      title: recordTitleFor(row.recordKind, row.recordId),
      sentence: reasonForHeldRow(row),
      action: row.canRetry
          ? TextButton(
              onPressed: () => unawaited(_retry(context)),
              child: const Text('Retry'),
            )
          : null,
    );
  }

  Future<void> _retry(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    String? said;
    try {
      await core.retryHeld(row.recordId);
      said = 'This record goes out again with the next sync.';
    } on CoreRefused catch (refused) {
      said = refusalSentenceFor(refused.failure);
    } on Object {
      said = coreIsGone;
    }
    await onRetried();
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }
}

/// One version from the account this device could not apply. There is
/// nothing to retry: what releases it is the app version, the key or the
/// earlier version it is waiting for.
class QuarantinedRowCard extends StatelessWidget {
  const QuarantinedRowCard({required this.row, super.key});

  final QuarantinedRow row;

  @override
  Widget build(BuildContext context) => _RowCard(
    title: recordTitleFor(row.recordKind, row.recordId),
    sentence: reasonForQuarantinedRow(row),
    action: null,
  );
}

class _RowCard extends StatelessWidget {
  const _RowCard({
    required this.title,
    required this.sentence,
    required this.action,
  });

  final String title;
  final String sentence;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(sentence),
            if (action != null)
              Align(alignment: Alignment.centerRight, child: action),
          ],
        ),
      ),
    );
  }
}
