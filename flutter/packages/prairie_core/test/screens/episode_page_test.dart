import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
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

/// Answers the watch read only once [gate] completes.
class _SlowWatch extends FakeHttpAdapter {
  _SlowWatch(this.gate) : super(_server);

  final Completer<void> gate;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (!options.uri.path.startsWith('/api/v2/watch/')) return super.fetch(options, requestStream, cancelFuture);
    requests.add(options);
    await gate.future;
    return jsonResponse(
      jsonEncode({
        ..._episode(2, 3),
        'versions': [
          {'file_id': '1', 'duration': 1500},
        ],
        'effective_subtitle_mode': 'always',
        'effective_subtitle_language': 'eng',
      }),
      200,
    );
  }
}

/// Shows the detail page [start] opens, following the route from there.
Future<ProviderContainer> _open(WidgetTester tester, DetailRoute start, FakeHttpAdapter adapter) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWith(_SignedIn.new),
      apiClientProvider.overrideWithValue(ApiClient(dio: Dio()..httpClientAdapter = adapter)),
    ],
  );
  addTearDown(container.dispose);
  container.read(routeProvider.notifier).go(start);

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
  return container;
}

void main() {
  setUp(installInMemorySharedPreferences);

  testWidgets('Play waits for the watch detail, so a remembered subtitle choice applies', (tester) async {
    final gate = Completer<void>();
    final adapter = _SlowWatch(gate);
    final container = await _open(tester, const DetailRoute(contentId: 's2e3', back: HomeRoute()), adapter);
    Future<void> load() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await load();
    await tester.tap(find.text('Start Over'));
    await load();
    expect(container.read(routeProvider), isA<DetailRoute>());

    gate.complete();
    await load();
    final route = container.read(routeProvider);
    expect(route, isA<PlayerRoute>());
    expect((route as PlayerRoute).launch.watch?.effectiveSubtitleLanguage, 'eng');
    // Play joined the page's own read.
    expect(adapter.requests.where((o) => o.uri.path == '/api/v2/watch/s2e3'), hasLength(1));
  });

  testWidgets('an episode opens its own page, and Back returns to it on the series page', (tester) async {
    final container = await _open(tester, const DetailRoute(contentId: 'show', back: HomeRoute()), FakeHttpAdapter(_server));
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

  testWidgets('an episode page shows the season poster, as episodes rarely have their own', (tester) async {
    await _open(
      tester,
      const DetailRoute(contentId: 's2e3', back: HomeRoute()),
      FakeHttpAdapter((o) {
        if (o.uri.path != '/api/v2/catalog/items/s2e3') return _server(o);
        return jsonResponse(
          jsonEncode({
            ..._episode(2, 3),
            'poster_url': '',
            'backdrop_url': '/img/backdrop.jpg',
            'season_poster_url': '/img/season.jpg',
            'series_poster_url': '/img/series.jpg',
          }),
          200,
        );
      }),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final shown = [
      for (final image in tester.widgetList<Image>(find.byType(Image)))
        if (image.image case ResizeImage(imageProvider: NetworkImage(:final url))) Uri.parse(url).path,
    ];
    expect(shown, contains('/img/season.jpg'));
  });
}
