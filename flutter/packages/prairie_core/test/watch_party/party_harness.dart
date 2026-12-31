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

class FakeRoomSocket implements RoomSocket {
  final incoming = StreamController<String>();
  final sent = <Map<String, Object?>>[];

  @override
  Stream<String> get frames => incoming.stream;
  @override
  void send(Map<String, Object?> frame) => sent.add(frame);
  @override
  Future<void> close() async {
    if (!incoming.isClosed) unawaited(incoming.close());
  }

  Future<void> push(Map<String, Object?> frame) async {
    incoming.add(jsonEncode(frame));
    await settle();
  }
}

Future<void> settle() async {
  for (var i = 0; i < 40; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class PartyHarness {
  PartyHarness({this.respond}) {
    http = FakeHttpAdapter((request) {
      final custom = respond?.call(request);
      if (custom != null) return custom;
      final path = request.uri.path;
      if (path.endsWith('/ws-ticket')) {
        return jsonResponse('{"ticket":"t1","protocol":"${PartyCapabilities.roomProtocol}","expires_in":30}', 200);
      }
      if (path.contains('/suggestions') && request.method == 'GET') return jsonResponse('{"items":[]}', 200);
      return reply(room);
    });
    controller = WatchPartyController(
      api: WatchPartyApi(
        ApiClient(dio: Dio()..httpClientAdapter = http),
        () => const PrairieSession(
          serverUrl: 'https://prairie.example',
          accessToken: 'token',
          username: 'user',
          profileId: 'p1',
        ),
      ),
      userAgent: 'test',
      connect: ({required serverUrl, required roomId, required ticket, required userAgent}) async {
        if (refuseSockets) throw StateError('refused');
        final socket = FakeRoomSocket();
        sockets.add(socket);
        return socket;
      },
      timing: const PartyTiming(backoff: [Duration(milliseconds: 1)], maxFailures: 3, reconnectBudget: Duration.zero),
    );
    controller.notices.listen(notices.add);
  }

  final ResponseBody? Function(RequestOptions request)? respond;
  Map<String, dynamic> room = roomJson(phase: 'lobby', playbackState: 'idle');
  bool refuseSockets = false;
  late final FakeHttpAdapter http;
  late final WatchPartyController controller;
  final sockets = <FakeRoomSocket>[];
  final notices = <String>[];

  static ResponseBody reply(Map<String, dynamic> room, {String token = 'room-token'}) =>
      jsonResponse(jsonEncode({'room': room, 'room_access_token': token}), 200);

  List<String> get calls => [for (final r in http.requests) '${r.method} ${r.uri.path}'];
  RequestOptions last(String method, String suffix) =>
      http.requests.lastWhere((r) => r.method == method && r.uri.path.endsWith(suffix));
  Map<String, dynamic> body(RequestOptions request) {
    final data = request.data;
    return data is String ? jsonDecode(data) as Map<String, dynamic> : Map<String, dynamic>.from(data as Map);
  }

  Future<FakeRoomSocket> join() async {
    expect(await controller.join('ABCD2345'), isTrue);
    await settle();
    return sockets.last;
  }
}
