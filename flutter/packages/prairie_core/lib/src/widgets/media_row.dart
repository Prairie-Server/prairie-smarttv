// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:prairie_core/prairie_core.dart';

/// Scrolls the page so [context]'s widget sits mid-screen. Focus alone scrolls a
/// widget only just into view, which cuts its outline off at the screen edge.
/// Does nothing inside a horizontal rail, where [MediaRow] centers the row.
void centerOnPage(BuildContext context) {
  // After the focus traversal's own jump, which would undo this.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null || axisDirectionToAxis(scrollable.axisDirection) == Axis.horizontal) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  });
}

/// A titled horizontal scroll rail of cards. Mirrors MediaRow.tsx.
class MediaRow<T> extends StatelessWidget {
  const MediaRow({
    super.key,
    required this.title,
    required this.items,
    required this.itemBuilder,
    this.variant = MediaRowVariant.poster,
    this.escapeUpFocusNode,
    this.cacheExtent,
    this.trailing,
    this.centerOnFocus = true,
  });

  final String title;
  final List<T> items;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final MediaRowVariant variant;
  /// Explicit fallback focus target for arrow-up when Flutter's geometric
  /// directional search can't find anything above this row (e.g. a rail
  /// sitting directly under a page hero) — the search is unreliable enough
  /// on real hardware that it can't be trusted as the only path back up.
  final FocusNode? escapeUpFocusNode;
  /// Off-screen extent to keep built; raise it so a card past the visible
  /// ones exists (and can take focus) before the rail is scrolled to it.
  final double? cacheExtent;

  /// A card after the items, such as a capped row's Explore all card.
  final Widget? trailing;

  /// Scrolls the page to center the whole row when focus enters it. Focus alone
  /// only scrolls the card into view, which can leave the title under the nav
  /// bar or the card's outline cut off at the screen edge.
  final bool centerOnFocus;

  void _onFocusChange(BuildContext context, bool hasFocus) {
    // The rail's own scroll position is below [context], so only the page moves.
    if (hasFocus && centerOnFocus) centerOnPage(context);
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    // Must fit card art + title/subtitle below — 240px clipped poster titles
    // (2:3 art alone is ~210px on a 140-wide card). Extra vertical padding
    // leaves room for the focused card's scale + amber ring without clipping.
    final height = variant == MediaRowVariant.landscape ? 284.0 : 308.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(title, style: const TextStyle(fontFamily: 'Fraunces', fontSize: 22, color: PrairieColors.ink)),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: height,
            // Arrow-up from a nested horizontal rail must leave the row for the
            // vertical page (detail hero / previous rail), not get trapped.
            child: Focus(
              canRequestFocus: false,
              onFocusChange: (hasFocus) => _onFocusChange(context, hasFocus),
              onKeyEvent: (node, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                if (event.logicalKey != LogicalKeyboardKey.arrowUp &&
                    event.logicalKey != LogicalKeyboardKey.arrowDown) {
                  return KeyEventResult.ignored;
                }
                final direction = event.logicalKey == LogicalKeyboardKey.arrowUp
                    ? TraversalDirection.up
                    : TraversalDirection.down;
                // Use the actually-focused card's rect, not this wrapper
                // node's (which spans the full row width) — the wrapper's
                // rect makes the geometric search unreliable, especially
                // for "up" out of the last row on the page.
                final focused = FocusManager.instance.primaryFocus;
                var handled = focused?.focusInDirection(direction) ?? false;
                if (!handled && direction == TraversalDirection.up && escapeUpFocusNode != null) {
                  escapeUpFocusNode!.requestFocus();
                  handled = true;
                }
                return handled ? KeyEventResult.handled : KeyEventResult.ignored;
              },
              child: ListView.separated(
                clipBehavior: Clip.none,
                // ponytail: webOS builds on Flutter 3.38, which lacks scrollCacheExtent;
                // switch once that SDK moves past 3.41.
                // ignore: deprecated_member_use
                cacheExtent: cacheExtent,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                scrollDirection: Axis.horizontal,
                itemCount: items.length + (trailing != null ? 1 : 0),
                separatorBuilder: (_, _) => const SizedBox(width: 16),
                itemBuilder: (context, index) =>
                    index < items.length ? itemBuilder(context, items[index], index) : trailing!,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum MediaRowVariant { poster, landscape }
