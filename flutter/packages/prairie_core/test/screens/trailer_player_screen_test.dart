// The fake player lives as long as its test.
// ignore_for_file: close_sinks

import 'dart:async';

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

class _FakeBackend implements VideoBackend {
  final positions = StreamController<Duration>.broadcast();
  final errors = StreamController<String>.broadcast();
  final completed = StreamController<void>.broadcast();
  final seeks = <Duration>[];
  String? url;
  bool failToOpen = false;
  bool hangOnOpen = false;
  bool hangOnClose = false;
  int disposals = 0;

  @override
  bool isPlaying = false;

  @override
  Duration? get duration => const Duration(seconds: 60);

  @override
  void attach(String url, {String? maxResolution, double? contentAspectRatio}) => this.url = url;

  @override
  Future<void> initialize({Duration? startPosition}) async {
    if (failToOpen) throw StateError('unsupported');
    if (hangOnOpen) await Completer<void>().future;
  }

  @override
  Future<void> play() async => isPlaying = true;

  @override
  Future<void> pause() async => isPlaying = false;

  @override
  Future<void> seekTo(Duration position) async => seeks.add(position);

  @override
  Widget buildSurface() => const Text('surface');

  @override
  Future<void> dispose() async {
    disposals++;
    if (hangOnClose) await Completer<void>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => switch (invocation.memberName) {
    #positionStream => positions.stream,
    #errorStream => errors.stream,
    #completedStream => completed.stream,
    _ => super.noSuchMethod(invocation),
  };
}

class _FakeYouTube implements YouTubeLauncher {
  final opened = <String>[];

  @override
  Future<bool> openWatchPage({required String videoId, required String watchUrl}) async {
    opened.add(videoId);
    return true;
  }
}

const _video = ItemVideo(site: 'YouTube', siteKey: 'abc', name: 'Official Trailer', kind: 'trailer', downloaded: true);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late _FakeBackend backend;
  late _FakeYouTube youTube;
  late ProviderContainer container;
  var backendsMade = 0;

  setUp(() {
    installInMemorySharedPreferences();
    backend = _FakeBackend();
    youTube = _FakeYouTube();
    backendsMade = 0;
  });

  Future<void> open(WidgetTester tester, {ResponseBody Function(RequestOptions)? server}) async {
    final adapter = FakeHttpAdapter(
      server ?? (_) => jsonResponse('{"url":"/api/v2/trailer-file?grant=g","content_type":"video/mp4"}', 200),
    );
    container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(_SignedIn.new),
        apiClientProvider.overrideWithValue(ApiClient(dio: Dio()..httpClientAdapter = adapter)),
        youTubeLauncherProvider.overrideWithValue(youTube),
        videoBackendFactoryProvider.overrideWithValue(({bool enableDiagnostics = false}) {
          backendsMade++;
          return backend;
        }),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(routeProvider.notifier)
        .go(const TrailerPlayerRoute(contentId: 'm1', video: _video, back: SearchRoute()));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => switch (ref.watch(routeProvider)) {
              TrailerPlayerRoute(:final contentId, :final video, :final back) =>
                TrailerPlayerScreen(contentId: contentId, video: video, back: back),
              _ => const Text('title page'),
            },
          ),
        ),
      ),
    );
    await _settle(tester);
  }

  testWidgets('asks for the downloaded copy, plays it, and returns when it ends', (tester) async {
    RequestOptions? asked;
    await open(
      tester,
      server: (o) {
        asked = o;
        return jsonResponse('{"url":"/api/v2/trailer-file?grant=g"}', 200);
      },
    );
    expect(asked?.method, 'POST');
    expect(asked?.uri.path, '/api/v2/catalog/items/m1/videos/abc/playback');
    expect(backend.url, 'https://prairie.example/api/v2/trailer-file?grant=g');
    expect(backend.isPlaying, isTrue);
    expect(find.text('surface'), findsOneWidget);
    expect(find.text('Official Trailer'), findsOneWidget);

    backend.completed.add(null);
    await _settle(tester);
    expect(find.text('title page'), findsOneWidget);
    expect(backend.disposals, 1);
    expect(youTube.opened, isEmpty);
  });

  testWidgets('Back stops the trailer', (tester) async {
    await open(tester);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('title page'), findsOneWidget);
    expect(backend.disposals, 1);
  });

  testWidgets('the remote pauses, resumes and seeks within the trailer', (tester) async {
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(backend.isPlaying, isFalse);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Official Trailer'), findsOneWidget, reason: 'the title stays while paused');
    await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlay);
    await tester.pump();
    expect(backend.isPlaying, isTrue);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Official Trailer'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(backend.seeks, const [Duration(seconds: 10), Duration.zero, Duration.zero]);

    backend.positions.add(const Duration(seconds: 55));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.mediaFastForward);
    await _settle(tester);
    expect(find.text('title page'), findsOneWidget);
  });

  testWidgets('a trailer the server no longer has opens in YouTube', (tester) async {
    await open(tester, server: (_) => jsonResponse('{"title":"Not found"}', 404));
    expect(backendsMade, 0);
    expect(youTube.opened, ['abc']);
    expect(find.text('title page'), findsOneWidget);
  });

  testWidgets('a file the TV cannot open, or that breaks midway, opens in YouTube', (tester) async {
    backend.failToOpen = true;
    await open(tester);
    expect(youTube.opened, ['abc']);
    expect(backend.disposals, 1);
    expect(find.text('title page'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    backend = _FakeBackend();
    await open(tester);
    backend.errors.add('decoder died');
    backend.errors.add('again');
    await _settle(tester);
    expect(youTube.opened, ['abc', 'abc']);
    expect(backend.disposals, 1);
    expect(find.text('title page'), findsOneWidget);
  });

  testWidgets('a player that never opens gives way to YouTube', (tester) async {
    backend.hangOnOpen = true;
    await open(tester);
    expect(youTube.opened, isEmpty);
    await tester.pump(trailerOpenTimeout);
    await _settle(tester);
    expect(youTube.opened, ['abc']);
    expect(find.text('title page'), findsOneWidget);
  });

  testWidgets('a player that never closes does not trap the viewer', (tester) async {
    backend
      ..failToOpen = true
      ..hangOnClose = true;
    await open(tester);
    await tester.pump(trailerReleaseTimeout);
    await _settle(tester);
    expect(youTube.opened, ['abc']);
    expect(find.text('title page'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    backend = _FakeBackend()..hangOnClose = true;
    await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pump(trailerReleaseTimeout);
    await _settle(tester);
    expect(find.text('title page'), findsOneWidget);
  });
}
