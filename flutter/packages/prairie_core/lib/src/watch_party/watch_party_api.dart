import 'dart:convert';

import 'package:prairie_core/src/api/api_client.dart';
import 'package:prairie_core/src/api/api_error.dart';
import 'package:prairie_core/src/models/auth.dart';
import 'package:prairie_core/src/watch_party/watch_party_models.dart';

const _base = '/api/v2/watch-together';

ApiClientOptions _sessionOptions(PrairieSession session) => ApiClientOptions(
  serverUrl: session.serverUrl,
  accessToken: session.accessToken,
  refreshToken: session.refreshToken,
  profileId: session.profileId,
  profileToken: session.profileToken,
);

/// A room plus the token that proves this profile is in it.
class PartyRoomAccess {
  const PartyRoomAccess({required this.room, required this.token});

  final PartyRoom room;
  final String token;
}

PartyRoomAccess _access(Map<String, dynamic> json) {
  final room = json['room'];
  final token = json['room_access_token'];
  if (room is! Map<String, dynamic> || token is! String || token.isEmpty) {
    throw const FormatException('incomplete room response');
  }
  return PartyRoomAccess(room: PartyRoom.fromJson(room), token: token);
}

class PartySocketTicket {
  const PartySocketTicket({required this.ticket, required this.protocol, required this.expiresIn});

  final String ticket;
  final String protocol;
  final int expiresIn;
}

enum PartyAvailabilityState { available, unsupported, notAllowed }

class PartyAvailability {
  const PartyAvailability(this.state, [this.features = const PartyCapabilities()]);

  final PartyAvailabilityState state;
  final PartyCapabilities features;

  bool get available => state == PartyAvailabilityState.available;
}

/// The Watch Party calls of one profile session. Nothing here retries: start,
/// select and promote act on the whole room.
class WatchPartyApi {
  const WatchPartyApi(this._client, this._session);

  final ApiClient _client;

  /// Read for every call: a party outlives an access token, and the refreshed
  /// one has to be used.
  final PrairieSession Function() _session;

  String get serverUrl => _session().serverUrl;

  Future<Map<String, dynamic>> _send(String method, String path, {Object? body, String? roomToken}) async {
    final json = await _client.request<Object?>(
      _sessionOptions(_session()),
      path,
      method: method,
      body: body,
      headers: roomToken == null ? null : {'X-Room-Token': roomToken},
    );
    return json is Map<String, dynamic> ? json : const {};
  }

  String _room(String roomId, [String suffix = '']) => '$_base/rooms/${Uri.encodeComponent(roomId)}$suffix';

  Future<PartyAvailability> availability() async {
    final List<Map<String, dynamic>> documents;
    try {
      documents = await Future.wait([
        _send('GET', '$_base/capabilities'),
        _send('GET', '/api/v2/playback/capabilities'),
      ]);
    } on ApiError catch (e) {
      // A server from before Watch Party has no such route.
      if (e.status == 404) return const PartyAvailability(PartyAvailabilityState.unsupported);
      rethrow;
    }
    final room = PartyCapabilities.fromJson(documents[0]);
    final playback = documents[1];
    final features = playback['features'];
    final canPlay =
        playback['state'] == 'available' &&
        features is List &&
        features.contains('watch_party_coordinator_v1') &&
        features.contains('fixed_media_file_v1');
    if (!room.supported || !canPlay) return const PartyAvailability(PartyAvailabilityState.unsupported);
    if (room.allowed != true || playback['allowed'] != true) {
      return const PartyAvailability(PartyAvailabilityState.notAllowed);
    }
    return PartyAvailability(PartyAvailabilityState.available, room);
  }

  /// [roomId] is chosen by the caller and kept for a retry, so a lost reply
  /// doesn't leave a second room behind.
  Future<PartyRoomAccess> createRoom(String roomId, {PartySelectionMode mode = PartySelectionMode.hostPick}) async =>
      _access(await _send('POST', '$_base/rooms', body: {'room_id': roomId, 'selection_mode': mode.wire}));

  Future<PartyRoomAccess> joinByCode(String code) async =>
      _access(await _send('POST', '$_base/join', body: {'code': code}));

  Future<PartyRoomAccess> getRoom(String roomId, String roomToken) async =>
      _access(await _send('GET', _room(roomId), roomToken: roomToken));

  Future<void> closeRoom(String roomId) => _send('DELETE', _room(roomId));

  Future<PartyRoomAccess> stage(String roomId, {required String contentId, int? fileId, int? libraryId}) async =>
      _access(
        await _send(
          'PUT',
          _room(roomId, '/staged-selection'),
          body: {
            'content_id': contentId,
            // v2 ids travel as strings.
            if (fileId != null) 'file_id': '$fileId',
            if (libraryId != null) 'library_id': '$libraryId',
          },
        ),
      );

  Future<PartyRoomAccess> start(String roomId) async => _access(await _send('POST', _room(roomId, '/playback/start')));

  Future<PartyRoomAccess> stop(String roomId) async => _access(await _send('POST', _room(roomId, '/playback/stop')));

  Future<PartyRoomAccess> setMode(String roomId, PartySelectionMode mode) async =>
      _access(await _send('PATCH', _room(roomId, '/selection-mode'), body: {'selection_mode': mode.wire}));

  Future<PartyRoomAccess> setPolicy(String roomId, PartyControlPolicy policy) async =>
      _access(await _send('PATCH', _room(roomId, '/policy'), body: {'guest_control_policy': policy.wire}));

  Future<List<PartySuggestion>> suggestions(String roomId, String roomToken) async {
    final json = await _send('GET', _room(roomId, '/suggestions?limit=50'), roomToken: roomToken);
    final items = json['items'];
    return [
      if (items is List)
        for (final item in items.whereType<Map<String, dynamic>>()) PartySuggestion.fromJson(item),
    ];
  }

  Future<void> suggest(
    String roomId,
    String roomToken, {
    required String suggestionId,
    required String contentId,
    required String contentType,
    required String title,
  }) => _send(
    'POST',
    _room(roomId, '/suggestions'),
    roomToken: roomToken,
    body: {'suggestion_id': suggestionId, 'content_id': contentId, 'content_type': contentType, 'title': title},
  );

  Future<void> removeSuggestion(String roomId, String roomToken, String suggestionId) =>
      _send('DELETE', _room(roomId, '/suggestions/${Uri.encodeComponent(suggestionId)}'), roomToken: roomToken);

  Future<void> vote(String roomId, String roomToken, String suggestionId, {required bool voted}) => _send(
    voted ? 'POST' : 'DELETE',
    _room(roomId, '/suggestions/${Uri.encodeComponent(suggestionId)}/vote'),
    roomToken: roomToken,
  );

  Future<PartyRoomAccess> promote(String roomId, String roomToken, String suggestionId) async => _access(
    await _send(
      'POST',
      _room(roomId, '/suggestions/promote'),
      roomToken: roomToken,
      body: {'suggestion_id': suggestionId},
    ),
  );

  Future<PartySocketTicket> socketTicket(String roomId, String roomToken) async {
    final json = await _send('POST', _room(roomId, '/ws-ticket'), roomToken: roomToken);
    final ticket = json['ticket'];
    final protocol = json['protocol'];
    final expiresIn = json['expires_in'];
    if (ticket is! String || ticket.isEmpty || protocol != PartyCapabilities.roomProtocol || expiresIn is! num) {
      throw const FormatException('unusable socket ticket');
    }
    return PartySocketTicket(ticket: ticket, protocol: protocol as String, expiresIn: expiresIn.toInt());
  }
}

/// When the room token runs out (ms since the epoch), read from the token
/// without checking it; the server does that. Null when it doesn't say.
int? roomTokenExpiryMs(String token) {
  final parts = token.split('.');
  if (parts.length < 2) return null;
  try {
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    final exp = claims is Map ? claims['exp'] : null;
    return exp is num ? (exp * 1000).round() : null;
  } on FormatException {
    return null;
  }
}
