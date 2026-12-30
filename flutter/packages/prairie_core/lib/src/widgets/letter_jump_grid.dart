import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:prairie_core/prairie_core.dart';

/// Reads the titles from [offset] on. [snapshot] is an earlier read's.
typedef CatalogSlotsFetch = Future<CatalogSlots> Function(int offset, int limit, String? snapshot);

const _pageSize = 60;

/// A whole title-sorted library as one poster grid, with an A–Z rail to jump
/// around in it. Titles load as they come into view; until then their cards
/// are blank but can already be focused.
class LetterJumpGrid extends StatefulWidget {
  const LetterJumpGrid({
    super.key,
    required this.letters,
    required this.fetch,
    required this.serverUrl,
    required this.onOpen,
    this.restorePosition,
  });

  final CatalogLetterIndex letters;
  final CatalogSlotsFetch fetch;
  final String serverUrl;
  final void Function(CatalogItem item, int position) onOpen;

  /// The title to start on, when returning from its details.
  final int? restorePosition;

  @override
  State<LetterJumpGrid> createState() => _LetterJumpGridState();
}

class _LetterJumpGridState extends State<LetterJumpGrid> {
  /// The titles by position; null where this app hides one.
  final _titles = <int, CatalogItem?>{};
  final _pagesLoaded = <int>{};
  final _pagesLoading = <int>{};
  final _retryTimers = <Timer>{};
  int _failures = 0;
  String? _snapshot;

  final _railFocus = FocusNode(debugLabel: 'alphabet-rail');
  ScrollController? _scroll;
  double _width = 0;
  double _height = 0;

  /// The card to move focus to, and its node. Every jump gets a new node, as
  /// the last one may still be on a card.
  late int _target;
  FocusNode _targetFocus = FocusNode(debugLabel: 'letter-jump-target');

  /// The card that has, or last had, focus.
  late final ValueNotifier<int> _position;

  int get _total => widget.letters.total;

  int get _columns {
    const delegate = posterGridDelegate;
    return math.max(1, ((_width - posterGridPadding.horizontal) / (delegate.maxCrossAxisExtent + delegate.crossAxisSpacing)).ceil());
  }

  /// The scroll offset that has [position]'s row in the middle.
  double _offsetOf(int position) {
    final rowHeight = posterGridDelegate.mainAxisExtent!;
    final rowExtent = rowHeight + posterGridDelegate.mainAxisSpacing;
    final rows = (_total / _columns).ceil();
    final content = posterGridPadding.vertical + rows * rowExtent - posterGridDelegate.mainAxisSpacing;
    final centered = posterGridPadding.top + (position ~/ _columns) * rowExtent + rowHeight / 2 - _height / 2;
    return centered.clamp(0, math.max(0, content - _height)).toDouble();
  }

  @override
  void initState() {
    super.initState();
    _target = (widget.restorePosition ?? 0).clamp(0, _total - 1);
    _position = ValueNotifier(_target);
    // As with autofocus: a sort button that has focus keeps it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FocusScope.of(context).autofocus(_targetFocus);
    });
  }

  @override
  void dispose() {
    for (final timer in _retryTimers) {
      timer.cancel();
    }
    _railFocus.dispose();
    _targetFocus.dispose();
    _position.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  void _focusTarget() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _targetFocus.requestFocus();
  });

  void _jumpTo(int position) {
    final previous = _targetFocus;
    setState(() {
      _target = position.clamp(0, _total - 1);
      _targetFocus = FocusNode(debugLabel: 'letter-jump-target');
    });
    _position.value = _target;
    _scroll?.jumpTo(_offsetOf(_target));
    _focusTarget();
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  Future<void> _load(int page) async {
    if (_pagesLoaded.contains(page) || !_pagesLoading.add(page)) return;
    final offset = page * _pageSize;
    final snapshot = _snapshot;
    try {
      CatalogSlots slots;
      try {
        slots = await widget.fetch(offset, _pageSize, snapshot);
      } on ApiError {
        // The server may have dropped the snapshot: read without it.
        if (snapshot == null) rethrow;
        if (_snapshot == snapshot) _snapshot = null;
        slots = await widget.fetch(offset, _pageSize, null);
      }
      if (!mounted) return;
      _failures = 0;
      setState(() {
        _snapshot = slots.snapshot ?? _snapshot;
        _pagesLoaded.add(page);
        _pagesLoading.remove(page);
        for (var i = 0; i < _pageSize && offset + i < _total; i++) {
          _titles[offset + i] = i < slots.slots.length ? slots.slots[i] : null;
        }
      });
      _leaveHiddenTitle();
    } catch (_) {
      if (!mounted) return;
      // Rebuilding asks again for whichever pages are still in view.
      final delay = Duration(seconds: math.min(30, 2 << math.min(_failures++, 4)));
      late final Timer timer;
      timer = Timer(delay, () {
        _retryTimers.remove(timer);
        setState(() => _pagesLoading.remove(page));
      });
      _retryTimers.add(timer);
    }
  }

  bool _isHidden(int position) => _titles.containsKey(position) && _titles[position] == null;

  /// Moves on when the focused card turned out to be a title this app hides.
  void _leaveHiddenTitle() {
    final position = _position.value;
    if (!_isHidden(position) || _railFocus.hasFocus) return;
    for (var next = position + 1; next < _total; next++) {
      if (!_isHidden(next)) return _jumpTo(next);
    }
    for (var next = position - 1; next >= 0; next--) {
      if (!_isHidden(next)) return _jumpTo(next);
    }
  }

  Widget _card(BuildContext context, int position) {
    unawaited(_load(position ~/ _pageSize));
    if (_isHidden(position)) return const SizedBox.shrink();
    final item = _titles[position];
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused) _position.value = position;
      },
      // The same card before and after its title loads, so focus stays.
      child: PosterCard(
        title: item?.title ?? '',
        subtitle: item?.subtitle,
        posterUrl: item?.posterUrl,
        serverUrl: widget.serverUrl,
        watched: item?.userState?.played ?? false,
        favorite: item?.userState?.isFavorite ?? false,
        progress: item?.progress,
        focusNode: position == _target ? _targetFocus : null,
        onTap: () {
          if (item != null) widget.onOpen(item, position);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _width = constraints.maxWidth;
              _height = constraints.maxHeight;
              return GridView.builder(
                clipBehavior: Clip.none,
                controller: _scroll ??= ScrollController(initialScrollOffset: _offsetOf(_target)),
                padding: posterGridPadding,
                gridDelegate: posterGridDelegate,
                itemCount: _total,
                itemBuilder: _card,
              );
            },
          ),
        ),
        if (widget.letters.letters.length > 1)
          ValueListenableBuilder(
            valueListenable: _position,
            builder: (context, position, _) => AlphabetRail(
              letters: widget.letters.letters,
              current: widget.letters.letterAt(position),
              focusNode: _railFocus,
              onJump: (letter) => _jumpTo(letter.position),
            ),
          ),
      ],
    );
  }
}

/// The A–Z rail at a grid's right edge. The whole rail is one stop for focus:
/// Up and Down pick a letter, OK jumps to it. Letters without titles are
/// dimmed and passed over.
class AlphabetRail extends StatefulWidget {
  const AlphabetRail({super.key, required this.letters, required this.current, required this.focusNode, required this.onJump});

  final List<CatalogLetter> letters;

  /// The letter of the grid's focused title.
  final String? current;
  final FocusNode focusNode;
  final void Function(CatalogLetter letter) onJump;

  @override
  State<AlphabetRail> createState() => _AlphabetRailState();
}

class _AlphabetRailState extends State<AlphabetRail> {
  static final _alphabet = ['#', for (var i = 0; i < 26; i++) String.fromCharCode(65 + i)];

  bool _focused = false;

  /// The letter picked while the rail has focus.
  int _picked = 0;

  CatalogLetter? _entry(int index) {
    for (final letter in widget.letters) {
      if (letter.letter == _alphabet[index]) return letter;
    }
    return null;
  }

  void _onFocusChange(bool focused) => setState(() {
    _focused = focused;
    if (!focused) return;
    final current = _alphabet.indexOf(widget.current ?? '');
    _picked = current >= 0 && _entry(current) != null
        ? current
        : [for (var i = 0; i < _alphabet.length; i++) i].firstWhere((i) => _entry(i) != null, orElse: () => 0);
  });

  /// Picks the next letter with titles. False past the last one.
  bool _move(int step) {
    for (var i = _picked + step; i >= 0 && i < _alphabet.length; i += step) {
      if (_entry(i) == null) continue;
      setState(() => _picked = i);
      return true;
    }
    return false;
  }

  void _jump(int index) {
    if (_entry(index) case final letter?) widget.onJump(letter);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(1);
      return KeyEventResult.handled;
    }
    // Up past the first letter leaves the rail for the sort buttons.
    if (key == LogicalKeyboardKey.arrowUp) return _move(-1) ? KeyEventResult.handled : KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.gameButtonA) {
      if (event is KeyDownEvent) _jump(_picked);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: _onFocusChange,
      onKeyEvent: _onKey,
      child: Semantics(
        label: 'Jump to letter',
        value: _focused ? _alphabet[_picked] : current,
        child: Container(
          width: 44,
          margin: const EdgeInsets.fromLTRB(0, 12, 12, 12),
          decoration: BoxDecoration(
            color: _focused ? PrairieColors.bgElevated : PrairieColors.bgSoft.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              for (var i = 0; i < _alphabet.length; i++)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _jump(i),
                    child: _RailLetter(
                      letter: _alphabet[i],
                      enabled: _entry(i) != null,
                      picked: _focused && i == _picked,
                      current: _alphabet[i] == current,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailLetter extends StatelessWidget {
  const _RailLetter({required this.letter, required this.enabled, required this.picked, required this.current});

  final String letter;
  final bool enabled;
  final bool picked;
  final bool current;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 32,
      alignment: Alignment.center,
      decoration: picked ? BoxDecoration(color: PrairieColors.ink, borderRadius: BorderRadius.circular(8)) : null,
      child: FittedBox(
        child: Text(
          letter,
          style: TextStyle(
            fontSize: 14,
            fontWeight: picked || current ? FontWeight.w800 : FontWeight.w500,
            color: picked
                ? PrairieColors.bg
                : current
                ? PrairieColors.amber
                : PrairieColors.muted.withValues(alpha: enabled ? 1 : 0.35),
          ),
        ),
      ),
    );
  }
}
