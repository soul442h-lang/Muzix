import 'dart:math' as math;
import 'package:flutter/material.dart';

class MuzixIntroScreen extends StatefulWidget {
  final Widget nextScreen;
  const MuzixIntroScreen({super.key, required this.nextScreen});

  @override
  State<MuzixIntroScreen> createState() => _MuzixIntroScreenState();
}

class _MuzixIntroScreenState extends State<MuzixIntroScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _drawProgress;
  late Animation<double> _scaleAnimation;
  late Animation<double> _glowOpacity;
  late Animation<double> _textOpacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2900),
    );

    // 1. Stroke & watercolor bloom reveal (0% -> 45%)
    _drawProgress = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.45, curve: Curves.easeOutCubic),
    );

    // 2. Netflix-style dramatic zoom punch (45% -> 100%)
    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 0.78, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOutQuart)),
        weight: 45,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 1.08)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 30,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.08, end: 4.5)
            .chain(CurveTween(curve: Curves.easeInExpo)),
        weight: 25,
      ),
    ]).animate(_controller);

    // 3. Glow & light sweep
    _glowOpacity = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 0.9), weight: 50),
      TweenSequenceItem(tween: Tween(begin: 0.9, end: 0.0), weight: 50),
    ]).animate(_controller);

    // 4. "MUZIX" title fade in/out
    _textOpacity = TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween(0.0), weight: 25),
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 25),
      TweenSequenceItem(tween: ConstantTween(1.0), weight: 25),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 25),
    ]).animate(_controller);

    _controller.forward().then((_) {
      if (mounted) {
        Navigator.of(context).pushReplacement(
          PageRouteBuilder(
            transitionDuration: const Duration(milliseconds: 450),
            pageBuilder: (_, __, ___) => widget.nextScreen,
            transitionsBuilder: (_, anim, __, child) =>
                FadeTransition(opacity: anim, child: child),
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return Center(
            child: Transform.scale(
              scale: _scaleAnimation.value,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 220,
                    height: 220,
                    child: CustomPaint(
                      painter: _WatercolorClefPainter(
                        progress: _drawProgress.value,
                        glow: _glowOpacity.value,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Opacity(
                    opacity: _textOpacity.value,
                    child: ShaderMask(
                      shaderCallback: (bounds) => const LinearGradient(
                        colors: [
                          Color(0xFF2196F3),
                          Color(0xFFE50914),
                          Color(0xFFFF9800),
                        ],
                      ).createShader(bounds),
                      child: const Text(
                        'M U Z I X',
                        style: TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 8,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _WatercolorClefPainter extends CustomPainter {
  final double progress;
  final double glow;

  _WatercolorClefPainter({required this.progress, required this.glow});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;

    // Soft watercolor aura blobs (blue, crimson red, warm amber)
    if (glow > 0.01) {
      final blueBlob = Paint()
        ..color = const Color(0xFF1E88E5).withValues(alpha: 0.32 * glow)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 28);
      final redBlob = Paint()
        ..color = const Color(0xFFE50914).withValues(alpha: 0.36 * glow)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 28);
      final goldBlob = Paint()
        ..color = const Color(0xFFFFA000).withValues(alpha: 0.28 * glow)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 24);

      canvas.drawCircle(Offset(cx - 24, cy - 30), 48, blueBlob);
      canvas.drawCircle(Offset(cx + 22, cy + 18), 52, redBlob);
      canvas.drawCircle(Offset(cx - 32, cy + 12), 40, goldBlob);
    }

    // Flowing musical staff lines
    final staffPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.22 * progress)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;

    for (int i = -1; i <= 1; i++) {
      final staffPath = Path();
      final yOffset = i * 9.0;
      staffPath.moveTo(16, cy + 12 + yOffset);
      staffPath.quadraticBezierTo(
        cx,
        cy - 18 + yOffset,
        size.width - 16,
        cy + 6 + yOffset,
      );
      canvas.drawPath(staffPath, staffPaint);
    }

    // Treble Clef Vector Path matching reference artwork
    final clefPath = Path();
    clefPath.moveTo(cx - 6, cy + 68);
    clefPath.cubicTo(
      cx - 28, cy + 72,
      cx - 30, cy + 44,
      cx - 10, cy + 44,
    );
    clefPath.cubicTo(
      cx + 8, cy + 44,
      cx + 12, cy + 78,
      cx - 8, cy + 84,
    );
    clefPath.cubicTo(
      cx + 18, cy + 86,
      cx + 24, cy + 52,
      cx + 6, cy - 35,
    );
    clefPath.cubicTo(
      cx - 2, cy - 72,
      cx - 14, cy - 84,
      cx - 4, cy - 92,
    );
    clefPath.cubicTo(
      cx + 12, cy - 76,
      cx + 18, cy - 46,
      cx - 16, cy - 18,
    );
    clefPath.cubicTo(
      cx - 46, cy + 6,
      cx - 44, cy + 46,
      cx - 2, cy + 48,
    );
    clefPath.cubicTo(
      cx + 34, cy + 50,
      cx + 38, cy + 8,
      cx + 8, cy + 4,
    );
    clefPath.cubicTo(
      cx - 14, cy + 2,
      cx - 18, cy + 24,
      cx - 4, cy + 30,
    );

    // Animate path drawing
    final metrics = clefPath.computeMetrics();
    final animatedClef = Path();
    for (final metric in metrics) {
      animatedClef.addPath(
        metric.extractPath(0, metric.length * progress),
        Offset.zero,
      );
    }

    // Blue-to-Crimson-to-Amber watercolor gradient stroke
    final rect = Rect.fromLTWH(0, 0, size.width, size.height);
    final clefPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFF2979FF),
          Color(0xFF8E24AA),
          Color(0xFFE50914),
          Color(0xFFFF6D00),
        ],
      ).createShader(rect)
      ..strokeWidth = 8.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    // White inner highlight for glossy 3D ribbon feel
    final highlightPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.45 * progress)
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    canvas.drawPath(animatedClef, clefPaint);
    canvas.drawPath(animatedClef, highlightPaint);

    // Floating musical notes
    if (progress > 0.4) {
      final noteAlpha = ((progress - 0.4) / 0.6).clamp(0.0, 1.0);
      _drawNote(canvas, Offset(cx - 34, cy - 58), const Color(0xFFE50914), noteAlpha);
      _drawNote(canvas, Offset(cx + 46, cy - 12), const Color(0xFF2979FF), noteAlpha);
      _drawNote(canvas, Offset(cx + 68, cy - 22), const Color(0xFFFF9100), noteAlpha);
      _drawNote(canvas, Offset(cx - 58, cy + 28), const Color(0xFF2979FF), noteAlpha);
    }
  }

  void _drawNote(Canvas canvas, Offset pos, Color color, double alpha) {
    final p = Paint()..color = color.withValues(alpha: alpha);
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    canvas.rotate(-0.3);
    canvas.drawOval(const Rect.fromLTWH(-6, -4, 11, 8), p);
    canvas.restore();
    canvas.drawLine(
      Offset(pos.dx + 4, pos.dy - 2),
      Offset(pos.dx + 4, pos.dy - 24),
      p..strokeWidth = 2.2,
    );
  }

  @override
  bool shouldRepaint(covariant _WatercolorClefPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.glow != glow;
}
