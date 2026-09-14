import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/notes/domain/note_attachment.dart';

const _hash =
    'a3f1b2c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f80';
const _otherHash =
    'b4e2c3d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8091';

Map<String, Object?> _entry({
  Object? hash = _hash,
  Object? mime = 'image/jpeg',
  Object? width = 3024,
  Object? height = 4032,
}) => {'hash': hash, 'mime': mime, 'width': width, 'height': height};

void main() {
  group('an attachment entry', () {
    test('survives a round trip through its own codec', () {
      const attachment = NoteAttachment(
        ciphertextHash: _hash,
        mime: 'image/jpeg',
        width: 3024,
        height: 4032,
      );

      final read = NoteAttachment.fromJson(attachment.toJson());

      check(read).equals(attachment);
    });

    test('emits no dimensions for a kind that is not drawn to a size', () {
      const memo = NoteAttachment(ciphertextHash: _hash, mime: 'audio/mp4');

      final json = memo.toJson();

      check(json.containsKey('width')).isFalse();
      check(json.containsKey('height')).isFalse();
      check(NoteAttachment.fromJson(json)).equals(memo);
    });

    test('compares by value, so an unchanged note is unchanged', () {
      const one = NoteAttachment(
        ciphertextHash: _hash,
        mime: 'image/png',
        width: 1,
        height: 2,
      );
      const same = NoteAttachment(
        ciphertextHash: _hash,
        mime: 'image/png',
        width: 1,
        height: 2,
      );

      check(one).equals(same);
      check(one.hashCode).equals(same.hashCode);
    });
  });

  group('an entry the reader refuses', () {
    test('one with no hash at all', () {
      check(
        () => NoteAttachment.fromJson(_entry(hash: null)),
      ).throws<FormatException>();
    });

    test('one whose address is not 64 lowercase hex', () {
      check(
        () => NoteAttachment.fromJson(_entry(hash: _hash.toUpperCase())),
      ).throws<FormatException>();
      check(
        () => NoteAttachment.fromJson(_entry(hash: 'deadbeef')),
      ).throws<FormatException>();
      check(
        () => NoteAttachment.fromJson(_entry(hash: 42)),
      ).throws<FormatException>();
    });

    test('one that does not say what its bytes are', () {
      check(
        () => NoteAttachment.fromJson(_entry(mime: null)),
      ).throws<FormatException>();
      check(
        () => NoteAttachment.fromJson(_entry(mime: '   ')),
      ).throws<FormatException>();
    });

    test('an image missing either dimension', () {
      check(
        () => NoteAttachment.fromJson(_entry(width: null)),
      ).throws<FormatException>();
      check(
        () => NoteAttachment.fromJson(_entry(height: null)),
      ).throws<FormatException>();
    });

    test('a dimension that is not a whole number of pixels', () {
      check(
        () => NoteAttachment.fromJson(_entry(width: 30.5)),
      ).throws<FormatException>();
    });

    test('an entry that is not an object', () {
      check(
        () => NoteAttachment.fromJson('the photo'),
      ).throws<FormatException>();
    });

    // Refused rather than skipped: a dropped entry is a reference that
    // vanishes. The next save pushes the note without the picture, and
    // nothing ever deletes its blob.
    test('and refusing one refuses the list it was in', () {
      check(
        () => NoteAttachment.listFromJson([
          _entry(),
          _entry(hash: 'not-an-address'),
        ]),
      ).throws<FormatException>();
    });
  });

  group('the list on a payload', () {
    test('an absent key is a note with no attachments', () {
      check(NoteAttachment.listFromJson(null)).isEmpty();
    });

    test('is read in the order the note holds them', () {
      final read = NoteAttachment.listFromJson([
        _entry(),
        _entry(hash: _otherHash, mime: 'audio/mp4', width: null, height: null),
      ]);

      check(
        read.map((each) => each.ciphertextHash),
      ).deepEquals([_hash, _otherHash]);
    });

    test('a list that is not one is refused', () {
      check(
        () => NoteAttachment.listFromJson({'hash': _hash}),
      ).throws<FormatException>();
    });
  });
}
