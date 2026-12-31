import '../models/auth.dart';
import '../models/catalog_item.dart';
import '../models/episode.dart';
import '../models/watch_detail.dart';
import '../player/trickplay.dart';
import 'api_client.dart';

ApiClientOptions _sessionOptions(PrairieSession session) => ApiClientOptions(
  serverUrl: session.serverUrl,
  accessToken: session.accessToken,
  refreshToken: session.refreshToken,
  profileId: session.profileId,
  profileToken: session.profileToken,
);

/// An episode's own artwork is a still, often missing, so its poster is the
/// season's, then the series', as on Android.
String? _posterUrl(Map<String, dynamic> json) {
  String? url(String key) => switch (json[key]) {
    final String value when value.trim().isNotEmpty => value,
    _ => null,
  };
  final own = url('poster_url');
  if (json['type'] != 'episode') return own;
  return url('season_poster_url') ?? url('series_poster_url') ?? own;
}

CatalogItem catalogItemFromJson(Map<String, dynamic> json) => CatalogItem(
  contentId: json['content_id'] as String,
  type: json['type'] as String,
  title: json['title'] as String,
  year: json['year'] as int?,
  runtime: json['runtime'] as int?,
  genres: (json['genres'] as List<dynamic>?)?.cast<String>(),
  contentRating: json['content_rating'] as String?,
  ratingImdb: (json['rating_imdb'] as num?)?.toDouble(),
  overview: json['overview'] as String?,
  posterUrl: _posterUrl(json),
  posterAvifUrl: json['poster_avif_url'] as String?,
  backdropUrl: json['backdrop_url'] as String?,
  backdropAvifUrl: json['backdrop_avif_url'] as String?,
  logoUrl: json['logo_url'] as String?,
  seriesId: json['series_id'] as String?,
  seriesTitle: json['series_title'] as String?,
  seasonNumber: json['season_number'] as int?,
  episodeNumber: json['episode_number'] as int?,
  positionSeconds: (json['position_seconds'] as num?)?.toDouble(),
  durationSeconds: (json['duration_seconds'] as num?)?.toDouble(),
  userState: json['user_state'] != null ? MediaItemUserState.fromJson(json['user_state'] as Map<String, dynamic>) : null,
);

/// Whether a title's or library's [type] is ebooks. A TV app has no reader,
/// so they aren't listed anywhere; audiobooks are.
bool isEbookType(String type) => const {'ebook', 'ebooks'}.contains(type.trim().toLowerCase());

/// A JSON list of title cards, without ebooks.
List<CatalogItem> catalogItemsFromJson(Object? items) => [
  for (final item in items as List<dynamic>? ?? const [])
    if (catalogItemFromJson(item as Map<String, dynamic>) case final card when !isEbookType(card.type)) card,
];

/// Mirrors `CatalogQuery` from src/api/catalog.ts.
class CatalogQuery {
  const CatalogQuery({
    this.libraryId,
    this.type,
    this.q,
    this.source,
    this.collectionId,
    this.offset,
    this.limit,
    this.snapshot,
    this.sort,
    this.order,
  });

  final int? libraryId;
  final String? type;
  final String? q;
  final String? source;
  final String? collectionId;
  final int? offset;
  final int? limit;
  final String? snapshot;
  final String? sort;
  final String? order;

  /// The same query from [sent] titles further on.
  CatalogQuery _after(int sent, String? cursor) => CatalogQuery(
    libraryId: libraryId,
    type: type,
    q: q,
    source: source,
    collectionId: collectionId,
    offset: (offset ?? 0) + sent,
    limit: limit,
    snapshot: cursor ?? snapshot,
    sort: sort,
    order: order,
  );

  // Unlike v1, v2 uses a POST body, an opaque window cursor, and an explicit
  // seek for later pages.
  Map<String, dynamic> get _body => {
    if (libraryId != null) 'library_id': '$libraryId',
    if (type != null) 'type': type,
    if (q != null && q!.isNotEmpty) 'q': q,
    if (source != null) 'source': source,
    if (collectionId != null) 'collection_id': collectionId,
    if (offset != null) 'seek': offset,
    if (limit != null) 'limit': limit,
    if (snapshot != null) 'cursor': snapshot,
    if (sort != null) 'sort': sort,
    if (order != null) 'order': order,
  };
}

/// Mirrors `CatalogResponse` from src/api/catalog.ts.
class CatalogResponse {
  const CatalogResponse({this.total, this.hasMore, this.snapshot, required this.items, required this.read});

  final int? total;
  final bool? hasMore;
  final String? snapshot;
  final List<CatalogItem> items;

  /// How many titles the server sent, hidden ones too: the next page's
  /// offset starts after them.
  final int read;
}

/// A window of a catalog query by position: [slots] holds one entry for every
/// title the server sent, null where this app hides it, so the entry at `i`
/// is the title at the query's offset plus `i`.
class CatalogSlots {
  const CatalogSlots({required this.slots, this.total, this.snapshot});

  final List<CatalogItem?> slots;
  final int? total;
  final String? snapshot;
}

/// Reads one window of [query] without closing up around hidden titles.
Future<CatalogSlots> fetchCatalogSlots(ApiClient client, PrairieSession session, CatalogQuery query) async {
  final json = await client.request<Map<String, dynamic>>(
    _sessionOptions(session),
    '/api/v2/catalog/query',
    method: 'POST',
    body: query._body,
  );
  return CatalogSlots(
    slots: [
      for (final item in json['items'] as List<dynamic>? ?? const [])
        if (catalogItemFromJson(item as Map<String, dynamic>) case final card) isEbookType(card.type) ? null : card,
    ],
    total: json['total'] as int?,
    snapshot: json['window_cursor'] as String?,
  );
}

/// Where a letter's titles start in a title-sorted list.
class CatalogLetter {
  const CatalogLetter({required this.letter, required this.position});

  /// `A` to `Z`, or `#` for everything else.
  final String letter;

  /// The zero-based position of the letter's first title.
  final int position;
}

/// The letters of a title-sorted list and where each one starts.
class CatalogLetterIndex {
  const CatalogLetterIndex({required this.total, required this.letters, required this.runs});

  final int total;

  /// Every letter that has titles, once.
  final List<CatalogLetter> letters;

  /// The list's stretches of one letter, in list order. A letter comes up
  /// again when the server's collation splits its titles.
  final List<CatalogLetter> runs;

  /// The letter the title at [position] is under.
  String? letterAt(int position) {
    String? letter;
    for (final run in runs) {
      if (run.position > position) break;
      letter = run.letter;
    }
    return letter;
  }
}

List<CatalogLetter> _lettersFromJson(Object? json) => [
  for (final entry in json as List<dynamic>? ?? const [])
    if (entry case {'letter': final String letter, 'position': final int position}) CatalogLetter(letter: letter, position: position),
];

/// How long the letters may hold up a library before it opens without them.
const _lettersTimeout = Duration(seconds: 3);

/// `POST /api/v2/catalog/letters`: the letter index of [query]'s titles. Null
/// when the server has none to give (an older server answers 404), in which
/// case the list has no letters to jump to.
Future<CatalogLetterIndex?> fetchCatalogLetters(ApiClient client, PrairieSession session, CatalogQuery query) async {
  try {
    final json = await client
        .request<Map<String, dynamic>>(
          _sessionOptions(session),
          '/api/v2/catalog/letters',
          method: 'POST',
          body: {
            if (query.libraryId != null) 'library_id': '${query.libraryId}',
            if (query.type != null) 'type': query.type,
            if (query.order != null) 'order': query.order,
          },
        )
        .timeout(_lettersTimeout);
    final letters = _lettersFromJson(json['letters']);
    final runs = _lettersFromJson(json['runs']);
    final total = json['total'] as int? ?? 0;
    if (letters.isEmpty || total <= 0) return null;
    return CatalogLetterIndex(total: total, letters: letters, runs: runs.isEmpty ? letters : runs);
  } catch (_) {
    return null;
  }
}

/// Mirrors `fetchCatalog`. Response caching (`cachedRequest`) isn't ported.
Future<CatalogResponse> fetchCatalog(ApiClient client, PrairieSession session, [CatalogQuery query = const CatalogQuery()]) async {
  final json = await client.request<Map<String, dynamic>>(
    _sessionOptions(session),
    '/api/v2/catalog/query',
    method: 'POST',
    body: query._body,
  );
  final page = json['page'] as Map<String, dynamic>?;
  final items = catalogItemsFromJson(json['items']);
  final sent = (json['items'] as List<dynamic>? ?? []).length;
  final hasMore = page?['has_more'] as bool?;
  final snapshot = json['window_cursor'] as String?;
  // Everything on this page was hidden: read on.
  if (items.isEmpty && sent > 0 && hasMore == true) {
    final next = await fetchCatalog(client, session, query._after(sent, snapshot));
    return CatalogResponse(
      total: next.total,
      hasMore: next.hasMore,
      snapshot: next.snapshot ?? snapshot,
      items: next.items,
      read: sent + next.read,
    );
  }
  return CatalogResponse(total: json['total'] as int?, hasMore: hasMore, snapshot: snapshot, items: items, read: sent);
}

/// One page of a catalog source read: its cards and the cursor for the next
/// page (null on the last).
class CatalogSourcePage {
  const CatalogSourcePage({required this.items, this.nextCursor});

  final List<CatalogItem> items;
  final String? nextCursor;
}

/// `GET /api/v2/catalog?source=…`: pages a non-query source, such as a Home
/// row's full list (`source=section&scope=home&section_id=…`) or the
/// profile's watch history (`source=history`). A row the profile can no
/// longer see answers 404.
Future<CatalogSourcePage> fetchCatalogSourcePage(
  ApiClient client,
  PrairieSession session, {
  required String source,
  String? scope,
  String? sectionId,
  String? cursor,
  int limit = 60,
}) async {
  final query = Uri(
    queryParameters: {
      'source': source,
      'scope': ?scope,
      'section_id': ?sectionId,
      'limit': '$limit',
      'cursor': ?cursor,
    },
  ).query;
  final json = await client.request<Map<String, dynamic>>(_sessionOptions(session), '/api/v2/catalog?$query');
  final page = json['page'] as Map<String, dynamic>?;
  final next = page?['has_more'] == true ? page!['next_cursor'] as String? : null;
  final items = catalogItemsFromJson(json['items']);
  final nextCursor = next == null || next.isEmpty ? null : next;
  // Everything on this page was hidden: read on.
  if (items.isEmpty && nextCursor != null && (json['items'] as List<dynamic>? ?? []).isNotEmpty) {
    return fetchCatalogSourcePage(
      client,
      session,
      source: source,
      scope: scope,
      sectionId: sectionId,
      cursor: nextCursor,
      limit: limit,
    );
  }
  return CatalogSourcePage(items: items, nextCursor: nextCursor);
}

/// Mirrors `CastMember`/`CrewMember` from src/api/catalog.ts.
class CastMember {
  const CastMember({required this.name, this.character, this.order, this.personId, this.photoUrl});
  final String name;
  final String? character;
  final int? order;
  final String? personId;
  final String? photoUrl;

  factory CastMember.fromJson(Map<String, dynamic> json) => CastMember(
    name: json['name'] as String,
    character: json['character'] as String?,
    order: json['order'] as int?,
    personId: json['person_id'] as String?,
    photoUrl: json['photo_url'] as String?,
  );
}

class CrewMember {
  const CrewMember({required this.name, required this.job, this.personId, this.photoUrl});
  final String name;
  final String job;
  final String? personId;
  final String? photoUrl;

  factory CrewMember.fromJson(Map<String, dynamic> json) =>
      CrewMember(name: json['name'] as String, job: json['job'] as String, personId: json['person_id'] as String?, photoUrl: json['photo_url'] as String?);
}

/// Mirrors `ItemVersion`/`ItemAudioTrack`/`ItemSubtitleTrack` from
/// src/api/catalog.ts.
class ItemVersion {
  const ItemVersion({
    required this.fileId,
    this.resolution,
    this.codecVideo,
    this.codecAudio,
    this.hdr,
    this.container,
    this.duration,
    this.trickplay,
  });

  final int fileId;
  final String? resolution;
  final String? codecVideo;
  final String? codecAudio;
  final bool? hdr;
  final String? container;
  final int? duration;
  final TrickplayInfo? trickplay;

  factory ItemVersion.fromJson(Map<String, dynamic> json) => ItemVersion(
    fileId: idFromJson(json['file_id']) ?? 0,
    resolution: json['resolution'] as String?,
    codecVideo: json['codec_video'] as String?,
    codecAudio: json['codec_audio'] as String?,
    hdr: json['hdr'] as bool?,
    container: json['container'] as String?,
    duration: json['duration'] as int?,
    trickplay: json['trickplay'] != null ? TrickplayInfo.fromJson(json['trickplay'] as Map<String, dynamic>) : null,
  );
}

class ItemExtra {
  const ItemExtra({
    required this.contentId,
    required this.kind,
    this.title,
    this.durationSeconds,
    this.fileId,
    this.stillUrl,
    this.stillThumbhash,
  });
  final String contentId;
  final String kind;
  final String? title;
  final int? durationSeconds;
  final int? fileId;

  /// A 16:9 image of the extra (presigned, short-lived); null when it has none.
  final String? stillUrl;
  final String? stillThumbhash;

  factory ItemExtra.fromJson(Map<String, dynamic> json) => ItemExtra(
    contentId: json['content_id'] as String,
    kind: json['kind'] as String,
    title: json['title'] as String?,
    durationSeconds: (json['duration_seconds'] as num?)?.toInt(),
    fileId: idFromJson(json['file_id']),
    stillUrl: json['still_url'] as String?,
    stillThumbhash: json['still_thumbhash'] as String?,
  );
}

/// A provider video of a title (v2 `ItemVideoInfo`): trailers and clips,
/// usually on YouTube.
class ItemVideo {
  const ItemVideo({
    required this.site,
    required this.siteKey,
    this.name,
    this.kind = '',
    this.isOfficial = false,
    this.language,
    this.downloaded = false,
  });

  /// The hosting site as the provider names it, e.g. `YouTube`.
  final String site;

  /// The video's id on [site].
  final String siteKey;
  final String? name;
  final String kind;
  final bool isOfficial;
  final String? language;

  /// The server has its own copy, which plays here instead of in YouTube.
  final bool downloaded;

  factory ItemVideo.fromJson(Map<String, dynamic> json) => ItemVideo(
    site: json['site'] as String? ?? '',
    siteKey: json['site_key'] as String? ?? '',
    name: json['name'] as String?,
    kind: json['kind'] as String? ?? '',
    isOfficial: json['is_official'] as bool? ?? false,
    language: json['language'] as String?,
    downloaded: json['downloaded'] as bool? ?? false,
  );
}

/// Every profile's star ratings of an item, averaged. The server omits it
/// below its minimum rating count.
class CommunityRating {
  const CommunityRating({required this.average, required this.count});
  final double average;
  final int count;

  factory CommunityRating.fromJson(Map<String, dynamic> json) => CommunityRating(
    average: (json['average'] as num).toDouble(),
    count: (json['count'] as num).toInt(),
  );
}

/// Mirrors `ItemDetail` (extends `CatalogItem`) from src/api/catalog.ts.
class ItemDetail {
  const ItemDetail({
    required this.item,
    this.tagline,
    this.ratingRtCritic,
    this.ratingRtAudience,
    this.userRating,
    this.communityRating,
    this.cast = const [],
    this.crew = const [],
    this.studios = const [],
    this.networks = const [],
    this.releaseDate,
    this.firstAirDate,
    this.lastAirDate,
    this.showStatus,
    this.seasonCount,
    this.episodeCount,
    this.seriesId,
    this.seriesTitle,
    this.seasonNumber,
    this.episodeNumber,
    this.userData,
    this.versions = const [],
    this.extras = const [],
    this.videos = const [],
    this.themes,
  });

  final CatalogItem item;
  final String? tagline;
  final int? ratingRtCritic;
  final int? ratingRtAudience;
  /// The acting profile's 1–5 star rating; absent when unrated.
  final int? userRating;
  final CommunityRating? communityRating;
  final List<CastMember> cast;
  final List<CrewMember> crew;
  final List<String> studios;
  final List<String> networks;
  final String? releaseDate;
  final String? firstAirDate;
  final String? lastAirDate;
  final String? showStatus;
  final int? seasonCount;
  final int? episodeCount;
  final String? seriesId;
  final String? seriesTitle;
  final int? seasonNumber;
  final int? episodeNumber;
  final WatchUserData? userData;
  final List<ItemVersion> versions;
  final List<ItemExtra> extras;

  /// Provider trailers and clips, in the server's order (trailers and
  /// official uploads first).
  final List<ItemVideo> videos;

  /// The local theme music this page plays, when the profile turned it on:
  /// the title's own, or (for a season or episode) its series'.
  final ThemeSongSet? themes;

  factory ItemDetail.fromJson(Map<String, dynamic> json) => ItemDetail(
    item: catalogItemFromJson(json),
    tagline: json['tagline'] as String?,
    ratingRtCritic: (json['rating_rt_critic'] as num?)?.toInt(),
    ratingRtAudience: (json['rating_rt_audience'] as num?)?.toInt(),
    userRating: (json['user_rating'] as num?)?.toInt(),
    communityRating: json['community_rating'] != null
        ? CommunityRating.fromJson(json['community_rating'] as Map<String, dynamic>)
        : null,
    cast: (json['cast'] as List<dynamic>? ?? []).map((j) => CastMember.fromJson(j as Map<String, dynamic>)).toList(),
    crew: (json['crew'] as List<dynamic>? ?? []).map((j) => CrewMember.fromJson(j as Map<String, dynamic>)).toList(),
    studios: (json['studios'] as List<dynamic>?)?.cast<String>() ?? const [],
    networks: (json['networks'] as List<dynamic>?)?.cast<String>() ?? const [],
    releaseDate: json['release_date'] as String?,
    firstAirDate: json['first_air_date'] as String?,
    lastAirDate: json['last_air_date'] as String?,
    showStatus: json['show_status'] as String?,
    seasonCount: json['season_count'] as int?,
    episodeCount: json['episode_count'] as int?,
    seriesId: json['series_id'] as String?,
    seriesTitle: json['series_title'] as String?,
    seasonNumber: json['season_number'] as int?,
    episodeNumber: json['episode_number'] as int?,
    userData: json['user_data'] != null ? WatchUserData.fromJson(json['user_data'] as Map<String, dynamic>) : null,
    versions: (json['versions'] as List<dynamic>? ?? []).map((j) => ItemVersion.fromJson(j as Map<String, dynamic>)).toList(),
    extras: (json['extras'] as List<dynamic>? ?? []).map((j) => ItemExtra.fromJson(j as Map<String, dynamic>)).toList(),
    videos: (json['videos'] as List<dynamic>? ?? []).map((j) => ItemVideo.fromJson(j as Map<String, dynamic>)).toList(),
    themes: ThemeSongSet.fromJson(json['themes']),
  );
}

/// Mirrors `fetchItemDetail`. Response caching isn't ported.
Future<ItemDetail> fetchItemDetail(ApiClient client, PrairieSession session, String contentId) async {
  final json = await client.request<Map<String, dynamic>>(
    _sessionOptions(session),
    '/api/v2/catalog/items/${Uri.encodeComponent(contentId)}',
  );
  return ItemDetail.fromJson(json);
}

/// Mirrors `SeasonSummary` from src/api/catalog.ts.
class SeasonSummary {
  const SeasonSummary({
    this.contentId,
    required this.seasonNumber,
    this.episodeCount,
    this.title,
    this.posterUrl,
    this.isSpecials = false,
  });
  final String? contentId;
  final int seasonNumber;
  final int? episodeCount;
  final String? title;
  final String? posterUrl;
  final bool isSpecials;

  factory SeasonSummary.fromJson(Map<String, dynamic> json) => SeasonSummary(
    contentId: json['content_id'] as String?,
    seasonNumber: json['season_number'] as int,
    episodeCount: json['episode_count'] as int?,
    title: json['title'] as String?,
    posterUrl: json['poster_url'] as String?,
    isSpecials: json['is_specials'] == true || json['season_number'] == 0,
  );
}

/// Mirrors `EpisodeSummary` from src/api/catalog.ts.
class EpisodeSummary {
  const EpisodeSummary({
    required this.contentId,
    required this.title,
    this.seasonNumber,
    this.episodeNumber,
    this.overview,
    this.posterUrl,
    this.stillUrl,
    this.runtime,
    this.airDate,
    this.userData,
    this.playable = true,
  });

  final String contentId;
  final String title;
  final int? seasonNumber;
  final int? episodeNumber;
  final String? overview;
  final String? posterUrl;
  final String? stillUrl;
  final int? runtime;

  /// `YYYY-MM-DD`.
  final String? airDate;
  final WatchUserData? userData;

  /// Has at least one file the server could read. Episode navigation and
  /// autoplay skip the rest, like web/Android.
  final bool playable;

  factory EpisodeSummary.fromJson(Map<String, dynamic> json) => EpisodeSummary(
    contentId: json['content_id'] as String,
    title: json['title'] as String,
    seasonNumber: json['season_number'] as int?,
    episodeNumber: json['episode_number'] as int?,
    overview: json['overview'] as String?,
    posterUrl: json['poster_url'] as String?,
    stillUrl: json['still_url'] as String?,
    runtime: json['runtime'] as int?,
    airDate: json['air_date'] as String?,
    userData: json['user_data'] != null ? WatchUserData.fromJson(json['user_data'] as Map<String, dynamic>) : null,
    playable: (json['files'] as List<dynamic>? ?? const []).any((f) => f is Map && f['unreadable'] != true),
  );
}

/// v2 `listSeriesSeasons`.
Future<List<SeasonSummary>> fetchSeasons(ApiClient client, PrairieSession session, String seriesId) async {
  final data = await client.request<dynamic>(
    _sessionOptions(session),
    '/api/v2/catalog/series/${Uri.encodeComponent(seriesId)}/seasons',
  );
  final list = data is List ? data : (data as Map<String, dynamic>)['items'] as List<dynamic>? ?? [];
  return list.map((j) => SeasonSummary.fromJson(j as Map<String, dynamic>)).toList();
}

/// v2 `listSeasonEpisodes`.
Future<List<EpisodeSummary>> fetchEpisodes(
  ApiClient client,
  PrairieSession session,
  String seriesId,
  int seasonNumber,
) async {
  final data = await client.request<dynamic>(
    _sessionOptions(session),
    '/api/v2/catalog/series/${Uri.encodeComponent(seriesId)}/seasons/$seasonNumber/episodes',
  );
  final list = data is List ? data : (data as Map<String, dynamic>)['items'] as List<dynamic>? ?? [];
  return list.map((j) => EpisodeSummary.fromJson(j as Map<String, dynamic>)).toList();
}

/// The playable episodes around [currentSeason] — the previous and next
/// regular seasons plus the current one — for the player's prev/next and
/// autoplay. Bounded to three season reads rather than the whole series;
/// a specials season only navigates within itself.
Future<SeriesContext> loadSeriesContext(
  ApiClient client,
  PrairieSession session, {
  required String seriesId,
  String? seriesTitle,
  required int currentSeason,
}) async {
  final seasons = await fetchSeasons(client, session, seriesId);
  final current = seasons.where((s) => s.seasonNumber == currentSeason).firstOrNull;
  final numbers = <int>{currentSeason};
  if (current == null || !current.isSpecials) {
    final regular = seasons.where((s) => !s.isSpecials).map((s) => s.seasonNumber).toList()..sort();
    final before = regular.where((n) => n < currentSeason);
    final after = regular.where((n) => n > currentSeason);
    if (before.isNotEmpty) numbers.add(before.last);
    if (after.isNotEmpty) numbers.add(after.first);
  }
  final lists = await Future.wait(
    numbers.map((n) => fetchEpisodes(client, session, seriesId, n).catchError((Object _) => <EpisodeSummary>[])),
  );
  final episodes = [
    for (final list in lists)
      for (final e in list)
        if (e.playable && e.seasonNumber != null && e.episodeNumber != null)
          EpisodeRef(contentId: e.contentId, title: e.title, seasonNumber: e.seasonNumber!, episodeNumber: e.episodeNumber!),
  ]..sort((a, b) => a.seasonNumber != b.seasonNumber ? a.seasonNumber - b.seasonNumber : a.episodeNumber - b.episodeNumber);
  return SeriesContext(seriesId: seriesId, seriesTitle: seriesTitle, episodes: episodes);
}

/// One local theme song (v2 `ThemeSong`).
class ThemeSong {
  const ThemeSong({required this.id, required this.title, this.container = '', this.durationSeconds = 0});

  final String id;
  final String title;
  final String container;
  final int durationSeconds;
}

/// A page's theme songs and the title that owns them (v2 `ThemeSongSet`).
/// A series' seasons and episodes share its set, so the owner is what keeps
/// music playing from page to page.
class ThemeSongSet {
  const ThemeSongSet({required this.ownerId, required this.items});

  final String ownerId;
  final List<ThemeSong> items;

  /// Null when [json] is absent, names no owner, or lists no songs.
  static ThemeSongSet? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final owner = '${json['owner_id'] ?? ''}';
    final items = [
      for (final song in json['items'] as List<dynamic>? ?? const [])
        if (song is Map<String, dynamic> && '${song['id'] ?? ''}'.isNotEmpty)
          ThemeSong(
            id: '${song['id']}',
            title: song['title'] as String? ?? '',
            container: song['container'] as String? ?? '',
            durationSeconds: (song['duration_seconds'] as num?)?.toInt() ?? 0,
          ),
    ];
    if (owner.isEmpty || items.isEmpty) return null;
    return ThemeSongSet(ownerId: owner, items: items);
  }
}
