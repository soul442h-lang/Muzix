import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

class MuzixColors {
  static const Color cobaltBlue = Color(0xFF2979FF);
  static const Color crimsonRed = Color(0xFFE50914);
  static const Color warmAmber = Color(0xFFFF9100);
  static const Color royalPurple = Color(0xFF8E24AA);

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [cobaltBlue, crimsonRed, warmAmber],
  );

  static const LinearGradient pillGradient = LinearGradient(
    colors: [cobaltBlue, crimsonRed],
  );
}

/// Reusable looping treble clef drawing animation replacing standard circular spinners
class MuzixLoader extends StatefulWidget {
  final double size;
  final String? label;

  const MuzixLoader({super.key, this.size = 56, this.label});

  @override
  State<MuzixLoader> createState() => _MuzixLoaderState();
}

class _MuzixLoaderState extends State<MuzixLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = _controller.value;
              final drawProgress = t < 0.65
                  ? Curves.easeOutCubic.transform(t / 0.65)
                  : 1.0;
              final fadeOut = t >= 0.65
                  ? 1.0 - Curves.easeIn.transform((t - 0.65) / 0.35)
                  : 1.0;

              return Opacity(
                opacity: fadeOut.clamp(0.15, 1.0).toDouble(),
                child: SizedBox(
                  width: widget.size,
                  height: widget.size,
                  child: CustomPaint(
                    painter: WatercolorClefPainter(
                      progress: drawProgress,
                      glow: 0.75 * fadeOut,
                      compact: true,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (widget.label != null) ...[
          const SizedBox(height: 10),
          Text(
            widget.label!,
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
        ],
      ],
    );
  }
}

/// Beat-reactive animated frequency bars matching the icon colors
class MuzixBeatVisualizer extends StatefulWidget {
  final bool isPlaying;
  final double height;
  final int barCount;

  const MuzixBeatVisualizer({
    super.key,
    required this.isPlaying,
    this.height = 28,
    this.barCount = 24,
  });

  @override
  State<MuzixBeatVisualizer> createState() => _MuzixBeatVisualizerState();
}

class _MuzixBeatVisualizerState extends State<MuzixBeatVisualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    if (widget.isPlaying) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant MuzixBeatVisualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.isPlaying && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final phase = _controller.value * 2 * math.pi;
        return SizedBox(
          height: widget.height,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(widget.barCount, (i) {
              final ratio = i / widget.barCount;
              final color = Color.lerp(
                MuzixColors.cobaltBlue,
                ratio < 0.5 ? MuzixColors.crimsonRed : MuzixColors.warmAmber,
                ratio,
              )!;

              final wave = widget.isPlaying
                  ? (0.25 +
                      0.75 *
                          ((math.sin(phase + i * 0.65) +
                                  math.cos(phase * 1.5 - i * 0.4)) /
                              4 +
                              0.5))
                  : 0.14;

              return Container(
                width: 3.2,
                height: (widget.height * wave).clamp(4.0, widget.height).toDouble(),
                margin: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),
        );
      },
    );
  }
}

/// Netflix-Style Opening Intro Animation
class MuzixIntroScreen extends StatefulWidget {
  final Widget nextScreen;
  const MuzixIntroScreen({super.key, required this.nextScreen});

  @override
  State<MuzixIntroScreen> createState() => _MuzixIntroScreenState();
}

class _MuzixIntroScreenState extends State<MuzixIntroScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final AudioPlayer _splashPlayer;
  late final Animation<double> _drawProgress;
  late final Animation<double> _scaleAnimation;
  late final Animation<double> _glowOpacity;
  late final Animation<double> _textOpacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _splashPlayer = AudioPlayer();

    _drawProgress = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.48, curve: Curves.easeOutCubic),
    );

    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 0.85, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 48,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 1.05)
            .chain(CurveTween(curve: Curves.easeInOutSine)),
        weight: 27,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.05, end: 3.2)
            .chain(CurveTween(curve: Curves.easeInCubic)),
        weight: 25,
      ),
    ]).animate(_controller);

    _glowOpacity = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 0.0, end: 0.85)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 0.85, end: 0.0)
            .chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_controller);

    _textOpacity = TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween(0.0), weight: 22),
      TweenSequenceItem(
        tween: Tween(begin: 0.0, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 28,
      ),
      TweenSequenceItem(tween: ConstantTween(1.0), weight: 25),
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 0.0)
            .chain(CurveTween(curve: Curves.easeIn)),
        weight: 25,
      ),
    ]).animate(_controller);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startIntro();
    });
  }

  Future<void> _startIntro() async {
    try {
      await _splashPlayer.setAsset(
        'assets/muzix_splash_audio_2p4s_fadeout_200ms.mp3',
      );
    } catch (_) {
      // If audio loading fails, the original splash animation still runs.
    }
    if (!mounted) return;

    // Start the independent intro player and the unchanged 2.4-second
    // animation together. The intro player is never connected to MediaSession.
    unawaited(_splashPlayer.play());
    _controller.forward().then((_) async {
      await _splashPlayer.stop();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 420),
          pageBuilder: (_, __, ___) => widget.nextScreen,
          transitionsBuilder: (_, anim, __, child) => FadeTransition(
            opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
            child: child,
          ),
        ),
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    unawaited(_splashPlayer.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            return Center(
              child: Transform.scale(
                scale: _scaleAnimation.value,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 210,
                      height: 210,
                      child: CustomPaint(
                        painter: WatercolorClefPainter(
                          progress: _drawProgress.value,
                          glow: _glowOpacity.value,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Opacity(
                      opacity: _textOpacity.value,
                      child: ShaderMask(
                        shaderCallback: (bounds) =>
                            MuzixColors.brandGradient.createShader(bounds),
                        child: const Text(
                          'M U Z I X',
                          style: TextStyle(
                            fontSize: 32,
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
      ),
    );
  }
}

class WatercolorClefPainter extends CustomPainter {
  final double progress;
  final double glow;
  final bool compact;

  WatercolorClefPainter({
    required this.progress,
    required this.glow,
    this.compact = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 210.0;
    canvas.save();
    canvas.scale(scale, scale);

    const cx = 105.0;
    const cy = 105.0;

    if (glow > 0.01) {
      canvas.drawCircle(
        const Offset(cx - 22, cy - 28),
        44,
        Paint()
          ..color = MuzixColors.cobaltBlue.withValues(alpha: 0.30 * glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
      );
      canvas.drawCircle(
        const Offset(cx + 20, cy + 16),
        48,
        Paint()
          ..color = MuzixColors.crimsonRed.withValues(alpha: 0.34 * glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
      );
      canvas.drawCircle(
        const Offset(cx - 30, cy + 10),
        36,
        Paint()
          ..color = MuzixColors.warmAmber.withValues(alpha: 0.26 * glow)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
      );
    }

    if (!compact) {
      final staffPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.22 * progress)
        ..strokeWidth = 1.2
        ..style = PaintingStyle.stroke;

      for (int i = -1; i <= 1; i++) {
        final yOffset = i * 8.5;
        final staffPath = Path()
          ..moveTo(14, cy + 11 + yOffset)
          ..quadraticBezierTo(cx, cy - 17 + yOffset, 196, cy + 6 + yOffset);
        canvas.drawPath(staffPath, staffPaint);
      }
    }

    final clefPath = Path()
      ..moveTo(cx - 6, cy + 66)
      ..cubicTo(cx - 27, cy + 70, cx - 29, cy + 43, cx - 10, cy + 43)
      ..cubicTo(cx + 8, cy + 43, cx + 12, cy + 76, cx - 8, cy + 82)
      ..cubicTo(cx + 18, cy + 84, cx + 23, cy + 50, cx + 6, cy - 34)
      ..cubicTo(cx - 2, cy - 70, cx - 14, cy - 82, cx - 4, cy - 90)
      ..cubicTo(cx + 12, cy - 74, cx + 18, cy - 45, cx - 16, cy - 17)
      ..cubicTo(cx - 45, cy + 6, cx - 43, cy + 45, cx - 2, cy + 47)
      ..cubicTo(cx + 33, cy + 49, cx + 37, cy + 8, cx + 8, cy + 4)
      ..cubicTo(cx - 14, cy + 2, cx - 18, cy + 23, cx - 4, cy + 29);

    final animatedClef = Path();
    for (final metric in clefPath.computeMetrics()) {
      animatedClef.addPath(
        metric.extractPath(0, metric.length * progress),
        Offset.zero,
      );
    }

    const rect = Rect.fromLTWH(0, 0, 210, 210);
    final clefPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          MuzixColors.cobaltBlue,
          MuzixColors.royalPurple,
          MuzixColors.crimsonRed,
          MuzixColors.warmAmber,
        ],
      ).createShader(rect)
      ..strokeWidth = compact ? 11.0 : 8.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final highlightPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.45 * progress)
      ..strokeWidth = compact ? 2.5 : 1.8
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    canvas.drawPath(animatedClef, clefPaint);
    canvas.drawPath(animatedClef, highlightPaint);

    if (!compact && progress > 0.35) {
      final noteAlpha = ((progress - 0.35) / 0.65).clamp(0.0, 1.0).toDouble();
      _drawNote(canvas, const Offset(cx - 32, cy - 55), MuzixColors.crimsonRed, noteAlpha);
      _drawNote(canvas, const Offset(cx + 44, cy - 12), MuzixColors.cobaltBlue, noteAlpha);
      _drawNote(canvas, const Offset(cx + 65, cy - 20), MuzixColors.warmAmber, noteAlpha);
      _drawNote(canvas, const Offset(cx - 55, cy + 26), MuzixColors.cobaltBlue, noteAlpha);
    }

    canvas.restore();
  }

  void _drawNote(Canvas canvas, Offset pos, Color color, double alpha) {
    final p = Paint()..color = color.withValues(alpha: alpha);
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    canvas.rotate(-0.3);
    canvas.drawOval(const Rect.fromLTWH(-5.5, -3.5, 10.5, 7.5), p);
    canvas.restore();
    canvas.drawLine(
      Offset(pos.dx + 3.5, pos.dy - 2),
      Offset(pos.dx + 3.5, pos.dy - 22),
      p..strokeWidth = 2.0,
    );
  }

  @override
  bool shouldRepaint(covariant WatercolorClefPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.glow != glow;
}
