import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/watch_api.dart';
import '../models/watch_detail.dart';
import '../player/theme_music.dart';
import '../routing/route.dart';
import '../routing/route_notifier.dart';
import '../watch_party/watch_party_models.dart';
import 'session_provider.dart';
import 'watch_party_provider.dart';

/// Moves the TV between the lobby and the player as the party moves.
///
/// Each selection opens the player once: someone who backs out stays on the
/// party screen until they choose to return or the host plays something else.
class WatchPartyOpener {
  WatchPartyOpener(this._ref);

  final Ref _ref;
  int? _openedRevision;
  bool _opening = false;

  PartyRoom? get _room => _ref.read(watchPartyProvider).room;

  bool get _inRoomPlayer {
    final route = _ref.read(routeProvider);
    return route is PlayerRoute && route.launch.roomRevision != null;
  }

  void _showParty() => _ref.read(routeProvider.notifier).go(const WatchPartyRoute(back: HomeRoute()));

  /// Called on every change of the party. Returns a message when the video
  /// could not be opened.
  Future<String?> follow() async {
    final room = _room;
    if (room == null || room.phase != PartyPhase.playing) {
      _openedRevision = null;
      if (_inRoomPlayer) _showParty();
      return null;
    }
    if (_openedRevision == room.selectionRevision) return null;
    return open();
  }

  /// Opens what the party is playing.
  Future<String?> open() async {
    final room = _room;
    final contentId = room?.contentId;
    final fileId = room?.fileId ?? 0;
    if (room == null || room.phase != PartyPhase.playing || contentId == null || fileId <= 0 || _opening) return null;
    _opening = true;
    _openedRevision = room.selectionRevision;
    WatchDetail? watch;
    try {
      final session = _ref.read(sessionProvider);
      if (session != null) watch = await fetchWatchDetail(_ref.read(apiClientProvider), session, contentId);
      // Before the party is read again below: this takes time too.
      if (watch != null) await _ref.read(themeMusicControllerProvider).stop();
    } catch (_) {
      // Reported below, unless the party has moved on.
    } finally {
      _opening = false;
    }
    final now = _room;
    if (now == null || now.phase != PartyPhase.playing) return null;
    if (now.selectionRevision != room.selectionRevision) return open();
    if (watch == null) return "Couldn't open the party's video. Try again from the Watch Party screen.";
    _ref
        .read(routeProvider.notifier)
        .go(
          PlayerRoute(
            launch: PlayerLaunch(
              fileId: fileId,
              contentId: contentId,
              title: watch.title,
              watch: watch,
              startPositionSeconds: now.anchorSeconds,
              roomRevision: now.selectionRevision,
            ),
            back: const WatchPartyRoute(back: HomeRoute()),
          ),
        );
    return null;
  }
}

final watchPartyOpenerProvider = Provider<WatchPartyOpener>(WatchPartyOpener.new);
