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

  group('namesMatch', () {
    test('names that sort as one thing count as one name', () {
      // The coupling the pair exists for. Before this rule, the two
      // spellings sorted side by side and still counted as two labels.
      check(namesMatch('Straße', 'Strasse')).isTrue();
      check(
        sorted(['Straße', 'Zoo', 'Strasse']),
      ).deepEquals(['Strasse', 'Straße', 'Zoo']);
    });

    test('case and accents fold, as they do in the order', () {
      check(namesMatch('Work', 'work')).isTrue();
      check(namesMatch('Ärzte', 'arzte')).isTrue();
      check(namesMatch('Zürich', 'zurich')).isTrue();
      check(namesMatch('Łódź', 'Lodz')).isTrue();
    });

    test('different names do not match', () {
      check(namesMatch('work', 'werk')).isFalse();
      check(namesMatch('Straße', 'Strasser')).isFalse();
      check(namesMatch('work', '')).isFalse();
    });

    test('comparing equal is not the test for the same name', () {
      // compareNames breaks a fold tie with the originals so the order is
      // total, which is exactly why it must not be used as equality: it
      // separates the pair this rule joins.
      check(compareNames('Straße', 'Strasse')).not((it) => it.equals(0));
      check(namesMatch('Straße', 'Strasse')).isTrue();
    });

    test('whitespace is not trimmed', () {
      // Trimming here would put equality back out of step with the order,
      // which sorts " work" nowhere near "work". Callers trim their input.
      check(namesMatch(' work', 'work')).isFalse();
    });
  });

  group('foldName', () {
    test('a stored key sorts by the same rule the comparison does', () {
      // What `notes.title_folded` holds, so the notes list -- which orders
      // in SQL, where a Dart comparator cannot reach -- files a name where
      // the label lists file it.
      check(foldName('Ärzte')).equals('arzte');
      check(foldName('Zoo')).equals('zoo');
      check(
        ['Zoo', 'Ärzte', 'apple', 'Zebra', 'Apfel'].map(foldName).toList()
          ..sort(),
      ).deepEquals(['apfel', 'apple', 'arzte', 'zebra', 'zoo']);
    });

    test('sharp s expands, so it keys beside ss and not beside s', () {
      check(foldName('Straße')).equals('strasse');
    });

    test('an untitled name folds to the empty key', () {
      // Which is what buckets an untitled note out of the alphabet: the
      // notes list orders `title_folded = ''` last.
      check(foldName('')).equals('');
    });

    test('whitespace is not trimmed, so a blank title is not empty', () {
      // Deliberate, for the reason namesMatch does not trim: a rule that
      // disagreed with itself is what this module exists to avoid. A
      // whitespace-only title therefore keys into the titled run.
      check(foldName('  ')).equals('  ');
    });
  });

  group('nameContains', () {
    test('a filter folds the same way the order does', () {
      // The point of sharing the fold: typing either spelling has to find
      // the entry typing it again would refuse to create.
      check(nameContains('Straße', 'strasse')).isTrue();
      check(nameContains('Strasse', 'straße')).isTrue();
    });

    test('case and accents fold on both sides', () {
      check(nameContains('Ärzte', 'arz')).isTrue();
      check(nameContains('Zürich', 'ZUR')).isTrue();
    });

    test('it matches anywhere in the name, not only the start', () {
      check(nameContains('Workout', 'out')).isTrue();
    });

    test('an empty query matches everything', () {
      // Which is what an untouched filter field should show.
      check(nameContains('anything', '')).isTrue();
    });

    test('a name that does not contain it does not match', () {
      check(nameContains('work', 'workout')).isFalse();
      check(nameContains('Zoo', 'arz')).isFalse();
    });
  });
}
