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

const _trailer = {'site': 'YouTube', 'site_key': 'abc123', 'name': 'Official Trailer', 'kind': 'trailer', 'is_official': true};

Map<String, dynamic> _title(int id, {Map<String, dynamic> request = const {'requestable': true}, List<Object> videos = const []}) => {
  'tmdb_id': id,
  'media_type': 'movie',
  'title': 'Wanted $id',
  'availability': 'missing',
  'request': request,
  'videos': videos,
};

/// A server whose title page answers [detail].
FakeHttpAdapter _server({Map<String, dynamic>? detail}) => FakeHttpAdapter((o) {
  ResponseBody ok(Object body, [int status = 200]) => jsonResponse(jsonEncode(body), status);
  final path = o.uri.path;
  if (path == '/api/v2/requests/status') {
    return ok({'requests_enabled': true, 'allowed': true, 'state': 'available', 'follow_supported': false});
  }
  if (path == '/api/v2/requests/search') {
    return ok({
      'results': [_title(7), _title(8)],
    });
  }
  if (path.startsWith('/api/v2/requests/detail/')) return ok(detail ?? _title(8));
  if (path == '/api/v2/requests' && o.method == 'POST') {
    return ok({
      'id': 'r1',
      'tmdb_id': 8,
      'media_type': 'movie',
      'title': 'Wanted 8',
      'status': 'pending',
      'state': 'pending',
    }, 201);
  }
  if (path == '/api/v2/catalog/query') {
    return ok({
      'items': [
        for (var i = 1; i <= 40; i++) {'content_id': 'm$i', 'type': 'movie', 'title': 'Movie $i'},
      ],
      'total': 40,
      'has_more': false,
    });
  }
  return jsonResponse('{"title":"Not found"}', 404);
});

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<ProviderContainer> _open(WidgetTester tester, Route start, FakeHttpAdapter adapter) async {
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
            builder: (context, ref, _) => switch (ref.watch(routeProvider)) {
              final SearchRoute route => SearchScreen(route: route),
              final RequestTitleRoute route => RequestTitleScreen(route: route),
              _ => const Text('elsewhere'),
            },
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return container;
}

/// Whether the focus is on, or inside, what [finder] matches.
bool _focused(WidgetTester tester, Finder finder) {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  final target = tester.element(finder);
  if (identical(focused, target)) return true;
  var found = false;
  bool visit(Element e) {
    if (identical(e, target)) found = true;
    return !found;
  }

  focused.visitAncestorElements(visit);
  if (!found) target.visitAncestorElements((e) => !(found = identical(e, focused)));
  return found;
}

Future<void> _search(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), 'wanted');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await _settle(tester);
}

RequestTitle _card(int id) => RequestTitle.fromJson(_title(id));

void main() {
  setUp(installInMemorySharedPreferences);

  group('Back to search', () {
    testWidgets('keeps the query, the results and the title that was open', (tester) async {
      final adapter = _server();
      final container = await _open(tester, const SearchRoute(), adapter);
      await _search(tester);
      await tester.tap(find.text('Movie 2'));
      final detail = container.read(routeProvider) as DetailRoute;
      await _settle(tester);
      expect(find.text('elsewhere'), findsOneWidget);
      int searches() => adapter.requests.where((o) => o.uri.path == '/api/v2/catalog/query').length;
      final before = searches();

      container.read(routeProvider.notifier).go(detail.back);
      await _settle(tester);

      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'wanted');
      expect(_focused(tester, find.text('Movie 2')), isTrue);
      expect(searches(), before, reason: 'the results come back without another search');
    });

    testWidgets('from a title to request puts the focus on its card', (tester) async {
      final container = await _open(tester, const SearchRoute(), _server());
      await _search(tester);
      await tester.dragUntilVisible(find.text('Wanted 8'), find.byType(PosterGrid), const Offset(0, -300));
      await tester.ensureVisible(find.text('Wanted 8'));
      await _settle(tester);
      await tester.tap(find.text('Wanted 8'));
      final page = container.read(routeProvider) as RequestTitleRoute;
      await _settle(tester);

      container.read(routeProvider.notifier).go(page.back);
      await _settle(tester);

      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'wanted');
      expect(_focused(tester, find.text('Wanted 8')), isTrue);
    });
  });

  group('A title to request', () {
    testWidgets('opens with the focus on Request, and says so in a notice once requested', (tester) async {
      await _open(tester, RequestTitleRoute(title: _card(8), back: const HomeRoute()), _server(detail: _title(8, videos: [_trailer])));
      expect(find.text('Trailer'), findsOneWidget);
      expect(_focused(tester, find.widgetWithText(ElevatedButton, 'Request')), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);

      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('Requested “Wanted 8”'), findsOneWidget);
      expect(tester.getCenter(find.text('Requested “Wanted 8”')).dy, lessThan(200));
      expect(find.byType(BackButton), findsOneWidget);
      expect(_focused(tester, find.byType(BackButton)), isFalse);

      await tester.pump(noticeDuration);
      await tester.pump();
      expect(find.text('Requested “Wanted 8”'), findsNothing);
    });

    testWidgets('focuses Trailer when there is nothing else to do', (tester) async {
      await _open(
        tester,
        RequestTitleRoute(title: _card(8), back: const HomeRoute()),
        _server(
          detail: _title(8, request: {'requestable': false, 'state': 'approved'}, videos: [_trailer]),
        ),
      );
      expect(_focused(tester, find.widgetWithText(OutlinedButton, 'Trailer')), isTrue);
    });

    testWidgets('leaves the focus on Back once the viewer moved there', (tester) async {
      final container = await _open(tester, RequestTitleRoute(title: _card(8), back: const HomeRoute()), _server());
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await _settle(tester);
      expect(_focused(tester, find.byType(BackButton)), isTrue);
      expect(container.read(routeProvider), isA<RequestTitleRoute>());
    });
  });

  testWidgets('a second notice replaces the first', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    showNotice(context, 'one');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    showNotice(context, 'two');
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('one'), findsNothing);
    expect(find.text('two'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('two'), findsNothing);
  });
}
