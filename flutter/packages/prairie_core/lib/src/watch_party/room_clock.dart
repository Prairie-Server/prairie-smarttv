import 'dart:math' as math;

/// Milliseconds since the epoch that never step when the TV corrects its wall
/// clock: the wall time at first use plus a stopwatch.
class MonotonicClock {
  MonotonicClock._();

  static final int _start = DateTime.now().millisecondsSinceEpoch;
  static final Stopwatch _watch = Stopwatch()..start();

  static int now() => _start + _watch.elapsedMilliseconds;
}

class _ClockSample {
  const _ClockSample(this.offsetMs, this.rttMs, this.atMs);

  final double offsetMs;
  final double rttMs;
  final int atMs;
}

/// Estimates the server's clock from ping/pong round trips. Commands name the
/// server time to act at, and a TV's own clock can be minutes off.
class RoomClock {
  RoomClock({int Function()? now}) : _now = now ?? MonotonicClock.now;

  static const _maxSamples = 8;
  static const _maxAgeMs = 10 * 60 * 1000;
  static const _maxRttMs = 5000;

  final int Function() _now;
  final List<_ClockSample> _samples = [];

  int localNow() => _now();

  /// Takes one pong. Returns whether it was usable.
  bool addSample({
    required int sentAtMs,
    required int receivedAtMs,
    required double serverReceivedAtMs,
    required double serverSentAtMs,
  }) {
    final hold = serverSentAtMs - serverReceivedAtMs;
    final rtt = (receivedAtMs - sentAtMs) - hold;
    if (hold < 0 || rtt < -2 || rtt > _maxRttMs) return false;
    final offset = ((serverReceivedAtMs - sentAtMs) + (serverSentAtMs - receivedAtMs)) / 2;
    final sample = _ClockSample(offset, math.max(0, rtt), receivedAtMs);
    // Two honest samples can't disagree by more than their round trips; when
    // they do, one of the clocks was changed and the older ones are worthless.
    final best = _best();
    if (best != null && (offset - best.offsetMs).abs() * 2 > sample.rttMs + best.rttMs + 100) _samples.clear();
    _samples.add(sample);
    if (_samples.length > _maxSamples) _samples.removeAt(0);
    return true;
  }

  _ClockSample? _best() {
    final now = _now();
    _ClockSample? best;
    for (final sample in _samples) {
      if (now - sample.atMs > _maxAgeMs) continue;
      if (best == null || sample.rttMs <= best.rttMs) best = sample;
    }
    return best;
  }

  /// The server's time now, or null before the first usable sample.
  int? serverNow() {
    final best = _best();
    return best == null ? null : (_now() + best.offsetMs).round();
  }

  void reset() => _samples.clear();
}
