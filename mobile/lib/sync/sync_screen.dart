import 'dart:async';

import 'package:flutter/material.dart';

import '../core/core_bindings.dart';
import '../core/core_client.dart';
import '../core/core_sync.dart';
import '../shared/shared_words.dart';
import 'sync_presence.dart';
import 'sync_words.dart';
import 'widgets/copy_notice_banner.dart';
import 'widgets/pictures_missing_section.dart';
import 'widgets/pictures_owed_section.dart';
import 'widgets/run_covered.dart';
import 'widgets/set_aside_card.dart';

/// What sync is doing, why it cannot if it cannot, and what that costs
/// (ADR-0032 §6). Where the app bar's indicator leads.
///
/// The indicator says the state in a glyph and a sentence; this says the
/// same sentence with room around it — the impact in both directions,
/// when the next pass is; then which notes hold a picture not uploaded
/// yet, and which hold a picture not on this device yet; and then which
/// records are held or could not be applied, with the retry where one
/// can work, and which notes hold a picture the server refused as too
/// large, with the way to them.
///
/// **The two impact sentences are independent**, because either can be
/// the whole story: an empty outbox with no way to pull looks settled
/// and is not, and a full outbox on a working connection is merely busy.
///
/// **It shows records, never note content.** A record is named by its
/// kind and the head of its id; which note that is, is answered on the
/// note's own card. No row type, and no entry naming a note with a
/// refused picture, has a field that could carry a payload
/// (ADR-0024 §9).
///
/// **No storage bar.** No reply carries what the account stores, so what
/// is drawn is the account's state, what a full one costs and how many
/// notes are waiting for room — not a figure this shell would have to
/// invent.
///
/// **Above it all, the copy banner the list draws**, whenever a notice
/// stands. An editor opened from a card here closes back onto this
/// screen when its note is deleted for good elsewhere, and the copy of
/// what was typed is then one tap away here, as on the list.
///
/// The presence is passed in rather than read from the context: this is
/// a pushed route, and the root navigator sits above the widget that
/// publishes it.
class SyncScreen extends StatefulWidget {
  const SyncScreen({
    required this.presence,
    required this.runCovered,
    super.key,
  });

  final SyncPresence presence;

  /// How the host that pushed this screen runs a route over itself; the
  /// copy review goes through it, as it does from the list.
  final RunCovered runCovered;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  @override
  void initState() {
    super.initState();
    widget.presence.addListener(_redraw);
    unawaited(widget.presence.readStatus());
  }

  @override
  void dispose() {
    widget.presence.removeListener(_redraw);
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.presence.status;
    return Scaffold(
      appBar: AppBar(title: const Text('Sync')),
      body: SafeArea(
        child: status == null
            ? const Center(child: CircularProgressIndicator())
            : CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: CopyNoticeBanner(
                      presence: widget.presence,
                      runCovered: widget.runCovered,
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    sliver: SliverToBoxAdapter(
                      child: _Summary(
                        status: status,
                        presence: widget.presence,
                      ),
                    ),
                  ),
                  if (status.notesWithPicturesOwed.isNotEmpty) ...[
                    const _HeadingSliver(picturesWaitingHeading),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      sliver: PicturesOwedSection(
                        noteIds: status.notesWithPicturesOwed,
                        accountState: status.accountState,
                        presence: widget.presence,
                      ),
                    ),
                  ],
                  if (status.notesWithPicturesNotOnDevice.isNotEmpty) ...[
                    const _HeadingSliver(picturesMissingHeading),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      sliver: PicturesMissingSection(
                        noteIds: status.notesWithPicturesNotOnDevice,
                        notStored: status.notesWithPicturesNotStored,
                        trashed: status.trashedNotesWithPicturesNotStored,
                        presence: widget.presence,
                      ),
                    ),
                  ],
                  const _HeadingSliver('What is set aside'),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                    sliver: SetAsideSection(
                      presence: widget.presence,
                      notesWithPicturesTooLarge:
                          status.notesWithPicturesTooLarge,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The state, what it costs in both directions, and when the next pass
/// is — the answer to "why, and what does it mean for me".
class _Summary extends StatelessWidget {
  const _Summary({required this.status, required this.presence});

  final Status status;
  final SyncPresence presence;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final inbound = inboundImpact(status, now);
    final waiting = notesWaitingForRoom(status);
    final pictures = picturesNotOnDevice(status.attachmentsNotOnDevice);
    final failed = picturesFailedFor(status, now);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(sentenceFor(status, now), style: theme.textTheme.titleMedium),
        if (status.accountState == AccountState.full) ...[
          const SizedBox(height: 4),
          const Text(accountFullExplanation),
          if (waiting != null) ...[const SizedBox(height: 4), Text(waiting)],
        ],
        const SizedBox(height: 4),
        Text(lastSyncedFor(status, now), style: theme.textTheme.bodySmall),
        const SizedBox(height: 16),
        Text(outboundImpact(status)),
        const SizedBox(height: 8),
        if (inbound != null) ...[Text(inbound), const SizedBox(height: 8)],
        if (pictures != null) ...[Text(pictures), const SizedBox(height: 8)],
        for (final line in failed) ...[Text(line), const SizedBox(height: 8)],
        Row(
          children: [
            Expanded(child: _NextPass(presence: presence)),
            const SizedBox(width: 8),
            _SyncNowButton(presence: presence, moving: isMoving(status)),
          ],
        ),
      ],
    );
  }
}

/// A section's name, under a rule closing the part above it.
class _HeadingSliver extends StatelessWidget {
  const _HeadingSliver(this.heading);

  final String heading;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    sliver: SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 24),
          Text(heading, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
        ],
      ),
    ),
  );
}

/// How long until the core wants the next pass, counted down where the
/// user can see it (ADR-0032 §7).
///
/// **It ticks here and nowhere else.** The countdown is not a field on
/// the status and not on the presence: a value moving with the clock
/// would rebuild the notes grid behind the app bar once a second.
///
/// The instant is read again each second rather than counted down from
/// a remembered one: the core moves it after every pass, and a countdown
/// that ran past zero and stayed there would be the confident lie this
/// screen exists to stop.
///
/// The second is a one-shot timer re-armed after each read, not a
/// repeating one. Nothing in this slice repeats on a period of its own,
/// and a tick that cannot outlive the read it followed is one that
/// cannot pile up behind a slow answer.
class _NextPass extends StatefulWidget {
  const _NextPass({required this.presence});

  final SyncPresence presence;

  @override
  State<_NextPass> createState() => _NextPassState();
}

class _NextPassState extends State<_NextPass> {
  Timer? _tick;
  int? _at;

  @override
  void initState() {
    super.initState();
    unawaited(_reread());
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _reread() async {
    Schedule? schedule;
    try {
      schedule = await widget.presence.core.schedule();
    } on Object {
      // A schedule that cannot be read leaves the last instant on
      // screen, counting on towards zero, and the next second asks
      // again.
      schedule = null;
    }
    if (!mounted) return;
    final read = schedule;
    if (read != null) setState(() => _at = read.nextPassAt);
    _tick?.cancel();
    _tick = Timer(const Duration(seconds: 1), () => unawaited(_reread()));
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    if (at == null) return const SizedBox.shrink();
    final seconds = DateTime.fromMillisecondsSinceEpoch(
      at,
    ).difference(DateTime.now()).inSeconds;
    return Text(
      seconds <= 0 ? 'Syncing now' : 'Next sync in ${seconds}s',
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

/// Asks for a pass now, spins until the schedule says no record pass is
/// in flight, and says nothing about the outcome.
///
/// What the pass did lands on the status this screen is already showing
/// — a pass that ended refused included, on its status line — so a
/// message would report the same fact twice and be a frame behind it.
/// The exception is a `SyncNow` the core refused as a command, or a core
/// that is gone: nothing else would say those.
///
/// The pass is the clock's, through the presence: a pass may already be
/// in flight when the button is pressed, and the press then waits for
/// that one to end rather than starting a second. It is `SyncNow`, not
/// the schedule's `SyncPass`: on a full account the press reads the
/// account's storage on the pass, so room freed elsewhere is used at
/// once rather than within the minute.
///
/// The press also tries every picture now, in a transfer the clock sends
/// as the press lands. The press's own spinner does not wait for it: the
/// pictures go on after it stops, and the status says how they went.
///
/// **It is busy while something moves, too** — [moving], the rule that
/// pulses the app bar's glyph (ADR-0032's 2026-10-06 revision) — so a
/// person sees the pictures they asked for coming down and is not
/// offered a tap that would only join them. Never because a scheduled
/// pass is in flight: that would flicker once every five seconds.
///
/// **It re-reads nothing.** The clock reports the status through the
/// presence before it hands the pass back, so a read here would ask
/// again for what has already arrived.
class _SyncNowButton extends StatefulWidget {
  const _SyncNowButton({required this.presence, required this.moving});

  final SyncPresence presence;

  /// The status reports activity: `isMoving`, read by the screen on
  /// every status it draws.
  final bool moving;

  @override
  State<_SyncNowButton> createState() => _SyncNowButtonState();
}

class _SyncNowButtonState extends State<_SyncNowButton> {
  var _syncing = false;

  Future<void> _syncNow() async {
    setState(() => _syncing = true);
    String? refusal;
    try {
      await widget.presence.syncNow();
    } on CoreRefused catch (refused) {
      refusal = refusalSentenceFor(refused.failure);
    } on Object {
      refusal = coreIsGone;
    }
    if (!mounted) return;
    setState(() => _syncing = false);
    if (refusal != null) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(refusal)));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_syncing || widget.moving) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return TextButton(
      onPressed: () => unawaited(_syncNow()),
      child: const Text('Sync now'),
    );
  }
}
