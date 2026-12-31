import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/prairie_theme.dart';

OverlayEntry? _current;

/// How long a notice stays up.
const noticeDuration = Duration(seconds: 4);

/// Tells the viewer how something they did went, in a card at the top of the
/// screen that goes away by itself. It takes no focus, so the remote keeps
/// working underneath, and it stays up when the app changes page. A second
/// notice replaces the first.
void showNotice(BuildContext context, String message, {IconData icon = Icons.info_outline}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  _remove(_current);
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _Notice(message: message, icon: icon, onDone: () => _remove(entry)),
  );
  _current = entry;
  overlay.insert(entry);
}

void _remove(OverlayEntry? entry) {
  // An entry that isn't current has been removed already.
  if (entry == null || !identical(entry, _current)) return;
  _current = null;
  entry.remove();
}

class _Notice extends StatefulWidget {
  const _Notice({required this.message, required this.icon, required this.onDone});

  final String message;
  final IconData icon;
  final VoidCallback onDone;

  @override
  State<_Notice> createState() => _NoticeState();
}

class _NoticeState extends State<_Notice> {
  late final Timer _timer = Timer(noticeDuration, widget.onDone);

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 48,
      left: 48,
      right: 48,
      child: IgnorePointer(
        child: ExcludeFocus(
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              builder: (_, shown, child) => Opacity(
                opacity: shown,
                child: Transform.translate(offset: Offset(0, -16 * (1 - shown)), child: child),
              ),
              child: Semantics(
                liveRegion: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 720),
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
                    decoration: BoxDecoration(
                      color: PrairieColors.bgElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: PrairieColors.amber.withValues(alpha: 0.45)),
                      boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 32, offset: Offset(0, 12))],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(widget.icon, color: PrairieColors.amber, size: 28),
                        const SizedBox(width: 16),
                        Flexible(
                          child: Text(widget.message, style: const TextStyle(color: PrairieColors.ink, fontSize: 18)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
