import 'dart:math' as math;

/// How to bring this player to the room's position.
enum CatchupKind {
  none,

  /// Move within the current stream.
  seek,

  /// Too far to fix by waiting: seek, or restart the stream there.
  seekOrReload,
}

/// Drift rules shared with the other apps, for a player that can't change its
/// playback rate: small drift is left alone, larger drift is a seek.
abstract final class RoomCatchup {
  static const deadbandSeconds = 0.4;
  static const hardSeekSeconds = 5.0;
  static const inPlaceSeekSeconds = 1.0;
  static const loopSettleMs = 1000;
  static const loopIntervalMs = 500;
  static const maxLoopIntervalMs = 16000;
  static const maxLeadSeconds = 2.0;

  /// What a play or pause command needs, given [drift] = room − local.
  static CatchupKind forCommand({
    required double drift,
    required bool commandPlays,
    required bool playWhenReady,
    required bool isPlaying,
    required bool reachableInPlace,
  }) {
    final distance = drift.abs();
    if (commandPlays && playWhenReady) {
      if (distance > hardSeekSeconds) return CatchupKind.seekOrReload;
      if (distance <= inPlaceSeekSeconds) return CatchupKind.none;
      if (reachableInPlace) return CatchupKind.seek;
      // A player that is still starting gets the chance to; one that is
      // running and off has to move.
      return isPlaying ? CatchupKind.seekOrReload : CatchupKind.none;
    }
    if (distance > hardSeekSeconds || (distance > inPlaceSeekSeconds && reachableInPlace)) return CatchupKind.seek;
    return CatchupKind.none;
  }

  /// Whether the drift loop should seek while the room plays.
  static bool loopSeeks({required double drift, required bool reachableInPlace}) =>
      drift.abs() > hardSeekSeconds || (drift.abs() > inPlaceSeekSeconds && reachableInPlace);
}

/// Aims loop seeks ahead by however long the last ones took to land, and backs
/// off when seeking doesn't help, so a slow TV doesn't seek forever.
class SeekLead {
  double leadSeconds = 0;
  int intervalMs = 1000;

  void landed(double leftoverDrift) {
    leadSeconds = (leadSeconds + leftoverDrift).clamp(0, RoomCatchup.maxLeadSeconds).toDouble();
    intervalMs = leftoverDrift.abs() > RoomCatchup.inPlaceSeekSeconds
        ? math.min(intervalMs * 2, RoomCatchup.maxLoopIntervalMs)
        : 1000;
  }

  void reset() {
    leadSeconds = 0;
    intervalMs = 1000;
  }
}
