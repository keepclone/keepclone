import 'dart:convert';

import '../../core/crypto/hkdf.dart';

/// Derives the record ids that are not stored anywhere.
///
/// A device joining an account years after it was created has to find the
/// settings record without asking the server which one it is -- the server
/// must not know. So the id is computed: `HKDF(master_key, "settings")`, per
/// `doc/adr/0018-records-on-the-wire.md`.
///
/// Everything else is found from there: settings holds the labels record id,
/// which is random per account precisely because its size correlates with how
/// many labels the account has.
///
/// **The master key does not exist yet**
/// (`doc/adr/0005-opt-in-end-to-end-encryption.md`), so
/// [RecordIds.withPlaceholderMasterKey] supplies a constant in its place. The
/// derivation itself is real: when key management lands, that factory is
/// replaced by the account's key and nothing else here changes.
class RecordIds {
  const RecordIds({required List<int> masterKey}) : _masterKey = masterKey;

  /// The derivation, wired to a constant standing in for the master key.
  ///
  /// Every account therefore derives the *same* settings record id today.
  /// That is a known gap rather than an oversight -- see the
  /// settings-identification residual in `doc/security.md` -- and it costs
  /// nothing across accounts, because a record id is only ever looked up
  /// inside one authenticated account.
  factory RecordIds.withPlaceholderMasterKey() =>
      RecordIds(masterKey: utf8.encode(placeholderMasterKey));

  /// Not a secret, and named so nobody mistakes it for one.
  static const String placeholderMasterKey = 'keepclone-placeholder-master-key';

  final List<int> _masterKey;

  /// The account's settings record: the one id every client can compute.
  String get settings => _derive('settings');

  /// One derived id, as lowercase hex.
  ///
  /// 16 bytes: far more than enough to be unique within an account, and well
  /// under the 64-character limit the API validates.
  String _derive(String info) {
    final bytes = hkdfSha256(
      inputKeyMaterial: _masterKey,
      info: utf8.encode(info),
      length: 16,
    );
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
