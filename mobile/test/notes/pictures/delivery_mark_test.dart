import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/delivery_mark.dart';

void main() {
  test('a delivered picture has no mark, full account or not', () {
    check(
      markOf(Delivery.delivered, accountFull: true),
    ).equals(PictureMark.none);
  });

  test('an owed picture is owed while the account has room', () {
    check(markOf(Delivery.owed, accountFull: false)).equals(PictureMark.owed);
  });

  test('an owed picture waits for space on a full account', () {
    check(
      markOf(Delivery.owed, accountFull: true),
    ).equals(PictureMark.waitingForSpace);
  });

  test('too large wins over a full account', () {
    check(
      markOf(Delivery.tooLarge, accountFull: true),
    ).equals(PictureMark.tooLarge);
  });
}
