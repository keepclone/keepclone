/// What a record actually is.
///
/// The server has one concept -- an opaque id and an opaque blob -- so the
/// kind travels *inside* the payload, where it is encrypted with everything
/// else (`doc/adr/0018-records-on-the-wire.md`). This enum is the client's
/// only way to tell a note from the labels record, which is why every
/// payload carries it and a payload without one is refused rather than
/// guessed at.
enum RecordKind {
  note('note'),
  labels('labels'),
  settings('settings'),
  devices('devices');

  const RecordKind(this.wireName);

  /// The value written to the payload's `kind` field.
  ///
  /// Spelled out rather than derived from [name] so renaming the Dart
  /// identifier cannot silently change the wire format.
  final String wireName;

  /// Whether the record's steady state is a single row.
  ///
  /// Notes keep every retained version; labels and settings do not, so a
  /// client purges the predecessor in the same flush that pushes a new
  /// version ([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)).
  bool get keepsOnlyNewestVersion => this != RecordKind.note;

  /// Reads a `kind` field written by another device.
  ///
  /// Throws [FormatException] for anything this build does not recognise, so
  /// an unknown record is skipped whole rather than applied as the wrong
  /// thing.
  static RecordKind fromWire(Object? value) {
    for (final kind in RecordKind.values) {
      if (kind.wireName == value) return kind;
    }
    throw FormatException('unknown record kind: $value');
  }
}
