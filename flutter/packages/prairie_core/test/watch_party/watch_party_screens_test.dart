import 'dart:convert';

import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';
import 'package:prairie_core/src/screens/watch_party_screen.dart';
import 'package:prairie_core/src/state/watch_party_provider.dart';
import 'package:prairie_core/src/watch_party/watch_party_api.dart';
import 'package:prairie_core/src/watch_party/watch_party_models.dart';
import 'package:prairie_core/src/widgets/party_code_dialog.dart';
import 'package:prairie_core/src/widgets/watch_party_navigator.dart';

import '../api/fake_http_adapter.dart';
import '../test_shared_preferences.dart';
import 'party_fixtures.dart';
import 'party_harness.dart';

class _SignedIn extends SessionNotifier {
  @override
  PrairieSession? build() =>
      const PrairieSession(serverUrl: 'https://prairie.example', username: 'u', profileId: 'p1', accessToken: 'tok');
}

const _features = PartyCapabilities(
  allowed: true,
  stagedSelection: true,
  lobbyReady: true,
  selectionModeSwitch: true,
  stopPlayback: true,
);

class _Tv {
  _Tv(this.tester, this.party, this.container);

  final WidgetTester tester;
  final PartyHarness party;
  final ProviderContainer container;

  Route get route => container.read(routeProvider);

  /// Lets replies and socket frames arrive, then draws.
  Future<void> settleAll() async {
    await tester.runAsync(settle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> push(Map<String, dynamic> room) async {
    await tester.runAsync(() => party.sockets.last.push({'type': 'snapshot', 'room': room}));
    await settleAll();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }
}

/// The Watch Party screen under the navigator, as in the app. The player is
/// only named: it needs a platform video backend.
Future<_Tv> _show(
  WidgetTester tester, {
  PartyAvailability availability = const PartyAvailability(PartyAvailabilityState.available, _features),
}) async {
  installInMemorySharedPreferences();
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final party = PartyHarness();
  final titles = FakeHttpAdapter(
    (o) => o.uri.path.startsWith('/api/v2/watch/')
        ? jsonResponse(
            jsonEncode({
              'content_id': 'movie:heat',
              'type': 'movie',
              'title': 'Heat',
              'versions': [
                {'file_id': '7', 'duration': 6000},
              ],
            }),
            200,
          )
        : jsonResponse('{}', 404),
  );
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWith(_SignedIn.new),
      apiClientProvider.overrideWithValue(ApiClient(dio: Dio()..httpClientAdapter = titles)),
      watchPartyAvailabilityProvider.overrideWith((ref) async => availability),
      watchPartyProvider.overrideWith((ref) => WatchPartyHolder(party.controller)),
    ],
  );
  container.read(routeProvider.notifier).go(const WatchPartyRoute(back: HomeRoute()));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: WatchPartyNavigator(
            child: Consumer(
              builder: (context, ref, _) => switch (ref.watch(routeProvider)) {
                WatchPartyRoute(:final back) => WatchPartyScreen(back: back),
                PlayerRoute() => const Text('PLAYER'),
                _ => const Text('ELSEWHERE'),
              },
            ),
          ),
        ),
      ),
    ),
  );
  final tv = _Tv(tester, party, container);
  await tv.settleAll();
  return tv;
}

void main() {
  testWidgets('hosting opens a lobby with its code', (tester) async {
    final tv = await _show(tester);
    await tester.tap(find.text('Host a party'));
    await tv.settleAll();
    await tv.settleAll();
    expect(find.text('ABCD 2345'), findsOneWidget);
    expect(find.text('Heat'), findsOneWidget);
    expect(find.text('Sam'), findsOneWidget);
    expect(find.text('Start for everyone'), findsOneWidget);
    expect(find.text('Stop for everyone'), findsNothing);
    expect(tester.takeException(), isNull);
    await tv.close();
  });

  testWidgets('a code typed on the pad joins that party', (tester) async {
    final tv = await _show(tester);
    tv.party.room = roomJson(phase: 'lobby', playbackState: 'idle', role: 'guest');
    await tester.tap(find.text('Join with a code'));
    await tester.pumpAndSettle();
    final dialog = find.byType(PartyCodeDialog);
    for (final character in 'ABCD2345'.split('')) {
      await tester.tap(find.descendant(of: dialog, matching: find.text(character)));
      await tester.pump();
    }
    await tester.tap(find.text('Join party'));
    await tv.settleAll();
    await tv.settleAll();
    expect(tv.party.body(tv.party.last('POST', '/join')), {'code': 'ABCD2345'});
    expect(dialog, findsNothing);
    expect(find.text("I'm ready"), findsOneWidget);
    expect(find.text('Start for everyone'), findsNothing);
    await tv.close();
  });

  testWidgets('the player opens once per pick and closes when the party stops', (tester) async {
    final tv = await _show(tester);
    await tester.runAsync(tv.party.join);
    await tv.settleAll();
    await tv.push(roomJson(revision: 2));
    expect(find.text('PLAYER'), findsOneWidget);
    final launch = (tv.route as PlayerRoute).launch;
    expect((launch.fileId, launch.contentId, launch.roomRevision), (7, 'movie:heat', 2));

    // Someone who backs out is left alone until they return.
    tv.container.read(routeProvider.notifier).go(const WatchPartyRoute(back: HomeRoute()));
    await tv.push(roomJson(revision: 2, generation: 3));
    expect(tv.route, isA<WatchPartyRoute>());
    await tester.tap(find.text('Return to the video'));
    await tv.settleAll();
    expect(tv.route, isA<PlayerRoute>());

    await tv.push(roomJson(phase: 'lobby', playbackState: 'idle', revision: 3, generation: 4));
    expect(tv.route, isA<WatchPartyRoute>());
    expect(find.text('Start for everyone'), findsOneWidget);
    await tv.close();
  });

  testWidgets('a closed party says so', (tester) async {
    final tv = await _show(tester);
    await tester.runAsync(tv.party.join);
    await tester.runAsync(() => tv.party.sockets.last.push({'type': 'room_closed', 'reason': 'host_left'}));
    await tv.settleAll();
    expect(find.byKey(const ValueKey('ended')), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tv.settleAll();
    expect(find.text('Host a party'), findsOneWidget);
    await tv.close();
  });

  testWidgets('a server without Watch Party is explained', (tester) async {
    final tv = await _show(
      tester,
      availability: const PartyAvailability(PartyAvailabilityState.unsupported, PartyCapabilities()),
    );
    expect(find.byKey(const ValueKey('unavailable')), findsOneWidget);
    expect(find.text('Host a party'), findsNothing);
    await tv.close();
  });
}
