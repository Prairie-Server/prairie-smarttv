import 'package:flutter/widgets.dart';

import '../models/watch_detail.dart';

/// A selectable text/subtitle track, as reported by the native player.
/// Deliberately minimal (just enough to label a picker) — richer per-track
/// metadata belongs in the server-driven [SubtitleTrackInfo] instead.
class SubtitleTrackChoice {
  const SubtitleTrackChoice({required this.trackId, required this.language});
  final int trackId;
  final String language;
}

/// Vertical placement for subtitle cues that carry ASS/SSA alignment tags.
enum SubtitleVerticalPosition { top, middle, bottom }

/// A subtitle cue normalized for the Smart TV overlay.
///
/// The native Tizen/webOS caption APIs can expose ASS override tags as literal
/// text. The overlay cannot render ASS styling, but it can preserve the cue's
/// vertical alignment instead of displaying tags or forcing every cue to bottom.
class SubtitleCaption {
  const SubtitleCaption({
    required this.text,
    this.verticalPosition = SubtitleVerticalPosition.bottom,
  });

  final String text;
  final SubtitleVerticalPosition verticalPosition;

  /// Punctuation glued to the next word, as in "Stop.Wait". Some subtitle
  /// tracks lose the space when two lines are joined. A period only counts
  /// between a lowercase letter and a new capitalised word, so "a.m.", "U.S.",
  /// "Ph.D." and "example.com" stay as they are.
  static final _missingSpace = RegExp(
    r"(?<=\p{Ll})\.(?=\p{Lu}[\p{Ll}'’]|[IA](?![\p{L}.]))"
    r'|(?<=[\p{Ll}\p{Lu}])[?!]+(?=\p{Lu})'
    r'|(?<=[\p{Ll}\p{Lu}]),(?=[\p{Ll}\p{Lu}])',
    unicode: true,
  );

  /// Removes ASS override blocks while retaining their supported alignment.
  /// Non-ASS brace text is left intact. Missing spaces after punctuation are
  /// added.
  static SubtitleCaption? parse(String rawText) {
    var position = SubtitleVerticalPosition.bottom;
    // ASS/SSA uses \\N and \\n for line breaks; native caption APIs can
    // expose those escapes literally instead of decoding them.
    final decodedText = rawText.replaceAll(RegExp(r'\\[Nn]'), '\n');
    final text = decodedText.replaceAllMapped(
      RegExp(r'\{\\([^}]*)\}'),
      (match) {
        final block = match.group(1)!;
        for (final alignment in RegExp(r'an([1-9])').allMatches(block)) {
          final value = int.parse(alignment.group(1)!);
          if (value >= 7) {
            position = SubtitleVerticalPosition.top;
          } else if (value >= 4) {
            position = SubtitleVerticalPosition.middle;
          } else {
            position = SubtitleVerticalPosition.bottom;
          }
        }
        return '';
      },
    ).trim();
    if (text.isEmpty) return null;
    return SubtitleCaption(
      text: text.replaceAllMapped(_missingSpace, (match) => '${match[0]} '),
      verticalPosition: position,
    );
  }
}

/// Platform-agnostic contract for video playback, implemented per platform
/// (Tizen via `video_player_videohole`, webOS via its own native path).
///
/// Mirrors the capability surface of src/platform/tizen/avplay.ts and
/// src/player/*. DRM configuration is a known gap — see the Tizen
/// implementation's TODOs.
///
/// Lifecycle (Tizen hole-punch requires the surface in the tree before
/// native prepare completes):
/// 1. [attach] — create the native controller (sync)
/// 2. mount [buildSurface] via setState
/// 3. [initialize] — await first frame / duration
/// 4. [play] / seek / …
/// 5. [dispose]
abstract class VideoBackend {
  /// Creates the native player for [url] without waiting for prepare.
  /// After this returns, [buildSurface] is valid to mount.
  ///
  /// [contentAspectRatio] is the server-probed display aspect (width÷height)
  /// used as a backstop when the native player reports a 0×0 video size for
  /// hole-punched playback — without it, the plane would fill the screen and
  /// stretch non-16:9 content.
  void attach(String url, {String? maxResolution, double? contentAspectRatio});

  /// Completes once the first frame/duration is known. Must only be called
  /// after [attach], ideally after [buildSurface] has been laid out for at
  /// least one frame (Tizen native player video-plane sizing).
  Future<void> initialize({Duration? startPosition});

  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);

  /// Emits playback position roughly once per second, for progress
  /// reporting to the Prairie server. Mirrors the polling in PlayerScreen.
  Stream<Duration> get positionStream;

  /// Native / pipeline failures after [initialize] (dead HLS, decoder error).
  /// Without this, a server encode that dies mid-play leaves the UI buffering.
  Stream<String> get errorStream;

  /// Fires once when the native player reaches end of stream. Both plugins
  /// react to their own `completed` event by pausing and seeking to the
  /// duration, which leaves the last frame (or last second, re-played) on
  /// screen unless the player screen acts on this.
  Stream<void> get completedStream;

  Duration? get duration;
  bool get isPlaying;
  bool get isInitialized;

  /// Whether the native player is currently stalled waiting on data — surfaced
  /// for the in-player "stats for nerds" overlay, not used by playback logic.
  bool get isBuffering;

  /// Diagnostics-only, fire-and-forget report of a player-state event string
  /// (e.g. `'init:start:…'`). No-op unless the platform backend has a
  /// diagnostics channel wired up and the user opted into it — see Tizen's
  /// `VideoholeVideoBackend` beacon, the only reachable logging on that TV.
  /// Exists on the interface so callers in `prairie_core` (which never sees
  /// the concrete backend type) can still instrument lifecycle moments the
  /// backend itself doesn't observe, like [initialize]'s own call site.
  void reportDiagnostic(String event);

  /// The most recent [reportDiagnostic] events, oldest first, recorded whether
  /// or not a beacon is wired up. Shown by the player's stats overlay.
  List<String> get recentDiagnostics;

  /// Text tracks the native player found in the current stream. Empty
  /// until after [initialize] resolves; may also be empty if the file has no
  /// embedded subtitles.
  List<SubtitleTrackChoice> get subtitleTracks;

  /// Selects a text track by id (from [subtitleTracks]), or `null` to turn
  /// subtitles off.
  Future<void> selectSubtitleTrack(int? trackId);

  /// Switches the native player to the source's [audioOrdinal]-th audio
  /// stream (the server's `audio_track_index`). Used for original-file
  /// playback, where the server serves every stream untouched and the client
  /// claims `client_selected_audio_track_v1`. [track] is that stream's
  /// probed metadata, for players whose track list omits streams they cannot
  /// decode (so the ordinal alone would land on the wrong track). Valid after
  /// [initialize].
  Future<void> selectAudioTrack(int audioOrdinal, {AudioTrackInfo? track, int sourceTrackCount = 0});

  /// Emits the subtitle text that should be on screen right now (`null`
  /// when nothing should be showing), driven by the native player's own
  /// subtitle decoding/timing.
  Stream<SubtitleCaption?> get captionStream;

  /// The platform's native video-rendering widget (e.g. `video_player_videohole`'s
  /// `VideoPlayer`), so the shared `PlayerScreen` never needs to know which
  /// native player produced it. Valid after [attach].
  Widget buildSurface();

  /// Releases the native player session. Mirrors the native player's
  /// `close()`/session teardown on player exit — must be called before
  /// leaving the player screen so the TV's single hardware decoder is
  /// freed for the next playback.
  Future<void> dispose();
}

/// A [VideoBackend] that can set its own output level, used to play theme
/// music quietly under a title page and fade it in. Backends without it play
/// themes at the TV's volume.
abstract interface class VideoBackendVolume {
  /// 0 (silent) to 1 (full).
  Future<void> setVolume(double volume);
}

/// Supplies a fresh [VideoBackend] instance per playback session. Platform
/// apps override [videoBackendFactoryProvider] with their real
/// implementation (see prairie_tizen's `VideoholeVideoBackend`) — `prairie_core`
/// only knows the interface, never the concrete native bridge.
///
/// [enableDiagnostics] mirrors `PlaybackSettings.enableDiagnosticsBeacon` at
/// the moment playback starts — platforms with a diagnostics beacon (Tizen)
/// use it to skip wiring one up at all when the user hasn't opted in.
typedef VideoBackendFactory = VideoBackend Function({bool enableDiagnostics});
