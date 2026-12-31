// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/prairie_theme.dart';

/// Branded loading state: the Prairie icon with its play mark rising over the
/// hills like the sun, matching the web app's art and timing. Used everywhere
/// the app would otherwise show a bare `CircularProgressIndicator` for a
/// full-screen or full-section wait (small inline spinners — e.g. a
/// "Signing in…" button icon — stay plain; there's no room for the icon at
/// that size).
///
/// It fades in after a short delay, so a fast load never flashes it. With
/// animations disabled it is a still icon above the word "Loading".
class PrairieLoadingIndicator extends StatefulWidget {
  const PrairieLoadingIndicator({super.key, this.size = 108});

  final double size;

  @override
  State<PrairieLoadingIndicator> createState() => _PrairieLoadingIndicatorState();
}

class _PrairieLoadingIndicatorState extends State<PrairieLoadingIndicator> with SingleTickerProviderStateMixin {
  /// The sun is up: the icon as it looks everywhere else.
  static const double _atRest = 0.5;

  late final AnimationController _sunrise = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_still) {
      _sunrise.value = _atRest;
    } else if (!_sunrise.isAnimating) {
      _sunrise.repeat();
    }
  }

  @override
  void dispose() {
    _sunrise.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = RepaintBoundary(
      child: CustomPaint(size: Size.square(widget.size), painter: _RisingSunPainter(_sunrise)),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 480),
      curve: const Interval(0.375, 1, curve: Curves.easeOut),
      builder: (context, opacity, child) => Opacity(opacity: opacity, child: child),
      child: _still
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(height: 12),
                const Text('Loading', style: TextStyle(color: PrairieColors.muted, fontSize: 16)),
              ],
            )
          : Semantics(label: 'Loading', child: icon),
    );
  }
}

/// Draws the icon on a 1024-unit square, at a point through one sunrise.
class _RisingSunPainter extends CustomPainter {
  _RisingSunPainter(this.progress) : super(repaint: progress);

  final Animation<double> progress;

  static const double _artSize = 1024;
  static const double _sunDrop = 270;
  static const double _fadeStart = 0.78;
  static const Cubic _easing = Cubic(0.22, 1, 0.36, 1);
  static const Rect _field = Rect.fromLTWH(0, 0, _artSize, _artSize);

  static final RRect _tile = RRect.fromRectAndRadius(_field, const Radius.circular(_artSize * 0.2));

  static final Paint _sky = Paint()
    ..shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xFF9FC6E3), Color(0xFFB5C7CF), Color(0xFFD8C09A), Color(0xFFF4B058), Color(0xFFFFA420)],
      stops: [0, 0.2, 0.36, 0.5, 0.66],
    ).createShader(_field);

  static final Paint _hillsPaint = Paint()..color = const Color(0xFF0A605D);

  static final Path _play = Path()
    ..moveTo(430, 448)
    ..arcToPoint(const Offset(458, 433), radius: const Radius.circular(18))
    ..lineTo(606, 536)
    ..arcToPoint(const Offset(606, 568), radius: const Radius.circular(19))
    ..lineTo(458, 671)
    ..arcToPoint(const Offset(430, 656), radius: const Radius.circular(18))
    ..close();

  static final Path _hills = Path()
    ..moveTo(0, 686)
    ..cubicTo(110, 645, 210, 619, 308, 619)
    ..cubicTo(380, 619, 435, 636, 486, 650)
    ..cubicTo(600, 636, 650, 662, 758, 707)
    ..cubicTo(860, 680, 910, 690, 1024, 727)
    ..lineTo(1024, 1024)
    ..lineTo(0, 1024)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value;
    final risen = _easing.transform((t / _PrairieLoadingIndicatorState._atRest).clamp(0.0, 1.0));
    final faded = _easing.transform(((t - _fadeStart) / (1 - _fadeStart)).clamp(0.0, 1.0));

    canvas
      ..save()
      ..scale(size.width / _artSize)
      ..clipRRect(_tile)
      ..drawRect(_field, _sky)
      ..save()
      ..translate(0, _sunDrop * (1 - risen))
      ..drawPath(_play, Paint()..color = Colors.white.withValues(alpha: 0.72 * (1 - faded)))
      ..restore()
      ..drawPath(_hills, _hillsPaint)
      ..restore();
  }

  @override
  bool shouldRepaint(_RisingSunPainter oldDelegate) => oldDelegate.progress != progress;
}
