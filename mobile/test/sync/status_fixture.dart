import 'package:keepclone/core/core_bindings.dart';

/// A [Status] with one cell of ADR-0032's table moved and the rest
/// settled, so a test names only what it is about.
///
/// The defaults are the healthy, idle, nothing-queued cell: the one a
/// device with nothing wrong is in.
///
/// [queued] follows [notesWaitingForRoom] unless a test sets it: in the
/// core a note waiting for room is one of the records the outbox holds,
/// so its rows are queued (`application/status.rs`). [hasUndeliveredWork]
/// follows the rows and the owed pictures unless a test sets it, as the
/// core's does. Set, with neither, it is an edit no pass has sealed yet.
///
/// A combination the core never answers stops the test, rather than
/// being repaired silently: notes waiting for room on an account that is
/// not full, [queued] set below the number of those notes, or
/// [hasUndeliveredWork] set `false` while anything is queued or owed.
Status aStatus({
  Activity activity = Activity.idle,
  Health health = Health.healthy,
  Loudness loudness = Loudness.calm,
  Severity severity = Severity.local,
  Remedy remedy = Remedy.none,
  Remedy systemicRemedy = Remedy.none,
  AccountState accountState = AccountState.ok,
  int? queued,
  int heldCount = 0,
  int quarantinedCount = 0,
  List<String> notesWaitingForRoom = const [],
  List<NoteWithPicturesTooLarge> notesWithPicturesTooLarge = const [],
  List<String> notesWithPicturesOwed = const [],
  bool? hasUndeliveredWork,
  int? lastSyncedAt,
  int? lastSuccessfulSyncAt,
  bool isStale = false,
  bool isStuck = false,
  bool lastAttemptFailed = false,
  bool lastPullFailed = false,
  AtRisk? atRisk,
  bool isOffline = false,
  int attachmentsNotOnDevice = 0,
  List<String> notesWithPicturesNotOnDevice = const [],
  List<String> stalledPictures = const [],
  int? lastStallAt,
  List<String> notesWithPicturesNotStored = const [],
  List<String> trashedNotesWithPicturesNotStored = const [],
}) {
  final rows = queued ?? notesWaitingForRoom.length;
  final undelivered = rows > 0 || notesWithPicturesOwed.isNotEmpty;
  assert(
    notesWaitingForRoom.isEmpty || accountState == AccountState.full,
    'the core lists notes waiting for room only for a full account',
  );
  assert(
    rows >= notesWaitingForRoom.length,
    'a note waiting for room is queued: queued is at least '
    '${notesWaitingForRoom.length}, not $rows',
  );
  assert(
    hasUndeliveredWork != false || !undelivered,
    'the core sets hasUndeliveredWork while anything is queued or owed',
  );
  return Status(
    activity: activity,
    health: health,
    loudness: loudness,
    severity: severity,
    remedy: remedy,
    systemicRemedy: systemicRemedy,
    accountState: accountState,
    queued: rows,
    heldCount: heldCount,
    quarantinedCount: quarantinedCount,
    notesWaitingForRoom: notesWaitingForRoom,
    notesWithPicturesTooLarge: notesWithPicturesTooLarge,
    notesWithPicturesOwed: notesWithPicturesOwed,
    hasUndeliveredWork: hasUndeliveredWork ?? undelivered,
    lastSyncedAt: lastSyncedAt,
    lastSuccessfulSyncAt: lastSuccessfulSyncAt,
    isStale: isStale,
    isStuck: isStuck,
    lastAttemptFailed: lastAttemptFailed,
    lastPullFailed: lastPullFailed,
    atRisk: atRisk,
    isOffline: isOffline,
    attachmentsNotOnDevice: attachmentsNotOnDevice,
    notesWithPicturesNotOnDevice: notesWithPicturesNotOnDevice,
    stalledPictures: stalledPictures,
    lastStallAt: lastStallAt,
    notesWithPicturesNotStored: notesWithPicturesNotStored,
    trashedNotesWithPicturesNotStored: trashedNotesWithPicturesNotStored,
  );
}

/// A held row, with the reason and the retry a test is about.
HeldRow aHeldRow({
  String recordId = 'record-1',
  RecordKind? recordKind = RecordKind.note,
  RowKind rowKind = RowKind.delta,
  HoldReason reason = HoldReason.rejectedPermanently,
  String? errorType,
  bool canRetry = true,
}) => HeldRow(
  recordId: recordId,
  recordKind: recordKind,
  rowKind: rowKind,
  reason: reason,
  errorType: errorType,
  canRetry: canRetry,
);

/// A version from the account this device could not apply.
QuarantinedRow aQuarantinedRow({
  String recordId = 'record-2',
  int seq = 7,
  RecordKind? recordKind = RecordKind.note,
  RowKind? rowKind = RowKind.delta,
  String errorType = 'unknown-type',
  String appVersion = '0.1.0',
}) => QuarantinedRow(
  recordId: recordId,
  seq: seq,
  recordKind: recordKind,
  rowKind: rowKind,
  errorType: errorType,
  appVersion: appVersion,
);

/// A note the copy review screen reads: a title and one line of body.
///
/// An empty [body] is a line with no spans, as the core answers one.
/// [trashedAt] set is a note in the trash, which still opens and reads.
Note aNote({
  String title = 'Shopping',
  String body = 'milk',
  int view = 1,
  int? trashedAt,
}) => Note(
  view: view,
  title: title,
  lines: [
    Line(
      spans: [
        if (body.isNotEmpty)
          Span(text: body, bold: false, italic: false, underline: false),
      ],
      heading: Heading.none,
      checked: false,
      indented: false,
    ),
  ],
  labels: const [],
  attachments: const [],
  showsCheckboxes: false,
  uncheckedRows: const [],
  checkedRows: const [],
  pinned: false,
  archived: false,
  trashedAt: trashedAt,
  canUndo: false,
  canRedo: false,
);
