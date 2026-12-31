import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:prairie_core/src/watch_party/watch_party_models.dart';

/// One open room socket. The controller only sees this, so tests can fake it.
abstract class RoomSocket {
  /// Text frames; closes when the connection does.
  Stream<String> get frames;
  void send(Map<String, Object?> frame);
  Future<void> close();
}

typedef RoomSocketConnector =
    Future<RoomSocket> Function({
      required String serverUrl,
      required String roomId,
      required String ticket,
      required String userAgent,
    });

Uri roomSocketUri(String serverUrl, String roomId) {
  final base = Uri.parse(serverUrl.replaceFirst(RegExp(r'/+$'), ''));
  return base.replace(
    scheme: base.scheme == 'https' ? 'wss' : 'ws',
    path: '${base.path}/api/v2/watch-together/rooms/${Uri.encodeComponent(roomId)}/ws',
  );
}

/// Opens the room socket. The single-use ticket is the only credential: the
/// account's own token must not go on this request.
Future<RoomSocket> connectRoomSocket({
  required String serverUrl,
  required String roomId,
  required String ticket,
  required String userAgent,
}) async {
  final client = HttpClient()
    ..userAgent = userAgent
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    final pending = WebSocket.connect(
      roomSocketUri(serverUrl, roomId).toString(),
      protocols: [PartyCapabilities.roomProtocol, 'prairie.ticket.$ticket'],
      customClient: client,
    );
    var timedOut = false;
    // A socket that opens after we gave up would hold this member's place.
    unawaited(
      pending.then((late) {
        if (timedOut) unawaited(late.close());
      }, onError: (Object _) {}),
    );
    final socket = await pending.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        timedOut = true;
        client.close(force: true);
        throw TimeoutException('room socket');
      },
    );
    if (socket.protocol != PartyCapabilities.roomProtocol) {
      await socket.close();
      throw const WebSocketException('unexpected room protocol');
    }
    socket.pingInterval = const Duration(seconds: 20);
    return _IoRoomSocket(socket, client);
  } catch (_) {
    client.close(force: true);
    rethrow;
  }
}

class _IoRoomSocket implements RoomSocket {
  _IoRoomSocket(this._socket, this._client);

  final WebSocket _socket;
  final HttpClient _client;

  @override
  late final Stream<String> frames = _socket.where((data) => data is String).cast<String>();

  @override
  void send(Map<String, Object?> frame) {
    if (_socket.readyState != WebSocket.open) throw const WebSocketException('room socket is not open');
    _socket.add(jsonEncode(frame));
  }

  @override
  Future<void> close() async {
    try {
      await _socket.close().timeout(const Duration(seconds: 2));
    } catch (_) {
      // The other end is gone; dropping the connection is all that's left.
    } finally {
      _client.close(force: true);
    }
  }
}
