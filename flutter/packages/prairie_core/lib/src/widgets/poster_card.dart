// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:prairie_core/prairie_core.dart';

/// Shared poster card used by Home rails, Library/Collection grids, and
/// Search results. Mirrors `.poster-card` from styles.css: a bordered,
/// translucent card (not a bare image) with a 2:3 art area, watched
/// checkmark, favorite heart, in-progress bar, and the shared card focus
/// (white outline, lift, drop shadow) rather than Material's default ripple.
class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.posterUrl,
    required this.serverUrl,
    required this.onTap,
    this.watched = false,
    this.favorite = false,
    this.progress,
    this.autofocus = false,
    this.focusNode,
    this.badges = const [],
  });

  final String title;
  final String? subtitle;
  final String? posterUrl;
  final String serverUrl;
  final VoidCallback onTap;
  final bool watched;
  final bool favorite;
  final double? progress;
  final bool autofocus;
  final FocusNode? focusNode;

  /// Short labels pinned to the art's top-left corner, such as a calendar
  /// card's PREMIERE.
  final List<String> badges;

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 140,
      child: InkWell(
        onTap: widget.onTap,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        onFocusChange: (value) {
          setState(() => _focused = value);
          if (value) centerOnPage(context);
        },
        borderRadius: BorderRadius.circular(16),
        focusColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: AnimatedScale(
          scale: _focused ? prairieCardFocusScale : 1.0,
          duration: prairieCardFocusDuration,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: PrairieColors.bgSoft.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(16),
              border: prairieCardBorder(focused: _focused),
              boxShadow: _focused ? prairieCardFocusShadow : null,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AspectRatio(
                    aspectRatio: 2 / 3,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        widget.posterUrl != null
                            ? Builder(
                                builder: (context) {
                                  final dpr = MediaQuery.devicePixelRatioOf(context);
                                  final resolved = resolveAssetUrl(widget.serverUrl, widget.posterUrl!);
                                  return Image.network(
                                    artworkSized(resolved, posterArtworkWidth),
                                    fit: BoxFit.cover,
                                    cacheWidth: (140 * dpr).round(),
                                    cacheHeight: (210 * dpr).round(),
                                    errorBuilder: (_, _, _) => const PosterFallback(),
                                  );
                                },
                              )
                            : const PosterFallback(),
                        if (widget.badges.isNotEmpty)
                          Positioned(
                            top: 6,
                            left: 6,
                            right: 34,
                            child: Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              children: [for (final label in widget.badges) _LabelBadge(label: label)],
                            ),
                          ),
                        if (widget.watched)
                          const Positioned(top: 6, right: 6, child: _Badge(icon: Icons.check, tooltip: 'Watched')),
                        if (widget.favorite)
                          Positioned(top: 6, right: widget.watched ? 34 : 6, child: const _Badge(icon: Icons.favorite, tooltip: 'Favorite')),
                        if (widget.progress != null && widget.progress! > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: widget.progress,
                              minHeight: 4,
                              backgroundColor: Colors.black45,
                              valueColor: const AlwaysStoppedAnimation(PrairieColors.amber),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(13, 11, 13, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: PrairieColors.ink, fontSize: 14, fontWeight: FontWeight.w600, height: 1.3),
                        ),
                        if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              widget.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: PrairieColors.muted, fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.tooltip});

  final IconData icon;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: DecoratedBox(
        decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
        child: Padding(padding: const EdgeInsets.all(4), child: Icon(icon, size: 14, color: PrairieColors.amber)),
      ),
    );
  }
}

class _LabelBadge extends StatelessWidget {
  const _LabelBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: PrairieColors.amber, borderRadius: BorderRadius.circular(6)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          style: const TextStyle(color: PrairieColors.bg, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.6),
        ),
      ),
    );
  }
}

class PosterFallback extends StatelessWidget {
  const PosterFallback({super.key});

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(color: PrairieColors.bgSoft, child: Center(child: Icon(Icons.movie_outlined, color: PrairieColors.muted)));
  }
}

/// The spacing every poster grid shares.
const posterGridPadding = EdgeInsets.fromLTRB(28, 28, 28, 32);
const posterGridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
  maxCrossAxisExtent: 160,
  // The poster at its widest, a two-line title and the subtitle.
  mainAxisExtent: 324,
  crossAxisSpacing: 16,
  mainAxisSpacing: 20,
);

/// A responsive poster grid (Libraries/Collections/Search results). Mirrors
/// PosterGrid.tsx's CSS grid layout.
class PosterGrid extends StatefulWidget {
  const PosterGrid({
    super.key,
    required this.items,
    required this.serverUrl,
    required this.onOpen,
    this.restoreContentId,
    this.header,
    this.footer,
    this.autofocusFirst = true,
    this.controller,
  });

  final List<CatalogItem> items;
  final String serverUrl;
  final void Function(CatalogItem item) onOpen;

  /// When set, focus the matching card after the first frame (returning from
  /// item details) instead of always autofocusing index 0.
  final String? restoreContentId;

  /// Scrolls above the grid with it, such as Search's Box sets row or a box
  /// set page's overview.
  final Widget? header;

  /// Scrolls below the grid with it, such as Search's "Available to
  /// request" row.
  final Widget? footer;

  /// Focus the first card when there's no card to restore. Off when the
  /// [header] holds the page's first action, such as a box set's Play.
  final bool autofocusFirst;

  final ScrollController? controller;

  @override
  State<PosterGrid> createState() => _PosterGridState();
}

class _PosterGridState extends State<PosterGrid> {
  final _restoreFocus = FocusNode(debugLabel: 'poster-grid-restore');
  bool _restoreApplied = false;

  @override
  void dispose() {
    _restoreFocus.dispose();
    super.dispose();
  }

  void _applyRestoreFocus() {
    if (_restoreApplied) return;
    _restoreApplied = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _restoreFocus.requestFocus();
      final ctx = _restoreFocus.context;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final restoreId = widget.restoreContentId;
    final restoreIndex = restoreId == null ? -1 : widget.items.indexWhere((item) => item.contentId == restoreId);
    if (restoreIndex >= 0) _applyRestoreFocus();

    Widget card(BuildContext context, int index) {
      final item = widget.items[index];
      final isRestore = index == restoreIndex;
      return PosterCard(
        title: item.title,
        subtitle: item.subtitle,
        posterUrl: item.posterUrl,
        serverUrl: widget.serverUrl,
        watched: item.userState?.played ?? false,
        favorite: item.userState?.isFavorite ?? false,
        progress: item.progress,
        autofocus: isRestore || (restoreIndex < 0 && index == 0 && widget.autofocusFirst),
        focusNode: isRestore ? _restoreFocus : null,
        onTap: () => widget.onOpen(item),
      );
    }

    final header = widget.header;
    final footer = widget.footer;
    if (header == null && footer == null) {
      return GridView.builder(
        controller: widget.controller,
        clipBehavior: Clip.none,
        padding: posterGridPadding,
        gridDelegate: posterGridDelegate,
        itemCount: widget.items.length,
        itemBuilder: card,
      );
    }
    return CustomScrollView(
      controller: widget.controller,
      clipBehavior: Clip.none,
      slivers: [
        if (header != null) SliverToBoxAdapter(child: header),
        SliverPadding(
          padding: posterGridPadding,
          sliver: SliverGrid.builder(gridDelegate: posterGridDelegate, itemCount: widget.items.length, itemBuilder: card),
        ),
        if (footer != null) SliverToBoxAdapter(child: footer),
      ],
    );
  }
}
