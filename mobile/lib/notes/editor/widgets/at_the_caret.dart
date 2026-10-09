import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'caret_anchor.dart';

/// Draws [child] at a `#token` in a field, as Keep draws its label
/// suggestions: under the line being typed, its left edge at the `#`.
///
/// It fills the visible note area — the `Scaffold` body, between the app
/// bar and the bottom strip — as the top child of a `Stack` over the
/// note's scroll view, and draws only inside it.
///
/// ```yaml
/// stands:   under the caret's line, [gap] below it, while the child's
///           full height fits there; otherwise on the side of the line
///           with more room, cut to that room, its rows scrolling
///           inside it
/// sideways: its left at the `#`, held [margin] inside the area
/// follows:  the line, in the same frame: the anchor's link carries
///           it, and every scroll that moves the field — the person's,
///           or the field's own bringing its caret back into view —
///           chooses its side and height again. A line scrolled past
///           the area's edge takes the picker with it, cut there
/// decided:  at layout, after the field's own layout in the same frame
/// ```
///
/// **The `#`'s left, not the caret's**, so the picker stands still while
/// the word grows and moves only when the word goes to another line.
class AtTheCaret extends StatelessWidget {
  const AtTheCaret({
    required this.anchor,
    required this.start,
    required this.caret,
    required this.child,
    super.key,
  });

  /// The field the token is typed in.
  final CaretAnchor anchor;

  /// The unit offset of the `#`.
  final int start;

  /// The unit offset of the caret, at the token's end.
  final int caret;

  final Widget child;

  /// Between the line and the picker, so it does not touch the text.
  static const gap = 4.0;

  /// The note's text margin, which the picker keeps on either side.
  static const margin = 16.0;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: _FollowTheCaret(
        anchor: anchor,
        start: start,
        caret: caret,
        child: child,
      ),
    );
  }
}

class _FollowTheCaret extends SingleChildRenderObjectWidget {
  const _FollowTheCaret({
    required this.anchor,
    required this.start,
    required this.caret,
    required super.child,
  });

  final CaretAnchor anchor;
  final int start;
  final int caret;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFollowTheCaret(anchor: anchor, start: start, caret: caret);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFollowTheCaret renderObject,
  ) {
    renderObject.update(anchor: anchor, start: start, caret: caret);
  }
}

/// A follower whose offset from the field is decided at its own
/// layout, from the caret's line as the field has just laid it out.
///
/// **The field is read during this layout, not after the frame.** The
/// field and this sit under one `Stack`, which lays the scroll view out
/// first; a field that changed marks that `Stack` for layout, and it is
/// shallower than this, so the field's lines are new when they are read
/// here. Read after the frame, the picker would stand one frame at the
/// line the word has just left.
final class _RenderFollowTheCaret extends RenderFollowerLayer {
  _RenderFollowTheCaret({
    required CaretAnchor anchor,
    required int start,
    required int caret,
  }) : _anchor = anchor,
       _start = start,
       _caret = caret,
       super(link: anchor.link, showWhenUnlinked: false);

  CaretAnchor _anchor;
  int _start;
  int _caret;

  /// Whether the field could be read at the last layout; nothing is
  /// drawn or hit where it could not.
  var _placed = false;

  /// Takes what the screen drew, and lays out again every time. The
  /// field's lines can move with none of these changing — another
  /// device's edit above the caret, a picture arriving above the field
  /// — and each such change draws the screen again.
  void update({
    required CaretAnchor anchor,
    required int start,
    required int caret,
  }) {
    _anchor = anchor;
    _start = start;
    _caret = caret;
    link = anchor.link;
    markNeedsLayout();
  }

  /// The scroll positions that move the field, as the last layout found
  /// them. Each scroll lays this out again, in the frame that draws it:
  /// the follower's paint alone would carry the picker with the line
  /// but keep the side and height chosen for where the line was, and
  /// the field scrolls its caret's line back into view after the frame
  /// a `#` is typed on a line out of view.
  List<ScrollPosition> _scrolls = const [];

  void _listenTo(List<ScrollPosition> scrolls) {
    if (listEquals(scrolls, _scrolls)) return;
    for (final scroll in _scrolls) {
      scroll.removeListener(markNeedsLayout);
    }
    _scrolls = scrolls;
    for (final scroll in _scrolls) {
      scroll.addListener(markNeedsLayout);
    }
  }

  @override
  void detach() {
    _listenTo(const []);
    super.detach();
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    _listenTo(_anchor.scrolls);
    final child = this.child;
    if (child == null) return;
    final width = math.max(0.0, size.width - 2 * AtTheCaret.margin);
    child.layout(
      BoxConstraints(maxWidth: width, maxHeight: size.height),
      parentUsesSize: true,
    );
    _CaretRead? read;
    // The field's size is not this object's to read in a plain layout.
    invokeLayoutCallback<BoxConstraints>((_) => read = _read());
    _placed = read != null;
    if (read case final read?) {
      offset = _place(child, read, width) - read.origin;
    }
  }

  /// The field's top-left in this area, and the `#`'s and the caret's
  /// rectangles in the field.
  _CaretRead? _read() {
    final field = _anchor.field;
    final hash = _anchor.caretRect(_start);
    final caret = _anchor.caretRect(_caret);
    if (field == null || hash == null || caret == null) return null;
    final origin = MatrixUtils.transformPoint(
      field.getTransformTo(this),
      Offset.zero,
    );
    return (origin: origin, hash: hash, caret: caret);
  }

  /// Where the child's top-left goes in this area. A child cut to the
  /// room on its side is laid out again at that height.
  Offset _place(RenderBox child, _CaretRead read, double width) {
    final line = read.caret.shift(read.origin);
    final full = child.size.height;
    final below = size.height - line.bottom;
    final above = line.top;
    final under = full + AtTheCaret.gap <= below || below >= above;
    final room = math.max(0.0, (under ? below : above) - AtTheCaret.gap);
    if (room < full) {
      child.layout(
        BoxConstraints(maxWidth: width, maxHeight: room),
        parentUsesSize: true,
      );
    }
    final top = under
        ? line.bottom + AtTheCaret.gap
        : line.top - AtTheCaret.gap - child.size.height;
    final rightmost = size.width - AtTheCaret.margin - child.size.width;
    final left = clampDouble(
      read.hash.left + read.origin.dx,
      AtTheCaret.margin,
      math.max(AtTheCaret.margin, rightmost),
    );
    return Offset(left, top);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _placed && super.hitTest(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_placed) super.paint(context, offset);
  }
}

typedef _CaretRead = ({Offset origin, Rect hash, Rect caret});
