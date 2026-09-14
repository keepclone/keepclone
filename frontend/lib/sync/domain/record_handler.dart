import 'deleted_record.dart';
import 'fork_outcome.dart';
import 'record_fetch.dart';
import 'record_gateway.dart';
import 'record_kind.dart';
import 'sync_severity.dart';
import 'unreadable_record.dart';

/// Everything one feature knows about its state being a record
/// (`doc/adr/0023-records-route-to-their-domain.md`).
///
/// One handler per kind, living in the feature that owns the kind. It says
/// what the record is called on the wire, where it lives, how its payload
/// turns into JSON and back, and whether the account keeps its older
/// versions. What it deliberately does *not* say is how the record is applied
/// or assembled: the service declares both of those at once through [bind],
/// which is what inverts the dependency -- the handler holds two closures
/// rather than the service it took them from.
///
/// [P] is the domain's own payload type, and it stops at this class. The
/// gateway reaches a handler only through members that do not mention it, so
/// one registry can hold four handlers with four unrelated payloads.
///
/// A handler with something to do about its own addressing overrides
/// [applyRecord] or [onAddressMoved]; the four in this app between them
/// adopt an id they did not mint and republish a set the account has moved.
/// Neither override names another kind: noticing that an address moved is
/// the gateway's, because the registry is what knows who owns which.
abstract class RecordHandler<P> {
  RecordGateway? _gateway;
  ApplyRecord<P>? _apply;
  AssembleRecord<P>? _assemble;

  /// What this record is called inside its payload, and nowhere else.
  RecordKind get kind;

  /// The newest payload generation this kind's decoders were written for.
  ///
  /// It is this kind's position on the ladder: the `M` a record's `format`,
  /// `minRead` and `minWrite` are compared against
  /// (`doc/adr/0026-payload-format-versioning.md`). A kind whose shape has
  /// never changed lags the project-wide generation harmlessly — a newer
  /// writer's payload declares which older readers it is safe for, and an
  /// unchanged shape declares all of them.
  ///
  /// Abstract and without a default for the reason [fetchedWhen] is, and
  /// the failure it prevents is the worse direction: a kind that inherited
  /// the current generation while its decoders were never updated for it
  /// would read a payload it does not understand and apply the result.
  int get supportedGeneration;

  /// Every top-level payload field this kind understands.
  ///
  /// The declaration the round-trip rule needs. A reader on the edit rung
  /// preserves the fields a newer writer added, through read → edit →
  /// write, and "which fields are new" is answerable only against a list of
  /// the ones that are not
  /// (`doc/adr/0026-payload-format-versioning.md` §3).
  ///
  /// **Not derivable by diffing what this build would assemble.** A field a
  /// payload legitimately omits — a note out of the trash carries no
  /// `trashed_at` — is indistinguishable that way from one this build has
  /// never heard of, and carrying it would put the note back in the trash.
  ///
  /// The envelope's own keys are not a kind's to declare; sync writes and
  /// rewrites those (`envelopeKeys`).
  Set<String> get payloadFields;

  /// What a hold on this kind costs the account, in either direction
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §6,
  /// `doc/adr/0028-outbox-gate.md` §6).
  ///
  /// One answer for both directions, because they cost the same thing: a
  /// version of this record the device could not apply and an edit of it the
  /// server has not taken both leave the account and this device disagreeing
  /// about the record.
  ///
  /// Abstract and without a default for the reason [fetchedWhen] is. A kind
  /// added later that inherited `local` would be quietly under-reported, and
  /// nobody would notice, because the failure is a warning that was not loud
  /// enough rather than a crash.
  SyncSeverity get holdSeverity;

  /// Whether the account keeps only this record's newest version.
  ///
  /// It lives here rather than on [RecordKind] because it is a property of
  /// the domain -- a note's history is the feature it has, a label set's is
  /// not -- while the kind is only the wire's name for the record
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  bool get keepsOnlyNewestVersion;

  /// Where the record for [subject] lives, minting an address if the account
  /// has none yet.
  ///
  /// [subject] names which thing of this kind is meant, for a kind that has
  /// more than one of them: a note passes its own id, and the three records
  /// the account has exactly one of ignore it.
  Future<String> addressOf(String? subject);

  /// When a device fetches this record, relative to its first cursor scan.
  ///
  /// Abstract and without a default on purpose. Whether a domain's state has
  /// to be there before the shell renders is that domain's to answer, and a
  /// domain added later must not be able to acquire an answer by inheriting
  /// one (`doc/adr/0018-records-on-the-wire.md`).
  RecordFetch get fetchedWhen;

  /// The address this device already knows, without minting one.
  ///
  /// Null means there is nothing to prioritise: either the account has never
  /// written this record, or -- for a kind with one record per thing -- there
  /// is no single address in the first place. Abstract for the reason
  /// [fetchedWhen] is: a kind that says it is fetched early and then answers
  /// null by default would be silently left out.
  Future<String?> knownAddress();

  Map<String, Object?> payloadToJson(P payload);

  P jsonToPayload(Map<String, Object?> json);

  /// Whether a service has said how this kind is applied and assembled.
  bool get isBound => _apply != null;

  /// Declares both halves of the crossing at once, and returns the closure
  /// that undoes it.
  ///
  /// One binding per kind, because applying a record is one transaction
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`): two owners
  /// would mean two writes to coordinate. The caller is the
  /// feature's module, which holds the returned closure and calls it when it
  /// tears down what it built (`core/module.dart`).
  void Function() bind({
    required ApplyRecord<P> apply,
    required AssembleRecord<P> assemble,
  }) {
    if (_apply != null) {
      throw StateError(
        '${kind.wireName} records are already bound; one kind is applied and '
        'assembled by exactly one service',
      );
    }
    _apply = apply;
    _assemble = assemble;
    return () {
      _apply = null;
      _assemble = null;
    };
  }

  /// Applies a record of this kind, exactly as the gateway received it.
  ///
  /// Override to do what this kind's addressing implies -- adopting an id
  /// this device did not mint, reporting that a pointer moved -- and call
  /// `super` for the apply itself. The gateway runs this inside one
  /// transaction, so anything an override writes commits with the record.
  ///
  /// **Reading and writing fail differently.** A payload this build cannot
  /// read raises [UnreadableRecord] and its record is held; anything the
  /// write raises propagates, because a device that cannot write is broken
  /// rather than poisoned
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md` §5).
  Future<void> applyRecord(String recordId, Map<String, Object?> json) async {
    final apply = _apply;
    if (apply == null) throw StateError(_unbound);
    await apply(recordId, readPayload(json));
  }

  /// [json] as this kind's own payload type, with a failure to read it
  /// named as one.
  ///
  /// The two exceptions caught are the two ways a hand-written `fromJson`
  /// says "this is not the shape I was promised": a `FormatException` from
  /// a field it parses, and a `TypeError` from one it casts. Neither can
  /// come from anywhere else here -- [jsonToPayload] only reads -- which is
  /// what keeps this from being the `catch (_)` the decision forbids.
  ///
  /// The reason is a constant. Neither exception's message may be reported:
  /// both quote the value they choked on, and that value is the user's
  /// content.
  ///
  /// The read seam for an override that does not delegate to
  /// [applyRecord]; the four handlers here all do, and go through it.
  P readPayload(Map<String, Object?> json) {
    try {
      return jsonToPayload(json);
    } on FormatException {
      throw UnreadableRecord(unreadablePayload, kind: kind);
    } on TypeError {
      throw UnreadableRecord(unreadablePayload, kind: kind);
    }
  }

  /// Takes an arriving version this kind is not ready to apply, and says so.
  ///
  /// Nothing by default: a record is applied when it arrives, and a kind
  /// that wants otherwise has to say why. Only notes do: a note somebody is
  /// typing into holds what arrives, and goes on holding until that hold is
  /// released — applying underneath a live editor is undone by the next
  /// keystroke, and reloading the editor would delete text under a cursor
  /// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
  ///
  /// [supersedes] names the version this device holds that the arriving one
  /// replaces, or null when it holds none. A handler that keeps the payload
  /// needs it: it is what the two sides last agreed on.
  ///
  /// Returning true means the record is **not** applied and its pending
  /// snapshot is **not** taken. Whoever held it owns releasing it.
  Future<bool> heldInstead(
    String recordId,
    Map<String, Object?> json, {
    String? supersedes,
  }) async => false;

  /// Whether this record is holding a version, which stops its queued rows
  /// going out until the hold clears.
  ///
  /// A record whose account version this device has deliberately not applied
  /// must not push one assembled without it: that would overwrite content
  /// this device knows about and chose to wait on
  /// ([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
  /// §2, and `frozen-by-owning-domain` in ADR-0028).
  ///
  /// The reason the gate records for a yes is that one, never
  /// `frozen-by-quarantine`: a domain holding a version it *could* read is
  /// not a fault, and the record's editor is the one surface that reports
  /// it.
  Future<bool> isFrozen(String recordId) async => false;

  /// Which of [ciphertextHashes] a record of this kind on this device names
  /// now, read from the domain's own tables -- a version this kind holds back
  /// from applying included.
  ///
  /// **One answer for everything that asks whether a blob is named**, and
  /// every asker can only keep or send more when it widens. It decides
  /// whether a blob this device sealed is worth uploading: a picture sealed
  /// and not yet put on anything is skipped, because the picker and every
  /// copy seal before they write the entry that names it
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §7). It
  /// decides which pending blobs the launch drops, what signing out warns
  /// about, and which confirmed blobs the transfer pass frees
  /// (`UnnamedBlobFree`). Asked here rather than answered in sync for the
  /// reason [blobsIn] is.
  ///
  /// Defaults to none, so a kind with nothing to say answers without
  /// knowing the question was about attachments.
  Future<Set<String>> addressesNamedAmong(Set<String> ciphertextHashes) async =>
      const {};

  /// Which record of this kind on this device names each of
  /// [ciphertextHashes], as the addresses each record names among them,
  /// keyed by record id; a record naming none is absent.
  ///
  /// What a surface needs to point at the record a blob is on, when sync has
  /// something to say about the blob -- the server refused it as too large --
  /// and the remedy is on that record. Read from the domain's own rows, not
  /// from versions it holds back: a blob this device sealed is on a record
  /// this device wrote.
  ///
  /// Defaults to none, for the reason [addressesNamedAmong] does.
  Future<Map<String, Set<String>>> recordsNamingAmong(
    Set<String> ciphertextHashes,
  ) async => const {};

  /// Every blob address a record of this kind on this device names, with
  /// the ones worth having soonest first.
  ///
  /// What the transfer pass downloads when every device keeps a full copy of
  /// the account's attachments
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §8): it
  /// takes them in this order, and names the same addresses
  /// [addressesNamedAmong] would. The order is the kind's, because only the
  /// kind knows what "recent" means for its records.
  ///
  /// Defaults to none, for the reason [addressesNamedAmong] does.
  Future<List<String>> addressesNamed() async => const [];

  /// Which blobs a queued version of this record names.
  ///
  /// The launch asks, before it drops a pending blob no record names: a
  /// forked branch held in the outbox can be the only thing naming a picture,
  /// once the pull has applied the account's version over the note's own
  /// tables ([addressesNamedAmong] then says nothing about it). It learns
  /// which by asking here rather than by reading a field off the payload: the
  /// shape of a kind's content is the domain's, and sync reading
  /// `attachments` itself would make one kind's field something sync
  /// understands generically (`doc/adr/0023-records-route-to-their-domain.md`).
  ///
  /// Defaults to none, so a kind with nothing to say answers without
  /// knowing the question was about attachments.
  ///
  /// **Total, never throwing.** [json] is a queued payload, which is
  /// usually one this device assembled but may also be one replayed out of
  /// the quarantine. An entry it cannot make sense of contributes no hash;
  /// refusing it is the reader's job, where the cost is one held record
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  Set<String> blobsIn(Map<String, Object?> json) => const {};

  /// What this kind does with a queued version whose parent is no longer the
  /// record's head.
  ///
  /// [json] is the payload as it was frozen: the local branch's newest
  /// version, which is the only place that branch still exists — the domain
  /// tables were overwritten by whatever arrived from the account.
  ///
  /// Abstract and without a default, for the reason [fetchedWhen] is. A fork
  /// costs each kind something different — a note loses text, a merged set
  /// loses entries, a record of write-once fields loses nothing — and a kind
  /// added later that silently inherited somebody else's answer would lose
  /// content on a path nobody was looking at
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Runs inside the transaction that drops the row, so anything written
  /// here commits with that drop or not at all. [json] is what [prepareFork]
  /// returned for it, and is written as it is.
  Future<ForkOutcome> resolveFork(String recordId, Map<String, Object?> json);

  /// Runs before the transaction [resolveFork] runs in; what it returns is
  /// what [resolveFork] is handed. Default: unchanged.
  ///
  /// For work a resolution needs that must not hold the database: a note
  /// seals the pictures its conflict copy keeps beside the note, which is up
  /// to 10 MiB each (`doc/adr/0014-attachments-as-content-addressed-blobs.md`
  /// §4). What it decides is not checked again inside the transaction.
  Future<Map<String, Object?>> prepareFork(
    String recordId,
    Map<String, Object?> json,
  ) async => json;

  /// What this kind makes of the records the account has deleted, and which
  /// of them it is finished with.
  ///
  /// Asked once per pass with every deleted record of this kind, so a domain
  /// that tells the user what it did says it once rather than once per
  /// record. Most of them carry no branch: they are records this device had
  /// and the account dropped while it was signed out, and keeping them would
  /// leave a note on screen that no longer exists anywhere else.
  ///
  /// **Nothing by default, and the default is a fact rather than a guess.**
  /// A record is deleted outright only at the end of a purge, and [purgeable]
  /// is where a domain says which of its records are due — only notes have
  /// such a rule (`doc/adr/0013-deletion-via-tombstone-and-purge.md`). For
  /// every other kind, a record a complete re-read of the log did not mention
  /// is not a deletion to act on: a merged set the account has moved past is
  /// republished rather than dropped
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §3).
  ///
  /// Returns the records this domain has finished with; the caller drops
  /// every local trace of each. **A record left out is left alone**, which is
  /// what makes the default safe: it keeps nothing and agrees to nothing.
  ///
  /// Runs inside the transaction that drops those records, so anything
  /// written here commits with the drop or not at all. [deleted] is what
  /// [prepareDeleted] returned, and is acted on as it is.
  Future<List<String>> resolveDeleted(List<DeletedRecord> deleted) async =>
      const [];

  /// Runs before the transaction [resolveDeleted] runs in; what it returns is
  /// what [resolveDeleted] is handed. Default: unchanged.
  ///
  /// The counterpart of [prepareFork] for the rejoin pass, and for the same
  /// reason: a note seals the pictures of every copy it will restore, and the
  /// pass is one transaction over every deleted record.
  Future<List<DeletedRecord>> prepareDeleted(
    List<DeletedRecord> deleted,
  ) async => deleted;

  /// Records of this kind the account may now drop entirely, if any.
  ///
  /// The rule for *when* a record has outlived its usefulness is the
  /// domain's: only notes have one, and only because the trash has a
  /// retention window (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  /// Sync asks the server to drop what this returns; it does not know what
  /// made a record eligible.
  Future<List<String>> purgeable();

  /// Drops this domain's local trace of a record the account has deleted.
  ///
  /// **Broadcast, not routed.** A tombstone carries no payload and therefore
  /// no kind, so every handler is asked and only the owner has anything to
  /// drop. Sync deletes its own rows for the record separately, in the same
  /// transaction -- an outbox row outliving the note it describes would push
  /// it straight back.
  Future<void> forget(String recordId);

  /// The record's payload as JSON, or null when there is nothing to say.
  Future<Map<String, Object?>?> assembleRecord(String recordId) async {
    final assemble = _assemble;
    if (assemble == null) throw StateError(_unbound);
    final payload = await assemble(recordId);
    return payload == null ? null : payloadToJson(payload);
  }

  /// What this kind does when the account moves its record somewhere this
  /// device was not writing to.
  ///
  /// Nothing, unless the kind has something stranded to recover. A domain
  /// that merges by union does: everything it wrote is still under the id it
  /// lost, so it republishes (`doc/adr/0018-records-on-the-wire.md`).
  Future<void> onAddressMoved() async {}

  /// Points this handler back at the gateway that just claimed its kind.
  ///
  /// `RecordGateway.register` is the only caller, and registration is the
  /// only moment: a handler cannot reach the gateway before the gateway
  /// knows about it, and cannot be moved to a second one afterwards.
  void setGateway(RecordGateway gateway) {
    if (_gateway != null && !identical(_gateway, gateway)) {
      throw StateError(
        'the handler for ${kind.wireName} records is already registered with '
        'another gateway',
      );
    }
    _gateway = gateway;
  }

  /// Says this kind's record has changed, from inside the handler.
  ///
  /// The handler's whole reach back into the gateway. Anything a handler
  /// wants to know *about another kind* it does not get to ask for: the
  /// registry knows that, and the handler is told.
  Future<void> markDirty({String? subject}) {
    final gateway = _gateway;
    if (gateway == null) {
      throw StateError(
        'the handler for ${kind.wireName} records is not registered with any '
        'gateway',
      );
    }
    return gateway.markDirty(kind, subject: subject);
  }

  String get _unbound =>
      'no service has bound ${kind.wireName} records. Composition is asserted '
      'at startup, so reaching this means the gateway was assembled by hand';
}

/// How a record of one kind is written into the domain that owns it.
typedef ApplyRecord<P> = Future<void> Function(String recordId, P payload);

/// How a record of one kind is built out of the domain that owns it, or null
/// when there is nothing left to say -- a note deleted between the edit and
/// the snapshot, an account with no settings row yet.
typedef AssembleRecord<P> = Future<P?> Function(String recordId);
