import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/account_storage.dart';
import '../domain/record_attention.dart';
import '../domain/record_gateway.dart';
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
/// **It reads the status for everything the icon also says.** The rows ride
/// on `SyncStatus`, so this screen and the icon are one fact rendered twice
/// rather than two reads that can disagree — which is the defect `F001`
/// removed one layer down. Three things it reads elsewhere, for one reason:
/// each moves too often to be a field on a value compared by value. The next
/// attempt moves with the clock (`SyncModule.nextAttemptAt`), how many
/// pictures are not on this device yet falls once per picture a transfer
/// pass keeps (`SyncModule.attachmentsNotOnDevice`,
/// `doc/adr/0014-attachments-as-content-addressed-blobs.md` §8), and what the
/// account stores moves with every write on it.
///
/// **It shows records, never note content.** A record is named by its kind
/// and the head of its id; which note that is, is answered by the marker on
/// the note's own card. Neither reportable type has a field that could
/// carry a payload, and that is what makes the detail safe to copy.
///
/// **What the account stores is read when it opens**, and shown under the
/// state: used of its limit over a bar, or used alone when nothing bounds
/// it (`SyncModule.accountStorage`). A record holding a picture the server
/// refused as too large gets a card beside the held ones, which opens the
/// record: the picture's remedy is Delete, and Delete is there.
class SyncScreen extends StatelessWidget {
  const SyncScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sync')),
      body: ValueListenableBuilder<SyncStatus>(
        valueListenable: context.read<SyncModule>().status,
        builder: (context, status, _) {
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverToBoxAdapter(child: _Summary(status: status)),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                sliver: _SetAside(records: recordsNeedingAttention(status)),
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
        if (status.accountFull) ...[
          const SizedBox(height: 4),
          const Text(accountFullExplanation),
        ],
        const SizedBox(height: 4),
        Text(lastSyncedFor(status, now), style: theme.textTheme.bodySmall),
        _StorageUsed(full: status.accountFull),
        const SizedBox(height: 16),
        Text(outboundImpact(status)),
        if (inbound != null) ...[const SizedBox(height: 8), Text(inbound)],
        const _PicturesNotOnDevice(),
        const SizedBox(height: 8),
        const Row(
          children: [
            Expanded(child: _NextAttempt()),
            SizedBox(width: 8),
            _SyncNowButton(),
          ],
        ),
        const Divider(height: 24),
        Text('What is set aside', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// What the account stores, against its limit when it has one, read once
/// when the screen opens.
///
/// A bar only when there is a limit to measure against, in the error colour
/// while the account is full. Nothing before the first read comes back, and
/// nothing with no session: a figure this device has not read is not one
/// to show.
class _StorageUsed extends StatefulWidget {
  const _StorageUsed({required this.full});

  final bool full;

  @override
  State<_StorageUsed> createState() => _StorageUsedState();
}

class _StorageUsedState extends State<_StorageUsed> {
  @override
  void initState() {
    super.initState();
    unawaited(context.read<SyncModule>().readAccountStorage());
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AccountStorageFigure?>(
      valueListenable: context.read<SyncModule>().accountStorage,
      builder: (context, figure, _) {
        if (figure == null) return const SizedBox.shrink();
        return _StorageFigure(figure: figure, full: widget.full);
      },
    );
  }
}

class _StorageFigure extends StatelessWidget {
  const _StorageFigure({required this.figure, required this.full});

  final AccountStorageFigure figure;
  final bool full;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final fraction = storageFractionFor(figure);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(storageUsedFor(figure)),
          if (fraction != null) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: fraction,
              color: full ? colours.error : colours.primary,
              semanticsLabel: 'Storage used',
            ),
          ],
        ],
      ),
    );
  }
}

/// How many pictures are not on this device yet, while there are any, and
/// falling as they arrive.
///
/// Its own listenable and not a field on the status, for the reason the
/// next attempt is: it moves once per picture. Says nothing with no session
/// and on a build that does not keep every attachment, where nothing counts.
class _PicturesNotOnDevice extends StatelessWidget {
  const _PicturesNotOnDevice();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int?>(
      valueListenable: context.read<SyncModule>().attachmentsNotOnDevice,
      builder: (context, count, _) {
        final sentence = picturesNotOnDevice(count);
        if (sentence == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(sentence),
        );
      },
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

/// The last section: every record held or unreadable, then every record
/// holding a picture the server refused as too large.
///
/// **The second list is read, not carried on the status.** A refusal is
/// about a blob, and a transfer never changes what the status says
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7), so it is
/// read again whenever the set of refused pictures changes.
class _SetAside extends StatefulWidget {
  const _SetAside({required this.records});

  final List<RecordAttention> records;

  @override
  State<_SetAside> createState() => _SetAsideState();
}

class _SetAsideState extends State<_SetAside> {
  late final SyncModule _sync;
  List<RecordNamingBlobs> _tooLarge = const [];

  /// Which read is the newest, so an older one answering last is dropped.
  int _reads = 0;

  @override
  void initState() {
    super.initState();
    _sync = context.read<SyncModule>();
    _sync.tooLargeUploads.addListener(_readTooLarge);
    _readTooLarge();
  }

  @override
  void dispose() {
    _sync.tooLargeUploads.removeListener(_readTooLarge);
    super.dispose();
  }

  void _readTooLarge() => unawaited(_reread(++_reads));

  Future<void> _reread(int read) async {
    final tooLarge = await _sync.recordsHoldingTooLargeUploads();
    if (!mounted || read != _reads) return;
    setState(() => _tooLarge = tooLarge);
  }

  @override
  Widget build(BuildContext context) {
    final records = widget.records;
    final tooLarge = _tooLarge;
    if (records.isEmpty && tooLarge.isEmpty) {
      return const SliverToBoxAdapter(child: _NothingIsSetAside());
    }
    return SliverList.builder(
      itemCount: records.length + tooLarge.length,
      itemBuilder: (context, index) => index < records.length
          ? _RecordCard(record: records[index])
          : _TooLargeCard(naming: tooLarge[index - records.length]),
    );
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
            Text(
              _titleFor(record.kind, record.recordId),
              style: theme.textTheme.titleMedium,
            ),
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
}

/// The kind and the head of the record's id.
///
/// Enough to tell two held records apart and to match one against a report,
/// and never a title: a record id is not content, and a note's own card is
/// where "which note is this" is answered.
String _titleFor(RecordKind? kind, String recordId) {
  final head = recordId.length <= 8 ? recordId : recordId.substring(0, 8);
  return '${kindLabelFor(kind)} · $head';
}

/// One record holding pictures the server refused as too large, and the way
/// to it.
///
/// Opening the record rather than deleting from here: which picture it is
/// is seen on the record, where the tile wears the mark and its viewer asks
/// before it deletes.
class _TooLargeCard extends StatelessWidget {
  const _TooLargeCard({required this.naming});

  final RecordNamingBlobs naming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = kindLabelFor(naming.kind);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _titleFor(naming.kind, naming.recordId),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(tooLargeSentenceFor(naming.addresses.length)),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => context.read<SyncModule>().openRecord(
                    context,
                    naming.kind,
                    naming.recordId,
                  ),
                  child: Text('Open ${label.toLowerCase()}'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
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
