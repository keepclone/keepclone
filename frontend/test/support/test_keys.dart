import 'package:keepclone/auth/domain/keyring.dart';
import 'package:keepclone/core/crypto/crypto_suite.dart';
import 'package:keepclone/sync/domain/record_ids.dart';

/// A fixed `id_key`, so a test can derive record ids without generating and
/// unwrapping a whole keyring.
///
/// The value is arbitrary. What matters is that it is *stable*: two devices in
/// one test derive the same settings record id only because they share this,
/// which is exactly the property the real derivation has for one account.
const List<int> testIdKey = [
  0x6b, 0x65, 0x65, 0x70, 0x63, 0x6c, 0x6f, 0x6e, //
  0x65, 0x2d, 0x74, 0x65, 0x73, 0x74, 0x2d, 0x69,
  0x64, 0x2d, 0x6b, 0x65, 0x79, 0x2d, 0x33, 0x32,
  0x2d, 0x62, 0x79, 0x74, 0x65, 0x73, 0x21, 0x21,
];

/// The record ids an account with [testIdKey] derives.
RecordIds testRecordIds() => const RecordIds(idKey: testIdKey);

/// A keyring built from fixed material, for tests that need to seal and open.
///
/// Deterministic on purpose: a test that encodes with one instance and decodes
/// with another is checking the format, not the randomness.
Keyring testKeyring({int epochNumber = 1, int epochKeyByte = 0x11}) => Keyring(
  idKey: testIdKey,
  identityPrivateKey: List.filled(32, 0x22),
  identityPublicKey: List.filled(32, 0x33),
  recoveryCode: 'TEST-TEST-TEST-TEST-TEST-TEST',
  epochs: [Epoch(number: epochNumber, key: List.filled(32, epochKeyByte))],
);

/// The suite the app ships, which every test here uses -- faking the crypto
/// would only prove the fake works.
CryptoSuite testSuite() => Aead1CryptoSuite();
