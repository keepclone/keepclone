import 'dart:convert';

import '../../core/transactor.dart';
import '../data/snapshot_queue.dart';
import 'deleted_record.dart';
import 'fork_outcome.dart';
import 'payload_format.dart';
import 'record_fetch.dart';
import 'record_handler.dart';
import 'record_kind.dart';
import 'record_payload.dart';
import 'sync_severity.dart';
import 'unreadable_record.dart';

/// One record naming blobs: which it is, of what kind, and which of the
/// addresses asked about it names ([RecordGateway.recordsNamingAmong]).
typedef RecordNamingBlobs = ({
  RecordKind kind,
  String recordId,
  Set<String> addresses,
});

/// The one crossing between every feature and the wire
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// It holds the registry and carries records in both directions. Inbound,
/// [receive] reads the kind out of the payload and hands the record to the
/// handler registered for it. Outbound, a service calls [markDirty] inside
/// the transaction that wrote the change, and the payload is assembled later,
/// when the edits stop -- which is what coalesces a burst of edits into one
/// record (`doc/adr/0016-snapshot-cadence-and-retention.md`).
///
/// The sync layer knows how to get bytes on and off the wire, which
/// [RecordKind] a payload declares, and which handler is registered for it.
/// It knows nothing else about any domain.
class RecordGateway {
  /// Builds the gateway over the queue that carries its records out, and
  /// tells that queue how to assemble one.
  ///
  /// **That tie is the knot in this wiring, and it is made here on purpose.**
  /// The two need each other -- the gateway marks a record dirty, the queue
  /// asks back for the payload when the quiet ends -- so one of them has to
  /// exist first, and a queue left half-wired would fail at the first flush
  /// rather than at startup. A queue outlives the widget tree, so a rebuilt
  /// app replaces the gateway carrying it.
  RecordGateway(this._queue, {required Transactor transactor})
    : _transactor = transactor {
    _queue.assembleWith(_assembleRecord);
  }

  final SnapshotQueue _queue;
  final Transactor _transactor;
  final Map<RecordKind, RecordHandler> _handlers = {};

  /// Claims [handler]'s kind for it.
  ///
  /// Throws [StateError] when that kind already has a handler: a second
  /// registration is a wiring mistake, and overwriting silently would leave
  /// the losing feature's records applied by somebody else's code.
  void register(RecordHandler handler) {
    if (_handlers.containsKey(handler.kind)) {
      throw StateError(
        '${handler.kind.wireName} records already have a handler; one kind is '
        'owned by exactly one feature',
      );
    }
    _handlers[handler.kind] = handler;
    handler.setGateway(this);
  }

  /// Fails unless every kind can cross in both directions.
  ///
  /// Two things, because the `switch` this replaced gave both of them free
  /// and a registry gives neither: every kind has a handler, and every
  /// handler has a binding. A handler registered and never bound would
  /// otherwise fail at the first record of its kind -- on a user's device,
  /// long after the run that broke it.
  ///
  /// Called by the composition root once the modules are built.
  void requireComposed() {
    for (final kind in RecordKind.values) {
      final handler = _handlers[kind];
      if (handler == null) {
        throw StateError(
          'no feature registered a handler for ${kind.wireName} records',
        );
      }
      if (!handler.isBound) {
        throw StateError(
          'the handler for ${kind.wireName} records is registered but no '
          'service bound how it is applied and assembled',
        );
      }
    }
    _requireOneEntryPoint();
  }

  /// One record's address is derived and the rest are inside it, which is
  /// what makes a device that has only just enrolled able to start at all
  /// (`doc/adr/0018-records-on-the-wire.md`). Two entry points would leave
  /// the order between them undefined; none would leave nothing to start
  /// from.
  void _requireOneEntryPoint() {
    final entryPoints = _handlers.values
        .where(
          (handler) => handler.fetchedWhen == RecordFetch.accountEntryPoint,
        )
        .map((handler) => handler.kind.wireName)
        .toList();
    if (entryPoints.length == 1) return;
    throw StateError(
      'exactly one kind is the account entry point, and ${entryPoints.length} '
      'claim it: $entryPoints',
    );
  }

  /// Whether the account keeps only the newest version of [kind].
  bool keepsOnlyNewestVersion(RecordKind kind) =>
      _handlerFor(kind).keepsOnlyNewestVersion;

  /// What a hold on [kind] costs the account.
  ///
  /// Asked of the registry for the reason [supportedGeneration] is: the
  /// answer is the domain's, and sync only routes the question
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6).
  SyncSeverity severityOf(RecordKind kind) => _handlerFor(kind).holdSeverity;

  /// The newest payload generation [kind]'s decoders were written for.
  ///
  /// The `M` of the ladder, per kind because the decoders are per kind
  /// (`doc/adr/0026-payload-format-versioning.md` §5). Asked of the registry
  /// rather than answered in sync, which knows no decoder.
  int supportedGeneration(RecordKind kind) =>
      _handlerFor(kind).supportedGeneration;

  /// Which rung [payload] lands on for the build reading it.
  ///
  /// The generic half of the ladder is the comparison, which lives once in
  /// [PayloadFormat.rungFor]; the per-kind half is which generation the
  /// domain's decoders were written for. This is where the two meet, and it
  /// is the only place either is consulted.
  ReaderRung rungFor(RecordPayload payload) =>
      payload.format.rungFor(supportedGeneration(payload.kind));

  /// The fields of [payload] the domain that owns its kind does not
  /// understand.
  ///
  /// What the round-trip rule carries: a reader on the edit rung preserves
  /// a newer writer's additions through read → edit → write, so that a mixed
  /// fleet keeps editing across additive changes without a version bump
  /// (`doc/adr/0026-payload-format-versioning.md` §3).
  ///
  /// Sync's own envelope is never carried. It is rewritten on every
  /// assembly, and a stale copy of it riding along inside a payload is
  /// exactly the misread the stamp exists to prevent.
  Map<String, Object?> unknownFieldsIn(RecordPayload payload) {
    final known = _handlerFor(payload.kind).payloadFields;
    return {
      for (final field in payload.json.keys)
        if (!known.contains(field) && !envelopeKeys.contains(field))
          field: payload.json[field],
    };
  }

  /// Every address this device knows for the records fetched at [fetch].
  ///
  /// Skips what the account has not written yet, so a device with no label
  /// set asks for nothing rather than for null. The *order* between two of
  /// these is the caller's; see `BeforeFirstPull`.
  Future<List<String>> addressesFor(RecordFetch fetch) async {
    final addresses = <String>[];
    for (final handler in _handlers.values) {
      if (handler.fetchedWhen != fetch) continue;
      final address = await handler.knownAddress();
      if (address == null) continue;
      addresses.add(address);
    }
    return addresses;
  }

  /// Applies one record another device pushed, and says what it turned out
  /// to be.
  ///
  /// The kind comes out of the payload, because nothing on the row says what
  /// it is (`doc/adr/0018-records-on-the-wire.md`). The whole apply is one
  /// transaction, so a record either lands or does not
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`) -- including
  /// anything the handler does about its own addressing, which is the one
  /// place applying a record may queue one.
  ///
  /// Throws [UnreadableRecord] for a payload this build cannot read -- one
  /// that is not a record object, names a kind added by a later release,
  /// does not declare its format, was written in a generation this build is
  /// not cleared to display, or holds something its own domain cannot parse.
  /// The caller holds that record rather than skipping it
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`). Anything else
  /// out of an apply is a failing device and propagates.
  ///
  /// **The ladder is checked before the domain is asked anything**, because
  /// the rung is what says whether asking is safe
  /// (`doc/adr/0026-payload-format-versioning.md`). The three rungs that
  /// apply all apply here; what separates them shows up later, on the way
  /// out, where a read-only record's queued rows are held back and an edited
  /// one carries the writer's unknown fields with it.
  Future<RecordPayload> receive(
    String recordId,
    String contentJson, {
    String? supersedes,
  }) async {
    final payload = RecordPayload.decode(contentJson);
    if (rungFor(payload) == ReaderRung.hold) {
      throw UnreadableRecord(newerPayloadGeneration, kind: payload.kind);
    }
    final handler = _handlerFor(payload.kind);

    if (await handler.heldInstead(
      recordId,
      payload.json,
      supersedes: supersedes,
    )) {
      return payload;
    }

    // **Before the apply, and outside its transaction.** A snapshot is
    // assembled from the domain tables when the edits stop, so between a
    // change and its flush the edit exists only in those tables -- and
    // applying over them would destroy it where no outbox rule could ever
    // see it, because there is no queued row yet
    // (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). Taking the
    // snapshot first turns it into a row the fork rule can resolve. Outside,
    // because the flush opens a transaction of its own.
    await _queue.flush(recordId);

    await _transactor.run(() async {
      // Only the entry point can move another record's address, because it
      // is the record the other addresses live inside
      // (`doc/adr/0018-records-on-the-wire.md`). Every other kind skips the
      // reads on one comparison.
      final carriesAddresses =
          handler.fetchedWhen == RecordFetch.accountEntryPoint;
      final before = carriesAddresses
          ? await _knownAddresses()
          : const <RecordKind, String>{};

      await handler.applyRecord(recordId, payload.json);
      await _reportMovedAddresses(before);
    });

    return payload;
  }

  /// Hands a queued row the account has moved past to the feature that owns
  /// its kind, and says what that feature did with it.
  ///
  /// The detection is uniform and lives in the sync layer -- a parent that is
  /// no longer the head is the same fact whatever the record holds -- while
  /// the *resolution* is per kind and lives in the domain, because what a
  /// fork costs is exactly what sync does not know
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// The caller runs this inside the transaction that drops the row, so a
  /// process ending between the two cannot lose an edit that nothing has
  /// taken over.
  Future<ForkOutcome> resolveFork(String recordId, String contentJson) async {
    final payload = RecordPayload.decode(contentJson);
    return _handlerFor(payload.kind).resolveFork(recordId, payload.json);
  }

  /// The forked [contentJson] as the feature that owns its kind wants
  /// [resolveFork] to be handed it.
  ///
  /// Asked before the transaction that resolves the fork, never inside it:
  /// what a domain does here may take long enough to hold the database
  /// (`RecordHandler.prepareFork`). A kind with nothing to prepare gets its
  /// payload back unchanged, byte for byte.
  Future<String> prepareFork(String recordId, String contentJson) async {
    final payload = RecordPayload.decode(contentJson);
    final prepared = await _handlerFor(
      payload.kind,
    ).prepareFork(recordId, payload.json);
    if (identical(prepared, payload.json)) return contentJson;
    return jsonEncode(prepared);
  }

  /// Hands the [kind] records the account has deleted to the feature that
  /// owns them, and says which of them may now go.
  ///
  /// The split is the one [resolveFork] makes: sync establishes the fact — a
  /// complete re-read of the log did not mention these records — and the
  /// domain decides what that costs. A note goes, and an undelivered edit for
  /// one becomes a note of its own rather than being lost or pushed back
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  ///
  /// [kind] comes from the record's head rather than from a payload, for the
  /// reason `SyncModule.retryHeldRecord` takes one: what is being resolved
  /// may have no payload at all, and sync does not decide which feature owns
  /// a record (`doc/adr/0023-records-route-to-their-domain.md`).
  Future<List<String>> resolveDeleted(
    RecordKind kind,
    List<DeletedRecord> deleted,
  ) => _handlerFor(kind).resolveDeleted(deleted);

  /// The [kind] records the account has deleted, as the feature that owns
  /// them wants [resolveDeleted] to be handed them.
  ///
  /// Asked before the transaction that resolves them, for the reason
  /// [prepareFork] is (`RecordHandler.prepareDeleted`).
  Future<List<DeletedRecord>> prepareDeleted(
    RecordKind kind,
    List<DeletedRecord> deleted,
  ) => _handlerFor(kind).prepareDeleted(deleted);

  /// Says the record [kind] holds for [subject] has changed and is owed to
  /// the account.
  ///
  /// A trigger and never a payload: what goes out is assembled when the edits
  /// stop, so a burst of them coalesces into one record and a process that
  /// dies in between still owes the record at its next launch
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  ///
  /// Must be called inside the transaction that wrote the change. A change
  /// saved on this device and owed to nobody is the failure that rule exists
  /// for, and it is silent, so this refuses rather than trusting the caller.
  Future<void> markDirty(RecordKind kind, {String? subject}) async {
    _requireTransaction(kind);
    final handler = _handlerFor(kind);
    await _queue.markDirty(await handler.addressOf(subject), kind);
  }

  /// Whether [kind]'s record for [subject] still owes a snapshot nobody has
  /// taken.
  ///
  /// The one fact that separates a note being read from a note being written
  /// to (`doc/adr/0030-versions-arriving-under-a-live-editor.md`). Asked of
  /// the queue rather than answered again in the domain, because two notions
  /// of "dirty" would eventually disagree and the disagreement would be a
  /// lost edit.
  Future<bool> hasPendingSnapshot(RecordKind kind, {String? subject}) async =>
      _queue.isScheduled(await _handlerFor(kind).addressOf(subject));

  /// Whether this record's queued rows are being held back by the domain
  /// that owns it.
  Future<bool> isFrozen(RecordKind kind, String recordId) =>
      _handlerFor(kind).isFrozen(recordId);

  /// Which of [ciphertextHashes] some record on this device names now, read
  /// from each domain's own tables.
  ///
  /// Asked of every kind, because an address says nothing about which kind
  /// would name it; a kind with nothing to say answers none
  /// (`doc/adr/0023-records-route-to-their-domain.md`). An empty question
  /// asks nobody.
  Future<Set<String>> addressesNamedAmong(Set<String> ciphertextHashes) async {
    if (ciphertextHashes.isEmpty) return const {};
    final named = <String>{};
    for (final handler in _handlers.values) {
      named.addAll(await handler.addressesNamedAmong(ciphertextHashes));
    }
    return named.intersection(ciphertextHashes);
  }

  /// Which record on this device names each of [ciphertextHashes], and of
  /// what kind, with the addresses each names among them.
  ///
  /// Asked of every kind for the reason [addressesNamedAmong] is; a kind
  /// with nothing to say answers none. The kind comes from the handler that
  /// answered, so a caller can hand the record back to its own domain
  /// without deciding which feature owns it
  /// (`doc/adr/0023-records-route-to-their-domain.md`). An empty question
  /// asks nobody.
  Future<List<RecordNamingBlobs>> recordsNamingAmong(
    Set<String> ciphertextHashes,
  ) async {
    if (ciphertextHashes.isEmpty) return const [];
    final naming = <RecordNamingBlobs>[];
    for (final handler in _handlers.values) {
      final byRecord = await handler.recordsNamingAmong(ciphertextHashes);
      for (final MapEntry(key: recordId, value: named) in byRecord.entries) {
        final addresses = named.intersection(ciphertextHashes);
        if (addresses.isEmpty) continue;
        naming.add((
          kind: handler.kind,
          recordId: recordId,
          addresses: addresses,
        ));
      }
    }
    return naming;
  }

  /// Every blob address some record on this device names, each once, in the
  /// order each kind ranks its own.
  ///
  /// Asked of every kind for the reason [addressesNamedAmong] is; a kind
  /// with nothing to say answers none.
  Future<List<String>> addressesNamed() async {
    final named = <String>{};
    for (final handler in _handlers.values) {
      named.addAll(await handler.addressesNamed());
    }
    return named.toList(growable: false);
  }

  /// Which blobs the queued version in [contentJson] names.
  ///
  /// Decodes and routes, the way [resolveFork] does: the caller hands over a
  /// payload it never looks inside, and the kind that owns the record
  /// answers (`doc/adr/0023-records-route-to-their-domain.md`).
  ///
  /// Throws [UnreadableRecord] for a payload that does not decode far enough
  /// to name its kind.
  Set<String> blobsIn(String contentJson) {
    final payload = RecordPayload.decode(contentJson);
    return _handlerFor(payload.kind).blobsIn(payload.json);
  }

  /// Drops what [kind]'s record for [subject] still owes the account,
  /// queued rows and pending snapshot alike.
  ///
  /// For a domain that has taken the content somewhere else: a note whose
  /// local branch has just become a conflict copy owes nothing under its own
  /// id any more, and a row left behind would push that branch back over the
  /// version the account settled on.
  Future<void> withdraw(RecordKind kind, {String? subject}) async =>
      _queue.withdraw(await _handlerFor(kind).addressOf(subject));

  /// Takes the record's snapshot now rather than waiting out the quiet.
  ///
  /// Cadence, not scheduling: it writes down what is already owed. A no-op
  /// when the record has nothing outstanding, and outside any transaction,
  /// because the callers are an editor closing and the app leaving the
  /// foreground.
  Future<void> flush(RecordKind kind, {String? subject}) async =>
      _queue.flush(await _handlerFor(kind).addressOf(subject));

  /// Takes every snapshot the account is still owed, whatever the record.
  ///
  /// For a caller about to reason about what this device has not delivered.
  /// An edit still inside the debounce window lives only in the domain
  /// tables, where no rule about the outbox can see it — and a record dropped
  /// while one was outstanding would take that edit with it
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> flushAll() => _queue.flushAll();

  /// Every record the account may now drop entirely, from every domain that
  /// has a rule for one.
  ///
  /// Sync asks the server to drop what this returns and knows nothing about
  /// what made a record eligible: today only notes have such a rule, and it
  /// is the trash's retention window
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  Future<List<String>> purgeableRecords() async {
    final purgeable = <String>[];
    for (final handler in _handlers.values) {
      final records = await handler.purgeable();
      purgeable.addAll(records);
    }
    return purgeable;
  }

  /// Drops every domain's local trace of a record the account has deleted.
  ///
  /// **Broadcast, not routed.** A tombstone carries no payload and therefore
  /// no kind, so there is nothing to route on; every handler is asked and
  /// only the owner has anything under that id. Sync's own rows for the
  /// record are not this method's -- the caller drops those in the same
  /// transaction, because an outbox row outliving the note it describes
  /// would push it straight back.
  Future<void> forget(String recordId) async {
    for (final handler in _handlers.values) {
      await handler.forget(recordId);
    }
  }

  /// Every address this device knows, by the kind that owns it.
  ///
  /// A kind with no address yet is absent rather than null, which is what
  /// makes a first sighting distinguishable from a move.
  Future<Map<RecordKind, String>> _knownAddresses() async {
    final addresses = <RecordKind, String>{};
    for (final handler in _handlers.values) {
      final address = await handler.knownAddress();
      if (address == null) continue;
      addresses[handler.kind] = address;
    }
    return addresses;
  }

  /// Tells each handler whose address the record just applied has moved.
  ///
  /// A kind absent from [before] is never reported: an address this device
  /// did not have strands nothing, because it published nothing under the
  /// old one. What being moved *costs* is the receiving handler's to decide
  /// -- for a domain that merges by union it means republishing everything
  /// it wrote (`doc/adr/0018-records-on-the-wire.md`).
  ///
  /// **No handler names another's kind for this.** The registry already
  /// knows which record carries the addresses and which handler owns each
  /// one, so a domain added later is included by answering the two members
  /// every handler answers.
  Future<void> _reportMovedAddresses(Map<RecordKind, String> before) async {
    for (final entry in before.entries) {
      final handler = _handlerFor(entry.key);
      final now = await handler.knownAddress();
      if (now == null || now == entry.value) continue;
      await handler.onAddressMoved();
    }
  }

  /// The payload for a record that has gone quiet.
  ///
  /// Handed over unencoded, because the queue still adds the version this
  /// one follows before it becomes a row
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  Future<Map<String, Object?>?> _assembleRecord(
    String recordId,
    RecordKind kind,
  ) => _handlerFor(kind).assembleRecord(recordId);

  void _requireTransaction(RecordKind kind) {
    if (Transactor.inTransaction) return;
    throw StateError(
      'markDirty(${kind.wireName}) ran outside a transaction. The change and '
      'the promise to sync it have to commit together, or a process ending '
      'between them loses the edit '
      '(doc/adr/0016-snapshot-cadence-and-retention.md)',
    );
  }

  /// The handler for a kind this build knows.
  ///
  /// A kind with no handler is a wiring mistake rather than a poison record
  /// -- `requireComposed` refuses that arrangement at startup -- so this
  /// stays loud. The record that *arrives* naming a kind this build does
  /// not know never reaches here: `RecordKind.fromWire` holds it
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  RecordHandler _handlerFor(RecordKind kind) {
    final handler = _handlers[kind];
    if (handler == null) {
      throw StateError(
        'no handler claims ${kind.wireName} records, which composition '
        'asserts at startup: reaching this means the gateway was assembled '
        'by hand',
      );
    }
    return handler;
  }
}
