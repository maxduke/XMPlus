import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../services/app_log.dart';
import 'app_icon_paths.dart';

/// The app's vector artwork, with the same sizing and semantics as [Icon].
class AppIcon extends Icon {
  const AppIcon(
    super.icon, {
    super.key,
    super.size,
    super.fill,
    super.weight,
    super.grade,
    super.opticalSize,
    super.color,
    super.shadows,
    super.semanticLabel,
    super.textDirection,
    super.applyTextScaling,
    super.blendMode,
    super.fontWeight,
  });

  @override
  Widget build(BuildContext context) {
    AppLog.instance.trace('lib/common/widgets/app_icon.dart::AppIcon.build');
    assert(textDirection != null || debugCheckHasDirectionality(context));
    final direction = textDirection ?? Directionality.of(context);
    final theme = IconTheme.of(context);
    final tentativeSize = size ?? theme.size ?? kDefaultFontSize;
    final iconSize = (applyTextScaling ?? theme.applyTextScaling ?? false)
        ? MediaQuery.textScalerOf(context).scale(tentativeSize)
        : tentativeSize;
    final data = icon;
    if (data == null) {
      return Semantics(
        label: semanticLabel,
        child: SizedBox.square(dimension: iconSize),
      );
    }
    final paused = _pausedShape(data);
    final paths = paused == null ? _pathsFor(data) : null;
    if (paused == null && paths == null) {
      return super.build(context);
    }
    final iconColor = color ?? theme.color ?? IconThemeData.fallback().color!;
    final effectiveColor = iconColor.withValues(
      alpha: iconColor.a * (theme.opacity ?? 1),
    );
    final effectiveShadows = shadows ?? theme.shadows;
    final effectiveBlend = blendMode ?? BlendMode.srcOver;
    final mirrored = data.matchTextDirection && direction == TextDirection.rtl;
    return Semantics(
      label: semanticLabel,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: iconSize,
          child: paused != null
              ? _PlaybackMorphIcon(
                  paused: paused,
                  color: effectiveColor,
                  shadows: effectiveShadows,
                  blendMode: effectiveBlend,
                  mirrored: mirrored,
                )
              : CustomPaint(
                  painter: _StaticIconPainter(
                    paths: paths!,
                    evenOddPath: _styleFor(data) == _VectorStyle.evenOddFill
                        ? _evenOddPathFor(data)
                        : null,
                    style: _styleFor(data),
                    color: effectiveColor,
                    shadows: effectiveShadows,
                    blendMode: effectiveBlend,
                    mirrored: mirrored,
                  ),
                ),
        ),
      ),
    );
  }
}

enum _VectorStyle {
  stroke,
  boldStroke,
  fillAndStroke,
  fillFirstAndStroke,
  evenOddFill,
}

_VectorStyle _styleFor(IconData icon) {
  AppLog.instance.trace('lib/common/widgets/app_icon.dart::_styleFor');
  return switch (icon) {
    Icons.favorite_rounded || Icons.star_rounded => _VectorStyle.fillAndStroke,
    Icons.thumb_up ||
    Icons.thumb_up_rounded => _VectorStyle.fillFirstAndStroke,
    Icons.settings ||
    Icons.play_circle_fill_rounded => _VectorStyle.evenOddFill,
    Icons.timer ||
    Icons.home ||
    Icons.headphones ||
    Icons.headphones_rounded ||
    Icons.download ||
    Icons.check_circle ||
    Icons.remove_circle ||
    Icons.verified_rounded => _VectorStyle.boldStroke,
    _ => _VectorStyle.stroke,
  };
}

final _pathCache = <IconData, List<Path>>{};
final _evenOddPathCache = <IconData, Path>{};

List<Path>? _pathsFor(IconData icon) {
  AppLog.instance.trace('lib/common/widgets/app_icon.dart::_pathsFor');
  final cached = _pathCache[icon];
  if (cached != null) return cached;
  final geometry = appIconPaths[icon];
  if (geometry == null) return null;
  final paths = <Path>[];
  for (final commands in geometry) {
    final path = Path();
    var i = 0;
    while (i < commands.length) {
      switch (commands[i++].toInt()) {
        case 0:
          path.moveTo(commands[i++], commands[i++]);
        case 1:
          path.lineTo(commands[i++], commands[i++]);
        case 2:
          path.cubicTo(
            commands[i++],
            commands[i++],
            commands[i++],
            commands[i++],
            commands[i++],
            commands[i++],
          );
        case 3:
          path.quadraticBezierTo(
            commands[i++],
            commands[i++],
            commands[i++],
            commands[i++],
          );
        case 4:
          final end = Offset(commands[i++], commands[i++]);
          final radius = Radius.elliptical(commands[i++], commands[i++]);
          final rotation = commands[i++];
          final largeArc = commands[i++] != 0;
          final clockwise = commands[i++] != 0;
          path.arcToPoint(
            end,
            radius: radius,
            rotation: rotation,
            largeArc: largeArc,
            clockwise: clockwise,
          );
        case 5:
          path.close();
        case 6:
          final cx = commands[i++];
          final cy = commands[i++];
          final rx = commands[i++];
          final ry = commands[i++];
          path.addOval(
            Rect.fromCenter(
              center: Offset(cx, cy),
              width: rx * 2,
              height: ry * 2,
            ),
          );
        case 7:
          final rect = Rect.fromLTWH(
            commands[i++],
            commands[i++],
            commands[i++],
            commands[i++],
          );
          path.addRRect(
            RRect.fromRectAndRadius(
              rect,
              Radius.elliptical(commands[i++], commands[i++]),
            ),
          );
        default:
          throw StateError('Unknown AppIcon vector opcode: ${commands[i - 1]}');
      }
    }
    paths.add(path);
  }
  return _pathCache[icon] = paths;
}

Path _evenOddPathFor(IconData icon) {
  AppLog.instance.trace('lib/common/widgets/app_icon.dart::_evenOddPathFor');
  final cached = _evenOddPathCache[icon];
  if (cached != null) return cached;
  final combined = Path()..fillType = PathFillType.evenOdd;
  for (final part in _pathsFor(icon) ?? const <Path>[]) {
    combined.addPath(part, Offset.zero);
  }
  return _evenOddPathCache[icon] = combined;
}

bool? _pausedShape(IconData icon) {
  AppLog.instance.trace('lib/common/widgets/app_icon.dart::_pausedShape');
  return switch (icon) {
    Icons.play_arrow ||
    Icons.play_arrow_rounded ||
    Icons.play_arrow_outlined ||
    Icons.play_arrow_sharp => false,
    Icons.pause ||
    Icons.pause_rounded ||
    Icons.pause_outlined ||
    Icons.pause_sharp => true,
    _ => null,
  };
}

class _StaticIconPainter extends CustomPainter {
  _StaticIconPainter({
    required this.paths,
    required this.evenOddPath,
    required this.style,
    required this.color,
    required this.paths,
    required this.shadows,
    required this.blendMode,
    required this.mirrored,
  }) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_StaticIconPainter.new',
    );
  }

  final List<Path> paths;
  final Path? evenOddPath;
  final _VectorStyle style;
  final Color color;
  final List<Shadow>? shadows;
  final BlendMode blendMode;
  final bool mirrored;

  @override
  void paint(Canvas canvas, Size size) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_StaticIconPainter.paint',
    );
    if (size.isEmpty) return;
    final unit = math.min(size.width, size.height) / 24;
    final strokeWidth = switch (style) {
      _VectorStyle.boldStroke => 2.25,
      _VectorStyle.fillAndStroke || _VectorStyle.fillFirstAndStroke => 1.5,
      _ => 1.8,
    };
    final strokePaint = Paint()
      ..color = color
      ..blendMode = blendMode
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fillPaint = Paint()
      ..color = color
      ..blendMode = blendMode
      ..style = PaintingStyle.fill;

    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(unit * (mirrored ? -1 : 1), unit);
    canvas.translate(-12, -12);

    void drawArtwork(Paint stroke, Paint fill) {
      AppLog.instance.trace(
        'lib/common/widgets/app_icon.dart::_StaticIconPainter.paint.drawArtwork',
      );
      switch (style) {
        case _VectorStyle.stroke || _VectorStyle.boldStroke:
          for (final path in paths) {
            canvas.drawPath(path, stroke);
          }
        case _VectorStyle.fillAndStroke:
          for (final path in paths) {
            canvas.drawPath(path, fill);
            canvas.drawPath(path, stroke);
          }
        case _VectorStyle.fillFirstAndStroke:
          if (paths.isNotEmpty) {
            canvas.drawPath(paths.first, fill);
          }
          for (final path in paths) {
            canvas.drawPath(path, stroke);
          }
        case _VectorStyle.evenOddFill:
          if (evenOddPath != null) {
            canvas.drawPath(evenOddPath!, fill);
          }
      }
    }

    if (shadows != null) {
      for (final shadow in shadows!) {
        final mask = shadow.blurRadius == 0
            ? null
            : MaskFilter.blur(
                BlurStyle.normal,
                Shadow.convertRadiusToSigma(shadow.blurRadius) / unit,
              );
        final shadowStroke = Paint()
          ..color = shadow.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = mask;
        final shadowFill = Paint()
          ..color = shadow.color
          ..style = PaintingStyle.fill
          ..maskFilter = mask;
        canvas.save();
        canvas.translate(shadow.offset.dx / unit, shadow.offset.dy / unit);
        drawArtwork(shadowStroke, shadowFill);
        canvas.restore();
      }
    }
    drawArtwork(strokePaint, fillPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StaticIconPainter oldDelegate) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_StaticIconPainter.shouldRepaint',
    );
    return oldDelegate.paths != paths ||
        oldDelegate.evenOddPath != evenOddPath ||
        oldDelegate.style != style ||
        oldDelegate.color != color ||
        !listEquals(oldDelegate.shadows, shadows) ||
        oldDelegate.blendMode != blendMode ||
        oldDelegate.mirrored != mirrored;
  }
}

class _PlaybackMorphIcon extends StatefulWidget {
  const _PlaybackMorphIcon({
    required this.paused,
    required this.color,
    required this.shadows,
    required this.blendMode,
    required this.mirrored,
  });

  final bool paused;
  final Color color;
  final List<Shadow>? shadows;
  final BlendMode blendMode;
  final bool mirrored;

  @override
  State<_PlaybackMorphIcon> createState() {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphIcon.createState',
    );
    return _PlaybackMorphIconState();
  }
}

class _PlaybackMorphIconState extends State<_PlaybackMorphIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shape;
  final _playbackPaths = <Path>[Path(), Path()];
  bool _reduceMotion = false;

  @override
  void initState() {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphIconState.initState',
    );
    super.initState();
    _shape = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: widget.paused ? 1 : 0,
    );
  }

  @override
  void didChangeDependencies() {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphIconState.didChangeDependencies',
    );
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _shape.value = widget.paused ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant _PlaybackMorphIcon oldWidget) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphIconState.didUpdateWidget',
    );
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused == widget.paused) return;
    final value = widget.paused ? 1.0 : 0.0;
    if (_reduceMotion) {
      _shape.value = value;
    } else {
      _shape.animateTo(value, curve: Curves.easeInOutCubic);
    }
  }

  @override
  void dispose() {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphIconState.dispose',
    );
    _shape.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphIconState.build',
    );
    return CustomPaint(
      painter: _PlaybackMorphPainter(
        playbackPaths: _playbackPaths,
        color: widget.color,
        shadows: widget.shadows,
        blendMode: widget.blendMode,
        mirrored: widget.mirrored,
        shape: _shape,
      ),
    );
  }
}

class _PlaybackMorphPainter extends CustomPainter {
  _PlaybackMorphPainter({
    required this.playbackPaths,
    required this.color,
    required this.shadows,
    required this.blendMode,
    required this.mirrored,
    required this.shape,
  }) : super(repaint: shape) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphPainter.new',
    );
  }

  final List<Path> playbackPaths;
  final Color color;
  final List<Shadow>? shadows;
  final BlendMode blendMode;
  final bool mirrored;
  final Animation<double> shape;

  // Matching four-corner silhouettes let both halves morph as actual paths.
  static const _play = <List<double>>[
    [8, 5, 12, 7.67, 12, 16.33, 8, 19],
    [12, 7.67, 18.5, 12, 18.5, 12, 12, 16.33],
  ];
  static const _pause = <List<double>>[
    [7, 5, 10, 5, 10, 19, 7, 19],
    [14, 5, 17, 5, 17, 19, 14, 19],
  ];

  void _interpolatePlayback(double t) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphPainter._interpolatePlayback',
    );
    final rounding = .12 * t;
    for (var part = 0; part < 2; part++) {
      final path = playbackPaths[part]..reset();
      final a = _play[part];
      final b = _pause[part];
      for (var corner = 0; corner < 4; corner++) {
        final i = corner * 2;
        final previous = (i + 6) % 8;
        final next = (i + 2) % 8;
        final x = a[i] + (b[i] - a[i]) * t;
        final y = a[i + 1] + (b[i + 1] - a[i + 1]) * t;
        final px = a[previous] + (b[previous] - a[previous]) * t;
        final py = a[previous + 1] + (b[previous + 1] - a[previous + 1]) * t;
        final nx = a[next] + (b[next] - a[next]) * t;
        final ny = a[next + 1] + (b[next + 1] - a[next + 1]) * t;
        if (corner == 0) {
          path.moveTo(x + (px - x) * rounding, y + (py - y) * rounding);
        } else {
          path.lineTo(x + (px - x) * rounding, y + (py - y) * rounding);
        }
        path.quadraticBezierTo(
          x,
          y,
          x + (nx - x) * rounding,
          y + (ny - y) * rounding,
        );
      }
      path.close();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphPainter.paint',
    );
    if (size.isEmpty) return;
    final unit = math.min(size.width, size.height) / 24;
    final t = shape.value;
    _interpolatePlayback(t);
    final paint = Paint()
      ..color = color
      ..blendMode = blendMode
      ..style = PaintingStyle.fill;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(unit * (mirrored ? -1 : 1), unit);
    canvas.rotate(math.sin(t * math.pi) * .045);
    canvas.translate(-12, -12);
    if (shadows != null) {
      for (final shadow in shadows!) {
        final shadowPaint = Paint()
          ..color = shadow.color
          ..style = PaintingStyle.fill
          ..maskFilter = shadow.blurRadius == 0
              ? null
              : MaskFilter.blur(
                  BlurStyle.normal,
                  Shadow.convertRadiusToSigma(shadow.blurRadius) / unit,
                );
        canvas.save();
        canvas.translate(shadow.offset.dx / unit, shadow.offset.dy / unit);
        for (final path in playbackPaths) {
          canvas.drawPath(path, shadowPaint);
        }
        canvas.restore();
      }
    }
    for (final path in playbackPaths) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PlaybackMorphPainter oldDelegate) {
    AppLog.instance.trace(
      'lib/common/widgets/app_icon.dart::_PlaybackMorphPainter.shouldRepaint',
    );
    return oldDelegate.color != color ||
        !listEquals(oldDelegate.shadows, shadows) ||
        oldDelegate.blendMode != blendMode ||
        oldDelegate.mirrored != mirrored;
  }
}
