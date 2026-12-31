import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:prairie_core/src/api/api_error.dart';
import 'package:prairie_core/src/watch_party/party_ids.dart';
import 'package:prairie_core/src/watch_party/room_clock.dart';
import 'package:prairie_core/src/watch_party/room_link.dart';
import 'package:prairie_core/src/watch_party/room_socket.dart';
import 'package:prairie_core/src/watch_party/watch_party_api.dart';
import 'package:prairie_core/src/watch_party/watch_party_models.dart';

/// Shared with the other Prairie apps; tests shrink them.
class PartyTiming {
  const PartyTiming({
    this.pingInterval = const Duration(seconds: 15),
    this.initialPingSpacing = const Duration(seconds: 2),
    this.initialSamples = 4,
    this.renewalMargin = const Duration(minutes: 6),
    this.unknownRenewal = const Duration(hours: 1),
    this.renewalRetry = const Duration(seconds: 30),
    this.stableConnection = const Duration(seconds: 30),
    this.reconnectBudget = const Duration(seconds: 150),
    this.maxFailures = 6,
    this.backoff = const [
      Duration(milliseconds: 500),
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 5),
    ],
  });

  final Duration pingInterval;
  final Duration initialPingSpacing;
  final int initialSamples;
  final Duration renewalMargin;
  final Duration unknownRenewal;
  final Duration renewalRetry;
  final Duration stableConnection;
  final Duration reconnectBudget;
  final int maxFailures;
  final List<Duration> backoff;
}

/// Why a party is over for this device.
enum PartyEndReason {
  hostLeft,
  notFound,
  ended,

  /// The same profile joined from another device.
  connectionReplaced,
  connectionLost,
  unauthorized,
}

class PartyEnded {
  const PartyEnded({required this.code, required this.reason, required this.wasHost});

  final String code;
  final PartyEndReason reason;
  final bool wasHost;

  /// Joining again with the code can still work.
  bool get canRejoin =>
      code.isNotEmpty && (reason == PartyEndReason.connectionReplaced || reason == PartyEndReason.connectionLost);
}

/// A command plus the socket connection it came over. One from an earlier
/// connection must not run.
class ReceivedCommand {
  const ReceivedCommand(this.command, this.connection);

  final PartyCommand command;
  final int connection;
}

/// One device's membership of one room: the shared state, its socket, and the
/// actions on it. The server decides everything; this only mirrors it.
class WatchPartyController extends ChangeNotifier implements RoomLink {
  WatchPartyController({
    required WatchPartyApi api,
    required String userAgent,
    RoomSocketConnector connect = connectRoomSocket,
    PartyTiming timing = const PartyTiming(),
    RoomClock? clock,
    math.Random? random,
  }) : _api = api,
       _userAgent = userAgent,
       _connect = connect,
       _timing = timing,
       clock = clock ?? RoomClock(),
       _random = random ?? math.Random();

  final WatchPartyApi _api;
  final String _userAgent;
  final RoomSocketConnector _connect;
  final PartyTiming _timing;
  @override
  final RoomClock clock;
  final math.Random _random;

  PartyRoom? _room;
  String _token = '';
  RoomSocket? _socket;
  Completer<void>? _wake;
  Timer? _pingTimer;
  Timer? _renewTimer;
  int _membership = 0;
  int _connection = 0;
  int _snapshots = 0;
  int _samples = 0;
  bool _busy = false;
  bool _reconciling = false;
  bool _disposed = false;
  String? _pendingRoomId;
  String? _echoedSessionId;
  ReceivedCommand? _command;
  PartyEnded? _ended;
  String? _error;
  List<PartySuggestion> _suggestions = const [];
  bool _suggestionsKnown = false;
  int _suggestionsVersion = 0;
  int _suggestionReads = 0;
  final Set<String> _votedIds = {};
  final List<String> _seenActivity = [];
  final _notices = StreamController<String>.broadcast();

  @override
  PartyRoom? get room => _room;
  PartyEnded? get ended => _ended;
  bool get busy => _busy;

  /// The last failed action, in words for the viewer.
  String? get error => _error;

  /// Whether the socket is open.
  @override
  bool get connected => _socket != null;

  /// Counts socket connections: a new one means attaching the player again.
  @override
  int get connection => _connection;

  /// The playback session the server confirmed for this connection.
  @override
  String? get echoedSessionId => _echoedSessionId;
  ReceivedCommand? get command => _command;
  List<PartySuggestion> get suggestions => _suggestions;
  bool get suggestionsKnown => _suggestionsKnown;
  bool votedFor(String suggestionId) => _votedIds.contains(suggestionId);

  /// Short messages to show over the player or lobby.
  Stream<String> get notices => _notices.stream;

  bool _alive(int membership) => !_disposed && membership == _membership && _room != null;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // --- Joining and leaving -------------------------------------------------

  /// Opens a room, with [contentId] as its first title when given.
  Future<bool> host({String? contentId, int? fileId, int? libraryId}) async {
    if (_busy) return false;
    final id = _pendingRoomId ??= newPartyId();
    final opened = await _enter(() => _api.createRoom(id));
    if (!opened) return false;
    _pendingRoomId = null;
    if (contentId != null) {
      final staged = await stage(contentId: contentId, fileId: fileId, libraryId: libraryId);
      final failure = _error;
      // The room is open all the same; the host can pick the title again.
      if (!staged && failure != null && !_disposed) _notices.add(failure);
    }
    return true;
  }

  Future<bool> join(String code) => _enter(() => _api.joinByCode(code));

  Future<bool> _enter(Future<PartyRoomAccess> Function() open) async {
    if (_busy) return false;
    _clear();
    final attempt = _membership;
    _busy = true;
    _error = null;
    _changed();
    try {
      final access = await open();
      // Left, signed out or closed while the reply was on its way.
      if (_disposed || attempt != _membership) return false;
      if (access.room.phase == PartyPhase.ended) throw ApiError('ended', 409, 'room_ended');
      _room = access.room;
      _setToken(access.token);
      unawaited(_runSocket(attempt));
      return true;
    } catch (e) {
      // That id is used up; after any other failure the room may exist.
      if (e is ApiError && e.code == 'room_ended') _pendingRoomId = null;
      if (!_disposed && attempt == _membership) _error = describePartyError(e);
      return false;
    } finally {
      if (attempt == _membership) {
        _busy = false;
        _changed();
      }
    }
  }

  /// Leaves this device's place. The room goes on; a host's room ends by
  /// itself unless the host comes back.
  void leave() {
    _clear();
    _changed();
  }

  /// Ends the room for everyone (host only).
  Future<bool> end() async {
    final room = _room;
    if (room == null || _busy) return false;
    final membership = _membership;
    _busy = true;
    _error = null;
    _changed();
    try {
      await _api.closeRoom(room.roomId);
      if (membership == _membership) leave();
      return true;
    } catch (e) {
      if (membership != _membership) return true;
      if (e is ApiError && (e.status == 404 || e.status == 409)) {
        leave();
        return true;
      }
      _error = describePartyError(e);
      return false;
    } finally {
      if (membership == _membership) {
        _busy = false;
        _changed();
      }
    }
  }

  void dismissEnded() {
    _ended = null;
    _changed();
  }

  void clearError() {
    _error = null;
    _changed();
  }

  void _clear() {
    _membership++;
    _room = null;
    _token = '';
    _ended = null;
    _busy = false;
    _reconciling = false;
    _error = null;
    _command = null;
    _suggestions = const [];
    _suggestionsKnown = false;
    _votedIds.clear();
    _seenActivity.clear();
    clock.reset();
    _renewTimer?.cancel();
    _dropSocket();
    final wake = _wake;
    _wake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  void _dropSocket() {
    _pingTimer?.cancel();
    _echoedSessionId = null;
    final socket = _socket;
    _socket = null;
    if (socket != null) unawaited(socket.close().catchError((_) {}));
  }

  void _finish(PartyEndReason reason) {
    final room = _room;
    if (room == null) return;
    final ended = PartyEnded(code: room.code, reason: reason, wasHost: room.role == PartyRole.host);
    _clear();
    _ended = ended;
    _changed();
  }

  @override
  void dispose() {
    _clear();
    _disposed = true;
    unawaited(_notices.close());
    super.dispose();
  }

  // --- Room state ----------------------------------------------------------

  void _setToken(String token) {
    _token = token;
    _planRenewal();
  }

  void _planRenewal() {
    final expiry = roomTokenExpiryMs(_token);
    final now = clock.serverNow() ?? DateTime.now().millisecondsSinceEpoch;
    final wait = expiry == null
        ? _timing.unknownRenewal
        : Duration(milliseconds: math.max(1000, expiry - now - _timing.renewalMargin.inMilliseconds));
    _scheduleRenewal(wait);
  }

  void _scheduleRenewal(Duration wait) {
    _renewTimer?.cancel();
    final membership = _membership;
    _renewTimer = Timer(wait, () async {
      final before = _token;
      await _reconcile();
      if (!_alive(membership)) return;
      // Same token again, or no answer: ask again a little later.
      if (_token == before) _scheduleRenewal(_timing.renewalRetry);
    });
  }

  /// Takes a room from an HTTP reply. [snapshotsAtStart] tells whether a newer
  /// one came over the socket meanwhile.
  void _acceptAccess(PartyRoomAccess access, int snapshotsAtStart) {
    final held = _room;
    if (held == null || access.room.roomId != held.roomId) return;
    if (access.token != _token) _setToken(access.token);
    if (access.room.phase == PartyPhase.ended) return _finish(PartyEndReason.ended);
    final next = access.room;
    final newer =
        next.generation > held.generation || (next.generation == held.generation && _snapshots == snapshotsAtStart);
    if (newer && !(next.preparationPending && next.inLobby && held.isPlaying)) _setRoom(next);
  }

  void _setRoom(PartyRoom next) {
    // A command for the new title can arrive just before the snapshot that
    // announces it, so only one for another title is dropped.
    if (_command?.command.selectionRevision != next.selectionRevision) _command = null;
    _room = next;
    _changed();
  }

  /// Reads the room again: after a frame that made no sense, a refused action,
  /// or when the token is about to run out.
  Future<void> _reconcile() async {
    final room = _room;
    if (room == null || _reconciling) return;
    final membership = _membership;
    final before = _snapshots;
    _reconciling = true;
    try {
      final access = await _api.getRoom(room.roomId, _token);
      if (_alive(membership)) _acceptAccess(access, before);
    } on ApiError catch (e) {
      if (!_alive(membership)) return;
      switch (e.status) {
        case 404:
          _finish(PartyEndReason.notFound);
        case 409:
          _finish(PartyEndReason.ended);
        case 403:
          _finish(PartyEndReason.unauthorized);
      }
    } catch (_) {
      // Offline: the socket loop deals with that.
    } finally {
      if (membership == _membership) _reconciling = false;
    }
  }

  // --- Host and guest actions ----------------------------------------------

  Future<bool> _act(Future<PartyRoomAccess?> Function(String roomId) call) async {
    final room = _room;
    if (room == null || _busy) return false;
    final membership = _membership;
    final before = _snapshots;
    _busy = true;
    _error = null;
    _changed();
    try {
      final access = await call(room.roomId);
      if (!_alive(membership)) return false;
      if (access != null) _acceptAccess(access, before);
      return true;
    } catch (e) {
      if (!_alive(membership)) return false;
      _error = describePartyError(e);
      if (e is ApiError && (e.status == 403 || e.status == 404 || e.status == 409)) unawaited(_reconcile());
      return false;
    } finally {
      if (membership == _membership) {
        _busy = false;
        _changed();
      }
    }
  }

  Future<bool> stage({required String contentId, int? fileId, int? libraryId}) =>
      _act((id) => _api.stage(id, contentId: contentId, fileId: fileId, libraryId: libraryId));

  Future<bool> start() => _act(_api.start);
  Future<bool> stop() => _act(_api.stop);
  Future<bool> setMode(PartySelectionMode mode) => _act((id) => _api.setMode(id, mode));
  Future<bool> setPolicy(PartyControlPolicy policy) => _act((id) => _api.setPolicy(id, policy));
  Future<bool> promote(String suggestionId) => _act((id) => _api.promote(id, _token, suggestionId));

  Future<bool> suggest({required String contentId, required String contentType, required String title}) async {
    final suggestionId = newPartyId();
    final sent = await _act((id) async {
      await _api.suggest(
        id,
        _token,
        suggestionId: suggestionId,
        contentId: contentId,
        contentType: contentType,
        title: title,
      );
      return null;
    });
    if (sent) unawaited(refreshSuggestions());
    return sent;
  }

  Future<bool> removeSuggestion(String suggestionId) async {
    final sent = await _act((id) async {
      await _api.removeSuggestion(id, _token, suggestionId);
      return null;
    });
    if (sent) unawaited(refreshSuggestions());
    return sent;
  }

  Future<bool> vote(String suggestionId, {required bool voted}) async {
    final sent = await _act((id) async {
      await _api.vote(id, _token, suggestionId, voted: voted);
      return null;
    });
    if (sent) {
      _suggestionsVersion++;
      voted ? _votedIds.add(suggestionId) : _votedIds.remove(suggestionId);
      _changed();
      unawaited(refreshSuggestions());
    }
    return sent;
  }

  Future<void> refreshSuggestions() async {
    final room = _room;
    if (room == null) return;
    final membership = _membership;
    _suggestionReads++;
    try {
      var version = _suggestionsVersion;
      var items = await _api.suggestions(room.roomId, _token);
      // A broadcast or vote overtook the reply: read again, but not for ever.
      for (var retry = 0; retry < 2 && _alive(membership) && version != _suggestionsVersion; retry++) {
        version = _suggestionsVersion;
        items = await _api.suggestions(room.roomId, _token);
      }
      if (!_alive(membership) || version != _suggestionsVersion) return;
      _suggestions = rankSuggestions(items);
      _suggestionsKnown = true;
      _votedIds
        ..clear()
        ..addAll([
          for (final item in items)
            if (item.votedByMe) item.id,
        ]);
      _changed();
    } catch (_) {
      // The next broadcast or connection brings them.
    } finally {
      _suggestionReads--;
    }
  }

  /// Sends one frame to the room. False when there is no open connection.
  @override
  bool send(Map<String, Object?> frame) {
    final socket = _socket;
    if (socket == null) return false;
    try {
      socket.send(frame);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool setLobbyReady(bool ready) => send({'type': 'lobby_ready', 'ready': ready});

  // --- Socket --------------------------------------------------------------

  Future<void> _runSocket(int membership) async {
    var failures = 0;
    var renewedAfterRefusal = false;
    var lastHealthy = clock.localNow();
    while (_alive(membership)) {
      final snapshotsBefore = _snapshots;
      int? openedAt;
      try {
        final ticket = await _api.socketTicket(_room!.roomId, _token);
        if (!_alive(membership)) return;
        if (ticket.expiresIn > 0) {
          final socket = await _connect(
            serverUrl: _api.serverUrl,
            roomId: _room!.roomId,
            ticket: ticket.ticket,
            userAgent: _userAgent,
          );
          if (!_alive(membership)) {
            unawaited(socket.close().catchError((_) {}));
            return;
          }
          openedAt = clock.localNow();
          renewedAfterRefusal = false;
          _opened(socket);
          await for (final frame in socket.frames) {
            if (!_alive(membership)) return;
            _onFrame(frame);
            if (!_alive(membership)) return;
          }
        } else {
          // Tickets can't outlive the room token.
          await _reconcile();
        }
      } on ApiError catch (e) {
        if (!_alive(membership)) return;
        if (e.status == 403 && !renewedAfterRefusal) {
          renewedAfterRefusal = true;
          await _reconcile();
          continue;
        }
        switch (e.status) {
          case 403 || 422:
            return _finish(PartyEndReason.unauthorized);
          case 404:
            return _finish(PartyEndReason.notFound);
          case 409:
            return _finish(PartyEndReason.ended);
        }
      } catch (_) {
        // Any other failure is worth another try.
      }
      if (!_alive(membership)) return;
      _dropSocket();
      _changed();
      final now = clock.localNow();
      final stable =
          openedAt != null && now - openedAt >= _timing.stableConnection.inMilliseconds && _snapshots > snapshotsBefore;
      if (stable) {
        failures = 0;
        lastHealthy = now;
        continue;
      }
      failures++;
      if (failures >= _timing.maxFailures && now - lastHealthy >= _timing.reconnectBudget.inMilliseconds) {
        return _finish(PartyEndReason.connectionLost);
      }
      final step = _timing.backoff[math.min(failures, _timing.backoff.length) - 1];
      await _pause(step * (1 + _random.nextDouble() / 4));
    }
  }

  /// Waits, but not past leaving the room.
  Future<void> _pause(Duration duration) async {
    final wake = _wake = Completer<void>();
    final timer = Timer(duration, () {
      if (!wake.isCompleted) wake.complete();
    });
    await wake.future;
    timer.cancel();
    if (identical(_wake, wake)) _wake = null;
  }

  void _opened(RoomSocket socket) {
    _socket = socket;
    _connection++;
    _samples = 0;
    _echoedSessionId = null;
    _command = null;
    _ping();
    unawaited(refreshSuggestions());
    _changed();
  }

  void _ping() {
    _pingTimer?.cancel();
    if (_socket == null) return;
    final sentAt = DateTime.fromMillisecondsSinceEpoch(clock.localNow(), isUtc: true);
    send({'type': 'ping', 'client_sent_at': sentAt.toIso8601String()});
    _pingTimer = Timer(_samples < _timing.initialSamples ? _timing.initialPingSpacing : _timing.pingInterval, _ping);
  }

  void _onFrame(String text) {
    final receivedAt = clock.localNow();
    try {
      final frame = jsonDecode(text);
      if (frame is! Map<String, dynamic>) throw const FormatException('frame is not an object');
      switch (frame['type']) {
        case 'snapshot':
          _onSnapshot(PartyRoom.fromJson(_object(frame['room'])));
        case 'transport_command':
          _command = ReceivedCommand(PartyCommand.fromJson(_object(frame['command'])), _connection);
          _changed();
        case 'suggestions_update':
          final items = frame['suggestions'];
          if (items is! List) throw const FormatException('no suggestions');
          final roomId = _room!.roomId;
          _suggestions = rankSuggestions([
            for (final item in items.whereType<Map<String, dynamic>>())
              if (item['room_id'] == null || item['room_id'] == roomId) PartySuggestion.fromJson(item),
          ]);
          _suggestionsVersion++;
          _changed();
          // Broadcasts don't carry this viewer's own votes.
          if (!_suggestionsKnown && _suggestionReads == 0) unawaited(refreshSuggestions());
        case 'room_closed':
          _finish(switch (frame['reason']) {
            'not_found' => PartyEndReason.notFound,
            'ended' => PartyEndReason.ended,
            _ => PartyEndReason.hostLeft,
          });
        case 'connection_replaced':
          _finish(PartyEndReason.connectionReplaced);
        case 'pong':
          _onPong(frame, receivedAt);
        case 'room_activity':
          _onActivity(frame);
        case 'error':
          final message = frame['message'];
          if (message is String && message.isNotEmpty) _notices.add(message);
      }
    } catch (_) {
      // Not understood, so what it changed is unknown: read the room.
      unawaited(_reconcile());
    }
  }

  static Map<String, dynamic> _object(Object? value) =>
      value is Map<String, dynamic> ? value : throw const FormatException('missing object');

  void _onSnapshot(PartyRoom next) {
    final held = _room!;
    if (next.roomId != held.roomId || next.generation < held.generation) return;
    _snapshots++;
    if (next.phase == PartyPhase.ended) return _finish(PartyEndReason.ended);
    _echoedSessionId = next.attachedSessionId;
    _setRoom(next);
  }

  void _onPong(Map<String, dynamic> frame, int receivedAt) {
    // Microseconds: the server stamps finer than a millisecond.
    double? at(String key) {
      final time = DateTime.tryParse('${frame[key] ?? ''}');
      return time == null ? null : time.microsecondsSinceEpoch / 1000;
    }

    final sent = at('client_sent_at');
    final serverReceived = at('server_received_at');
    final serverSent = at('server_sent_at');
    if (sent == null || serverReceived == null || serverSent == null) return;
    final first = clock.serverNow() == null;
    final used = clock.addSample(
      sentAtMs: sent.round(),
      receivedAtMs: receivedAt,
      serverReceivedAtMs: serverReceived,
      serverSentAtMs: serverSent,
    );
    if (used) {
      _samples++;
      // Until now the token's expiry was judged by this device's own clock.
      if (first) _planRenewal();
      _changed();
    }
  }

  void _onActivity(Map<String, dynamic> frame) {
    final room = _room!;
    final id = '${frame['event_id'] ?? ''}';
    if (!room.isPlaying || room.hasUpNext || _seenActivity.contains(id)) return;
    _seenActivity.add(id);
    if (_seenActivity.length > 64) _seenActivity.removeAt(0);
    final name = frame['actor_name'];
    final who = name is String && name.isNotEmpty ? name : 'Someone';
    final text = switch (frame['action']) {
      'play' => '$who pressed play',
      'pause' => '$who paused',
      'seek' => '$who moved to another point',
      _ => null,
    };
    if (text != null) _notices.add(text);
  }
}

/// A failed Watch Party call in words for the viewer.
String describePartyError(Object error) {
  if (error is! ApiError) return "Couldn't reach the server. Try again.";
  if (error.code == 'room_ended' || error.code == 'no_active_room') return 'This party has ended.';
  return switch (error.status) {
    401 => 'Sign in again to use Watch Party.',
    403 when error.code == 'profile_verification_required' => 'Unlock this profile again to use Watch Party.',
    403 => "You can't do that in this party.",
    404 => 'No party found. Check the code.',
    409 => 'The party changed. Try again.',
    422 => "This title can't be played in a party.",
    429 => 'Too many tries. Wait a moment.',
    503 => 'Watch Party is not available right now.',
    _ => "Something went wrong. Try again.",
  };
}

/// What a finished party tells the viewer.
String describePartyEnd(PartyEnded ended) => switch (ended.reason) {
  PartyEndReason.hostLeft => ended.wasHost ? 'The party has ended.' : 'The host left, so the party has ended.',
  PartyEndReason.notFound || PartyEndReason.ended => 'The party has ended.',
  PartyEndReason.connectionReplaced => 'You joined this party on another device.',
  PartyEndReason.connectionLost => 'Lost the connection to the party.',
  PartyEndReason.unauthorized => 'You no longer have access to this party.',
};
