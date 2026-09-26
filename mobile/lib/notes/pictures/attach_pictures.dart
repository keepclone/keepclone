import 'package:logging/logging.dart';

import '../../core/core_bindings.dart';
import 'picking/picked_picture.dart';

final _logger = Logger('attachPictures');

/// Why one picture of a pick did not go on the note.
enum PictureRefusal {
  /// The core refused it against one of its caps, bytes or pixels.
  tooLarge,

  /// Nothing here or in the core can draw it: the decoder found no
  /// frame, or the core read no picture in the bytes.
  cannotBeDrawn,

  /// Anything else — the session went, the view moved, the core was not
  /// there. Nothing about the picture follows from it.
  couldNotAttach,
}

/// What an attach throws for a picture the note no longer takes: it
/// was trashed, found gone or closed while the pick was out.
///
/// Nothing was refused and nothing went on. Whatever ended the note
/// says so in its own sentence, which a sentence about the pictures
/// would replace, so such a picture is not counted, not said and not
/// logged as a fault.
final class NoteTakesNoPictures implements Exception {
  const NoteTakesNoPictures();

  @override
  String toString() => 'NoteTakesNoPictures';
}

/// Puts every picture of a pick on the note, and answers what to say
/// about the ones that did not go on — null when they all did.
///
/// **One picture's refusal does not cost the others.** Each is judged
/// on its own inside its own `try`, so a pick of five holding one the
/// decoder cannot read still puts four on the note. There is no batch
/// attach in the core, and they go one after another: each is a buffer
/// of about a megabyte crossing the bridge.
///
/// [attach] answers the core's refusal, or null for a picture that
/// went on. It holds no rule: which refusal means what is read off the
/// core's typed [Failure] and nothing is re-derived here. Its one
/// expected throw is [NoteTakesNoPictures]; anything else it throws is
/// a fault, logged severe and said as a picture that could not be
/// attached.
Future<String?> attachPictures(
  List<Picked> pictures,
  Future<Failure?> Function(PickedPicture picture) attach,
) async {
  final refused = <PictureRefusal>[];
  for (final picture in pictures) {
    final refusal = await _attachOne(picture, attach);
    if (refusal != null) refused.add(refusal);
  }
  return refused.isEmpty ? null : whatDidNotGoOn(refused);
}

/// Why [picture] did not go on, or null when there is nothing to say
/// about it: it went on, or the note no longer takes pictures.
Future<PictureRefusal?> _attachOne(
  Picked picture,
  Future<Failure?> Function(PickedPicture picture) attach,
) async {
  if (picture is! PickedPicture) return PictureRefusal.cannotBeDrawn;
  try {
    final failure = await attach(picture);
    return failure == null ? null : refusalFor(failure);
  } on NoteTakesNoPictures {
    return null;
  } on Object catch (error, stackTrace) {
    _logger.severe('could not attach a picture', error, stackTrace);
    return PictureRefusal.couldNotAttach;
  }
}

/// What a refusal of the core's says about the picture.
PictureRefusal refusalFor(Failure failure) => switch (failure) {
  Failure_PictureTooLarge() ||
  Failure_PictureTooManyPixels() => PictureRefusal.tooLarge,
  Failure_PictureUnreadable() => PictureRefusal.cannotBeDrawn,
  _ => PictureRefusal.couldNotAttach,
};

/// One sentence for everything a pick did not attach.
///
/// One rather than one each: several notices in a row are one notice,
/// because each replaces the last. The reason is named only when every
/// picture was refused for the same one — a mixed pick has no single
/// thing to tell the person to do.
String whatDidNotGoOn(List<PictureRefusal> refused) {
  final count = refused.length;
  final reasons = refused.toSet();
  final named = switch (reasons.length == 1 ? reasons.single : null) {
    PictureRefusal.tooLarge => 'too large to attach.',
    PictureRefusal.cannotBeDrawn => 'in a format this app cannot show.',
    _ => null,
  };
  if (named == null) {
    return count == 1
        ? 'That picture could not be attached.'
        : '$count pictures could not be attached.';
  }
  return count == 1 ? 'That picture is $named' : '$count pictures are $named';
}
