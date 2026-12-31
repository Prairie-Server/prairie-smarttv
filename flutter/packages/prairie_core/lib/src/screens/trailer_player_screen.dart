import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart' show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prairie_core/prairie_core.dart';
import 'package:prairie_core/src/lib/trailer_rail.dart';
import 'package:prairie_core/src/widgets/trailer_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How far Left/Right and the remote's seek keys move within a trailer.
const trailerSeekStep = Duration(seconds: 10);

/// How long the TV's player gets to open a trailer before YouTube does.
const trailerOpenTimeout = Duration(seconds: 30);

/// How long leaving waits for the TV's player to close. On Tizen a player
/// that was never created also never finishes closing.
const trailerReleaseTimeout = Duration(seconds: 5);

/// Plays a trailer the server downloaded, then returns to the title page.
/// It is a plain file outside the watch session: no resume point, history or
/// track pickers. A trailer that can't be played here opens in YouTube, as
/// one that was never downloaded does.
class TrailerPlayerScreen extends ConsumerStatefulWidget {
  const TrailerPlayerScreen({super.key, required this.contentId, required this.video, required this.back});

  final String contentId;
  final ItemVideo video;
  final Route back;

  @override
  ConsumerState<TrailerPlayerScreen> createState() => _TrailerPlayerScreenState();
}

class _TrailerPlayerScreenState extends ConsumerState<TrailerPlayerScreen> {
  VideoBackend? _backend;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  Timer? _hideTimer;
  bool _loading = true;
  bool _chromeVisible = true;

  /// Set once, by whichever comes first: Back, the end, or a failure.
  bool _leaving = false;
  Duration _position = Duration.zero;

  late final YouTubeTrailerEntry _entry = YouTubeTrailerEntry(widget.video);

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _leaving = true;
    unawaited(_releaseQuietly());
    super.dispose();
  }

  /// Stops listening and frees the TV's single decoder.
  Future<void> _release() async {
    _hideTimer?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final backend = _backend;
    _backend = null;
    await backend?.dispose().timeout(trailerReleaseTimeout);
  }

  Future<void> _start() async {
    try {
      final session = ref.read(sessionProvider);
      if (session == null) throw StateError('Signed out');
      final client = ref.read(apiClientProvider);
      final maxResolution = ref.read(tvCapabilitiesProvider).maxResolution;
      final createBackend = ref.read(videoBackendFactoryProvider);
      // The title page's theme lets go of the decoder first.
      await ref.read(themeMusicControllerProvider).stop();
      final settings = await loadPlaybackSettings(SharedPreferencesAsync());
      final url = await requestTrailerPlayback(client, session, contentId: widget.contentId, siteKey: widget.video.siteKey);
      if (_leaving) return;
      final backend = createBackend(enableDiagnostics: settings.enableDiagnosticsBeacon);
      backend.attach(url, maxResolution: maxResolution);
      _subscriptions.addAll([
        backend.errorStream.listen((_) => unawaited(_fallBack())),
        backend.completedStream.listen((_) => unawaited(_exit())),
        backend.positionStream.listen((position) {
          if (mounted) setState(() => _position = position);
        }),
      ]);
      // The surface has to be on screen before the native player prepares.
      setState(() => _backend = backend);
      await WidgetsBinding.instance.endOfFrame;
      if (_leaving) return;
      await backend.initialize().timeout(trailerOpenTimeout);
      if (_leaving) return;
      await backend.play().timeout(trailerOpenTimeout);
      if (_leaving) return;
      setState(() => _loading = false);
      _showChrome();
    } catch (_) {
      await _fallBack();
    }
  }

  /// Opens the trailer in YouTube instead, then returns to the title page.
  Future<void> _fallBack() async {
    if (_leaving) return;
    _leaving = true;
    await _releaseQuietly();
    if (!mounted) return;
    await openYouTubeTrailer(context, ref, _entry);
    _goBack();
  }

  Future<void> _exit() async {
    if (_leaving) return;
    _leaving = true;
    await _releaseQuietly();
    _goBack();
  }

  /// A player that fails to close must not trap the viewer on this screen.
  Future<void> _releaseQuietly() async {
    try {
      await _release();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  void _goBack() {
    if (mounted) ref.read(routeProvider.notifier).go(widget.back);
  }

  /// Shows the title and progress. They hide again unless it's paused.
  void _showChrome() {
    _hideTimer?.cancel();
    setState(() => _chromeVisible = true);
    if (!(_backend?.isPlaying ?? false)) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _chromeVisible = false);
    });
  }

  Future<void> _setPlaying(bool playing) async {
    final backend = _backend;
    if (backend == null || _loading || backend.isPlaying == playing) return;
    await (playing ? backend.play() : backend.pause());
    if (!_leaving) _showChrome();
  }

  Future<void> _seekBy(Duration offset) async {
    final backend = _backend;
    if (backend == null || _loading) return;
    final duration = backend.duration;
    var target = _position + offset;
    if (target < Duration.zero) target = Duration.zero;
    // Past the end is the end of the trailer.
    if (duration != null && duration > Duration.zero && target >= duration) return _exit();
    setState(() => _position = target);
    await backend.seekTo(target);
    if (!_leaving) _showChrome();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (isSystemRemoteKey(key)) return KeyEventResult.ignored;
    // Back reaches PopScope.
    if (key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.browserBack) {
      return KeyEventResult.ignored;
    }
    final media = remoteMediaActionFor(key);
    if (media == RemoteMediaAction.fastForward || key == LogicalKeyboardKey.arrowRight) {
      _run(_seekBy(trailerSeekStep));
    } else if (media == RemoteMediaAction.rewind || key == LogicalKeyboardKey.arrowLeft) {
      _run(_seekBy(-trailerSeekStep));
    } else if (event is KeyRepeatEvent) {
      // Holding a button must not toggle playback over and over.
    } else if (media == RemoteMediaAction.stop) {
      unawaited(_exit());
    } else if (media == RemoteMediaAction.play) {
      _run(_setPlaying(true));
    } else if (media == RemoteMediaAction.pause) {
      _run(_setPlaying(false));
    } else if (media == RemoteMediaAction.playPause ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space) {
      _run(_setPlaying(!(_backend?.isPlaying ?? false)));
    } else {
      _showChrome();
    }
    return KeyEventResult.handled;
  }

  /// A refused seek or pause leaves the trailer as it was; a player that
  /// really died reports it on its error stream.
  void _run(Future<void> command) => unawaited(command.catchError((Object _) {}));

  @override
  Widget build(BuildContext context) {
    final backend = _backend;
    final total = backend?.duration?.inMilliseconds ?? 0;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_exit());
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          onKeyEvent: _onKey,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (backend != null) Center(child: backend.buildSurface()),
              PlayerScrim(loading: _loading, chromeVisible: _chromeVisible),
              if (_loading) const Center(child: PrairieLoadingIndicator()),
              if (_chromeVisible)
                Positioned(
                  left: 48,
                  right: 48,
                  bottom: 40,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (!_loading) ...[
                            Icon(backend?.isPlaying ?? false ? Icons.play_arrow : Icons.pause, color: PrairieColors.ink, size: 28),
                            const SizedBox(width: 12),
                          ],
                          Expanded(
                            child: Text(
                              _entry.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontFamily: 'Fraunces', fontSize: 24, color: PrairieColors.ink),
                            ),
                          ),
                        ],
                      ),
                      if (!_loading && total > 0) ...[
                        const SizedBox(height: 14),
                        LinearProgressIndicator(
                          value: (_position.inMilliseconds / total).clamp(0.0, 1.0),
                          color: PrairieColors.amber,
                          backgroundColor: Colors.white24,
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
