import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/auth/server_address.dart';

/// The table the caution is decided by. Every row is an address a
/// person could plausibly type into the connect screen.
const _table = <String, AddressVerdict>{
  '': AddressVerdict.empty,
  '   ': AddressVerdict.empty,
  'notes.example.com': AddressVerdict.unusable,
  'http://': AddressVerdict.unusable,
  'ftp://notes.example.com': AddressVerdict.unusable,
  'https://notes.example.com': AddressVerdict.fine,
  'https://10.0.2.2:8080': AddressVerdict.fine,
  'http://localhost:8080': AddressVerdict.fine,
  'http://LOCALHOST:8080': AddressVerdict.fine,
  'http://127.0.0.1:8080': AddressVerdict.fine,
  'http://127.9.9.9': AddressVerdict.fine,
  'http://10.0.2.2:8080': AddressVerdict.fine,
  'http://10.255.1.4': AddressVerdict.fine,
  'http://172.16.0.5': AddressVerdict.fine,
  'http://172.31.255.254': AddressVerdict.fine,
  'http://192.168.1.10:8080': AddressVerdict.fine,
  'http://169.254.10.1': AddressVerdict.fine,
  'http://[::1]:8080': AddressVerdict.fine,
  'http://[fe80::1]:8080': AddressVerdict.fine,
  'http://[fd00::1]:8080': AddressVerdict.fine,
  'http://[fc00::1]': AddressVerdict.fine,
  'http://[fdff:ffff::1]': AddressVerdict.fine,
  'http://keepclone.local:8080': AddressVerdict.fine,
  'http://KEEPCLONE.LOCAL:8080': AddressVerdict.fine,
  'http://localhost.:8080': AddressVerdict.fine,
  'http://127.0.0.1.:8080': AddressVerdict.fine,
  '  http://192.168.1.10:8080  ': AddressVerdict.fine,
  'http://notes.example.com': AddressVerdict.cleartextElsewhere,
  'http://203.0.113.4:8080': AddressVerdict.cleartextElsewhere,
  'http://172.32.0.1': AddressVerdict.cleartextElsewhere,
  'http://172.15.255.255': AddressVerdict.cleartextElsewhere,
  'http://192.169.1.10': AddressVerdict.cleartextElsewhere,
  'http://11.0.0.1': AddressVerdict.cleartextElsewhere,
  'http://[2001:db8::1]': AddressVerdict.cleartextElsewhere,
  'http://[fec0::1]': AddressVerdict.cleartextElsewhere,
  'http://[fbff::1]': AddressVerdict.cleartextElsewhere,
  'http://notes.localdomain': AddressVerdict.cleartextElsewhere,
  'http://local.example.com': AddressVerdict.cleartextElsewhere,
};

void main() {
  group('an address is classified from its text alone', () {
    _table.forEach((typed, verdict) {
      test('"$typed" is ${verdict.name}', () {
        check(verdictOn(typed)).equals(verdict);
      });
    });
  });

  test('a host name is never local, however it is spelled', () {
    check(isLocalHost('notes.example.com')).isFalse();
    check(isLocalHost('localhost.example.com')).isFalse();
  });
}
