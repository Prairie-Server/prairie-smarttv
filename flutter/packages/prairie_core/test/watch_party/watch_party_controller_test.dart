import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/src/api/api_client.dart';
import 'package:prairie_core/src/models/auth.dart';
import 'package:prairie_core/src/watch_party/room_socket.dart';
import 'package:prairie_core/src/watch_party/watch_party_api.dart';
import 'package:prairie_core/src/watch_party/watch_party_controller.dart';
import 'package:prairie_core/src/watch_party/watch_party_models.dart';

import '../api/fake_http_adapter.dart';
import 'party_fixtures.dart';
import 'party_harness.dart';

void main() {
  late PartyHarness h;
  void make([ResponseBody? Function(RequestOptions)? respond]) {
    h = PartyHarness(respond: respond);
    addTearDown(h.controller.dispose);
  }

  const base = '/api/v2/watch-together';

  test('joining opens the room, then its socket', () async {
    make();
    final socket = await h.join();
    expect(h.body(h.last('POST', '/join')), {'code': 'ABCD2345'});
    final ticket = h.last('POST', '/ws-ticket');
    expect(ticket.uri.path, '$base/rooms/room-1/ws-ticket');
    expect(ticket.headers['X-Room-Token'], 'room-token');
    expect(h.controller.connected, isTrue);
    expect(h.controller.connection, 1);
    expect(h.controller.busy, isFalse);
    expect(socket.sent.first['type'], 'ping');
  });

  test('hosting stages the title it was opened with', () async {
    make();
    expect(await h.controller.host(contentId: 'movie:heat', fileId: 7, libraryId: 3), isTrue);
    expect(h.calls.take(1), ['POST $base/rooms']);
    expect(h.body(h.last('PUT', '/staged-selection')), {'content_id': 'movie:heat', 'file_id': '7', 'library_id': '3'});
  });

  test('a retried room keeps its id, so it is not opened twice', () async {
    var fail = true;
    make((r) => fail && r.uri.path == '$base/rooms' ? jsonResponse('{}', 503) : null);
    expect(await h.controller.host(), isFalse);
    expect(h.controller.error, 'Watch Party is not available right now.');
    fail = false;
    expect(await h.controller.host(), isTrue);
    final ids = h.http.requests.where((r) => r.uri.path == '$base/rooms').map((r) => h.body(r)['room_id']).toSet();
    expect(ids, hasLength(1));
  });

  test('a wrong code says so and leaves no room', () async {
    make((r) => r.uri.path.endsWith('/join') ? jsonResponse('{}', 404) : null);
    expect(await h.controller.join('ABCD2345'), isFalse);
    expect(h.controller.room, isNull);
    expect(h.controller.error, 'No party found. Check the code.');
  });

  test('leaving while the join is on its way opens nothing', () async {
    make();
    final joining = h.controller.join('ABCD2345');
    h.controller.leave();
    expect(await joining, isFalse);
    await settle();
    expect(h.controller.room, isNull);
    expect(h.sockets, isEmpty);
  });

  test('snapshots replace the room, but never with an older one', () async {
    make();
    final socket = await h.join();
    await socket.push({'type': 'snapshot', 'room': roomJson(generation: 5, attached: 's1')});
    expect(h.controller.room!.isPlaying, isTrue);
    expect(h.controller.echoedSessionId, 's1');
    await socket.push({'type': 'snapshot', 'room': roomJson(generation: 4, phase: 'lobby')});
    expect(h.controller.room!.isPlaying, isTrue);
  });

  test('a command survives the snapshot that announces its title', () async {
    make();
    final socket = await h.join();
    await socket.push({
      'type': 'transport_command',
      'command': {
        'command_id': 'c1',
        'selection_revision': 2,
        'action': 'play',
        'playback_state': 'playing',
        'position_seconds': 12.5,
        'execute_at': '2026-12-30T10:00:00.250Z',
      },
    });
    await socket.push({'type': 'snapshot', 'room': roomJson(generation: 5, revision: 2)});
    expect(h.controller.command!.command.positionSeconds, 12.5);
    expect(h.controller.command!.connection, 1);
    await socket.push({'type': 'snapshot', 'room': roomJson(generation: 6, revision: 3)});
    expect(h.controller.command, isNull);
  });

  test('a frame that makes no sense reads the room again', () async {
    make();
    final socket = await h.join();
    h.room = roomJson(generation: 9);
    await socket.push({'type': 'transport_command'});
    expect(h.calls.last, 'GET $base/rooms/room-1');
    expect(h.controller.room!.isPlaying, isTrue);
    await socket.push({'type': 'something_new'});
    expect(h.calls.where((c) => c == 'GET $base/rooms/room-1'), hasLength(1));
  });

  test('pongs set the room clock', () async {
    make();
    final socket = await h.join();
    final sent = socket.sent.first['client_sent_at'];
    await socket.push({
      'type': 'pong',
      'client_sent_at': sent,
      'server_received_at': '2030-01-01T00:00:00.000100Z',
      'server_sent_at': '2030-01-01T00:00:00.000200Z',
    });
    final now = h.controller.clock.serverNow()!;
    expect(now - DateTime.utc(2030).millisecondsSinceEpoch, inInclusiveRange(-5, 2000));
  });

  test('a dropped connection comes back as a new one', () async {
    make();
    final socket = await h.join();
    await socket.push({'type': 'snapshot', 'room': roomJson(generation: 5, attached: 's1')});
    await socket.close();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(h.sockets, hasLength(2));
    expect(h.controller.connection, 2);
    expect(h.controller.echoedSessionId, isNull);
    expect(h.controller.room, isNotNull);
  });

  test('gives up when the connection stays away, and offers the way back', () async {
    make();
    h.refuseSockets = true;
    await h.controller.join('ABCD2345');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.controller.room, isNull);
    expect(h.controller.ended!.reason, PartyEndReason.connectionLost);
    expect(h.controller.ended!.canRejoin, isTrue);
    expect(h.controller.ended!.code, 'ABCD2345');
  });

  test('the server closing the room ends it here', () async {
    make();
    final socket = await h.join();
    await socket.push({'type': 'room_closed', 'reason': 'host_left'});
    expect(h.controller.room, isNull);
    expect(h.controller.ended!.reason, PartyEndReason.hostLeft);
    expect(h.sockets, hasLength(1));
    h.controller.dismissEnded();
    expect(h.controller.ended, isNull);
  });

  test('another device taking over does not fight for the place', () async {
    make();
    final socket = await h.join();
    await socket.push({'type': 'connection_replaced', 'reason': 'x'});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.controller.ended!.reason, PartyEndReason.connectionReplaced);
    expect(h.sockets, hasLength(1));
  });

  test('host actions use their endpoints', () async {
    make();
    await h.join();
    final c = h.controller;
    expect(await c.start(), isTrue);
    expect(await c.stop(), isTrue);
    expect(await c.setMode(PartySelectionMode.vote), isTrue);
    expect(await c.setPolicy(PartyControlPolicy.guestPlayPause), isTrue);
    expect(h.calls, containsAll(['POST $base/rooms/room-1/playback/start', 'POST $base/rooms/room-1/playback/stop']));
    expect(h.body(h.last('PATCH', '/selection-mode')), containsPair('selection_mode', 'vote'));
    expect(h.body(h.last('PATCH', '/policy')), containsPair('guest_control_policy', 'guest_play_pause'));
  });

  test('a refused action explains itself and reads the room again', () async {
    make((r) => r.uri.path.endsWith('/playback/start') ? jsonResponse('{}', 409) : null);
    await h.join();
    expect(await h.controller.start(), isFalse);
    await settle();
    expect(h.controller.error, 'The party changed. Try again.');
    expect(h.calls.last, 'GET $base/rooms/room-1');
  });

  test('ending a party that is already gone still leaves it', () async {
    make((r) => r.method == 'DELETE' ? jsonResponse('{}', 404) : null);
    await h.join();
    expect(await h.controller.end(), isTrue);
    expect(h.controller.room, isNull);
  });

  test('suggestions are ranked by votes, and a vote is remembered', () async {
    Map<String, Object?> item(String id, int votes, {bool mine = false}) => {
      'id': id,
      'room_id': 'room-1',
      'content_id': 'movie:$id',
      'content_type': 'movie',
      'title': id,
      'vote_count': votes,
      'voted_by_me': mine,
      'created_at': '2026-12-30T10:00:0${votes}Z',
    };
    var voted = false;
    make((r) {
      if (!r.uri.path.contains('/suggestions')) return null;
      if (r.method != 'GET') {
        voted = true;
        return jsonResponse('{}', 200);
      }
      return jsonResponse(
        jsonEncode({
          'items': [item('a', 1), item('b', 2, mine: voted)],
        }),
        200,
      );
    });
    await h.join();
    expect(h.controller.suggestionsKnown, isTrue);
    expect([for (final s in h.controller.suggestions) s.id], ['b', 'a']);
    expect(h.controller.votedFor('b'), isFalse);
    expect(await h.controller.vote('b', voted: true), isTrue);
    await settle();
    expect(h.controller.votedFor('b'), isTrue);
  });

  test('says who did what while the party plays, once', () async {
    make();
    final socket = await h.join();
    final activity = {'type': 'room_activity', 'event_id': 'e1', 'actor_name': 'Sam', 'action': 'pause'};
    await socket.push(activity);
    expect(h.notices, isEmpty);
    await socket.push({'type': 'snapshot', 'room': roomJson(generation: 5)});
    await socket.push(activity);
    await socket.push(activity);
    expect(h.notices, ['Sam paused']);
  });

  test('capabilities need the coordinator, not just the room API', () async {
    var features = '"watch_party_coordinator_v1","fixed_media_file_v1"';
    make((r) {
      if (r.uri.path == '$base/capabilities') {
        return jsonResponse(
          '{"state":"available","allowed":true,"staged_selection":true,"connection_replaced":true,'
          '"socket_protocol":"${PartyCapabilities.roomProtocol}"}',
          200,
        );
      }
      if (r.uri.path == '/api/v2/playback/capabilities')
        return jsonResponse('{"state":"available","allowed":true,"features":[$features]}', 200);
      return null;
    });
    final api = WatchPartyApi(
      ApiClient(dio: Dio()..httpClientAdapter = h.http),
      () => const PrairieSession(serverUrl: 'https://prairie.example', accessToken: 't', username: 'u', profileId: 'p'),
    );
    expect((await api.availability()).state, PartyAvailabilityState.available);
    features = '"fixed_media_file_v1"';
    expect((await api.availability()).state, PartyAvailabilityState.unsupported);
  });

  test('codes are read the way people type them', () {
    expect(normalizePartyCode('abcd 2345'), 'ABCD2345');
    expect(normalizePartyCode('abcd-234'), isNull);
    expect(formatPartyCode('ABCD2345'), 'ABCD 2345');
    expect(
      partyInviteUrl('https://prairie.example', '/rooms/join?code=ABCD2345'),
      'https://prairie.example/rooms/join?code=ABCD2345',
    );
  });
}
