import 'unreadable_record.dart';

/// What a record actually is.
///
/// The server has one concept -- an opaque id and an opaque blob -- so the
/// kind travels *inside* the payload, where it is encrypted with everything
/// else (`doc/adr/0018-records-on-the-wire.md`). This enum is the client's
/// only way to tell a note from the labels record, which is why every
/// payload carries it and a payload without one is refused rather than
/// guessed at.
///
/// A name and nothing else. What a kind *implies* -- where its record lives,
/// how its payload is shaped, whether the account keeps its older versions --
/// belongs to the feature that owns it, on its `RecordHandler`
/// (`doc/adr/0023-records-route-to-their-domain.md`). What it stays is a
/// closed set, which is what lets composition assert that every kind has an
/// owner.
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

  /// Reads a `kind` field written by another device.
  ///
  /// Throws [UnreadableRecord] for anything this build does not recognise,
  /// so a record type a later release added is held until the upgrade that
  /// understands it, rather than applied as the wrong thing or passed over
  /// for good (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  static RecordKind fromWire(Object? value) {
    for (final kind in RecordKind.values) {
      if (kind.wireName == value) return kind;
    }
    throw const UnreadableRecord(unknownKind);
  }
}
