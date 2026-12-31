// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prairie_core/prairie_core.dart';

/// Builds a whole row, so the card Back returns to exists to take the focus.
const _restoreCacheExtent = 100000.0;

/// Mirrors SearchScreen.tsx.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.route = const SearchRoute()});

  final SearchRoute route;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _controller = TextEditingController();
  final _fieldFocus = FocusNode();
  final _entryFocus = FocusNode();
  String _submitted = '';
  List<CatalogItem> _items = [];

  /// How many titles the server has sent: where the next page starts.
  int _read = 0;
  bool _hasMore = false;
  String? _snapshot;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;

  /// Box sets matching the query, listed above the titles.
  List<BoxSet> _boxSets = [];

  /// Titles the library lacks that the viewer can request, listed below
  /// the titles under "Available to request".
  List<RequestTitle> _requestable = [];

  /// Bumped per search so a slow answer to an older query is dropped.
  int _generation = 0;

  /// On the box set or request card that Back returns to. The grid holds the
  /// focus of its own cards.
  final _restoreFocus = FocusNode(debugLabel: 'search-restore');
  var _scroll = ScrollController();
  String? _restoreContentId;
  String? _restoreBoxSetId;
  String? _restoreRequestKey;

  /// Whether Back returned to a card that's still among the results, which
  /// takes the focus the keyboard button has otherwise.
  bool get _restoring => _restoreContentId != null || _restoreBoxSetId != null || _restoreRequestKey != null;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    final results = widget.route.results;
    if (results != null) _restore(results);
  }

  void _restore(SearchResults results) {
    _controller.text = results.query;
    _submitted = results.query;
    _items = results.items;
    _read = results.read;
    _hasMore = results.hasMore;
    _snapshot = results.snapshot;
    _boxSets = results.boxSets;
    _requestable = results.requestable;
    _scroll.dispose();
    _scroll = ScrollController(initialScrollOffset: results.scrollOffset);

    final route = widget.route;
    if (_items.any((item) => item.contentId == route.restoreContentId)) {
      _restoreContentId = route.restoreContentId;
    } else if (_boxSets.any((boxSet) => boxSet.id == route.restoreBoxSetId)) {
      _restoreBoxSetId = route.restoreBoxSetId;
    } else if (_requestable.any((title) => title.key == route.restoreRequestKey)) {
      _restoreRequestKey = route.restoreRequestKey;
    }
    if (_restoreBoxSetId != null || _restoreRequestKey != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _restoreFocus.requestFocus();
      });
    }
    // The viewer may have left before these arrived, or just requested one of
    // the titles. The rows already here stay up until the answers come.
    _searchBoxSets(_submitted, _generation);
    _searchRequestable(_submitted, _generation);
  }

  /// Where Back from one of the results leads: this search, as it is now.
  SearchRoute _backRoute({String? contentId, String? boxSetId, String? requestKey}) => SearchRoute(
    results: SearchResults(
      query: _submitted,
      items: _items,
      read: _read,
      hasMore: _hasMore,
      snapshot: _snapshot,
      boxSets: _boxSets,
      requestable: _requestable,
      scrollOffset: _scroll.hasClients ? _scroll.offset : 0,
    ),
    restoreContentId: contentId,
    restoreBoxSetId: boxSetId,
    restoreRequestKey: requestKey,
  );

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _controller.dispose();
    _fieldFocus.dispose();
    _entryFocus.dispose();
    _restoreFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Same rationale as ConnectScreen's handler: a focused `TextField`
  /// swallows arrow keys for cursor movement, so escaping it (down into the
  /// results grid) needs geometry-based directional focus driven explicitly.
  bool _handleHardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || !identical(focused, _fieldFocus)) return false;
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };
    if (direction == null) return false;
    return focused.focusInDirection(direction);
  }

  Future<void> _submit() async {
    final q = _controller.text.trim();
    final generation = ++_generation;
    // The new results start at the top, not where Back left the old ones.
    final oldScroll = _scroll;
    WidgetsBinding.instance.addPostFrameCallback((_) => oldScroll.dispose());
    setState(() {
      _scroll = ScrollController();
      _restoreContentId = null;
      _restoreBoxSetId = null;
      _restoreRequestKey = null;
      _submitted = q;
      _boxSets = [];
      _requestable = [];
    });
    if (q.isEmpty) {
      setState(() {
        _items = [];
        _hasMore = false;
        _snapshot = null;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    // Box sets only add to the titles, so a slow answer never holds them up.
    _searchBoxSets(q, generation);
    _searchRequestable(q, generation);
    try {
      final session = ref.read(sessionProvider)!;
      final page = await fetchCatalog(ref.read(apiClientProvider), session, CatalogQuery(q: q, offset: 0, limit: 48));
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = page.items;
        _read = page.read;
        _hasMore = page.hasMore ?? false;
        _snapshot = page.snapshot;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is ApiError ? e.message : 'Search failed');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _searchBoxSets(String q, int generation) async {
    try {
      final libraries = await ref.read(librariesProvider.future);
      if (!librariesHaveBoxSets(libraries)) return;
      final sets = await searchBoxSets(ref.read(apiClientProvider), ref.read(sessionProvider)!, q);
      if (!mounted || generation != _generation) return;
      setState(() => _boxSets = sets);
    } catch (_) {
      // Optional: the titles still show.
    }
  }

  /// Android TV's request search: two characters at least, and only titles
  /// the library doesn't have (those are among the results already).
  Future<void> _searchRequestable(String q, int generation) async {
    if (q.length < 2) return;
    try {
      if (!await ref.read(requestsAvailableProvider.future)) return;
      final titles = await searchRequestTitles(ref.read(apiClientProvider), ref.read(sessionProvider)!, q);
      if (!mounted || generation != _generation) return;
      setState(() => _requestable = withoutLibraryTitles(titles));
    } catch (_) {
      // Optional: the library results still show.
    }
  }

  Widget _resultsFooter(String serverUrl) {
    if (_requestable.isEmpty) return const SizedBox.shrink();
    return MediaRow<RequestTitle>(
      title: 'Available to request',
      items: _requestable,
      cacheExtent: _restoreRequestKey == null ? null : _restoreCacheExtent,
      itemBuilder: (context, title, index) => RequestTitleCard(
        title: title,
        serverUrl: serverUrl,
        focusNode: title.key == _restoreRequestKey ? _restoreFocus : null,
        onTap: () => ref
            .read(routeProvider.notifier)
            .go(
              RequestTitleRoute(
                title: title,
                back: _backRoute(requestKey: title.key),
              ),
            ),
      ),
    );
  }

  /// Rows above the titles. Always a widget, even an empty one, so the grid
  /// keeps one scroll view (and its focus) when a row arrives late.
  Widget _resultsHeader(String serverUrl) {
    if (_boxSets.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: MediaRow<BoxSet>(
        title: 'Box sets',
        items: _boxSets,
        escapeUpFocusNode: _entryFocus,
        cacheExtent: _restoreBoxSetId == null ? null : _restoreCacheExtent,
        itemBuilder: (context, boxSet, index) => PosterCard(
          title: boxSet.title,
          subtitle: boxSet.cardCaption,
          posterUrl: boxSet.posterUrl,
          serverUrl: serverUrl,
          focusNode: boxSet.id == _restoreBoxSetId ? _restoreFocus : null,
          onTap: () => ref
              .read(routeProvider.notifier)
              .go(
                BoxSetRoute(
                  boxSet: boxSet,
                  back: _backRoute(boxSetId: boxSet.id),
                ),
              ),
        ),
      ),
    );
  }

  Future<void> _loadMore() async {
    if (_submitted.isEmpty) return;
    setState(() => _loadingMore = true);
    try {
      final session = ref.read(sessionProvider)!;
      final page = await fetchCatalog(
        ref.read(apiClientProvider),
        session,
        CatalogQuery(q: _submitted, offset: _read, limit: 48, snapshot: _snapshot),
      );
      if (!mounted) return;
      setState(() {
        _items = [..._items, ...page.items];
        _read += page.read;
        _hasMore = page.hasMore ?? false;
        if (page.snapshot != null) _snapshot = page.snapshot;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is ApiError ? e.message : 'Could not load more');
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider)!;
    return ShellScaffold(
      active: ShellTab.search,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _fieldFocus,
                    decoration: InputDecoration(
                      labelText: 'Query',
                      hintText: 'Title…',
                      // Default focus lands here (see below) rather than on
                      // the field itself, so opening this screen doesn't pop
                      // the on-screen keyboard until the viewer opts in.
                      suffixIcon: IconButton(
                        focusNode: _entryFocus,
                        autofocus: !_restoring,
                        icon: const Icon(Icons.keyboard),
                        tooltip: 'Enter search text',
                        onPressed: () => _fieldFocus.requestFocus(),
                      ),
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(onPressed: _submit, icon: const Icon(Icons.search), label: const Text('Search')),
              ],
            ),
          ),
          if (_error != null) Text(_error!, style: const TextStyle(color: PrairieColors.danger)),
          if (!_loading && _submitted.isNotEmpty && _items.isEmpty && _boxSets.isEmpty && _requestable.isEmpty)
            Text('No matches for "$_submitted".', style: const TextStyle(color: PrairieColors.muted)),
          Expanded(
            child: _loading
                ? const Center(child: PrairieLoadingIndicator())
                : PosterGrid(
                    items: _items,
                    serverUrl: session.serverUrl,
                    controller: _scroll,
                    restoreContentId: _restoreContentId,
                    autofocusFirst: _restoreBoxSetId == null && _restoreRequestKey == null,
                    header: _resultsHeader(session.serverUrl),
                    footer: _resultsFooter(session.serverUrl),
                    onOpen: (item) => ref.read(routeProvider.notifier).go(
                      DetailRoute(
                        contentId: item.contentId,
                        seed: item,
                        back: _backRoute(contentId: item.contentId),
                      ),
                    ),
                  ),
          ),
          if (_hasMore && !_loading)
            Padding(
              padding: const EdgeInsets.all(16),
              child: ElevatedButton.icon(
                onPressed: _loadingMore ? null : _loadMore,
                icon: const Icon(Icons.more_horiz),
                label: Text(_loadingMore ? 'Loading…' : 'Load more'),
              ),
            ),
        ],
      ),
    );
  }
}
