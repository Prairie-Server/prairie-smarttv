/// Whether a native "completed" signal came too early to be the real end.
///
/// Tizen's player reports completion against the duration it read from the
/// stream, and a progressive remux (fragmented MP4 written to a pipe) carries
/// none: its moov says 0 and there is no mehd box. The plugin then counts the
/// stream as finished a second after the first frame, and the player used to
/// auto-advance through a whole season that way. The plan's source runtime is
/// the trustworthy end; completion more than [windowSeconds] before it is a
/// playback failure, not the end of the episode. Without a runtime there is
/// nothing to compare against, so completion is taken at its word.
bool isEarlyCompletion(double positionSeconds, double? durationSeconds, {double windowSeconds = 15}) {
  if (durationSeconds == null || durationSeconds <= 0) return false;
  return positionSeconds < durationSeconds - windowSeconds;
}
