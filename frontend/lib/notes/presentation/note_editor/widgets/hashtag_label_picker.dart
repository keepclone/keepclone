import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:appflowy_editor/appflowy_editor.dart';

import '../../../domain/label_hashtag.dart';
import '../../../domain/label_index.dart';
import 'inline_label_picker.dart';

/// What a picked row means: complete that hashtag with that name.
typedef HashtagChosen =
    Future<void> Function(LocatedHashtag located, String name);

/// Wraps the body editor and offers labels while a `#label` is being typed.
///
/// **The card's state is derived, not tracked.** Every time the selection
/// notifier fires, the hashtag under the caret is recomputed from the
/// document, and that one rule covers everything the card has to do:
///
/// - typing `#` at the start of a word opens it, and `a#b` does not;
/// - typing on keeps it open with a narrower list;
/// - a space, deleting the `#`, or moving the caret away closes it;
/// - Escape closes it too, because AppFlowy's own escape binding sets
///   `selection = null` and this asks the selection.
///
/// [EditorState.apply] ends by assigning the selection, and
/// `PropertyValueNotifier` fires on every assignment rather than only on a
/// change, so that notifier really does see every keystroke. The markup
/// toolbar leans on the same property.
///
/// The one thing it does track is [_dismissed]. A completion leaves `#Work`
/// behind with the caret at its end, which is a perfectly good hashtag the
/// recomputation would reopen the card on immediately.
class HashtagLabelPicker extends StatefulWidget {
  const HashtagLabelPicker({
    super.key,
    required this.editorState,
    required this.labels,
    required this.onChosen,
    required this.enabled,
    required this.child,
  });

  /// The editor whose caret is watched. May be replaced -- a version
  /// arriving from the account brings a whole new [EditorState] -- which is
  /// why the listener is moved in `didUpdateWidget` rather than attached
  /// once.
  final EditorState editorState;

  /// The account's labels, which decide what is offered and in what order.
  final LabelIndex labels;

  final HashtagChosen onChosen;

  /// Whether a label may be attached at all. False for a note this device
  /// may not write: a picker that offered a label it could not attach would
  /// make read-only a lie (ADR-0024).
  final bool enabled;

  final Widget child;

  @override
  State<HashtagLabelPicker> createState() => _HashtagLabelPickerState();
}

/// Which hashtag is meant, for deciding whether two frames are looking at
/// the same one. Its text is not part of it: typing into a hashtag does not
/// make it a different hashtag.
typedef _Token = ({Path path, int start});

class _HashtagLabelPickerState extends State<HashtagLabelPicker> {
  static const _cardWidth = 280.0;
  static const _cardMaxHeight = 220.0;

  /// Between the caret's line and the card, so the card does not sit on the
  /// text being typed.
  static const _gap = 4.0;

  final _portal = OverlayPortalController();

  LocatedHashtag? _showing;
  Rect? _caret;
  _Token? _dismissed;
  bool _refreshQueued = false;

  @override
  void initState() {
    super.initState();
    widget.editorState.selectionNotifier.addListener(_queueRefresh);
  }

  @override
  void didUpdateWidget(HashtagLabelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editorState != widget.editorState) {
      oldWidget.editorState.selectionNotifier.removeListener(_queueRefresh);
      widget.editorState.selectionNotifier.addListener(_queueRefresh);
    }
    // The label set changing can empty the card out from under the user, and
    // read-only arriving mid-edit has to take it away.
    _queueRefresh();
  }

  @override
  void dispose() {
    widget.editorState.selectionNotifier.removeListener(_queueRefresh);
    super.dispose();
  }

  /// Recomputes after the frame, and only once per frame.
  ///
  /// [EditorState.selectionRects] reads render objects, which while the
  /// notifier is firing still describe where the caret was *before* the
  /// keystroke. Placing the card from here directly puts it one character
  /// behind the text it belongs to.
  void _queueRefresh() {
    if (_refreshQueued) return;
    _refreshQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshQueued = false;
      if (mounted) _refresh();
    });
  }

  void _refresh() {
    final located = widget.enabled
        ? hashtagUnderCaret(widget.editorState)
        : null;
    final token = located == null ? null : _tokenOf(located);

    // A dismissal silences the hashtag it was made on and nothing else, so
    // deleting the `#` and typing it again asks the question afresh.
    if (!_sameToken(_dismissed, token)) _dismissed = null;

    if (located == null ||
        _dismissed != null ||
        !_hasSomethingToOffer(located)) {
      _hide();
      return;
    }

    final caret = _caretRect();
    if (caret == null) {
      _hide();
      return;
    }

    setState(() {
      _showing = located;
      _caret = caret;
    });
    _portal.show();
  }

  void _hide() {
    if (_showing == null) return;
    setState(() {
      _showing = null;
      _caret = null;
    });
    _portal.hide();
  }

  bool _hasSomethingToOffer(LocatedHashtag located) {
    final query = located.hashtag.query;
    return widget.labels.matching(query).isNotEmpty ||
        widget.labels.nameToCreate(query) != null;
  }

  static _Token _tokenOf(LocatedHashtag located) =>
      (path: located.path, start: located.hashtag.start);

  static bool _sameToken(_Token? a, _Token? b) =>
      a != null &&
      b != null &&
      a.start == b.start &&
      listEquals(a.path, b.path);

  Rect? _caretRect() {
    final rects = widget.editorState.selectionRects();
    return rects.isEmpty ? null : rects.first;
  }

  Future<void> _choose(String name) async {
    final located = _showing;
    if (located == null) return;
    // Recorded before the completion runs: it leaves the same hashtag in
    // place, only spelled out, and the card must not come straight back.
    _dismissed = _tokenOf(located);
    _hide();
    await widget.onChosen(located, name);
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _buildCard,
      child: widget.child,
    );
  }

  Widget _buildCard(BuildContext context) {
    final located = _showing;
    final caret = _caret;
    if (located == null || caret == null) return const SizedBox.shrink();

    final query = located.hashtag.query;
    final screen = MediaQuery.sizeOf(context);
    return Positioned(
      left: _leftWithin(screen, caret),
      top: _topWithin(screen, caret),
      width: _cardWidth,
      child: InlineLabelPicker(
        matches: widget.labels.matching(query),
        nameToCreate: widget.labels.nameToCreate(query),
        maxHeight: _cardMaxHeight,
        onSelect: (label) => _choose(label.name),
        onCreate: _choose,
      ),
    );
  }

  double _leftWithin(Size screen, Rect caret) =>
      caret.left.clamp(0.0, _atLeastZero(screen.width - _cardWidth));

  /// Below the caret's line, or above it when there is no room below --
  /// which on a phone with the keyboard up is most of the time.
  double _topWithin(Size screen, Rect caret) {
    final below = caret.bottom + _gap;
    if (below + _cardMaxHeight <= screen.height) return below;
    return _atLeastZero(caret.top - _gap - _cardMaxHeight);
  }

  static double _atLeastZero(double value) => value < 0 ? 0 : value;
}
