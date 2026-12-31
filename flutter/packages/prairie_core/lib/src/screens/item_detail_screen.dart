// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prairie_core/prairie_core.dart';
import 'package:prairie_core/src/lib/detail_metadata.dart';
import 'package:prairie_core/src/lib/trailer_rail.dart';
import 'package:prairie_core/src/state/watch_party_provider.dart';
import 'package:prairie_core/src/watch_party/party_rules.dart';
import 'package:prairie_core/src/widgets/trailer_card.dart';

/// Mirrors ItemDetailScreen.tsx. Viewport-based lazy-loading/hero-settle
/// timing (IntersectionObserver, `heroSettled`/`heroBackdropReady` gating)
/// isn't ported — Flutter's own lazy list/grid builders and image caching
/// cover the same concern natively, so there's no JS-main-thread decode
/// contention to design around here.
class ItemDetailScreen extends ConsumerStatefulWidget {
  const ItemDetailScreen({
    super.key,
    required this.contentId,
    this.seed,
    required this.back,
    this.fromMoreLikeThis = false,
    this.season,
    this.restoreEpisodeId,
  });

  final String contentId;
  final CatalogItem? seed;
  final Route back;

  /// Opened from another title's More like this rail; see [moreLikeThisRoute].
  final bool fromMoreLikeThis;

  /// The season a series page opens on, and the episode to focus there; see
  /// [DetailRoute.season] and [DetailRoute.restoreEpisodeId].
  final int? season;
  final String? restoreEpisodeId;

  @override
  ConsumerState<ItemDetailScreen> createState() => _ItemDetailScreenState();
}

class _ItemDetailScreenState extends ConsumerState<ItemDetailScreen> {
  ItemDetail? _detail;
  List<SeasonSummary> _seasons = [];
  int? _seasonNumber;
  List<EpisodeSummary> _episodes = [];
  bool _episodesLoading = false;
  List<CatalogItem> _similar = [];

  /// The box set this movie belongs to, for the row under the trailers.
  BoxSetDetail? _boxSet;
  bool _loading = true;
  bool _busyPlay = false;
  bool _busyAction = false;
  String? _error;
  int? _selectedFileId;

  // Pre-play configurables (not part of the TS original, which only offered
  // mid-playback switching) — the watch detail for whichever content would
  // actually play right now (the movie itself, or the next-up episode).
  WatchDetail? _playbackWatch;
  int? _selectedAudioTrackIndex;
  /// `null` = use the saved preferred-subtitle-language setting, `''` =
  /// explicitly off, otherwise a specific track's language code.
  String? _selectedSubtitleLanguage;

  // Optimistic user-state overrides (ItemDetail/CatalogItem are immutable).
  bool? _favoriteOverride;
  bool? _watchlistOverride;
  bool? _playedOverride;
  /// 0 = cleared locally, so `null` can still mean "no override".
  int? _ratingOverride;
  /// Community rating re-read after rating; a record so "now hidden" differs
  /// from "not refreshed".
  ({CommunityRating? value})? _communityOverride;
  int _communityGeneration = 0;

  /// Null (unknown) hides "Add to collection".
  CollectionCapabilities? _collectionCapabilities;

  final _watchCache = <String, WatchDetail>{};

  /// Watch reads under way, so Play joins the page's own instead of asking
  /// twice.
  final _watchReads = <String, Future<WatchDetail>>{};
  final _scrollController = ScrollController();
  final _playFocus = FocusNode(debugLabel: 'detail-play');
  final _backFocus = FocusNode(debugLabel: 'detail-back');
  /// Target for Down out of the season chips — directional focus search
  /// technically "succeeds" from the chip row, but on real hardware it skips
  /// straight past the episode grid and lands on the Cast row below it, so
  /// this bypasses that search rather than trusting it (same problem class
  /// as MediaRow's escapeUpFocusNode, just the opposite direction).
  final _firstEpisodeFocus = FocusNode(debugLabel: 'detail-first-episode');
  /// The episode whose page the viewer just came back from.
  final _restoredEpisodeFocus = FocusNode(debugLabel: 'detail-restored-episode');
  /// Null once focused, or once the viewer picked another season.
  late String? _restoreEpisodeId = widget.restoreEpisodeId;
  /// Once the viewer moves focus/scroll themselves, stop re-pinning to Play.
  bool _userMovedFocus = false;
  bool _pinScheduled = false;
  bool _pinPlayEnabled = false;
  bool _pinning = false;
  /// Lower rails stay unfocusable until the hero actions have been focused once,
  /// so async "More like this" mounts can't steal the initial focus.
  bool _heroPinned = false;

  bool get _isFavorite => _favoriteOverride ?? _detail?.item.userState?.isFavorite ?? false;
  bool get _inWatchlist => _watchlistOverride ?? _detail?.item.userState?.inWatchlist ?? false;
  bool get _played => _playedOverride ?? _detail?.item.userState?.played ?? false;
  int? get _userRating {
    final r = _ratingOverride ?? _detail?.userRating;
    return r == 0 ? null : r;
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocusManagerChange);
    _load();
    _loadCollectionCapabilities();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusManagerChange);
    _scrollController.dispose();
    _playFocus.dispose();
    _backFocus.dispose();
    _firstEpisodeFocus.dispose();
    _restoredEpisodeFocus.dispose();
    super.dispose();
  }

  void _onFocusManagerChange() {
    if (_pinning || !_heroPinned || _userMovedFocus) return;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return;
    if (primary == _playFocus || primary == _backFocus) return;
    // Focus landed below the hero (seasons, episodes, More like this, …).
    _userMovedFocus = true;
  }

  /// Keep the hero actions focused at the top. Async seasons/similar mounts
  /// otherwise steal focus onto "More like this" posters and scroll them into
  /// view — after which D-pad up can't escape the horizontal rail.
  void _pinToHeroActions({required bool playEnabled}) {
    if (_userMovedFocus || !mounted) return;
    // The latest answer wins when several loads finish within one frame.
    _pinPlayEnabled = playEnabled;
    if (_pinScheduled) return;
    _pinScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pinScheduled = false;
      if (!mounted || _userMovedFocus) return;
      _pinning = true;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      _playFocus.skipTraversal = !_pinPlayEnabled;
      final target = _pinPlayEnabled ? _playFocus : _backFocus;
      target.requestFocus();
      _pinning = false;
      if (!_heroPinned && mounted) {
        setState(() => _heroPinned = true);
      }
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _seasons = [];
      _episodes = [];
      _seasonNumber = null;
      _similar = [];
      _boxSet = null;
      _selectedFileId = null;
      _favoriteOverride = null;
      _watchlistOverride = null;
      _playedOverride = null;
      _ratingOverride = null;
      _communityOverride = null;
      _communityGeneration++;
      _watchCache.clear();
      _watchReads.clear();
      _userMovedFocus = false;
      _heroPinned = false;
    });
    try {
      final client = ref.read(apiClientProvider);
      final session = ref.read(sessionProvider)!;
      final item = await fetchItemDetail(client, session, widget.contentId);
      if (!mounted) return;
      setState(() {
        _detail = item;
        _selectedFileId = preferredVersion(item)?.fileId;
        _loading = false;
      });
      _pinToHeroActions(playEnabled: !isSeriesType(item.item.type));
      _selectThemeMusic(item);
      if (isSeriesType(item.item.type)) {
        _loadSeasons();
      } else {
        _loadPlaybackOptionsFor(widget.contentId);
        if (item.item.type.toLowerCase() == 'movie') _loadBoxSet();
      }
      _loadSimilar();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiError ? e.message : 'Could not load title';
        _loading = false;
      });
    }
  }

  Future<void> _loadSeasons() async {
    try {
      final seasons = await fetchSeasons(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId);
      if (!mounted || seasons.isEmpty) return;
      setState(() => _seasons = seasons);
      _pinToHeroActions(playEnabled: false);
      final wanted = seasons.any((s) => s.seasonNumber == widget.season) ? widget.season : null;
      _selectSeason(wanted ?? seasons.first.seasonNumber);
    } catch (_) {
      // Seasons are optional — a movie or a server without the endpoint
      // must not block the rest of the page.
    }
  }

  Future<void> _selectSeason(int seasonNumber) async {
    setState(() {
      _seasonNumber = seasonNumber;
      _episodesLoading = true;
    });
    try {
      final episodes = await fetchEpisodes(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId, seasonNumber);
      if (!mounted) return;
      setState(() => _episodes = episodes);
      final nextUp = pickNextUpEpisode(episodes);
      _pinToHeroActions(playEnabled: nextUp != null);
      if (nextUp != null) _loadPlaybackOptionsFor(nextUp.contentId);
      if (episodes.any((e) => e.contentId == _restoreEpisodeId)) _focusRestoredEpisode();
    } catch (_) {
      // Ignore — episode grid just stays empty for this season.
    } finally {
      if (mounted) setState(() => _episodesLoading = false);
    }
  }

  /// Focuses the episode the viewer came back from, once the hero has been
  /// pinned (the grid can't take focus before) and the grid is on screen.
  void _focusRestoredEpisode([int tries = 10]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userMovedFocus || _restoreEpisodeId == null) return;
      final target = _restoredEpisodeFocus.context;
      // Pinned this very frame: the grid only takes focus from the next one.
      if (!_heroPinned || target == null || !_restoredEpisodeFocus.canRequestFocus) {
        if (tries > 0) {
          _focusRestoredEpisode(tries - 1);
          WidgetsBinding.instance.scheduleFrame();
        }
        return;
      }
      _userMovedFocus = true;
      _restoredEpisodeFocus.requestFocus();
      Scrollable.ensureVisible(target, alignment: 0.5);
    });
  }

  /// Pre-fetches watch detail (audio/subtitle track lists) for whichever
  /// content would actually play right now, so the Playback options panel
  /// can offer track pre-selection before the viewer presses Play.
  ///
  /// Always hits the real `/watch/{id}` endpoint rather than going through
  /// [_resolveWatchDetail] — that method's fallback builds a synthetic
  /// `WatchDetail` from the already-loaded `ItemDetail`, which carries no
  /// audio/subtitle track data at all (`ItemVersion` never had it), so the
  /// Playback options panel would be empty.
  Future<void> _loadPlaybackOptionsFor(String contentId) async {
    try {
      final watch = await _readWatch(contentId);
      if (!mounted) return;
      setState(() {
        _playbackWatch = watch;
        _selectedAudioTrackIndex = null;
        _selectedSubtitleLanguage = null;
      });
    } catch (_) {
      // Optional — Play itself re-resolves watch detail regardless.
    }
  }

  /// This page as a route, for pages that come back to it.
  DetailRoute get _selfRoute => DetailRoute(
    contentId: widget.contentId,
    seed: widget.seed,
    back: widget.back,
    fromMoreLikeThis: widget.fromMoreLikeThis,
    season: _seasonNumber ?? widget.season,
  );

  /// An episode opens its own page: Resume, Start Over, audio and subtitles.
  void _openEpisode(EpisodeSummary episode) {
    ref.read(routeProvider.notifier).go(
      DetailRoute(
        contentId: episode.contentId,
        back: DetailRoute(
          contentId: widget.contentId,
          seed: widget.seed,
          back: widget.back,
          fromMoreLikeThis: widget.fromMoreLikeThis,
          season: _seasonNumber,
          restoreEpisodeId: episode.contentId,
        ),
      ),
    );
  }

  void _openSimilar(CatalogItem item) {
    final next = moreLikeThisRoute(_selfRoute, item);
    if (next != null) ref.read(routeProvider.notifier).go(next);
  }

  /// Plays the page's theme music when the profile turned it on for this TV,
  /// or silences a theme from another title. A page of the same series keeps
  /// the theme playing.
  Future<void> _selectThemeMusic(ItemDetail detail) async {
    ThemeMusicSettings? preferences;
    try {
      preferences = await ref.read(themeMusicPreferencesProvider.future);
    } catch (_) {
      preferences = null;
    }
    if (!mounted || _detail != detail) return;
    final controller = ref.read(themeMusicControllerProvider);
    if (preferences == null || !preferences.enabled) {
      controller.select(null, loop: false);
    } else {
      controller.select(detail.themes, loop: preferences.loop);
    }
  }

  /// Only asked when some library gathers box sets; the row is optional.
  Future<void> _loadBoxSet() async {
    try {
      final libraries = await ref.read(librariesProvider.future);
      if (!librariesHaveBoxSets(libraries)) return;
      final boxSet = await fetchItemBoxSet(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId);
      if (!mounted || boxSet == null || boxSet.items.isEmpty) return;
      setState(() => _boxSet = boxSet);
    } catch (_) {}
  }

  void _openBoxSetMovie(CatalogItem item) {
    final next = moreLikeThisRoute(_selfRoute, item);
    if (next != null) ref.read(routeProvider.notifier).go(next);
  }

  void _openBoxSet(BoxSet boxSet) {
    ref.read(routeProvider.notifier).go(BoxSetRoute(boxSet: boxSet, back: _selfRoute));
  }

  Future<void> _loadSimilar() async {
    try {
      final result = await fetchSimilarItems(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId);
      if (!mounted) return;
      setState(() => _similar = result.cards);
      final detail = _detail;
      final playEnabled = detail != null &&
          (!isSeriesType(detail.item.type) || pickNextUpEpisode(_episodes) != null);
      _pinToHeroActions(playEnabled: playEnabled);
    } catch (_) {
      // Recommendations are optional.
    }
  }

  Future<WatchDetail> _readWatch(String id) => _watchReads[id] ??= () async {
    try {
      final watch = await fetchWatchDetail(ref.read(apiClientProvider), ref.read(sessionProvider)!, id);
      _watchCache[id] = watch;
      return watch;
    } finally {
      _watchReads.remove(id);
    }
  }();

  /// What Play launches with: the server's watch detail, which also holds
  /// the remembered subtitle choice. When it can't be read, this page's own
  /// title still plays from what the page knows.
  Future<WatchDetail> _resolveWatchDetail(String id) async {
    final cached = _watchCache[id];
    if (cached != null) return cached;
    try {
      return await _readWatch(id);
    } catch (_) {
      final detail = _detail;
      if (detail == null || detail.item.contentId != id || detail.versions.isEmpty) rethrow;
      return WatchDetail(
        contentId: detail.item.contentId,
        type: detail.item.type,
        title: detail.item.title,
        overview: detail.item.overview,
        posterUrl: detail.item.posterUrl,
        backdropUrl: detail.item.backdropUrl,
        year: detail.item.year,
        versions: detail.versions
            .map(
              (v) => FileVersion(
                fileId: v.fileId,
                resolution: v.resolution,
                codecVideo: v.codecVideo,
                codecAudio: v.codecAudio,
                container: v.container,
                duration: v.duration,
                trickplay: v.trickplay,
              ),
            )
            .toList(),
        userData: detail.userData,
        seriesId: detail.seriesId,
        seasonNumber: detail.item.seasonNumber,
        episodeNumber: detail.item.episodeNumber,
      );
    }
  }

  Future<void> _play(String id, String title, {bool startFromBeginning = false, int? preferredFileId}) async {
    setState(() {
      _busyPlay = true;
      _error = null;
    });
    try {
      final watch = await _resolveWatchDetail(id);
      final fileId = selectPlaybackFileId(watch, preferredFileId: preferredFileId ?? (id == widget.contentId ? _selectedFileId : null));
      if (fileId == null) throw StateError('No playable file for this title');
      // An explicit 0, not null: omitting the position asks the server to
      // resume, which is exactly what Start Over must not do.
      final startPosition = startFromBeginning
          ? 0.0
          : resumePositionSeconds(watch.userData?.positionSeconds, watch.userData?.durationSeconds);
      if (!mounted) return;
      // The TV has one decoder: the theme lets it go before the video starts.
      await ref.read(themeMusicControllerProvider).stop();
      if (!mounted) return;
      ref.read(routeProvider.notifier).go(
        PlayerRoute(
          launch: PlayerLaunch(
            fileId: fileId,
            title: watch.title.isNotEmpty ? watch.title : title,
            contentId: id,
            startPositionSeconds: startPosition,
            watch: watch,
            initialAudioTrackIndex: _selectedAudioTrackIndex,
            initialSubtitleLanguage: _selectedSubtitleLanguage,
          ),
          back: _selfRoute,
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = e is ApiError ? e.message : 'Play failed');
    } finally {
      if (mounted) setState(() => _busyPlay = false);
    }
  }

  /// Hosts a party with this title, or hands it to the party already joined.
  Future<void> _useInParty(PartyTitleAction action, String id, String title, String type) async {
    final party = ref.read(watchPartyProvider).controller;
    if (party == null || party.busy) return;
    party.clearError();
    final fileId = id == widget.contentId ? _selectedFileId : null;
    final done = await switch (action) {
      PartyTitleAction.host => party.host(contentId: id, fileId: fileId),
      PartyTitleAction.stage => party.stage(contentId: id, fileId: fileId),
      PartyTitleAction.suggest => party.suggest(contentId: id, contentType: type, title: title),
    };
    if (!mounted) return;
    if (!done) {
      _notify(party.error ?? "Couldn't reach the party.");
    } else if (party.room != null) {
      ref.read(routeProvider.notifier).go(WatchPartyRoute(back: _selfRoute));
    }
  }

  /// Local extras and downloaded trailers play here; any other YouTube video
  /// opens in the TV's YouTube app.
  void _openTrailer(TrailerRailEntry entry) {
    switch (entry) {
      case LocalTrailerEntry(:final extra):
        if (_busyPlay) return;
        _play(extra.contentId, entry.title);
      case YouTubeTrailerEntry(:final video) when video.downloaded:
        if (_busyPlay) return;
        ref.read(routeProvider.notifier).go(TrailerPlayerRoute(contentId: widget.contentId, video: video, back: _selfRoute));
      case final YouTubeTrailerEntry video:
        openYouTubeTrailer(context, ref, video);
    }
  }

  Future<void> _toggleFavorite() async {
    if (_detail == null) return;
    final next = !_isFavorite;
    setState(() {
      _favoriteOverride = next;
      _busyAction = true;
    });
    try {
      await setFavorite(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId, next);
    } catch (e) {
      if (mounted) setState(() => _favoriteOverride = !next);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _toggleWatchlist() async {
    if (_detail == null) return;
    final next = !_inWatchlist;
    setState(() {
      _watchlistOverride = next;
      _busyAction = true;
    });
    try {
      await setWatchlist(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId, next);
    } catch (e) {
      if (mounted) setState(() => _watchlistOverride = !next);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _toggleWatched() async {
    if (_detail == null) return;
    final next = !_played;
    setState(() {
      _playedOverride = next;
      _busyAction = true;
    });
    try {
      await setWatched(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId, next);
    } catch (e) {
      // Without this the rollback is the only sign that the write failed.
      if (mounted) setState(() => _playedOverride = !next);
      _notify(watchedFailureMessage(watched: next, error: e));
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _rate(int? rating) async {
    if (_detail == null || _busyAction) return;
    final previous = _ratingOverride;
    setState(() {
      _ratingOverride = rating ?? 0;
      _busyAction = true;
    });
    try {
      await setUserRating(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId, rating);
    } catch (e) {
      if (mounted) setState(() => _ratingOverride = previous);
      return;
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
    _refreshCommunityRating();
  }

  /// Re-reads only the community rating after the viewer's own rating
  /// changed: the server hides it below its minimum count, so it can't be
  /// derived locally. A newer write supersedes an older refresh in flight.
  Future<void> _refreshCommunityRating() async {
    final generation = ++_communityGeneration;
    try {
      final fresh = await fetchItemDetail(ref.read(apiClientProvider), ref.read(sessionProvider)!, widget.contentId);
      if (mounted && generation == _communityGeneration) {
        setState(() => _communityOverride = (value: fresh.communityRating));
      }
    } catch (_) {
      // Best effort: the next page load shows the current figure.
    }
  }

  Future<void> _loadCollectionCapabilities() async {
    try {
      final capabilities = await fetchCollectionCapabilities(ref.read(apiClientProvider), ref.read(sessionProvider)!);
      if (mounted) setState(() => _collectionCapabilities = capabilities);
    } catch (_) {}
  }

  void _notify(String message) {
    if (!mounted) return;
    showNotice(context, message);
  }

  /// Picks one of the profile's own manual collections (or makes a new one)
  /// and adds this title; picking a collection that already holds it removes
  /// it instead, mirroring the web dialog's ticks.
  Future<void> _addToCollection() async {
    final capabilities = _collectionCapabilities;
    if (capabilities == null || _detail == null || _busyAction) return;
    final client = ref.read(apiClientProvider);
    final session = ref.read(sessionProvider)!;
    setState(() => _busyAction = true);
    try {
      final collections = (await fetchPersonalCollections(
        client,
        session,
        containsItem: capabilities.containsItem ? widget.contentId : null,
      )).where((c) => c.isManual && canEditCollection(capabilities, c, session.profileId)).toList();
      if (!mounted) return;
      // A record so dismissing the sheet (null) differs from "New collection…".
      final choice = await showModalBottomSheet<({CollectionCard? collection})>(
        context: context,
        backgroundColor: PrairieColors.bgElevated,
        builder: (context) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                autofocus: true,
                leading: const Icon(Icons.add, color: PrairieColors.amber),
                title: const Text('New collection…', style: TextStyle(color: PrairieColors.ink)),
                onTap: () => Navigator.pop(context, (collection: null)),
              ),
              for (final collection in collections)
                ListTile(
                  title: Text(collection.displayTitle, style: const TextStyle(color: PrairieColors.ink)),
                  trailing: collection.contains == true ? const Icon(Icons.check, color: PrairieColors.amber) : null,
                  onTap: () => Navigator.pop(context, (collection: collection)),
                ),
            ],
          ),
        ),
      );
      if (choice == null || !mounted) return;
      var target = choice.collection;
      if (target == null) {
        final name = await showCollectionNameDialog(
          context,
          title: 'New collection',
          confirmLabel: 'Create',
          confirmIcon: Icons.add,
        );
        if (name == null || !mounted) return;
        target = await createCollection(client, session, name);
      }
      if (target.contains == true) {
        await removeCollectionItem(client, session, target.id, widget.contentId);
        _notify('Removed from “${target.displayTitle}”');
      } else {
        await addCollectionItem(client, session, target.id, widget.contentId);
        _notify('Added to “${target.displayTitle}”');
      }
    } catch (e) {
      _notify(e is ApiError ? e.message : 'Could not update the collection');
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  String _playLabel({required bool isSeries, EpisodeSummary? nextUp}) {
    if (_busyPlay) return 'Starting…';
    final detail = _detail;
    if (detail == null) return 'Play';
    if (!isSeries) {
      final movieResume = hasResumeProgress(
        detail.userData?.positionSeconds,
        detail.userData?.durationSeconds,
        isInProgress: detail.userData?.isInProgress,
      );
      final seconds = resumePositionSeconds(detail.userData?.positionSeconds, detail.userData?.durationSeconds);
      if (movieResume && seconds != null) return formatResumeLabel(seconds);
      return 'Play';
    }
    if (nextUp == null) return 'Play';
    final code = nextUp.seasonNumber != null && nextUp.episodeNumber != null
        ? 'S${nextUp.seasonNumber} · E${nextUp.episodeNumber}'
        : null;
    final episodeResume = hasResumeProgress(
      nextUp.userData?.positionSeconds,
      nextUp.userData?.durationSeconds,
      isInProgress: nextUp.userData?.isInProgress,
    );
    if (episodeResume) return code != null ? 'Resume $code' : 'Resume';
    return code != null ? 'Play $code' : 'Play';
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider)!;
    final detail = _detail;
    final isSeries = detail != null && isSeriesType(detail.item.type);
    final nextUp = isSeries ? pickNextUpEpisode(_episodes) : null;
    final movieResume = detail != null &&
        !isSeries &&
        hasResumeProgress(
          detail.userData?.positionSeconds,
          detail.userData?.durationSeconds,
          isInProgress: detail.userData?.isInProgress,
        );
    final episodeResume = nextUp != null &&
        hasResumeProgress(
          nextUp.userData?.positionSeconds,
          nextUp.userData?.durationSeconds,
          isInProgress: nextUp.userData?.isInProgress,
        );
    final showStartOver = movieResume || (isSeries && episodeResume);
    final playLabel = _playLabel(isSeries: isSeries, nextUp: nextUp);
    final partyFeatures = ref.watch(watchPartyFeaturesProvider);
    final partyAction = (isSeries ? nextUp != null : const {'movie', 'episode'}.contains(detail?.item.type))
        ? ref.watch(watchPartyProvider.select((p) => p.controller == null ? null : partyTitleAction(p.room, partyFeatures)))
        : null;
    final trailers = detail == null ? const <TrailerRailEntry>[] : trailerRailEntries(detail);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(routeProvider.notifier).go(widget.back);
      },
      child: Scaffold(
        body: _loading && detail == null
          ? const Center(child: PrairieLoadingIndicator())
          : detail == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_error ?? 'Not found', style: const TextStyle(color: PrairieColors.danger)),
                  const SizedBox(height: 16),
                  TextButton.icon(
                    onPressed: () => ref.read(routeProvider.notifier).go(widget.back),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('Back'),
                  ),
                ],
              ),
            )
          : NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification is UserScrollNotification) {
                  _userMovedFocus = true;
                }
                return false;
              },
              child: ListView(
              controller: _scrollController,
              padding: EdgeInsets.zero,
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                    child: Text(_error!, style: const TextStyle(color: PrairieColors.danger)),
                  ),
                _Hero(
                  detail: detail,
                  serverUrl: session.serverUrl,
                  busyPlay: _busyPlay,
                  busyAction: _busyAction,
                  isFavorite: _isFavorite,
                  inWatchlist: _inWatchlist,
                  played: _played,
                  userRating: _userRating,
                  communityRating: _communityOverride != null ? _communityOverride!.value : detail.communityRating,
                  playLabel: playLabel,
                  showStartOver: showStartOver,
                  playEnabled: !isSeries || nextUp != null,
                  seasonCount: _seasons.length,
                  playFocusNode: _playFocus,
                  backFocusNode: _backFocus,
                  onBack: () => ref.read(routeProvider.notifier).go(widget.back),
                  onPlay: () {
                    if (isSeries) {
                      if (nextUp == null) return;
                      _play(nextUp.contentId, nextUp.title);
                    } else {
                      _play(widget.contentId, detail.item.title);
                    }
                  },
                  onStartOver: () {
                    if (isSeries && nextUp != null) {
                      _play(nextUp.contentId, nextUp.title, startFromBeginning: true);
                    } else {
                      _play(widget.contentId, detail.item.title, startFromBeginning: true);
                    }
                  },
                  watchPartyLabel: partyAction?.label,
                  onWatchParty: partyAction == null
                      ? null
                      : () => isSeries
                            ? _useInParty(partyAction, nextUp!.contentId, nextUp.title, 'episode')
                            : _useInParty(partyAction, widget.contentId, detail.item.title, detail.item.type),
                  onToggleFavorite: _toggleFavorite,
                  onToggleWatchlist: _toggleWatchlist,
                  onToggleWatched: _toggleWatched,
                  onRate: _rate,
                  onAddToCollection: (_collectionCapabilities?.allowed ?? false) ? _addToCollection : null,
                  audioTracks: _currentPlaybackVersion(isSeries)?.audioTracks ?? const [],
                  subtitleTracks: _currentPlaybackVersion(isSeries)?.subtitleTracks ?? const [],
                  selectedAudioTrackIndex: _selectedAudioTrackIndex,
                  selectedSubtitleLanguage: _selectedSubtitleLanguage,
                  onAudioChanged: (v) => setState(() => _selectedAudioTrackIndex = v),
                  onSubtitleChanged: (v) => setState(() => _selectedSubtitleLanguage = v),
                ),
                ExcludeFocus(
                  excluding: !_heroPinned,
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                if (!isSeries && detail.versions.length > 1) ...[
                  const SizedBox(height: 24),
                  const Text('Version', style: TextStyle(fontFamily: 'Fraunces', fontSize: 20, color: PrairieColors.ink)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final version in detail.versions)
                        ChoiceChip(
                          label: Text(
                            _versionLabel(version),
                            style: TextStyle(
                              color: _selectedFileId == version.fileId ? Colors.white : PrairieColors.ink,
                              fontWeight: _selectedFileId == version.fileId ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                          selected: _selectedFileId == version.fileId,
                          selectedColor: PrairieColors.amber,
                          backgroundColor: PrairieColors.bgElevated.withValues(alpha: 0.72),
                          onSelected: (_) => setState(() {
                            _selectedFileId = version.fileId;
                            // Track lists differ per file version.
                            _selectedAudioTrackIndex = null;
                            _selectedSubtitleLanguage = null;
                          }),
                        ),
                    ],
                  ),
                ],
                Builder(
                  // Audio/subtitle pickers live next to Play in the hero now;
                  // this just shows the technical summary line for the
                  // selected version.
                  builder: (context) {
                    final version = _currentPlaybackVersion(isSeries);
                    if (version == null) return const SizedBox.shrink();
                    final summary = [
                      if (version.container != null) version.container!.toUpperCase(),
                      if (version.resolution != null) version.resolution!,
                      if (version.codecVideo != null) version.codecVideo!.toUpperCase(),
                      if (version.codecAudio != null) '${version.codecAudio!.toUpperCase()} audio',
                      if (version.duration != null) formatRuntimeSeconds(version.duration!),
                    ].join(' · ');
                    if (summary.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 24),
                      child: Text(summary, style: const TextStyle(color: PrairieColors.muted, fontSize: 13)),
                    );
                  },
                ),
                if (isSeries && _seasons.isNotEmpty) ...[
                  const SizedBox(height: 32),
                  Focus(
                    canRequestFocus: false,
                    onKeyEvent: (node, event) {
                      if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.arrowDown) {
                        return KeyEventResult.ignored;
                      }
                      if (_episodes.isEmpty) return KeyEventResult.ignored;
                      final first = _episodes.first.contentId == _restoreEpisodeId ? _restoredEpisodeFocus : _firstEpisodeFocus;
                      first.requestFocus();
                      return KeyEventResult.handled;
                    },
                    child: Wrap(
                      spacing: 8,
                      children: [
                        for (final season in _seasons)
                          _SeasonChip(
                            label: season.title ?? 'Season ${season.seasonNumber}',
                            selected: _seasonNumber == season.seasonNumber,
                            onTap: () {
                              _restoreEpisodeId = null;
                              _selectSeason(season.seasonNumber);
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_episodesLoading)
                    const Center(child: PrairieLoadingIndicator())
                  else
                    GridView.builder(
                      clipBehavior: Clip.none,
                      padding: EdgeInsets.zero,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 280,
                        mainAxisExtent: episodeCardHeight(MediaQuery.textScalerOf(context).scale(12) / 12),
                        crossAxisSpacing: 14,
                        mainAxisSpacing: 14,
                      ),
                      itemCount: _episodes.length,
                      itemBuilder: (context, index) {
                        final episode = _episodes[index];
                        return _EpisodeCard(
                          episode: episode,
                          serverUrl: session.serverUrl,
                          focusNode: episode.contentId == _restoreEpisodeId
                              ? _restoredEpisodeFocus
                              : (index == 0 ? _firstEpisodeFocus : null),
                          onTap: () => _openEpisode(episode),
                        );
                      },
                    ),
                ],
                        ],
                      ),
                    ),
                    // Cast/Similar are full-bleed MediaRows with their own
                    // 24px inset — nesting them in the Padding above would
                    // double it to 48px, leaving a visible extra gutter.
                    if (detail.cast.isNotEmpty)
                      MediaRow<CastMember>(
                        title: 'Cast',
                        items: detail.cast,
                        escapeUpFocusNode: _playFocus.skipTraversal ? _backFocus : _playFocus,
                        itemBuilder: (context, member, index) => _CastMemberCard(member: member, serverUrl: session.serverUrl),
                      ),
                    // Upstream page order: cast, trailers and extras, more like
                    // this, then details.
                    if (trailers.isNotEmpty)
                      MediaRow<TrailerRailEntry>(
                        title: 'Trailers & Extras',
                        items: trailers,
                        variant: MediaRowVariant.landscape,
                        escapeUpFocusNode: _playFocus.skipTraversal ? _backFocus : _playFocus,
                        itemBuilder: (context, entry, index) => TrailerCard(
                          entry: entry,
                          serverUrl: session.serverUrl,
                          onTap: () => _openTrailer(entry),
                        ),
                      ),
                    // The movie's box set, in release order, ending in an
                    // Explore all card that opens the box set's page.
                    if (_boxSet case final boxSet?)
                      MediaRow<CatalogItem>(
                        title: boxSet.boxSet.title,
                        items: boxSet.items,
                        escapeUpFocusNode: _playFocus.skipTraversal ? _backFocus : _playFocus,
                        itemBuilder: (context, item, index) => PosterCard(
                          title: item.title,
                          subtitle: item.subtitle,
                          posterUrl: item.posterUrl,
                          serverUrl: session.serverUrl,
                          watched: item.userState?.played ?? false,
                          progress: item.progress,
                          badges: [if (item.contentId == widget.contentId) 'THIS FILM'],
                          onTap: () => _openBoxSetMovie(item),
                        ),
                        trailing: ExploreAllCard(onTap: () => _openBoxSet(boxSet.boxSet)),
                      ),
                    if (_similar.isNotEmpty)
                      MediaRow<CatalogItem>(
                        title: 'More like this',
                        items: _similar,
                        escapeUpFocusNode: _playFocus.skipTraversal ? _backFocus : _playFocus,
                        itemBuilder: (context, item, index) => PosterCard(
                          title: item.title,
                          subtitle: item.subtitle,
                          posterUrl: item.posterUrl,
                          serverUrl: session.serverUrl,
                          watched: item.userState?.played ?? false,
                          onTap: () => _openSimilar(item),
                        ),
                      ),
                    if (_hasDetailsSection(detail))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 4, 24, 32),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Details', style: TextStyle(fontFamily: 'Fraunces', fontSize: 22, color: PrairieColors.ink)),
                            const SizedBox(height: 4),
                            const Text('Info', style: TextStyle(color: PrairieColors.muted, fontSize: 12)),
                            const SizedBox(height: 12),
                            _DetailsTable(detail: detail, isSeries: isSeries),
                          ],
                        ),
                      ),
                  ],
                ),
                ),
              ],
            ),
            ),
      ),
    );
  }

  FileVersion? _currentPlaybackVersion(bool isSeries) {
    final watch = _playbackWatch;
    if (watch == null || watch.versions.isEmpty) return null;
    if (isSeries) return watch.versions.first;
    final fileId = _selectedFileId ?? watch.versions.first.fileId;
    return selectFileVersion(watch, fileId) ?? watch.versions.first;
  }

  bool _hasDetailsSection(ItemDetail detail) {
    return (detail.item.genres?.isNotEmpty ?? false) ||
        detail.studios.isNotEmpty ||
        detail.networks.isNotEmpty ||
        detail.releaseDate != null ||
        detail.firstAirDate != null ||
        detail.showStatus != null;
  }

  String _versionLabel(ItemVersion version) {
    final bits = <String>[];
    if (version.resolution != null && version.resolution!.isNotEmpty) bits.add(version.resolution!);
    if (version.codecVideo != null && version.codecVideo!.isNotEmpty) bits.add(version.codecVideo!);
    if (version.hdr == true) bits.add('HDR');
    if (version.container != null && version.container!.isNotEmpty) bits.add(version.container!);
    return bits.isEmpty ? 'File ${version.fileId}' : bits.join(' · ');
  }
}

/// Mirrors `.detail-hero`: backdrop art fills the section, and everything —
/// poster thumbnail, title, tagline, meta, overview, and the Play/Start
/// over/favorite/watchlist/watched row — sits stacked on top of it as one
/// piece of content, not as separate blocks below a small banner.
class _Hero extends StatelessWidget {
  const _Hero({
    required this.detail,
    required this.serverUrl,
    required this.busyPlay,
    required this.busyAction,
    required this.isFavorite,
    required this.inWatchlist,
    required this.played,
    required this.userRating,
    required this.communityRating,
    required this.playLabel,
    required this.showStartOver,
    required this.playEnabled,
    required this.seasonCount,
    required this.playFocusNode,
    required this.backFocusNode,
    required this.onBack,
    required this.onPlay,
    required this.onStartOver,
    required this.onToggleFavorite,
    required this.onToggleWatchlist,
    required this.onToggleWatched,
    required this.onRate,
    this.onAddToCollection,
    this.watchPartyLabel,
    this.onWatchParty,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.selectedAudioTrackIndex,
    this.selectedSubtitleLanguage,
    this.onAudioChanged,
    this.onSubtitleChanged,
  });

  final ItemDetail detail;
  final String serverUrl;
  final bool busyPlay;
  final bool busyAction;
  final bool isFavorite;
  final bool inWatchlist;
  final bool played;
  final int? userRating;
  final CommunityRating? communityRating;
  final String playLabel;
  final bool showStartOver;
  final bool playEnabled;
  final int seasonCount;
  final FocusNode playFocusNode;
  final FocusNode backFocusNode;
  final VoidCallback onBack;
  final VoidCallback onPlay;
  final VoidCallback onStartOver;
  final VoidCallback onToggleFavorite;
  final VoidCallback onToggleWatchlist;
  final VoidCallback onToggleWatched;
  final ValueChanged<int?> onRate;
  /// Null hides the action (capabilities don't allow collection editing).
  final VoidCallback? onAddToCollection;

  /// Null hides the Watch Party action.
  final String? watchPartyLabel;
  final VoidCallback? onWatchParty;
  final List<AudioTrackInfo> audioTracks;
  final List<SubtitleTrackInfo> subtitleTracks;
  final int? selectedAudioTrackIndex;
  final String? selectedSubtitleLanguage;
  final ValueChanged<int?>? onAudioChanged;
  final ValueChanged<String?>? onSubtitleChanged;

  @override
  Widget build(BuildContext context) {
    final backdrop = detail.item.backdropUrl;
    final poster = detail.item.posterUrl;
    final isSeries = isSeriesType(detail.item.type);
    final facts = isSeries ? seriesFactTokens(detail, seasonCount: seasonCount) : movieFactTokens(detail);
    final directed = crewLine(detail);
    final starring = starringText(detail);
    // Size the hero to its content so ListView doesn't scroll through a tall
    // empty region past the Play row. Backdrop fills via Positioned.
    return Stack(
      children: [
        const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(color: PrairieColors.bgElevated))),
        if (backdrop != null)
          Positioned.fill(
            child: Builder(
              builder: (context) {
                final dpr = MediaQuery.devicePixelRatioOf(context);
                final logicalW = MediaQuery.sizeOf(context).width;
                final resolved = resolveAssetUrl(serverUrl, backdrop);
                return Image.network(
                  artworkSized(resolved, heroArtworkWidth),
                  fit: BoxFit.cover,
                  cacheWidth: (logicalW * dpr).round().clamp(1, 1280),
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                );
              },
            ),
          ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  const Color(0xFF0A0C10).withValues(alpha: 0.92),
                  const Color(0xFF0A0C10).withValues(alpha: 0.55),
                  const Color(0xFF0A0C10).withValues(alpha: 0.25),
                ],
                stops: const [0.18, 0.55, 1.0],
              ),
            ),
          ),
        ),
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  focusNode: backFocusNode,
                  onPressed: onBack,
                  style: TextButton.styleFrom(
                    foregroundColor: PrairieColors.ink,
                    backgroundColor: const Color(0x590A0C10),
                    padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
                    shape: const StadiumBorder(),
                  ),
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: const Text('Back', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                const SizedBox(height: 20),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1024),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (poster != null && backdrop != null) ...[
                        DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 40, offset: const Offset(0, 18))],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Builder(
                              builder: (context) {
                                final dpr = MediaQuery.devicePixelRatioOf(context);
                                final resolved = resolveAssetUrl(serverUrl, poster);
                                return Image.network(
                                  artworkSized(resolved, detailPosterArtworkWidth),
                                  width: 160,
                                  height: 240,
                                  fit: BoxFit.cover,
                                  cacheWidth: (160 * dpr).round(),
                                  cacheHeight: (240 * dpr).round(),
                                  errorBuilder: (_, _, _) => const SizedBox(width: 160, height: 240, child: PosterFallback()),
                                );
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 20),
                      ],
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              detailSourcesLine(detail),
                              style: const TextStyle(color: PrairieColors.amber, fontSize: 13, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 6),
                            if (detail.item.logoUrl != null)
                              Image.network(
                                resolveAssetUrl(serverUrl, detail.item.logoUrl!),
                                height: 64,
                                fit: BoxFit.contain,
                                alignment: Alignment.bottomLeft,
                                errorBuilder: (_, _, _) =>
                                    Text(detail.item.title, style: const TextStyle(fontFamily: 'Fraunces', fontSize: 32, color: PrairieColors.ink)),
                              )
                            else
                              Text(detail.item.title, style: const TextStyle(fontFamily: 'Fraunces', fontSize: 32, color: PrairieColors.ink)),
                            if (detail.tagline != null) ...[
                              const SizedBox(height: 4),
                              Text(detail.tagline!, style: const TextStyle(color: PrairieColors.amber, fontStyle: FontStyle.italic)),
                            ],
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (detail.item.contentRating != null)
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      border: Border.all(color: PrairieColors.ink.withValues(alpha: 0.35)),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      child: Text(detail.item.contentRating!, style: const TextStyle(color: PrairieColors.ink, fontSize: 12)),
                                    ),
                                  ),
                                Text(facts.join(' · '), style: const TextStyle(color: PrairieColors.muted)),
                              ],
                            ),
                            if (detail.ratingRtCritic != null || detail.ratingRtAudience != null || communityRating != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                [
                                  if (communityRating case final c?)
                                    'Community ${c.average.toStringAsFixed(1)}/5 (${c.count})',
                                  if (detail.ratingRtCritic != null) 'Critics ${detail.ratingRtCritic}%',
                                  if (detail.ratingRtAudience != null) 'Audience ${detail.ratingRtAudience}%',
                                ].join(' · '),
                                style: const TextStyle(color: PrairieColors.muted, fontSize: 13),
                              ),
                            ],
                            if (detail.item.overview != null) ...[
                              const SizedBox(height: 12),
                              Text(
                                detail.item.overview!,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: PrairieColors.muted, height: 1.4),
                              ),
                            ],
                            if (directed != null) ...[
                              const SizedBox(height: 8),
                              Text(directed, style: const TextStyle(color: PrairieColors.muted, fontSize: 13)),
                            ],
                            if (starring != null) ...[
                              const SizedBox(height: 4),
                              Text(starring, style: const TextStyle(color: PrairieColors.muted, fontSize: 13)),
                            ],
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 12,
                              runSpacing: 8,
                              children: [
                                ElevatedButton.icon(
                                  focusNode: playFocusNode,
                                  onPressed: (busyPlay || !playEnabled) ? null : onPlay,
                                  icon: const Icon(Icons.play_arrow),
                                  label: Text(playLabel),
                                ),
                                if (showStartOver)
                                  OutlinedButton.icon(
                                    onPressed: busyPlay ? null : onStartOver,
                                    icon: const Icon(Icons.replay),
                                    label: const Text('Start Over'),
                                  ),
                                if (onWatchParty != null)
                                  OutlinedButton.icon(
                                    onPressed: onWatchParty,
                                    icon: const Icon(Icons.groups_outlined),
                                    label: Text(watchPartyLabel ?? 'Watch Party'),
                                  ),
                                if (audioTracks.length > 1)
                                  _TrackPickerButton(
                                    icon: Icons.audiotrack,
                                    valueLabel: selectedAudioTrackIndex == null
                                        ? 'Auto'
                                        : formatAudioLabel(audioTracks[selectedAudioTrackIndex!], selectedAudioTrackIndex!),
                                    onTap: () async {
                                      final choice = await showModalBottomSheet<int?>(
                                        context: context,
                                        backgroundColor: PrairieColors.bgElevated,
                                        builder: (context) => SafeArea(
                                          child: ListView(
                                            shrinkWrap: true,
                                            children: [
                                              ListTile(
                                                title: const Text('Auto', style: TextStyle(color: PrairieColors.ink)),
                                                trailing: selectedAudioTrackIndex == null ? const Icon(Icons.check, color: PrairieColors.amber) : null,
                                                onTap: () => Navigator.pop(context, null),
                                              ),
                                              for (var i = 0; i < audioTracks.length; i++)
                                                ListTile(
                                                  title: Text(formatAudioLabel(audioTracks[i], i), style: const TextStyle(color: PrairieColors.ink)),
                                                  trailing: selectedAudioTrackIndex == i ? const Icon(Icons.check, color: PrairieColors.amber) : null,
                                                  onTap: () => Navigator.pop(context, i),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );
                                      onAudioChanged?.call(choice);
                                    },
                                  ),
                                if (subtitleTracks.isNotEmpty)
                                  _TrackPickerButton(
                                    icon: Icons.subtitles_outlined,
                                    valueLabel: selectedSubtitleLanguage == ''
                                        ? 'Off'
                                        : selectedSubtitleLanguage == null
                                            ? 'Auto'
                                            : _selectedSubtitleValueLabel(selectedSubtitleLanguage!, subtitleTracks),
                                    onTap: () async {
                                      final choice = await showModalBottomSheet<String?>(
                                        context: context,
                                        backgroundColor: PrairieColors.bgElevated,
                                        builder: (context) => SafeArea(
                                          child: ListView(
                                            shrinkWrap: true,
                                            children: [
                                              ListTile(
                                                title: const Text('Off', style: TextStyle(color: PrairieColors.ink)),
                                                trailing: selectedSubtitleLanguage == '' ? const Icon(Icons.check, color: PrairieColors.amber) : null,
                                                onTap: () => Navigator.pop(context, ''),
                                              ),
                                              ListTile(
                                                title: const Text('Auto', style: TextStyle(color: PrairieColors.ink)),
                                                trailing: selectedSubtitleLanguage == null ? const Icon(Icons.check, color: PrairieColors.amber) : null,
                                                onTap: () => Navigator.pop(context, null),
                                              ),
                                              for (final (i, track) in subtitleTracks.indexed)
                                                if ((track.language ?? '').isNotEmpty)
                                                  // A track the server can't show stays listed but
                                                  // can't be picked (or focused).
                                                  isUnplayableSubtitle(track)
                                                      ? ListTile(
                                                          enabled: false,
                                                          title: Text(
                                                            formatSubtitleTrackLabel(track, i),
                                                            style: const TextStyle(color: PrairieColors.muted),
                                                          ),
                                                          subtitle: const Text(
                                                            'Unsupported format',
                                                            style: TextStyle(color: PrairieColors.muted, fontSize: 12),
                                                          ),
                                                        )
                                                      : ListTile(
                                                          title: Text(
                                                            formatSubtitleTrackLabel(track, i),
                                                            style: const TextStyle(color: PrairieColors.ink),
                                                          ),
                                                          trailing: selectedSubtitleLanguage == track.language
                                                              ? const Icon(Icons.check, color: PrairieColors.amber)
                                                              : null,
                                                          onTap: () => Navigator.pop(context, track.language),
                                                        ),
                                            ],
                                          ),
                                        ),
                                      );
                                      onSubtitleChanged?.call(choice);
                                    },
                                  ),
                                IconButton(
                                  onPressed: busyAction ? null : onToggleFavorite,
                                  icon: Icon(isFavorite ? Icons.favorite : Icons.favorite_border, color: PrairieColors.amber),
                                  tooltip: 'Favorite',
                                ),
                                IconButton(
                                  onPressed: busyAction ? null : onToggleWatchlist,
                                  icon: Icon(inWatchlist ? Icons.bookmark : Icons.bookmark_border, color: PrairieColors.amber),
                                  tooltip: 'Watchlist',
                                ),
                                IconButton(
                                  onPressed: busyAction ? null : onToggleWatched,
                                  icon: Icon(played ? Icons.check_circle : Icons.check_circle_outline, color: PrairieColors.amber),
                                  tooltip: 'Watched',
                                ),
                                if (onAddToCollection != null)
                                  IconButton(
                                    onPressed: busyAction ? null : onAddToCollection,
                                    icon: const Icon(Icons.playlist_add, color: PrairieColors.amber),
                                    tooltip: 'Add to collection',
                                  ),
                                _TrackPickerButton(
                                  icon: userRating == null ? Icons.star_border : Icons.star,
                                  valueLabel: userRating == null ? 'Rate' : '$userRating / 5',
                                  onTap: () async {
                                    // A record so dismissing the sheet (null) differs from "Clear".
                                    final choice = await showModalBottomSheet<({int? rating})>(
                                      context: context,
                                      backgroundColor: PrairieColors.bgElevated,
                                      builder: (context) => SafeArea(
                                        child: ListView(
                                          shrinkWrap: true,
                                          children: [
                                            for (var stars = 5; stars >= 1; stars--)
                                              ListTile(
                                                autofocus: stars == (userRating ?? 5),
                                                title: Row(
                                                  children: [
                                                    for (var i = 1; i <= 5; i++)
                                                      Icon(i <= stars ? Icons.star : Icons.star_border, color: PrairieColors.amber, size: 22),
                                                  ],
                                                ),
                                                trailing: userRating == stars ? const Icon(Icons.check, color: PrairieColors.amber) : null,
                                                onTap: () => Navigator.pop(context, (rating: stars)),
                                              ),
                                            if (userRating != null)
                                              ListTile(
                                                title: const Text('Clear rating', style: TextStyle(color: PrairieColors.ink)),
                                                onTap: () => Navigator.pop(context, (rating: null)),
                                              ),
                                          ],
                                        ),
                                      ),
                                    );
                                    if (choice != null && choice.rating != userRating) onRate(choice.rating);
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Compact audio/subtitle track picker button that sits next to Play — the
/// button's own label always shows the current selection, so focusing it is
/// enough to see what's active without opening the picker.
class _TrackPickerButton extends StatelessWidget {
  const _TrackPickerButton({required this.icon, required this.valueLabel, required this.onTap});

  final IconData icon;
  final String valueLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(valueLabel),
    );
  }
}

class _DetailsTable extends StatelessWidget {
  const _DetailsTable({required this.detail, required this.isSeries});

  final ItemDetail detail;
  final bool isSeries;

  @override
  Widget build(BuildContext context) {
    final rows = <(String, String)>[];
    if (detail.item.genres?.isNotEmpty ?? false) {
      rows.add(('Genres', detail.item.genres!.join(', ')));
    }
    if (detail.studios.isNotEmpty) rows.add(('Studios', detail.studios.join(', ')));
    if (detail.networks.isNotEmpty) rows.add(('Networks', detail.networks.join(', ')));
    final aired = formatAirDate(detail.releaseDate ?? detail.firstAirDate);
    if (aired != null) rows.add((isSeries ? 'First Aired' : 'Released', aired));
    if (detail.showStatus != null && detail.showStatus!.isNotEmpty) {
      rows.add(('Status', detail.showStatus!));
    }
    return Column(
      children: [
        for (final row in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 120, child: Text(row.$1, style: const TextStyle(color: PrairieColors.muted, fontSize: 13))),
                Expanded(child: Text(row.$2, style: const TextStyle(color: PrairieColors.ink, fontSize: 14))),
              ],
            ),
          ),
      ],
    );
  }
}

/// Focusable cast member card — plain widgets aren't part of the focus tree
/// at all, which made directional nav skip the whole Cast row entirely.
/// Season selector — replaces the bare default `ChoiceChip` (barely
/// distinguishable selected/unselected states) with the app's own
/// bordered-pill focus/selected language, matching `_SectionButton`.
class _SeasonChip extends StatefulWidget {
  const _SeasonChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SeasonChip> createState() => _SeasonChipState();
}

class _SeasonChipState extends State<_SeasonChip> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final focused = _focused;
    final selected = widget.selected;
    return Material(
      color: focused
          ? PrairieColors.focusFill
          : selected
              ? PrairieColors.amber.withValues(alpha: 0.18)
              : PrairieColors.bgElevated.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(20),
        onFocusChange: (value) => setState(() => _focused = value),
        focusColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: focused
                  ? PrairieColors.ink.withValues(alpha: 0.85)
                  : selected
                      ? PrairieColors.amber.withValues(alpha: 0.6)
                      : PrairieColors.ink.withValues(alpha: 0.12),
              width: focused ? 3 : selected ? 2 : 1,
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: focused ? PrairieColors.ink : selected ? PrairieColors.amberBright : PrairieColors.ink,
              fontWeight: focused || selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _CastMemberCard extends StatefulWidget {
  const _CastMemberCard({required this.member, required this.serverUrl});

  final CastMember member;
  final String serverUrl;

  @override
  State<_CastMemberCard> createState() => _CastMemberCardState();
}

class _CastMemberCardState extends State<_CastMemberCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final member = widget.member;
    return Focus(
      onFocusChange: (value) => setState(() => _focused = value),
      child: SizedBox(
        width: 120,
        child: Column(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: _focused ? PrairieColors.amber : Colors.transparent, width: 3),
              ),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: CircleAvatar(
                  radius: 45,
                  backgroundColor: PrairieColors.bgElevated,
                  backgroundImage: member.photoUrl != null ? NetworkImage(resolveAssetUrl(widget.serverUrl, member.photoUrl!)) : null,
                  child: member.photoUrl == null ? const Icon(Icons.person, color: PrairieColors.muted) : null,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(member.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: PrairieColors.ink, fontSize: 13)),
            if (member.character != null)
              Text(member.character!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: PrairieColors.muted, fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

class _EpisodeCard extends StatefulWidget {
  const _EpisodeCard({required this.episode, required this.serverUrl, required this.onTap, this.focusNode});

  final EpisodeSummary episode;
  final String serverUrl;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  State<_EpisodeCard> createState() => _EpisodeCardState();
}

class _EpisodeCardState extends State<_EpisodeCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final episode = widget.episode;
    final still = episode.stillUrl ?? episode.posterUrl;
    final meta = episodeCardMeta(airDate: episode.airDate, runtimeMinutes: episode.runtime);
    final overview = episode.overview?.trim() ?? '';
    return InkWell(
      focusNode: widget.focusNode,
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(12),
      onFocusChange: (value) {
        setState(() => _focused = value);
        if (value) centerOnPage(context);
      },
      // The theme's default focusColor (a light amber overlay) would
      // otherwise paint on top of the outline below.
      focusColor: Colors.transparent,
      highlightColor: Colors.transparent,
      splashFactory: NoSplash.splashFactory,
      child: AnimatedScale(
        scale: _focused ? prairieCardFocusScale : 1.0,
        duration: prairieCardFocusDuration,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: prairieCardBorder(focused: _focused, resting: Colors.transparent),
            boxShadow: _focused ? prairieCardFocusShadow : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: still != null
                      ? Image.network(resolveAssetUrl(widget.serverUrl, still), fit: BoxFit.cover, errorBuilder: (_, _, _) => const PosterFallback())
                      : const PosterFallback(),
                ),
              ),
              const SizedBox(height: 6),
              // "2. Title" over air date and runtime, then the description.
              Text(
                episodeCardTitle(episodeNumber: episode.episodeNumber, title: episode.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: PrairieColors.ink, fontSize: 13),
              ),
              if (meta != null)
                Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: PrairieColors.muted, fontSize: 12)),
              if (overview.isNotEmpty) ...[
                const SizedBox(height: 4),
                // Gives way first if the text still runs out of room.
                Flexible(
                  child: Text(
                    overview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: PrairieColors.muted, fontSize: 12, height: 1.35),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Button label for the currently selected subtitle language — prefers a
/// human language name, then the matching track's formatted label, never a
/// raw codec identifier like `HDMV_PGS_SUBTITLE`.
String _selectedSubtitleValueLabel(String language, List<SubtitleTrackInfo> tracks) {
  final humanized = humanizeTrackLanguage(language);
  if (humanized != 'Unknown') return humanized;
  final index = tracks.indexWhere((t) => t.language == language);
  if (index >= 0) return formatSubtitleTrackLabel(tracks[index], index);
  return 'Subtitle';
}
