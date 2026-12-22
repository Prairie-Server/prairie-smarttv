import 'dart:convert';

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';
import 'package:prairie_core/src/screens/item_detail_screen.dart';

import '../api/fake_http_adapter.dart';
import '../test_shared_preferences.dart';

class _SignedIn extends SessionNotifier {
  @override
  PrairieSession? build() =>
      const PrairieSession(serverUrl: 'https://prairie.example', username: 'u', profileId: 'p', accessToken: 'tok');
}

Map<String, dynamic> _episode(int season, int number) => {
  'content_id': 's${season}e$number',
  'type': 'episode',
  'title': 'Story $season-$number',
  'season_number': season,
  'episode_number': number,
  'series_id': 'show',
  'series_title': 'The Show',
  'files': [
    {'file_id': '1'},
  ],
};

ResponseBody _server(RequestOptions o) {
  ResponseBody ok(Object body) => jsonResponse(jsonEncode(body), 200);
  switch (o.uri.path) {
    case '/api/v2/catalog/items/show':
      return ok({'content_id': 'show', 'type': 'series', 'title': 'The Show'});
    case '/api/v2/catalog/items/s2e3':
      return ok({
        ..._episode(2, 3),
        'user_data': {'position_seconds': 300, 'duration_seconds': 1500, 'is_in_progress': true},
        'versions': [
          {'file_id': '1', 'duration': 1500},
        ],
      });
    case '/api/v2/catalog/series/show/seasons':
      return ok([
        {'season_number': 1, 'title': 'Season 1'},
        {'season_number': 2, 'title': 'Season 2'},
      ]);
    case '/api/v2/catalog/series/show/seasons/1/episodes':
      return ok([for (var i = 1; i <= 3; i++) _episode(1, i)]);
    case '/api/v2/catalog/series/show/seasons/2/episodes':
      return ok([for (var i = 1; i <= 3; i++) _episode(2, i)]);
  }
  // Everything else on the page is optional.
  return jsonResponse('{"title":"Not found"}', 404);
}

void main() {
  setUp(installInMemorySharedPreferences);

  testWidgets('an episode opens its own page, and Back returns to it on the series page', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiClientProvider.overrideWithValue(ApiClient(dio: Dio()..httpClientAdapter = FakeHttpAdapter(_server))),
      ],
    );
    addTearDown(container.dispose);
    container.read(routeProvider.notifier).go(const DetailRoute(contentId: 'show', back: HomeRoute()));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                final route = ref.watch(routeProvider);
                if (route is! DetailRoute) return const SizedBox();
                return ItemDetailScreen(
                  key: ValueKey(route.contentId),
                  contentId: route.contentId,
                  back: route.back,
                  season: route.season,
                  restoreEpisodeId: route.restoreEpisodeId,
                );
              },
            ),
          ),
        ),
      ),
    );
    // Spinners never settle, so step through the loads instead.
    Future<void> load() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> press(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.tap(target);
      await load();
    }

    await load();
    await press(find.text('Season 2'));
    await press(find.textContaining('Story 2-3'));

    final page = container.read(routeProvider);
    expect(page, isA<DetailRoute>().having((r) => r.contentId, 'contentId', 's2e3'));
    expect(find.text('The Show · S2 · E3'), findsOneWidget);
    expect(find.text('Start Over'), findsOneWidget);

    await press(find.text('Back').first);

    final series = container.read(routeProvider);
    expect(series, isA<DetailRoute>().having((r) => r.contentId, 'contentId', 'show'));
    expect((series as DetailRoute).season, 2);
    expect(find.textContaining('Story 2-3'), findsOneWidget);
    expect(find.textContaining('Story 1-3'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'detail-restored-episode');
  });
}
