import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../../domain/attachable_image.dart';

final _logger = Logger('attachPictures');

/// Puts every picture a pick handed over onto the note, and answers what to
/// say about the ones that did not go on — null when they all did.
///
/// **One picture's refusal does not cost the others.** Each is judged on its
/// own bytes, so a gallery pick of five that holds one screenshot in a format
/// this client cannot draw still puts four on the note. That is the whole
/// reason this is a loop with a `try` inside it rather than around it.
///
/// They go on one after another, because each seals a blob and two at once
/// would be two multi-megabyte buffers for no gain. Each appears as it lands,
/// through the attachment watch that already feeds the grid.
///
/// Separated from the screen so that this rule is provable without a device,
/// a picker or an account's keys: [attach] is the only thing it touches, and
/// a caller that refuses the second of three is a test.
Future<String?> attachPictures(
  List<Uint8List> pictures,
  Future<void> Function(Uint8List picture) attach,
) async {
  final refused = <ImageRefusal>[];
  var failed = 0;
  for (final picture in pictures) {
    try {
      await attach(picture);
    } on ImageRefused catch (refusal) {
      refused.add(refusal.reason);
    } on Object catch (error, stackTrace) {
      // Not a judgement about the picture but a device that could not keep
      // it: said out loud here, because the sentence the user gets cannot
      // carry it.
      _logger.severe('could not attach a picture', error, stackTrace);
      failed++;
    }
  }
  if (refused.isEmpty && failed == 0) return null;
  return _whatDidNotGoOn(refused, failed);
}

/// One sentence for everything a pick did not attach.
///
/// One rather than one each: several notices in a row are one notice as far
/// as the user is concerned, because each replaces the last. The reason is
/// named only when every picture was refused for the same one — a mixed pick
/// has no single thing to tell the user to do about it.
String _whatDidNotGoOn(List<ImageRefusal> refused, int failed) {
  final count = refused.length + failed;
  if (failed > 0 || refused.toSet().length > 1) {
    return count == 1
        ? 'That picture could not be attached.'
        : '$count pictures could not be attached.';
  }
  final subject = count == 1 ? 'That picture is' : '$count pictures are';
  return switch (refused.first) {
    ImageRefusal.tooLarge => '$subject too large to attach.',
    ImageRefusal.cannotBeDrawn => '$subject in a format this app cannot show.',
  };
}
