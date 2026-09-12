import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/blob_reclaim.dart';
import '../domain/record_attention.dart';
import '../domain/record_kind.dart';
import '../domain/sync_status.dart';
import '../sync_module.dart';
import 'record_attention_text.dart';
import 'sync_status_text.dart';

/// What sync is doing, why it cannot if it cannot, and what that costs
/// (`doc/adr/0032-what-the-app-says-about-sync.md` §6).
///
/// Where the app bar icon leads. The icon says the state in a glyph and a
/// sentence; this says the same sentence with room around it — the impact in
/// both directions, when the next attempt is, and then which records are held
/// or unreadable, with the retry where one can work
/// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §9,
/// `doc/adr/0028-outbox-gate.md` §5).
///
/// **The two impact sentences are independent**, because either can be the
/// whole story: an empty outbox with no way to pull looks settled and is
/// not, and a full outbox on a healthy connection is merely busy.
///
/// **It reads the status and loads nothing.** The rows ride on `SyncStatus`,
/// so this screen and the icon are one fact rendered twice rather than two
/// reads that can disagree — which is the defect `F001` removed one layer
/// down. Two things it reads elsewhere, and each for its own reason: the next
/// attempt moves with the clock and therefore cannot be a field on a value
/// compared by value (`SyncModule.nextAttemptAt`), and the last reclaim is not
/// one of the two axes ADR-0032 fixes (`SyncModule.lastReclaim`).
///
/// **It shows records, never note content.** A record is named by its kind
/// and the head of its id; which note that is, is answered by the marker on
/// the note's own card. Neither reportable type has a field that could
/// carry a payload, and that is what makes the detail safe to copy.
class SyncScreen extends StatelessWidget {
  const SyncScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sync')),
      body: ValueListenableBuilder<SyncStatus>(
        valueListenable: context.read<SyncModule>().status,
        builder: (context, status, _) {
          final records = recordsNeedingAttention(status);
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverToBoxAdapter(child: _Summary(status: status)),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                sliver: records.isEmpty
                    ? const SliverToBoxAdapter(child: _NothingIsSetAside())
                    : SliverList.builder(
                        itemCount: records.length,
                        itemBuilder: (context, index) =>
                            _RecordCard(record: records[index]),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The state, what it costs in both directions, and when the next attempt
/// is — the answer to "why, and what does it mean for me".
class _Summary extends StatelessWidget {
  const _Summary({required this.status});

  final SyncStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final inbound = inboundImpact(status, now);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(sentenceFor(status, now), style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(lastSyncedFor(status, now), style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
        Text(outboundImpact(status)),
        if (inbound != null) ...[const SizedBox(height: 8), Text(inbound)],
        const SizedBox(height: 8),
        const Row(
          children: [
            Expanded(child: _NextAttempt()),
            SizedBox(width: 8),
            _SyncNowButton(),
          ],
        ),
        const Divider(height: 24),
        const _Reclaim(),
        const Divider(height: 24),
        Text('What is set aside', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// How long until the loop tries again, counted down where the user can see
/// it (`doc/adr/0032-what-the-app-says-about-sync.md` §7).
///
/// It ticks here and nowhere else. The app bar reads a status that is
/// republished on outcomes; a countdown there would republish it once a
/// second and rebuild the notes grid behind it.
///
/// **Nothing ticks when there is nothing to count down to.** With no session
/// the loop is not running, `nextAttemptAt` is null and no timer is started.
///
/// trap: a widget test that gives the harness a session starts that loop,
/// and this then schedules a frame every second — which `pumpAndSettle`
/// waits out until it times out. Such a test has to `pump` a fixed duration.
class _NextAttempt extends StatefulWidget {
  const _NextAttempt();

  @override
  State<_NextAttempt> createState() => _NextAttemptState();
}

class _NextAttemptState extends State<_NextAttempt> {
  Timer? _tick;
  DateTime? _at;

  @override
  void initState() {
    super.initState();
    _at = context.read<SyncModule>().nextAttemptAt;
    if (_at == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _reread());
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// The instant is read again each second rather than counted down from a
  /// remembered one: the loop moves it on every tick, and a countdown that
  /// ran past zero and stayed there would be the confident lie this screen
  /// exists to stop.
  void _reread() {
    final at = context.read<SyncModule>().nextAttemptAt;
    if (at == null) {
      _tick?.cancel();
      _tick = null;
    }
    setState(() => _at = at);
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    if (at == null) return const SizedBox.shrink();
    final seconds = at.difference(DateTime.now()).inSeconds;
    return Text(
      seconds <= 0 ? 'Trying again now' : 'Next attempt in ${seconds}s',
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

/// Asks for a flush now, and says nothing about the answer.
///
/// What the attempt did lands on the status this screen is already showing,
/// so a snackbar would report the same fact twice and be behind it by a
/// frame.
class _SyncNowButton extends StatefulWidget {
  const _SyncNowButton();

  @override
  State<_SyncNowButton> createState() => _SyncNowButtonState();
}

class _SyncNowButtonState extends State<_SyncNowButton> {
  bool _syncing = false;

  Future<void> _syncNow() async {
    final sync = context.read<SyncModule>();
    setState(() => _syncing = true);
    await sync.syncNow();
    if (!mounted) return;
    setState(() => _syncing = false);
    await sync.refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    if (_syncing) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return TextButton(onPressed: _syncNow, child: const Text('Sync now'));
  }
}

/// What this device last freed from the account's blob store, and a control
/// that does it now.
///
/// **Not derived from `SyncStatus`**, which everything else on this screen is:
/// ADR-0032 fixes that value as the two axes plus what falls out of them, and
/// when this device last tidied up is neither. So this is the one row with a
/// listenable of its own (`SyncModule.lastReclaim`).
class _Reclaim extends StatelessWidget {
  const _Reclaim();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<BlobReclaim?>(
      valueListenable: context.read<SyncModule>().lastReclaim,
      builder: (context, reclaim, _) => Row(
        children: [
          Expanded(
            child: Text(
              reclaimedFor(reclaim, DateTime.now()),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 8),
          const _ReclaimNowButton(),
        ],
      ),
    );
  }
}

/// Asks for a sweep now, and says nothing about the answer.
///
/// What it achieved lands on the line beside it, for the reason `Sync now`
/// reports nothing either. It arms the sweep and asks for a flush — the rails
/// it has to satisfy are facts of a flush, so this is the press getting a
/// sweep that can actually propose something
/// (`SyncModule.reclaimNow`).
class _ReclaimNowButton extends StatefulWidget {
  const _ReclaimNowButton();

  @override
  State<_ReclaimNowButton> createState() => _ReclaimNowButtonState();
}

class _ReclaimNowButtonState extends State<_ReclaimNowButton> {
  bool _reclaiming = false;

  Future<void> _reclaimNow() async {
    final sync = context.read<SyncModule>();
    setState(() => _reclaiming = true);
    await sync.reclaimNow();
    if (!mounted) return;
    setState(() => _reclaiming = false);
    await sync.refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    if (_reclaiming) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return TextButton(onPressed: _reclaimNow, child: const Text('Reclaim now'));
  }
}

/// The settled state of the last section, said in full rather than as an
/// empty list.
///
/// It answers for the records only. What the outbox owes and what this
/// device may not have seen are two sentences above it, so this one no
/// longer has to claim that everything typed has reached the server —
/// which it could not know.
class _NothingIsSetAside extends StatelessWidget {
  const _NothingIsSetAside();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Text(
        'No record is held, and none arrived that could not be read.',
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
