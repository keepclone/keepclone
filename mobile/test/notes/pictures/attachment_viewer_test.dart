import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/attachment_viewer.dart';
import 'package:keepclone/notes/pictures/picture_source.dart';

import 'picture_fixture.dart';

/// The viewer's caller, as the editor is: it holds the note's pictures,
/// takes one off when told, and rebuilds the viewer from what is left.
final class _Note {
  _Note(this.pictures);

  List<CardAttachment> pictures;
  final removed = <String>[];
  late StateSetter _redraw;

  Future<void> remove(CardAttachment picture) async {
    removed.add(picture.hash);
    leaveOut(picture.hash);
  }

  /// The note read again without [hash], as the core answers it once it
  /// learnt the account deleted that picture: nobody here removed it.
  void leaveOut(String hash) {
    _redraw(() {
      pictures = [
        for (final each in pictures)
          if (each.hash != hash) each,
      ];
    });
  }

  Widget viewer({required int at, bool deletable = true}) => StatefulBuilder(
    builder: (context, setState) {
      _redraw = setState;
      return AttachmentViewer(
        attachments: pictures,
        initialIndex: at,
        onRemove: deletable ? remove : null,
      );
    },
  );
}

/// Pushes the viewer over a page, as the editor pushes it, so a pop
/// has somewhere to go.
Future<void> _open(
  WidgetTester tester,
  _Note note, {
  int at = 0,
  bool deletable = true,
}) async {
  await pumpUnderSource(
    tester,
    PictureCore(),
    Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => _mountedAgain(
              PictureSource.maybeOf(context)!,
              note.viewer(at: at, deletable: deletable),
            ),
          ),
        ),
        child: const Text('the note'),
      ),
    ),
  );
  await tester.tap(find.text('the note'));
  await tester.pumpAndSettle();
}

/// A pushed route is not under the page that pushed it, so the source
/// is mounted over it again, as the editor does.
Widget _mountedAgain(PictureSource source, Widget child) => PictureSource(
  core: source.core,
  arrivals: source.arrivals,
  presence: source.presence,
  child: child,
);

void main() {
  testWidgets('it opens on the picture tapped, counting all of them', (
    tester,
  ) async {
    final note = _Note([picture('v1'), picture('v2'), picture('v3')]);

    await _open(tester, note, at: 1);

    expect(find.text('Image 2 of 3'), findsOneWidget);
  });

  testWidgets('a swipe moves to the next picture', (tester) async {
    final note = _Note([picture('v1'), picture('v2')]);
    await _open(tester, note);

    await tester.fling(find.byType(PageView), const Offset(-600, 0), 1500);
    await tester.pumpAndSettle();

    expect(find.text('Image 2 of 2'), findsOneWidget);
  });

  testWidgets('a pinch zooms the picture on screen', (tester) async {
    final note = _Note([picture('v1'), picture('v2')]);
    await _open(tester, note);

    await _pinchOpen(tester);

    final zoom = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!;
    check(zoom.value.getMaxScaleOnAxis()).isGreaterThan(1);
  });

  testWidgets('a picture whose bytes arrive while it is on screen is asked '
      'for again', (tester) async {
    // The viewer draws the picture whole, through the provider with no
    // size of its own, so its failed load is the one the cache keeps.
    final core = PictureCore();
    final note = _Note([picture('v1')]);
    await pumpUnderSource(tester, core, note.viewer(at: 0));
    check(core.asked('v1')).equals(1);

    core.client.raise(const CoreEvent.attachmentsArrived(hashes: ['v1']));
    await tester.pump();
    await tester.pump();

    check(core.asked('v1')).equals(2);
  });

  group('deleting asks first', () {
    testWidgets('Cancel deletes nothing', (tester) async {
      final note = _Note([picture('v1'), picture('v2')]);
      await _open(tester, note);

      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      expect(find.text('Delete this image?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      check(note.removed).isEmpty();
    });

    testWidgets('the question says the delete cannot be undone', (
      tester,
    ) async {
      await _open(tester, _Note([picture('v1')]));

      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();

      expect(find.text('This cannot be undone.'), findsOneWidget);
    });

    testWidgets('Delete takes off the picture on screen', (tester) async {
      final note = _Note([picture('v1'), picture('v2')]);
      await _open(tester, note, at: 1);

      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      check(note.removed).deepEquals(['v2']);
      expect(find.text('Image'), findsOneWidget);
    });

    testWidgets('the page after a zoomed picture that was deleted still '
        'turns', (tester) async {
      final note = _Note([picture('v1'), picture('v2'), picture('v3')]);
      await _open(tester, note);
      await _pinchOpen(tester);

      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.fling(find.byType(PageView), const Offset(-600, 0), 1500);
      await tester.pumpAndSettle();

      check(note.removed).deepEquals(['v1']);
      expect(find.text('Image 2 of 2'), findsOneWidget);
    });

    testWidgets('deleting the last picture closes the viewer', (tester) async {
      final note = _Note([picture('v1')]);
      await _open(tester, note);

      await tester.tap(find.bySemanticsLabel('Delete this image'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(find.byType(AttachmentViewer), findsNothing);
      expect(find.text('the note'), findsOneWidget);
    });
  });

  group('a picture the account deleted', () {
    testWidgets('a page whose load answers it deleted says no sentence', (
      tester,
    ) async {
      final core = PictureCore()
        ..refusals['d1'] = const Failure.blobDeleted(hash: 'd1');

      await pumpUnderSource(tester, core, _Note([picture('d1')]).viewer(at: 0));

      expect(find.text('This image cannot be displayed.'), findsNothing);
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
    });

    testWidgets('a page whose bytes are not the picture named still says '
        'so', (tester) async {
      final core = PictureCore()
        ..refusals['d2'] = const Failure.blobAddressMismatch(
          expected: 'd2',
          actual: 'other',
        );

      await pumpUnderSource(tester, core, _Note([picture('d2')]).viewer(at: 0));

      expect(find.text('This image cannot be displayed.'), findsOneWidget);
    });

    testWidgets('the list coming back without the picture on screen shows '
        'the one in its place, counting one fewer', (tester) async {
      final note = _Note([picture('d3'), picture('d4'), picture('d5')]);
      await _open(tester, note, at: 1);

      note.leaveOut('d4');
      await tester.pumpAndSettle();

      expect(find.text('Image 2 of 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('d5')), findsOneWidget);
      check(note.removed).isEmpty();
    });

    testWidgets('the list coming back without its only picture closes the '
        'viewer', (tester) async {
      final note = _Note([picture('d6')]);
      await _open(tester, note);

      note.leaveOut('d6');
      await tester.pumpAndSettle();

      expect(find.byType(AttachmentViewer), findsNothing);
    });
  });

  testWidgets('a note that takes no edits offers no deletion', (tester) async {
    await _open(tester, _Note([picture('v1')]), deletable: false);

    expect(find.bySemanticsLabel('Delete this image'), findsNothing);
  });

  group('the caption says what the mark cannot', () {
    testWidgets('a picture refused as too large names its remedy', (
      tester,
    ) async {
      await _open(tester, _Note([picture('c1', delivery: Delivery.tooLarge)]));

      expect(
        find.text('Too large for this server. Delete it from the note.'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Too large to upload'), findsOneWidget);
    });

    testWidgets('a picture waiting for space says so', (tester) async {
      final core = PictureCore(accountState: AccountState.full);
      final presence = await core.presence();
      final note = _Note([picture('c2', delivery: Delivery.owed)]);

      await pumpUnderSource(
        tester,
        core,
        note.viewer(at: 0),
        presence: presence,
      );

      expect(find.text('Waiting for space on your account.'), findsOneWidget);
    });

    testWidgets('a picture merely owed says nothing but its mark', (
      tester,
    ) async {
      await _open(tester, _Note([picture('c3', delivery: Delivery.owed)]));

      expect(find.bySemanticsLabel('Not uploaded yet'), findsOneWidget);
      expect(find.textContaining('space'), findsNothing);
      expect(find.textContaining('Too large'), findsNothing);
    });
  });
}

/// Two fingers spreading apart over the page on screen.
Future<void> _pinchOpen(WidgetTester tester) async {
  final centre = tester.getCenter(find.byType(PageView));
  final first = await tester.startGesture(centre - const Offset(20, 0));
  final second = await tester.startGesture(centre + const Offset(20, 0));
  await tester.pump();
  await first.moveTo(centre - const Offset(120, 0));
  await second.moveTo(centre + const Offset(120, 0));
  await tester.pump();
  await first.up();
  await second.up();
  await tester.pumpAndSettle();
}
