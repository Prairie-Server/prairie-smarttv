import 'dart:async';
import 'dart:math' as math;

import 'reload_budget.dart';
import 'room_catchup.dart';
import 'room_link.dart';
import 'watch_party_controller.dart' show ReceivedCommand;
import 'watch_party_models.dart';

enum RoomPlayerState { idle, buffering, ready, ended }

/// One reading of the local player.
class RoomPlayerSample {
  const RoomPlayerSample({
    required this.sessionId,
    required this.selectionRevision,
    required this.positionSeconds,
    required this.playWhenReady,
    required this.isPlaying,
    required this.state,
    this.durationSeconds,
    this.seekPending = false,
  });

  final String sessionId;

  /// The room selection this player was opened for.
  final int selectionRevision;
  final double positionSeconds;
  final double? durationSeconds;
  final bool playWhenReady;
  final bool isPlaying;
  final RoomPlayerState state;

  /// A seek or a stream restart has not landed yet.
  final bool seekPending;
}

/// The local player, as the room drives it.
abstract interface class RoomPlayerPort {
  /// Null while no stream is loaded.
  RoomPlayerSample? sample();

  void seekTo(double seconds);

  void setPlaying(bool playing);

  /// Whether [seconds] can be reached without restarting the stream.
  bool isBuffered(double seconds);
}

enum RoomNotice { denied, reconnecting, clockUnavailable }

enum RoomRequestResult { notInRoom, denied, reconnecting, sent, ignored }

class _Reference {
  const _Reference(this.position, this.executeAtMs, this.playing);

  final double position;
  final int executeAtMs;
  final bool playing;

  double at(int serverNowMs) => playing ? position + math.max(0, serverNowMs - executeAtMs) / 1000 : position;
}

class _Pending {
  _Pending(this.received, this.acceptedAt);

  final ReceivedCommand received;
  final int acceptedAt;
  int? dueAt;
  int? deferredSince;
}

class _Readiness {
  _Readiness(this.commandId, this.seekTarget, this.armedWith);

  final String commandId;
  final double? seekTarget;

  /// The snapshot in force when the command ran. Its `is_ready` flags belong to
  /// the previous wait, so only a later snapshot can confirm this one.
  final PartyRoom armedWith;
  int? lastSentAt;
}

class _ReportHold {
  _ReportHold(this.commandId, this.playing, this.since);

  final String commandId;
  final bool playing;
  final int since;
  bool released = false;
}

/// Keeps the local player in step with a watch party.
///
/// Only the server's commands move the player. Viewer input becomes a request,
/// and the player reports back where it is. These TVs cannot change playback
/// speed, so drift is corrected by seeking.
class RoomPlaybackBinding {
  RoomPlaybackBinding({required this.link, required this.player, this.onNotice, this.onChanged});

  static const tickMs = 250;
  static const _reportMs = 1500;
  static const _readyRetryMs = 500;
  static const _bufferingGraceMs = 2000;
  static const _clockWaitMs = 3000;
  static const _commandQuietMs = 250;
  static const _attachEchoMs = 2000;
  static const _attachRetryMs = 500;
  static const _deferMs = 5000;
  static const _maxDelayMs = 5000;
  static const _holdMaxMs = 3000;
  static const _pendingSeekMs = 5000;
  static const _maxProjectionMs = 1000;
  static const _seekMatchSeconds = 1.0;

  final RoomLink link;
  final RoomPlayerPort player;
  final void Function(RoomNotice notice)? onNotice;

  /// Called when [pendingSeekSeconds] changes.
  final void Function()? onChanged;

  final ReloadBudget _reloads = ReloadBudget();
  final SeekLead _lead = SeekLead();
  Timer? _ticker;
  Timer? _executeTimer;
  bool _disposed = false;

  int? _revision;
  (int, String)? _attached;
  int? _attachSentAt;

  int? _seenConnection;
  String? _seenCommandId;
  _Pending? _pending;
  bool _clockNoticeSent = false;
  _Reference? _reference;
  int _appliedAt = 0;
  _Readiness? _readiness;
  int? _catchUpSentAt;
  bool _deferredReload = false;
  _ReportHold? _hold;
  String? _reportedCommandId;
  int? _lastReportAt;
  int? _stalledSince;
  bool _stallSent = false;
  int _lastBusyAt = 0;
  int _lastLoopSeekAt = 0;
  int _lastLoopCheckAt = 0;
  bool _measureLead = false;
  double? _seekTarget;
  int _seekTargetAt = 0;
  double? _answeredTarget;

  RoomPlayerSample? _sample;
  int _sampledAt = 0;

  /// Where the viewer asked the room to go, until the room answers.
  double? get pendingSeekSeconds => _seekTarget;

  void start() {
    _ticker ??= Timer.periodic(const Duration(milliseconds: tickMs), (_) => tick());
    tick();
  }

  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _executeTimer?.cancel();
  }

  // --- Viewer requests ---------------------------------------------------

  RoomRequestResult requestPlaying(bool playing) {
    final sample = player.sample();
    if (playing && sample?.state == RoomPlayerState.ended) return RoomRequestResult.ignored;
    return _request(playing ? PartyAction.play : PartyAction.pause, sample?.positionSeconds, isPaused: !playing);
  }

  RoomRequestResult requestSeek(double seconds, {String? intent}) {
    if (!seconds.isFinite || seconds < 0) return RoomRequestResult.ignored;
    final result = _request(PartyAction.seek, seconds, isPaused: link.room?.isPaused ?? false, intent: intent);
    if (result == RoomRequestResult.sent) {
      _seekTarget = seconds;
      _seekTargetAt = _now;
      _answeredTarget = null;
      onChanged?.call();
    }
    return result;
  }

  RoomRequestResult _request(PartyAction action, double? position, {required bool isPaused, String? intent}) {
    final room = link.room;
    if (room == null || room.phase != PartyPhase.playing) return RoomRequestResult.notInRoom;
    if (action == PartyAction.seek ? !room.maySeek : !room.mayPlayPause) {
      onNotice?.call(RoomNotice.denied);
      return RoomRequestResult.denied;
    }
    final sent =
        link.connected &&
        link.send({
          'type': 'transport_request',
          'action': action.name,
          'position_seconds': ?position,
          'is_paused': isPaused,
          'intent': ?intent,
        });
    if (sent) return RoomRequestResult.sent;
    onNotice?.call(RoomNotice.reconnecting);
    return RoomRequestResult.reconnecting;
  }

  // --- Room commands -----------------------------------------------------

  void accept(ReceivedCommand received) {
    if (_disposed) return;
    final command = received.command;
    if (received.connection != link.connection || command.id.isEmpty) return;
    if (_seenConnection == received.connection && _seenCommandId == command.id) return;
    _seenConnection = received.connection;
    _seenCommandId = command.id;
    _deferredReload = false;
    _reloads.abandon();
    _readiness = null;
    final pending = _pending = _Pending(received, _now);
    if (command.action == PartyAction.seek && _matchesPendingSeek(command.positionSeconds)) {
      _answeredTarget = _seekTarget;
    }
    if (link.clock.serverNow() == null) player.setPlaying(false);
    _schedule(pending);
    _step();
  }

  void _schedule(_Pending pending) {
    _executeTimer?.cancel();
    final serverNow = link.clock.serverNow();
    var delay = tickMs;
    if (serverNow == null) {
      pending.dueAt = null;
      if (!_clockNoticeSent && _now - pending.acceptedAt >= _clockWaitMs) {
        _clockNoticeSent = true;
        onNotice?.call(RoomNotice.clockUnavailable);
      }
    } else {
      delay = (pending.received.command.executeAtMs - serverNow).clamp(0, _maxDelayMs);
      pending.dueAt = _now + delay;
    }
    _wakeIn(delay, pending);
  }

  void _wakeIn(int delayMs, _Pending pending) {
    _executeTimer = Timer(Duration(milliseconds: delayMs), () {
      if (_disposed || !identical(_pending, pending)) return;
      _execute(pending);
      _step();
    });
  }

  void _execute(_Pending pending) {
    _read();
    final room = link.room;
    final sample = _sample;
    final command = pending.received.command;
    // The previous title's player may still be up when the next one starts.
    final missing = sample == null || (room != null && sample.selectionRevision < room.selectionRevision);
    if (missing || sample.seekPending) {
      final since = pending.deferredSince ??= _now;
      // Without a player there is nothing to run the command on, however long
      // it takes; a seek that never lands must not block the room for ever.
      if (missing || _now - since < _deferMs) {
        _wakeIn(tickMs, pending);
        return;
      }
    }
    if (room == null ||
        room.phase != PartyPhase.playing ||
        command.selectionRevision != room.selectionRevision ||
        sample.selectionRevision != room.selectionRevision ||
        ((command.sessionId ?? '').isNotEmpty && command.sessionId != sample.sessionId) ||
        pending.received.connection != link.connection) {
      _pending = null;
      return;
    }
    final serverNow = link.clock.serverNow();
    // Also when still early: a wait is capped, and the clock may have moved.
    if (serverNow == null || serverNow < command.executeAtMs) {
      _schedule(pending);
      return;
    }
    _pending = null;
    _clockNoticeSent = false;

    final roomPlays = command.state == PartyPlaybackState.playing;
    final plays = switch (command.action) {
      PartyAction.play => command.state != PartyPlaybackState.waiting,
      PartyAction.pause => false,
      PartyAction.seek => roomPlays,
    };
    final wasFollowing = _reference?.playing ?? false;
    final reference = _Reference(command.positionSeconds, command.executeAtMs, plays);
    final target = reference.at(serverNow);
    final drift = target - _localPosition(sample);
    _measureLead = false;
    if (!plays) player.setPlaying(false);
    if (command.action == PartyAction.seek) {
      player.seekTo(target);
      _lastBusyAt = _now;
    } else {
      final kind = _decide(sample, target, drift, plays: plays);
      switch (kind) {
        case CatchupKind.none:
          if (plays && drift.abs() <= RoomCatchup.deadbandSeconds) _reloads.settle();
        case CatchupKind.seek:
          _seek(target, lead: plays && wasFollowing && sample.isPlaying);
        case CatchupKind.seekOrReload:
          if (!_seekOrReload(sample, target, plays: plays)) _deferredReload = true;
      }
    }
    if (plays) player.setPlaying(true);

    _reference = reference;
    _appliedAt = _now;
    if (_seekTarget != null &&
        ((command.action == PartyAction.seek && _matchesPendingSeek(command.positionSeconds)) ||
            _answeredTarget == _seekTarget)) {
      _clearSeekTarget();
    }
    _hold = _ReportHold(command.id, plays, _now);
    _readiness = command.state == PartyPlaybackState.waiting
        ? _Readiness(command.id, command.action == PartyAction.seek ? command.positionSeconds : null, room)
        : null;
    _read();
  }

  CatchupKind _decide(RoomPlayerSample sample, double target, double drift, {required bool plays}) =>
      RoomCatchup.forCommand(
        drift: drift,
        commandPlays: plays,
        playWhenReady: sample.playWhenReady,
        isPlaying: sample.isPlaying,
        reachableInPlace: player.isBuffered(target),
      );

  void _seek(double target, {required bool lead}) {
    final led = target + _lead.leadSeconds;
    final useLead = lead && _lead.leadSeconds > 0 && player.isBuffered(led);
    player.seekTo(useLead ? led : target);
    _measureLead = lead;
    _lastBusyAt = _now;
  }

  /// False when the stream would have to restart and may not do so yet.
  bool _seekOrReload(RoomPlayerSample sample, double target, {required bool plays}) {
    if (player.isBuffered(target)) {
      _seek(target, lead: false);
      return true;
    }
    if (!_reloads.allows(_now)) return false;
    _lead.reset();
    _measureLead = false;
    player.seekTo(_reloads.begin(target, _now, durationSeconds: sample.durationSeconds, roomMoves: plays));
    _lastBusyAt = _now;
    return true;
  }

  // --- Loop --------------------------------------------------------------

  /// Runs one pass. Also called when the room or connection changes.
  void tick() {
    if (_disposed) return;
    final pending = _pending;
    final dueAt = pending?.dueAt;
    if (pending != null && dueAt != null && pending.deferredSince == null && _now >= dueAt) {
      _executeTimer?.cancel();
      _execute(pending);
    }
    _step();
  }

  void _step() {
    _read();
    final room = link.room;
    if (room == null || room.phase != PartyPhase.playing) {
      _resetEpoch();
      _revision = null;
      return;
    }
    if (_revision != room.selectionRevision) {
      _resetEpoch(keepPendingFor: room.selectionRevision);
      _reloads.reset();
      _revision = room.selectionRevision;
    }
    if (!link.connected || _now - _seekTargetAt >= _pendingSeekMs) _clearSeekTarget();

    final sample = _sample;
    if (sample == null || sample.sessionId.isEmpty || sample.selectionRevision != room.selectionRevision) return;
    if (!_attach(sample)) return;

    final ended = sample.state == RoomPlayerState.ended;
    final paused = ended || !sample.playWhenReady;
    final playable = !sample.seekPending && (ended || sample.state == RoomPlayerState.ready);
    final stalled = sample.state == RoomPlayerState.buffering && sample.playWhenReady && !sample.seekPending;
    if (sample.seekPending || stalled) _lastBusyAt = _now;

    _sendReadiness(room, sample, playable: playable, ended: ended, paused: paused);
    // The room is about to move on; nothing about this title matters any more.
    if (room.hasUpNext) return;
    final catchingUp = _sendCatchUp(room, sample, playable: playable, paused: paused);
    _sendStall(room, sample, stalled: stalled, paused: paused);

    if (_reloads.inFlight) {
      if (!sample.seekPending && sample.isPlaying && _reloads.landedAt(_localPosition(sample))) {
        _reloads.land(_now);
      } else {
        _reloads.expire(_now);
      }
    }
    _retryReload(sample);
    _correctDrift(room, sample, stalled: stalled);
    _sendReport(sample, paused: paused, blocked: stalled || sample.seekPending || (catchingUp && !playable));
  }

  bool _attach(RoomPlayerSample sample) {
    if (!link.connected) return false;
    final key = (link.connection, sample.sessionId);
    final echoed = link.echoedSessionId == sample.sessionId;
    final sentAt = _attachSentAt;
    final waited = sentAt == null ? null : _now - sentAt;
    final due = _attached != key
        ? _attached?.$1 != key.$1 || waited == null || waited >= _attachRetryMs
        : !echoed && (waited == null || waited >= _attachEchoMs);
    if (due && link.send({'type': 'attach_session', 'session_id': sample.sessionId})) {
      _attached = key;
      _attachSentAt = _now;
    }
    return _attached == key && echoed;
  }

  void _sendReadiness(
    PartyRoom room,
    RoomPlayerSample sample, {
    required bool playable,
    required bool ended,
    required bool paused,
  }) {
    final readiness = _readiness;
    if (readiness == null) return;
    final confirmed = !identical(room, readiness.armedWith) && (room.self?.isReady ?? false);
    if (room.playbackState != PartyPlaybackState.waiting && !identical(room, readiness.armedWith) || confirmed) {
      _readiness = null;
      return;
    }
    if (_pending != null || !playable) return;
    final target = readiness.seekTarget;
    final tolerance = room.isHost ? 15.0 : 5.0;
    if (target != null && !ended && (sample.positionSeconds - target).abs() > tolerance) return;
    final last = readiness.lastSentAt;
    if (last != null && _now - last < _readyRetryMs) return;
    readiness.lastSentAt = _now;
    link.send(_playerFrame('ready', sample, paused: paused, commandId: readiness.commandId));
    link.send({
      ..._playerFrame('state_report', sample, paused: paused, commandId: readiness.commandId),
      'is_ready': true,
    });
    _lastReportAt = _now;
  }

  /// Tells the room this member caught up after joining late. Returns whether
  /// the room is still waiting to hear that.
  bool _sendCatchUp(PartyRoom room, RoomPlayerSample sample, {required bool playable, required bool paused}) {
    if (_readiness != null) return true;
    if (!room.selfCatchingUp || (room.self?.isReady ?? false)) {
      _catchUpSentAt = null;
      return false;
    }
    final last = _catchUpSentAt;
    if (_pending == null && playable && (last == null || _now - last >= _readyRetryMs)) {
      _catchUpSentAt = _now;
      link.send(_playerFrame('ready', sample, paused: paused, commandId: _seenCommandId));
    }
    return true;
  }

  void _sendStall(PartyRoom room, RoomPlayerSample sample, {required bool stalled, required bool paused}) {
    if (!stalled) {
      _stalledSince = null;
      _stallSent = false;
      return;
    }
    final since = _stalledSince ??= _now;
    if (_stallSent || !room.isPlaying || _now - since < _bufferingGraceMs) return;
    _stallSent = link.send(_playerFrame('buffering', sample, paused: paused));
  }

  void _retryReload(RoomPlayerSample sample) {
    if (!_deferredReload || _pending != null || sample.seekPending) return;
    if (!sample.isPlaying && !sample.playWhenReady) return;
    final serverNow = link.clock.serverNow();
    final reference = _reference;
    if (reference == null || !reference.playing) {
      _deferredReload = false;
      return;
    }
    if (serverNow == null) return;
    final target = reference.at(serverNow);
    final drift = target - _localPosition(sample);
    switch (_decide(sample, target, drift, plays: true)) {
      case CatchupKind.none:
        _deferredReload = false;
        if (drift.abs() <= RoomCatchup.deadbandSeconds) _reloads.settle();
      case CatchupKind.seek || CatchupKind.seekOrReload:
        if (_seekOrReload(sample, target, plays: true)) _deferredReload = false;
    }
  }

  void _correctDrift(PartyRoom room, RoomPlayerSample sample, {required bool stalled}) {
    final reference = _reference;
    final serverNow = link.clock.serverNow();
    if (_pending != null || reference == null || !reference.playing || !room.isPlaying || serverNow == null) return;
    if (!sample.isPlaying || sample.state != RoomPlayerState.ready || sample.seekPending || stalled) return;
    if (_reloads.inFlight || _deferredReload) return;
    if (_now - math.max(_appliedAt, math.max(_lastBusyAt, _lastLoopSeekAt)) < RoomCatchup.loopSettleMs) return;
    if (_now - _lastLoopCheckAt < RoomCatchup.loopIntervalMs) return;
    _lastLoopCheckAt = _now;

    final target = reference.at(serverNow);
    final duration = sample.durationSeconds;
    // The room's clock runs on past the last frame; there is nothing to seek to.
    if (duration != null && duration > 0 && target >= duration) return;
    final drift = target - _localPosition(sample);
    if (drift.abs() <= RoomCatchup.deadbandSeconds) _reloads.settle();
    if (_measureLead) {
      _measureLead = false;
      _lead.landed(drift);
    }
    final reachable = player.isBuffered(target);
    if (!RoomCatchup.loopSeeks(drift: drift, reachableInPlace: reachable)) return;
    if (_now - math.max(_lastBusyAt, _lastLoopSeekAt) < _lead.intervalMs) return;
    if (reachable) {
      _seek(target, lead: true);
      _lastLoopSeekAt = _now;
    } else if (_seekOrReload(sample, target, plays: true)) {
      _lastLoopSeekAt = _now;
    }
  }

  void _sendReport(RoomPlayerSample sample, {required bool paused, required bool blocked}) {
    final hold = _hold;
    if (hold != null) {
      final age = _now - hold.since;
      if (age >= _commandQuietMs && !sample.seekPending && hold.playing == !paused) {
        _reportedCommandId = hold.commandId;
        _hold = null;
      } else if (age >= _holdMaxMs) {
        hold.released = true;
      }
    }
    if (blocked || (_hold != null && !_hold!.released)) return;
    final dueAt = _pending?.dueAt;
    if (dueAt != null && (dueAt - _now).abs() <= _commandQuietMs) return;
    final last = _lastReportAt;
    if (last != null && _now - last < _reportMs) return;
    if (link.send(_playerFrame('state_report', sample, paused: paused, commandId: _reportedCommandId))) {
      _lastReportAt = _now;
    }
  }

  // --- Helpers -----------------------------------------------------------

  int get _now => link.clock.localNow();

  void _read() {
    _sample = player.sample();
    _sampledAt = _now;
  }

  double _localPosition(RoomPlayerSample sample) {
    if (!sample.isPlaying || sample.state != RoomPlayerState.ready) return sample.positionSeconds;
    return sample.positionSeconds + (_now - _sampledAt).clamp(0, _maxProjectionMs) / 1000;
  }

  bool _matchesPendingSeek(double seconds) {
    final target = _seekTarget;
    return target != null && (target - seconds).abs() <= _seekMatchSeconds;
  }

  void _clearSeekTarget() {
    _answeredTarget = null;
    if (_seekTarget == null) return;
    _seekTarget = null;
    onChanged?.call();
  }

  Map<String, Object?> _playerFrame(String type, RoomPlayerSample sample, {required bool paused, String? commandId}) =>
      {
        'type': type,
        'session_id': sample.sessionId,
        'position_seconds': sample.positionSeconds,
        'is_paused': paused,
        if (commandId != null && commandId.isNotEmpty) 'command_id': commandId,
      };

  void _resetEpoch({int? keepPendingFor}) {
    _attached = null;
    _attachSentAt = null;
    // The first command of a new title can arrive before its player is up.
    if (keepPendingFor == null || _pending?.received.command.selectionRevision != keepPendingFor) {
      _executeTimer?.cancel();
      _pending = null;
    }
    _reference = null;
    _readiness = null;
    _catchUpSentAt = null;
    _deferredReload = false;
    _reloads.abandon();
    _lead.reset();
    _measureLead = false;
    _hold = null;
    _reportedCommandId = null;
    _lastReportAt = null;
    _stalledSince = null;
    _stallSent = false;
    _clearSeekTarget();
  }
}
