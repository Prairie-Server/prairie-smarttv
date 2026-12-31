import 'dart:math' as math;

/// Limits how often a member who fell behind may restart its stream.
///
/// A restart takes seconds, during which the room moves on. Without a limit a
/// slow TV would restart for ever and never show a frame.
class ReloadBudget {
  static const staleMs = 30000;
  static const _firstWaitMs = 10000;
  static const _maxWaitMs = 60000;
  static const _maxAheadSeconds = 10.0;

  int? _startedAt;
  double _target = 0;
  int _attempts = 0;
  int _nextAllowedAt = 0;
  double _lastLoadSeconds = 0;

  bool get inFlight => _startedAt != null;

  bool allows(int nowMs) => _startedAt == null && nowMs >= _nextAllowedAt;

  /// Starts a restart towards [target] and returns the position to load, which
  /// is ahead of it by about as long as the previous restart took.
  double begin(double target, int nowMs, {double? durationSeconds, bool roomMoves = true}) {
    var aimed = target + (roomMoves ? math.min(_lastLoadSeconds, _maxAheadSeconds) : 0);
    if (durationSeconds != null && durationSeconds > 0) aimed = math.min(aimed, durationSeconds);
    aimed = math.max(aimed, math.max(0, target));
    _startedAt = nowMs;
    _target = aimed;
    return aimed;
  }

  /// Whether playback at [position] means the restart has arrived.
  bool landedAt(double position) => inFlight && position >= _target - 0.4 && position <= _target + 2;

  void land(int nowMs) {
    final started = _startedAt;
    if (started == null) return;
    _lastLoadSeconds = (nowMs - started) / 1000;
    _finish(nowMs);
  }

  /// Gives up on a restart that never arrived.
  void expire(int nowMs) {
    final started = _startedAt;
    if (started != null && nowMs - started >= staleMs) _finish(nowMs);
  }

  /// A newer command made the restart irrelevant.
  void abandon() => _startedAt = null;

  /// The member is in step again, so the next slip may restart at once.
  void settle() {
    if (inFlight) return;
    _attempts = 0;
    _nextAllowedAt = 0;
  }

  void reset() {
    _startedAt = null;
    _attempts = 0;
    _nextAllowedAt = 0;
  }

  void _finish(int nowMs) {
    _startedAt = null;
    _nextAllowedAt = nowMs + math.min(_firstWaitMs << math.min(_attempts, 3), _maxWaitMs);
    _attempts++;
  }
}
