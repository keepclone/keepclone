import 'package:flutter/widgets.dart';

/// The card in the hand: a copy drawn on the overlay, above every other
/// card and outside the section's clip, following the finger.
///
/// **A copy, and the gesture is not its.** The press that lifted the
/// card is running on the recognizer of the card still in the list, so
/// this one ignores the pointer; were it to take it, the drop would
/// never reach the list.
///
/// Its position is a value of its own, so following the finger rebuilds
/// one positioned box rather than the section.
final class FloatingCard {
  /// Draws [card] at [at], in global coordinates, [size] big.
  FloatingCard.show(
    BuildContext context, {
    required Widget card,
    required Offset at,
    required this.size,
  }) : _overlay = Overlay.of(context) {
    _at.value = at;
    _entry = OverlayEntry(builder: (_) => _following(card));
    _overlay.insert(_entry);
  }

  final OverlayState _overlay;
  final Size size;
  final _at = ValueNotifier(Offset.zero);
  late final OverlayEntry _entry;

  /// Where the card is drawn, in global coordinates.
  Rect get globalRect => _at.value & size;

  void moveTo(Offset global) => _at.value = global;

  void remove() {
    _entry
      ..remove()
      ..dispose();
    _at.dispose();
  }

  Widget _following(Widget card) => ValueListenableBuilder<Offset>(
    valueListenable: _at,
    child: IgnorePointer(child: card),
    builder: (context, global, child) {
      final local = _toOverlay(global);
      return Positioned(
        left: local.dx,
        top: local.dy,
        width: size.width,
        height: size.height,
        child: child!,
      );
    },
  );

  /// [global] in the overlay's own coordinates, which are the screen's
  /// only when the overlay happens to fill it.
  Offset _toOverlay(Offset global) {
    final box = _overlay.context.findRenderObject();
    return box is RenderBox ? box.globalToLocal(global) : global;
  }
}
