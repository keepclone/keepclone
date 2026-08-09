import 'dart:convert';
import 'dart:typed_data';

import '../../auth/domain/keyring.dart';
import '../../core/crypto/hkdf.dart';

/// Derives the record ids that are not stored anywhere.
///
/// A device joining an account years after it was created has to find the
/// settings record without asking the server which one it is -- the server
/// must not know. So the id is computed: `HKDF(id_key, "settings")`, per
/// `doc/adr/0018-records-on-the-wire.md`.
///
/// Everything else is found from there: settings holds the labels record id,
/// which is random per account precisely because its size correlates with how
/// many labels the account has.
///
/// [idKey] is the account's own key from its [Keyring], which is generated
/// once and never rotated -- rotating it would move the account's entry point
/// to somewhere no device could find it (`doc/encryption.md`). Two accounts
/// therefore derive different settings ids, which is what stops the record
/// naming itself in a database dump.
class RecordIds {
  const RecordIds({required List<int> idKey}) : _idKey = idKey;

  /// The ids for the account these keys belong to.
  factory RecordIds.forAccount(Keyring keyring) =>
      RecordIds(idKey: keyring.idKey);

  final List<int> _idKey;

  /// The account's settings record: the one id every client can compute.
  String get settings => _derive('settings');

  /// One derived id, shaped as a version-4 UUID.
  ///
  /// 16 bytes, which is a UUID exactly, so the derivation feeds the format
  /// with nothing padded or truncated.
  String _derive(String info) => _asUuidV4(
    hkdfSha256(inputKeyMaterial: _idKey, info: utf8.encode(info), length: 16),
  );
}

/// Whether [id] is shaped the way every record id on the wire must be.
///
/// The client's half of the rule the server enforces on push (`SyncDtos.kt`),
/// kept beside the derivation because both answer one question: what a record
/// id looks like. Every id an account stores -- notes, the labels record,
/// settings -- has to be indistinguishable from the rest, or the odd one out
/// names itself to anyone holding a dump.
///
/// Checks **form only**. `00000000-0000-4000-8000-000000000001` passes and is
/// a perfect landmark; uniformity is a property of how ids are generated, and
/// this catches the accident rather than the intent.
bool isRecordIdShape(String id) => _recordIdShape.hasMatch(id);

/// Rejects [id] unless it is shaped the way every record id must be.
///
/// [isRecordIdShape] as a guard, for the boundary every outgoing record
/// passes through. Deliberately **not** an assert: `doc/security.md` and
/// `doc/adr/0018-records-on-the-wire.md` say this property is established
/// client-side and holds regardless of what the server does, and an assert
/// holds it only in debug builds -- leaving the shipped app relying on the
/// one party the documents say it must not depend on. One regex per record
/// against a five-second debounce is not a cost worth that gap.
///
/// Throws [ArgumentError], because an id of the wrong shape is a bug in
/// whatever minted it rather than a condition to recover from: nothing above
/// can repair the id, and letting it past is how a landmark reaches a
/// database dump.
void requireRecordIdShape(String id) {
  if (isRecordIdShape(id)) return;
  throw ArgumentError.value(
    id,
    'recordId',
    'not a lowercase v4 UUID; an id shaped unlike its neighbours is a '
        'landmark in a database dump (doc/security.md)',
  );
}

final RegExp _recordIdShape = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}'
  r'-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Renders 16 uniformly-random bytes as a version-4 UUID.
///
/// **The shape is a security property, not cosmetics.** Every other record id
/// in an account is a `Uuid().v4()`, so an id shaped any other way is a
/// landmark: a host holding a database dump could pick the settings record
/// out of every account with `where record_id not like '%-%'`, which is
/// exactly what deriving the id is meant to prevent. See the settings
/// residual in `doc/security.md`.
///
/// Pinning the version and variant bits is what RFC 9562 4.4 requires, and
/// what every v4 generator does to its randomness. It spends 6 of the 128
/// bits; the remaining 122 are precisely what a random v4 carries.
///
/// Written out rather than delegated to `package:uuid` because a client in
/// another language has to reproduce this byte for byte -- the derivation is
/// a cross-client contract (`doc/adr/0018-records-on-the-wire.md`), so it is
/// specified here rather than inside a dependency.
String _asUuidV4(Uint8List bytes) {
  final pinned = Uint8List.fromList(bytes)
    ..[6] = (bytes[6] & 0x0f) | 0x40
    ..[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = pinned.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}'
      '-${hex.substring(12, 16)}-${hex.substring(16, 20)}'
      '-${hex.substring(20)}';
}
