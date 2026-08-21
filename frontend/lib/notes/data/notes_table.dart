import 'package:drift/drift.dart';

/// Note-domain state, in the client's own table
/// (`frontend/doc/architecture/persistence.md`).
///
/// A note's labels are **not** here: they are a relation, in `note_labels`
/// next to this file. The array a snapshot carries exists only on the wire.
@DataClassName('NoteRow')
class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();

  /// The title as `core/util/name_order.dart` folds it, so SQL can order by
  /// the rule the label lists order by -- case and accents stripped, "Ärzte"
  /// filed under `a` rather than after `z`.
  ///
  /// Derived and local, like `documents.preview`: not on `NoteSnapshot`, not
  /// on the wire, and adding it bumped no payload format
  /// (`doc/adr/0026-payload-format-versioning.md`). It has no default on
  /// purpose -- that makes it a required argument of
  /// `NotesCompanion.insert`, so a new insert cannot leave a note filed
  /// under nothing.
  ///
  /// Changing the fold means backfilling this column. Nothing shows a stale
  /// one at runtime; the list is simply in the wrong order
  /// (`frontend/doc/architecture/persistence.md`).
  TextColumn get titleFolded => text()();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  /// The note's colour as `#RRGGBB`, or null for Default.
  ///
  /// A string, and the raw one the record carried. It is stored exactly as
  /// given and never parsed here, which is what lets a value this build
  /// cannot read survive a read and a re-push unchanged instead of being
  /// normalised away -- `core/theme/note_palette.dart` is what reads it, at
  /// render time (`doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md`).
  TextColumn get colour => text().nullable()();

  /// The note's place in the user's own order (see `util/rank_between.dart`).
  ///
  /// A string rather than an integer so that moving one note rewrites one
  /// row -- which matters here, because a note is also the unit of sync.
  ///
  /// **Every note has one**, minted at the top of the account when the note
  /// is created and rewritten only by a drag. It has no default on purpose,
  /// for the reason [titleFolded] has none: that makes it a required
  /// argument of `NotesCompanion.insert`, so a new insert cannot leave a
  /// note out of the order it is about to be shown in. Nothing substitutes
  /// for a missing one anywhere above this column -- a required field a
  /// reader quietly fills in is not a required field
  /// (`doc/adr/0015-ordering-via-rank-strings.md`).
  TextColumn get rank => text()();

  /// When the note went to the trash, or null while it is live.
  ///
  /// A stamp rather than a flag because the retention period is measured
  /// from it. `updatedAt` cannot serve: it means *last edited*, so any later
  /// write to a trashed row -- a label unlinked, or the rewrite a label
  /// deleted for good forces -- would restart the period
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  DateTimeColumn get trashedAt => dateTime().nullable()();

  /// The note this one forked off, and the version its edit was based on --
  /// both null for a note that is not a conflict copy, which is nearly all
  /// of them (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Two columns rather than one, because they are read separately: the
  /// record id is what a comparison view fetches, and the change id is what
  /// tells it which version the two sides last agreed on.
  TextColumn get forkedFromRecordId => text().nullable()();
  TextColumn get forkedFromChangeId => text().nullable()();

  /// Why this note is a copy nobody asked for, as the payload spells it, and
  /// null for every note that is not one
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  ///
  /// Separate from the two columns above because the two facts have
  /// different lifetimes: the origin is where the copy came from and is
  /// permanent, while this says the copy is still waiting to be reviewed and
  /// is cleared by "keep both". Nothing derives one from the other.
  ///
  /// The wire's own spelling rather than a Dart index, so that renaming a
  /// value in `NoteCopyCause` cannot silently re-read every stored row as a
  /// different cause.
  TextColumn get copyCause => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
