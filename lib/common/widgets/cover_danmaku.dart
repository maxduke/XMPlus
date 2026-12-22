import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../api/xmly_comments.dart';
import '../../models/xmly_models.dart';
import '../../services/app_log.dart';
import '../../services/app_runtime.dart';

class _DanmakuEntry {
  const _DanmakuEntry({
    required this.id,
    required this.text,
    required this.highlighted,
  });

  final String id;
  final String text;
  final bool highlighted;
}

class _ActiveDanmaku {
  _ActiveDanmaku({
    required this.uid,
    required this.entry,
    required this.lane,
    required this.x,
    required this.width,
    required this.speed,
  }) {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_ActiveDanmaku.new',
    );
  }

  final int uid;
  final _DanmakuEntry entry;
  final int lane;
  double x;
  final double width;
  final double speed;
}

/// Optional multi-lane episode comment danmaku overlaid on the player cover.
/// Defaults to off in memory so it adds zero network traffic or state keys.
class CoverDanmakuOverlay extends StatefulWidget {
  const CoverDanmakuOverlay({
    required this.runtime,
    required this.track,
    required this.playing,
    required this.size,
    required this.child,
    this.onOpenComments,
    super.key,
  });

  final AppRuntime runtime;
  final Track? track;
  final bool playing;
  final double size;
  final Widget child;
  final VoidCallback? onOpenComments;

  @override
  State<CoverDanmakuOverlay> createState() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::CoverDanmakuOverlay.createState',
    );
    return _CoverDanmakuOverlayState();
  }
}

class _CoverDanmakuOverlayState extends State<CoverDanmakuOverlay>
    with SingleTickerProviderStateMixin {
  static bool _enabled = false;
  static const _laneCount = 3;
  static const _minGap = 24.0;
  static const _baseSpeed = 48.0;
  static const _maxEntries = 40;

  late final Ticker _ticker;
  Duration? _lastElapsed;
  bool _reduceMotion = false;
  int _loadGeneration = 0;
  String? _loadedTrackId;
  List<_DanmakuEntry> _entries = const [];
  final List<_ActiveDanmaku> _active = [];
  int _cursor = 0;
  int _nextUid = 1;
  double _cooldown = 0;
  int _preferredLane = 0;

  @override
  void initState() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState.initState',
    );
    super.initState();
    _ticker = createTicker(_onTick);
    _loadIfNeeded();
  }

  @override
  void didChangeDependencies() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState.didChangeDependencies',
    );
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant CoverDanmakuOverlay oldWidget) {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState.didUpdateWidget',
    );
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track?.id != widget.track?.id) {
      _loadIfNeeded();
    }
    if (oldWidget.playing != widget.playing || oldWidget.size != widget.size) {
      _syncTicker();
    }
  }

  @override
  void dispose() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState.dispose',
    );
    _ticker.dispose();
    super.dispose();
  }

  void _syncTicker() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._syncTicker',
    );
    final shouldRun =
        _enabled &&
        widget.playing &&
        !_reduceMotion &&
        _entries.isNotEmpty &&
        widget.size > 0;
    if (shouldRun && !_ticker.isActive) {
      _lastElapsed = null;
      _ticker.start();
    } else if (!shouldRun && _ticker.isActive) {
      _ticker.stop();
      _lastElapsed = null;
    }
  }

  double _estimateWidth(_DanmakuEntry entry) {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._estimateWidth',
    );
    var units = 0.0;
    for (final code in entry.text.runes) {
      units += code > 0x7F ? 12.0 : 7.0;
    }
    return units + 18.0;
  }

  void _onTick(Duration elapsed) {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._onTick',
    );
    final previous = _lastElapsed;
    _lastElapsed = elapsed;
    if (previous == null) return;
    final dt = ((elapsed - previous).inMicroseconds / 1000000.0).clamp(
      0.0,
      0.05,
    );
    final width = widget.size;
    if (width <= 0 || _entries.isEmpty) return;

    var changed = false;
    for (var i = _active.length - 1; i >= 0; i--) {
      final item = _active[i];
      item.x -= item.speed * dt;
      if (item.x + item.width < -12) {
        _active.removeAt(i);
        changed = true;
      }
    }

    _cooldown = math.max(0.0, _cooldown - dt);
    if (_cooldown <= 0 && _active.length < _laneCount * 2) {
      for (var attempt = 0; attempt < _laneCount; attempt++) {
        final lane = (_preferredLane + attempt) % _laneCount;
        var blocked = false;
        for (final item in _active) {
          if (item.lane == lane && item.x + item.width + _minGap > width) {
            blocked = true;
            break;
          }
        }
        if (blocked) continue;
        final entry = _entries[_cursor % _entries.length];
        _cursor = (_cursor + 1) % _entries.length;
        final itemWidth = _estimateWidth(entry);
        final speed = _baseSpeed + (entry.text.length % 5) * 4.0;
        _active.add(
          _ActiveDanmaku(
            uid: _nextUid++,
            entry: entry,
            lane: lane,
            x: width + 8,
            width: itemWidth,
            speed: speed,
          ),
        );
        _preferredLane = (lane + 1) % _laneCount;
        _cooldown = 1.0;
        changed = true;
        break;
      }
    }

    if (mounted && (changed || _active.isNotEmpty)) {
      setState(() {
        AppLog.instance.trace(
          'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._onTick.closure#1',
        );
      });
    }
  }

  static String _formatText(String raw) {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._formatText',
    );
    final clean = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return '';
    if (clean.length <= 28) return clean;
    return '${clean.substring(0, 27).trimRight()}…';
  }

  void _loadIfNeeded() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._loadIfNeeded',
    );
    final track = widget.track;
    final trackId = track?.id;
    if (trackId != _loadedTrackId) {
      _loadedTrackId = trackId;
      _entries = const [];
      _active.clear();
      _cursor = 0;
      _cooldown = 0;
      _loadGeneration += 1;
      _syncTicker();
    }
    if (!_enabled || track == null) return;
    if (_entries.isNotEmpty) {
      _syncTicker();
      return;
    }
    final generation = ++_loadGeneration;
    unawaited(_fetchComments(track.id, generation));
  }

  Future<void> _fetchComments(String trackId, int generation) async {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._fetchComments',
    );
    try {
      final page = await XmlyComments(widget.runtime.client).load(trackId);
      if (!mounted || generation != _loadGeneration || !_enabled) return;
      final seen = <String>{};
      final items = <_DanmakuEntry>[];
      for (final comment in page.comments) {
        final text = _formatText(comment.content);
        if (text.isEmpty || !seen.add(text)) continue;
        items.add(
          _DanmakuEntry(
            id: comment.id,
            text: text,
            highlighted: comment.likes >= 20,
          ),
        );
        if (items.length >= _maxEntries) break;
      }
      setState(() {
        AppLog.instance.trace(
          'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._fetchComments.closure#1',
        );
        _entries = items;
        _active.clear();
        _cursor = 0;
        _cooldown = 0;
      });
      _syncTicker();
    } catch (error, stack) {
      AppLog.instance.write(
        AppLogLevel.warning,
        'player',
        '加载封面弹幕评论失败',
        error: error,
        stackTrace: stack,
        promptUser: false,
      );
    }
  }

  void _toggle() {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._toggle',
    );
    setState(() {
      AppLog.instance.trace(
        'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState._toggle.closure#1',
      );
      _enabled = !_enabled;
      if (!_enabled) {
        _active.clear();
      }
    });
    if (_enabled) {
      _loadIfNeeded();
    } else {
      _syncTicker();
    }
  }

  @override
  Widget build(BuildContext context) {
    AppLog.instance.trace(
      'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState.build',
    );
    final colors = Theme.of(context).colorScheme;
    final laneHeight = 28.0;
    final topBase = math.max(12.0, widget.size * 0.14);
    final danmakuChildren = <Widget>[];
    if (_enabled && _active.isNotEmpty) {
      for (final item in _active) {
        final top = topBase + item.lane * (laneHeight + 8.0);
        danmakuChildren.add(
          Positioned(
            key: ValueKey(item.uid),
            left: item.x,
            top: top,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: item.entry.highlighted
                    ? colors.primary.withValues(alpha: 0.72)
                    : const Color(0x8A000000),
                borderRadius: BorderRadius.circular(12),
                border: item.entry.highlighted
                    ? Border.all(
                        color: Colors.white.withValues(alpha: 0.35),
                        width: 0.5,
                      )
                    : null,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                child: Text(
                  item.entry.text,
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    height: 1.25,
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    return SizedBox.square(
      dimension: widget.size,
      child: Stack(
        children: [
          Positioned.fill(child: widget.child),
          if (danmakuChildren.isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) {
                      AppLog.instance.trace(
                        'lib/common/widgets/cover_danmaku.dart::_CoverDanmakuOverlayState.build.closure#1',
                      );
                      return const LinearGradient(
                        colors: [
                          Colors.transparent,
                          Colors.white,
                          Colors.white,
                          Colors.transparent,
                        ],
                        stops: [0.0, 0.08, 0.92, 1.0],
                      ).createShader(bounds);
                    },
                    child: Stack(children: danmakuChildren),
                  ),
                ),
              ),
            ),
          if (widget.track != null)
            Positioned(
              right: 8,
              bottom: 8,
              child: Tooltip(
                message: _enabled ? '关闭弹幕（长按查看评论）' : '开启弹幕（长按查看评论）',
                child: GestureDetector(
                  onLongPress: widget.onOpenComments,
                  child: Material(
                    color: _enabled
                        ? colors.primary.withValues(alpha: 0.85)
                        : const Color(0x88000000),
                    borderRadius: BorderRadius.circular(14),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: _toggle,
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Text(
                          '弹',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
