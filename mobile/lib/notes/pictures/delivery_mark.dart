import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import 'picture_source.dart';

/// What a picture says about the account holding its bytes.
///
/// The core names the state (`CardAttachment.delivery`) and supplies no
/// words; the words below are this shell's, and they are the ones
/// `frontend/` shipped.
enum PictureMark {
  /// The account holds it, or it was never this device's to send.
  none,

  /// Owed to the account, and going up on a later pass.
  owed,

  /// Owed to the account, which is full.
  waitingForSpace,

  /// Refused by the account as too large, for good: the person removes
  /// or replaces it, and nothing sends it again.
  tooLarge,
}

/// The tile's name for each mark, and the viewer's caption for the two
/// that have a remedy worth a sentence.
abstract final class PictureMarkWords {
  static const owed = 'Not uploaded yet';
  static const waitingForSpace = 'Not uploaded yet, waiting for space';
  static const tooLarge = 'Too large to upload';
  static const waitingCaption = 'Waiting for space on your account.';
  static const tooLargeCaption =
      'Too large for this server. Delete it from the note.';
}

/// The one join this slice makes: the core's delivery with whether the
/// account is full, which the core documents as the shell's to make
/// rather than a fourth variant.
///
/// Too large wins over a full account: a picture refused whatever the
/// account holds is not waiting for space.
PictureMark markOf(Delivery delivery, {required bool accountFull}) =>
    switch (delivery) {
      Delivery.delivered => PictureMark.none,
      Delivery.tooLarge => PictureMark.tooLarge,
      Delivery.owed =>
        accountFull ? PictureMark.waitingForSpace : PictureMark.owed,
    };

/// Builds [builder] with the mark [delivery] makes, again each time the
/// sync presence moves while the picture is owed.
///
/// The presence is read through [PictureSource] and never looked up
/// from the sync slice's scope, which a pushed route is not under.
class PictureMarkBuilder extends StatelessWidget {
  const PictureMarkBuilder({
    required this.delivery,
    required this.builder,
    super.key,
  });

  final Delivery delivery;
  final Widget Function(BuildContext context, PictureMark mark) builder;

  @override
  Widget build(BuildContext context) {
    final presence = PictureSource.maybeOf(context)?.presence;
    if (delivery != Delivery.owed || presence == null) {
      return builder(context, markOf(delivery, accountFull: false));
    }
    return ListenableBuilder(
      listenable: presence,
      builder: (context, _) => builder(
        context,
        markOf(
          delivery,
          accountFull: presence.status?.accountState == AccountState.full,
        ),
      ),
    );
  }
}

/// The mark in a tile's corner: a cloud on a dark circle while the
/// picture is owed, a red "!" once the account refused it.
///
/// **An overlay, never a size.** Whoever places it keeps the picture's
/// box as it was, and a tile too small to hold it wears none. The
/// cloud's colours are not the theme's: it stands on a photograph in
/// either brightness. The "!" is the theme's error colour, because it
/// is an error before it is an overlay.
class DeliveryBadge extends StatelessWidget {
  const DeliveryBadge({required this.delivery, super.key});

  /// The smallest shorter side a tile may have and still wear the mark:
  /// a row of panoramas is a few pixels tall.
  static const double smallestTile = 32;

  /// How far the mark sits in from its corner.
  static const double inset = 4;

  static const double _diameter = 24;
  static const double _glyph = 16;

  final Delivery delivery;

  @override
  Widget build(BuildContext context) {
    return PictureMarkBuilder(
      delivery: delivery,
      builder: (context, mark) => switch (mark) {
        PictureMark.none => const SizedBox.shrink(),
        PictureMark.owed => const _OnItsWay(label: PictureMarkWords.owed),
        PictureMark.waitingForSpace => const _OnItsWay(
          label: PictureMarkWords.waitingForSpace,
        ),
        PictureMark.tooLarge => const _TooLarge(),
      },
    );
  }
}

class _OnItsWay extends StatelessWidget {
  const _OnItsWay({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: label,
      child: const ExcludeSemantics(
        child: _Circle(
          fill: Colors.black54,
          glyph: Icons.cloud_upload_outlined,
          ink: Colors.white,
        ),
      ),
    );
  }
}

class _TooLarge extends StatelessWidget {
  const _TooLarge();

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: PictureMarkWords.tooLarge,
      child: ExcludeSemantics(
        child: _Circle(
          fill: colours.error,
          glyph: Icons.priority_high,
          ink: colours.onError,
        ),
      ),
    );
  }
}

class _Circle extends StatelessWidget {
  const _Circle({required this.fill, required this.glyph, required this.ink});

  final Color fill;
  final IconData glyph;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
      child: SizedBox.square(
        dimension: DeliveryBadge._diameter,
        child: Icon(glyph, size: DeliveryBadge._glyph, color: ink),
      ),
    );
  }
}

/// The sentence the tile's mark has no room for, at the foot of the
/// viewer's page: a full account, or a picture refused as too large.
///
/// Too large names its remedy, Delete, which is the viewer's own; a
/// full account names none, because what frees space is not this
/// picture's to do. A picture merely owed says nothing more than its
/// mark, which goes a moment later.
class DeliveryCaption extends StatelessWidget {
  const DeliveryCaption({required this.delivery, super.key});

  final Delivery delivery;

  @override
  Widget build(BuildContext context) {
    return PictureMarkBuilder(
      delivery: delivery,
      builder: (context, mark) => switch (mark) {
        PictureMark.none || PictureMark.owed => const SizedBox.shrink(),
        PictureMark.waitingForSpace => const _Caption(
          PictureMarkWords.waitingCaption,
        ),
        PictureMark.tooLarge => const _Caption(
          PictureMarkWords.tooLargeCaption,
        ),
      },
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.bottomLeft,
      child: DecoratedBox(
        // The picture may run under the foot of the page, so the
        // sentence gets a ground of its own to be read against.
        decoration: const BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.all(Radius.circular(4)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(text, style: const TextStyle(color: Colors.white)),
        ),
      ),
    );
  }
}
