import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/util/name_order.dart';

void main() {
  List<String> sorted(List<String> names) => names.toList()..sort(compareNames);

  test('an umlaut sorts with its base letter, not after z', () {
    // Dart's own compareTo puts every accented letter past z, which is the
    // whole reason this function exists: "Ärzte" belongs next to "Arzt".
    check(
      sorted(['Zoo', 'Ärzte', 'Apfel']),
    ).deepEquals(['Apfel', 'Ärzte', 'Zoo']);
  });

  test('German words land in DIN 5007-1 order', () {
    check(
      sorted(['Zoo', 'Übel', 'Öl', 'Ost', 'Uhr', 'Ärzte', 'Apfel']),
    ).deepEquals(['Apfel', 'Ärzte', 'Öl', 'Ost', 'Übel', 'Uhr', 'Zoo']);
  });

  test('sharp s sorts as ss', () {
    // `removeDiacritics` alone maps it to a single s, which would file
    // "Straße" beside "Strase" instead of beside "Strasse".
    check(
      sorted(['Straße', 'Stramm', 'Strauss']),
    ).deepEquals(['Stramm', 'Straße', 'Strauss']);
  });

  test('the two spellings of one word stay adjacent and stable', () {
    check(
      sorted(['Straße', 'Strasse', 'Stramm']),
    ).deepEquals(['Stramm', 'Strasse', 'Straße']);
    // Same answer whichever order they arrived in: names that fold alike
    // fall back to comparing the originals, so the order is total.
    check(
      sorted(['Straße', 'Strasse']),
    ).deepEquals(sorted(['Strasse', 'Straße']));
  });

  test('case does not split a list into two blocks', () {
    check(
      sorted(['work', 'Admin', 'Books']),
    ).deepEquals(['Admin', 'Books', 'work']);
  });

  test('accents outside German fold too', () {
    check(
      sorted(['Zürich', 'Łódź', 'Ångström', 'Škoda', 'Çelik', 'Việt']),
    ).deepEquals(['Ångström', 'Çelik', 'Łódź', 'Škoda', 'Việt', 'Zürich']);
  });

  test('identical names compare equal', () {
    check(compareNames('work', 'work')).equals(0);
    check(compareNames('Work', 'work')).equals(0);
  });
}
