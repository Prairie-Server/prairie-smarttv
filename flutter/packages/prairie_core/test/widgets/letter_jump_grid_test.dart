import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

const _letters = [
  CatalogLetter(letter: 'A', position: 0),
  CatalogLetter(letter: 'M', position: 90),
  CatalogLetter(letter: 'T', position: 150),
];
const _index = CatalogLetterIndex(total: 200, letters: _letters, runs: _letters);

CatalogItem _title(int i) => CatalogItem(contentId: 'c$i', type: 'movie', title: 'Title $i');

CatalogSlots _window(int offset, int limit, {Set<int> hidden = const {}}) => CatalogSlots(
  slots: [for (var i = offset; i < offset + limit && i < 200; i++) hidden.contains(i) ? null : _title(i)],
  total: 200,
  snapshot: 'snap',
);

void main() {
  late List<(int, String?)> reads;
  late List<int> opened;

  setUp(() {
    reads = [];
    opened = [];
  });

  Future<void> pump(WidgetTester tester, {CatalogSlotsFetch? fetch, int? restorePosition}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: LetterJumpGrid(
            letters: _index,
            serverUrl: 'https://prairie.example',
            restorePosition: restorePosition,
            onOpen: (item, position) {
              expect(item.contentId, 'c$position');
              opened.add(position);
            },
            fetch: (offset, limit, snapshot) {
              reads.add((offset, snapshot));
              return fetch?.call(offset, limit, snapshot) ?? Future.value(_window(offset, limit));
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key, [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
  }

  AlphabetRail rail(WidgetTester tester) => tester.widget(find.byType(AlphabetRail));

  /// Goes right along the first row until the rail has focus.
  Future<void> toRail(WidgetTester tester) async {
    for (var i = 0; i < 20 && !rail(tester).focusNode.hasFocus; i++) {
      await press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(rail(tester).focusNode.hasFocus, isTrue);
  }

  testWidgets('a jump focuses the first title of the letter, passing letters without titles', (tester) async {
    await pump(tester);
    expect(rail(tester).current, 'A');
    await toRail(tester);
    await press(tester, LogicalKeyboardKey.arrowDown, 2);
    await press(tester, LogicalKeyboardKey.enter);
    expect(rail(tester).focusNode.hasFocus, isFalse);
    expect(rail(tester).current, 'T');
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [150]);
  });

  testWidgets('left from the rail goes back to the titles', (tester) async {
    await pump(tester);
    await toRail(tester);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(rail(tester).focusNode.hasFocus, isFalse);
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, hasLength(1));
  });

  testWidgets('a tap on a letter jumps', (tester) async {
    await pump(tester);
    await tester.tap(find.text('M'));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [90]);
  });

  testWidgets('a blank card keeps focus when its title loads', (tester) async {
    final gate = Completer<void>();
    await pump(
      tester,
      restorePosition: 90,
      fetch: (offset, limit, _) async {
        await gate.future;
        return _window(offset, limit);
      },
    );
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, isEmpty);
    gate.complete();
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [90]);
  });

  testWidgets('returns to the title it was left on, reading only what is in view', (tester) async {
    await pump(tester, restorePosition: 170);
    expect(rail(tester).current, 'T');
    expect(reads.map((r) => r.$1), isNot(contains(0)));
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [170]);
  });

  testWidgets('a jump to a hidden title lands on the next one', (tester) async {
    await pump(tester, fetch: (offset, limit, _) async => _window(offset, limit, hidden: {90, 91}));
    await tester.tap(find.text('M'));
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [92]);
  });

  testWidgets('reads again without a snapshot the server dropped', (tester) async {
    await pump(
      tester,
      fetch: (offset, limit, snapshot) async {
        if (snapshot != null) throw ApiError('Expired', 410);
        return _window(offset, limit);
      },
    );
    await tester.tap(find.text('T'));
    await tester.pumpAndSettle();
    expect(reads, containsAllInOrder([(0, null), (120, 'snap'), (120, null)]));
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [150]);
  });

  testWidgets('a failed read is tried again', (tester) async {
    var failures = 2;
    await pump(
      tester,
      fetch: (offset, limit, _) async {
        if (failures-- > 0) throw ApiError('Unavailable', 503);
        return _window(offset, limit);
      },
    );
    expect(find.text('Title 0'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('Title 0'), findsOneWidget);
  });
}
