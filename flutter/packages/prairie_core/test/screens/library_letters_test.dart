import 'dart:convert';

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

import '../api/fake_http_adapter.dart';
import '../test_shared_preferences.dart';

class _SignedIn extends SessionNotifier {
  @override
  PrairieSession? build() =>
      const PrairieSession(serverUrl: 'https://prairie.example', username: 'u', profileId: 'p', accessToken: 'tok');
}

const _library = Library(id: 4, name: 'Films', type: 'movies');

void main() {
  setUp(installInMemorySharedPreferences);

  Future<ProviderContainer> pump(WidgetTester tester, {required bool letters, int? restorePosition}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = FakeHttpAdapter((o) {
      if (o.uri.path == '/api/v2/catalog/letters' && letters) {
        const runs = [
          {'letter': 'A', 'position': 0},
          {'letter': 'T', 'position': 80},
        ];
        return jsonResponse(jsonEncode({'total': 100, 'letters': runs, 'runs': runs}), 200);
      }
      if (o.uri.path == '/api/v2/catalog/query') {
        final body = o.data as Map<String, dynamic>;
        final from = body['seek'] as int? ?? 0;
        return jsonResponse(
          jsonEncode({
            'items': [
              for (var i = from; i < 100 && i < from + (body['limit'] as int); i++)
                {'content_id': 'c$i', 'type': 'movie', 'title': 'Title $i'},
            ],
            'total': 100,
            'has_more': from + (body['limit'] as int) < 100,
          }),
          200,
        );
      }
      return jsonResponse('{"title":"Not found"}', 404);
    });
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiClientProvider.overrideWithValue(ApiClient(dio: Dio()..httpClientAdapter = adapter)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Material(
            child: LibraryBrowseScreen(library: _library, tab: LibraryTabType.movies, restorePosition: restorePosition),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('a jumped-to title opens, and Back returns to it', (tester) async {
    final container = await pump(tester, letters: true);
    await tester.tap(find.text('T'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final route = container.read(routeProvider) as DetailRoute;
    expect(route.contentId, 'c80');
    expect((route.back as LibraryRoute).restorePosition, 80);
  });

  testWidgets('the letters go away in any other order and come back with titles', (tester) async {
    await pump(tester, letters: true);
    expect(find.byType(AlphabetRail), findsOneWidget);
    await tester.tap(find.text('Year'));
    await tester.pumpAndSettle();
    expect(find.byType(AlphabetRail), findsNothing);
    expect(find.text('Title 0'), findsOneWidget);
    await tester.tap(find.text('Title'));
    await tester.pumpAndSettle();
    expect(find.byType(AlphabetRail), findsOneWidget);
  });

  testWidgets('a remembered place counts for the first list only', (tester) async {
    await pump(tester, letters: true, restorePosition: 80);
    expect(find.text('Title 80'), findsOneWidget);
    await tester.tap(find.text('Year'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title'));
    await tester.pumpAndSettle();
    expect(find.text('Title 0'), findsOneWidget);
    expect(find.text('Title 80'), findsNothing);
  });

  testWidgets('a server without letters gets the plain list', (tester) async {
    await pump(tester, letters: false);
    expect(find.byType(LetterJumpGrid), findsNothing);
    expect(find.text('Title 0'), findsOneWidget);
  });
}
