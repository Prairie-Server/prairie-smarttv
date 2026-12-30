// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

void main() {
  test('the focus outline is drawn outside the card, where artwork cannot cover it', () {
    final focused = prairieCardBorder(focused: true);
    expect(focused.top.strokeAlign, BorderSide.strokeAlignOutside);
    expect(focused.top.color, prairieCardFocusOutline);
    expect(focused.top.width, prairieCardFocusOutlineWidth);
    expect(prairieCardBorder(focused: false).top.color, isNot(prairieCardFocusOutline));
    expect(prairieCardBorder(focused: false, resting: Colors.transparent).top.color, Colors.transparent);
  });

  test('an episode takes the season poster, then the series one, then its own', () {
    String? poster(String type, Map<String, dynamic> art) =>
        catalogItemFromJson({'content_id': 'c', 'type': type, 'title': 'T', ...art}).posterUrl;

    expect(poster('episode', {'poster_url': 'own', 'season_poster_url': 'season', 'series_poster_url': 'series'}), 'season');
    expect(poster('episode', {'season_poster_url': ' ', 'series_poster_url': 'series'}), 'series');
    expect(poster('episode', {'poster_url': 'own'}), 'own');
    expect(poster('episode', {}), isNull);
    expect(poster('movie', {'poster_url': 'own', 'series_poster_url': 'series'}), 'own');
  });

  testWidgets('moving down to a row brings all of it on screen, title included', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Widget row(String name) => MediaRow<int>(
      title: name,
      items: const [0, 1, 2],
      itemBuilder: (context, item, index) => PosterCard(
        title: '$name $index',
        serverUrl: 'https://prairie.example',
        posterUrl: null,
        autofocus: name == 'A' && index == 0,
        onTap: () {},
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: Column(children: [for (final name in ['A', 'B', 'C', 'D']) row(name)])),
        ),
      ),
    );
    await tester.pumpAndSettle();

    void expectWhole(String name) {
      final box = tester.getRect(find.ancestor(of: find.text('$name 0'), matching: find.byType(MediaRow<int>)));
      expect(box.center.dy, closeTo(270, 1));
      expect(tester.getRect(find.text(name)).top, greaterThan(0));
    }

    for (final (key, name) in [
      (LogicalKeyboardKey.arrowDown, 'B'),
      (LogicalKeyboardKey.arrowDown, 'C'),
      (LogicalKeyboardKey.arrowUp, 'B'),
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expectWhole(name);
    }
  });

  testWidgets('a focused grid card is scrolled clear of the screen edge', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GridView(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 4, mainAxisExtent: 440),
            children: [
              for (var i = 0; i < 24; i++)
                PosterCard(
                  title: 'T$i',
                  serverUrl: 'https://prairie.example',
                  posterUrl: null,
                  autofocus: i == 0,
                  onTap: () {},
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (var row = 1; row <= 3; row++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    final card = tester.getRect(find.ancestor(of: find.text('T12'), matching: find.byType(PosterCard)));
    expect(card.center.dy, closeTo(270, 1));
  });
}
