import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../common/widgets/app_icon.dart';
import '../common/widgets/app_scrollbar.dart';
import '../common/widgets/adaptive_text.dart';
import '../common/widgets/content_paging.dart';
import '../models/xmly_models.dart';
import '../services/app_log.dart';
import '../services/app_runtime.dart';
import 'playback_mode_control.dart';

void _recordQueueError(
  String operation,
  Object error,
  StackTrace stack, {
  bool recoverable = false,
}) {
  AppLog.instance.trace("lib/pages/player_queue_panel.dart::_recordQueueError");

  final log = AppLog.instance;
  if (log.errorWasRecorded(error)) return;
  final expected =
      error is XmlyException &&
      const {
        'client_closed',
        'request_cancelled',
        'cancelled',
        'download_stopped',
        'stopped',
        'closed',
        'login_required',
        'login_expired',
        'auth_required',
        'account_changed',
        'account_mismatch',
        'missing_account',
        'confirmation_required',
        'confirmation_changed',
        'insufficient_quota',
        'usage_uncertain',
        'rate_limited',
        'queue_full',
        'catalogue_limit',
        'queue_changed',
        'catalogue_changed',
      }.contains(error.code);
  log.write(
    recoverable || expected ? AppLogLevel.warning : AppLogLevel.error,
    'player_queue_panel',
    operation,
    error: error,
    stackTrace: stack,
    promptUser: !recoverable && !expected,
  );
}

// Shared by the mini and expanded player; released with the player service.
final _positions = Expando<_QueuePosition>();
final _albumMeta = <String, ({int total, int pageSize})>{};

void _cacheAlbumMeta(String albumId, int total, int pageSize) {
  AppLog.instance.trace('lib/pages/player_queue_panel.dart::_cacheAlbumMeta');
  if (albumId.isEmpty || total <= 0 || pageSize <= 0) return;
  if (_albumMeta.length >= 64 && !_albumMeta.containsKey(albumId)) {
    _albumMeta.remove(_albumMeta.keys.first);
  }
  _albumMeta[albumId] = (total: total, pageSize: pageSize);
}

class _QueuePosition {
  String? trackId;
  String? playingTrackId;
  double fraction = 0;
}

class PlayerQueuePanel extends StatefulWidget {
  const PlayerQueuePanel({required this.runtime, super.key});
  final AppRuntime runtime;

  @override
  State<PlayerQueuePanel> createState() {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::PlayerQueuePanel.createState",
    );
    return _PlayerQueuePanelState();
  }
}

class _PlayerQueuePanelState extends State<PlayerQueuePanel> {
  late final _position = _positions[widget.runtime.player] ??= _QueuePosition();
  ScrollController? _scroll;
  List<Track> _tracks = const [];
  int? _browsingPage;
  String _browsingAlbumId = '';
  List<Track> _browsingTracks = const [];
  double _rowExtent = 64;
  bool _busy = false;
  bool _confirmClear = false;
  String? _error;

  String get _effectiveAlbumId {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._effectiveAlbumId.get',
    );
    final player = widget.runtime.player;
    return player.sourceAlbumId.isNotEmpty
        ? player.sourceAlbumId
        : (player.current?.albumId ?? '');
  }

  ({int total, int pageSize}) _resolvedAlbumMeta(String albumId) {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._resolvedAlbumMeta',
    );
    final player = widget.runtime.player;
    final pageSize = player.albumPageSize ?? xmlyAlbumPageSize;
    if (albumId.isNotEmpty &&
        player.sourceAlbumId == albumId &&
        (player.albumTotal ?? 0) > 0) {
      _cacheAlbumMeta(albumId, player.albumTotal!, pageSize);
      return (total: player.albumTotal!, pageSize: pageSize);
    }
    if (albumId.isNotEmpty && _albumMeta[albumId] != null) {
      return _albumMeta[albumId]!;
    }
    return (total: 0, pageSize: pageSize);
  }

  bool get _isBrowsing {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._isBrowsing.get',
    );
    return _browsingPage != null &&
        _browsingAlbumId.isNotEmpty &&
        _browsingAlbumId == _effectiveAlbumId;
  }

  void _enterBrowsing(String albumId, int page, List<Track> tracks) {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._enterBrowsing',
    );
    if (!mounted) return;
    setState(() {
      AppLog.instance.trace(
        'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._enterBrowsing.closure#1',
      );
      _browsingPage = page;
      _browsingAlbumId = albumId;
      _browsingTracks = tracks;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppLog.instance.trace(
        'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._enterBrowsing.closure#2',
      );
      if (mounted && _scroll?.hasClients == true) {
        _scroll!.jumpTo(0);
      }
    });
  }

  Future<AlbumPage?> _fetchAlbumPage(
    String albumId,
    int page,
    int pageSize,
  ) async {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._fetchAlbumPage',
    );
    AlbumPage? loaded;
    await _run(() async {
      AppLog.instance.trace(
        'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._fetchAlbumPage.closure#1',
      );
      final result = await widget.runtime.client.album(
        albumId,
        page: page,
        pageSize: pageSize,
      );
      if (result.tracks.isEmpty) {
        throw const XmlyException('empty_album', '该页暂无声音');
      }
      _cacheAlbumMeta(albumId, result.total, pageSize);
      loaded = result;
    });
    if (!mounted || _error != null) return null;
    return loaded;
  }

  void _exitBrowsing() {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._exitBrowsing',
    );
    _browsingPage = null;
    _browsingAlbumId = '';
    _browsingTracks = const [];
  }

  void _returnToLiveQueue() {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._returnToLiveQueue',
    );
    if (!_isBrowsing) {
      _showCurrent();
      return;
    }
    setState(() {
      AppLog.instance.trace(
        'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._returnToLiveQueue.closure#1',
      );
      _exitBrowsing();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppLog.instance.trace(
        'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._returnToLiveQueue.closure#2',
      );
      if (mounted) _showCurrent();
    });
  }

  Future<void> _playBrowsedTrack(Track track) async {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._playBrowsedTrack',
    );
    final player = widget.runtime.player;
    final client = widget.runtime.client;
    final albumId = _browsingAlbumId;
    final page = _browsingPage;
    await player.playAlbum(
      albumId,
      track.id,
      page: page,
      track: track,
      accountIdentity: client.accountAvailable ? client.identity : null,
    );
    if (!mounted) return;
    setState(() {
      AppLog.instance.trace(
        'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._playBrowsedTrack.closure#1',
      );
      _exitBrowsing();
    });
  }

  @override
  void didChangeDependencies() {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.didChangeDependencies",
    );

    super.didChangeDependencies();
    final scaler = MediaQuery.textScalerOf(context);
    _rowExtent = math.max(
      64,
      scaler.scale(16) * 1.5 + scaler.scale(14) * 1.5 + 12,
    );
    if (_scroll != null) return;
    _tracks = widget.runtime.player.queue;
    final currentId = widget.runtime.player.current?.id;
    final samePlaying =
        currentId != null && currentId == _position.playingTrackId;
    final anchor = _tracks.indexWhere((track) {
      AppLog.instance.trace(
        "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.didChangeDependencies.closure#1",
      );
      return track.id == _position.trackId;
    });
    final useSaved = samePlaying && anchor >= 0;
    final index = useSaved ? anchor : widget.runtime.player.cursor;
    _position.playingTrackId = currentId;
    _scroll = ScrollController(
      initialScrollOffset:
          (math.max(0, index) + (useSaved ? _position.fraction : 0)) *
          _rowExtent,
      keepScrollOffset: false,
    )..addListener(_remember);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppLog.instance.trace(
        "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.didChangeDependencies.closure#2",
      );

      if (mounted) _remember();
    });
  }

  void _remember() {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._remember",
    );

    if (_isBrowsing) return;
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients || _tracks.isEmpty) return;
    final row = math.max(0, scroll.offset) / _rowExtent;
    final index = row.floor().clamp(0, _tracks.length - 1);
    _position
      ..trackId = _tracks[index].id
      ..fraction = (row - index).clamp(0, 1);
  }

  @override
  void dispose() {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.dispose",
    );

    _remember();
    _scroll?.dispose();
    super.dispose();
  }

  void _showCurrent() {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._showCurrent",
    );

    if (_isBrowsing) {
      _returnToLiveQueue();
      return;
    }
    final scroll = _scroll, index = widget.runtime.player.cursor;
    if (scroll == null || !scroll.hasClients || index < 0) return;
    final target =
        index * _rowExtent -
        (scroll.position.viewportDimension - _rowExtent) / 2;
    scroll.animateTo(
      target.clamp(0, scroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _run(Future<void> Function() command) {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._run",
    );
    return AppLog.instance.runWithErrorScope(() async {
      AppLog.instance.trace(
        "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._run.closure#1",
      );

      if (_busy) return;
      setState(() {
        AppLog.instance.trace(
          "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._run.closure#1.closure#1",
        );

        _busy = true;
        _error = null;
      });
      try {
        await command();
      } catch (error, stack) {
        _recordQueueError('Queue command failed', error, stack);
        if (mounted) {
          setState(() {
            AppLog.instance.trace(
              "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._run.closure#1.closure#2",
            );

            _error = error is XmlyException ? error.message : '队列操作失败，请重试';
          });
        }
      } finally {
        if (mounted)
          setState(() {
            AppLog.instance.trace(
              "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._run.closure#1.closure#3",
            );
            _busy = false;
          });
      }
    });
  }

  Future<void> _clear() async {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._clear",
    );
    setState(() {
      AppLog.instance.trace(
        "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._clear.closure#1",
      );
      _confirmClear = false;
      _exitBrowsing();
    });
    await _run(widget.runtime.player.clearQueue);
  }

  Future<void> _reverse() async {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._reverse",
    );

    _exitBrowsing();
    await _run(widget.runtime.player.reverseQueue);
    if (!mounted || _error != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppLog.instance.trace(
        "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._reverse.closure#1",
      );

      if (mounted) _showCurrent();
    });
  }

  int _albumCurrentPage(int total, int pageSize) {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._albumCurrentPage',
    );
    final player = widget.runtime.player;
    final lastPage = total > 0 ? (total / pageSize).ceil().clamp(1, 10000) : 10000;
    if (_isBrowsing) {
      return _browsingPage!.clamp(1, lastPage);
    }
    if (player.queueSource == 'album' &&
        player.albumPage != null &&
        _tracks.length <= pageSize) {
      return player.albumPage!.clamp(1, lastPage);
    }
    final pos = player.current?.officialPosition ?? player.current?.orderNo;
    if (pos != null && pos > 0) {
      return ((pos - 1) ~/ pageSize + 1).clamp(1, lastPage);
    }
    return (player.albumPage ?? 1).clamp(1, lastPage);
  }

  void _openAlbumPageJump() {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._openAlbumPageJump',
    );
    unawaited(_jumpAlbumPage());
  }

  Future<void> _jumpAlbumPage() async {
    AppLog.instance.trace(
      'lib/pages/player_queue_panel.dart::_PlayerQueuePanelState._jumpAlbumPage',
    );
    final player = widget.runtime.player;
    final albumId = _effectiveAlbumId;
    if (_busy || albumId.isEmpty) return;
    final meta = _resolvedAlbumMeta(albumId);
    var total = meta.total;
    final pageSize = meta.pageSize;
    final isLiveAlbumQueue =
        player.queueSource == 'album' && player.sourceAlbumId == albumId;
    AlbumPage? prefetched;
    if (total <= 0) {
      prefetched = await _fetchAlbumPage(albumId, 1, pageSize);
      if (prefetched == null) return;
      total = prefetched.total;
    }
    if (total <= pageSize) {
      if (isLiveAlbumQueue) return;
      final page1 = prefetched ?? await _fetchAlbumPage(albumId, 1, pageSize);
      if (page1 != null) _enterBrowsing(albumId, 1, page1.tracks);
      return;
    }
    final target = await showPageJumpDialog(
      context,
      page: _albumCurrentPage(total, pageSize),
      total: total,
      pageSize: pageSize,
    );
    if (target == null || !mounted) return;
    if (isLiveAlbumQueue &&
        target == (player.albumPage ?? 1) &&
        _tracks.length <= pageSize) {
      if (_isBrowsing) _returnToLiveQueue();
      return;
    }
    final pageData = prefetched != null && prefetched.page == target
        ? prefetched
        : await _fetchAlbumPage(albumId, target, pageSize);
    if (pageData != null) {
      _enterBrowsing(albumId, target, pageData.tracks);
    }
  }

  @override
  Widget build(BuildContext context) {
    AppLog.instance.trace(
      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build",
    );
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          AppLog.instance.trace(
            "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1",
          );
          return ListenableBuilder(
            listenable: widget.runtime,
            builder: (context, _) {
              AppLog.instance.trace(
                "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1",
              );

              final player = widget.runtime.player;
              _tracks = player.queue;
              final browsing = _isBrowsing;
              final displayTracks = browsing ? _browsingTracks : _tracks;
              final effectiveAlbumId = _effectiveAlbumId;
              final albumMeta = _resolvedAlbumMeta(effectiveAlbumId);
              final albumTotal = albumMeta.total;
              final albumPageSize = albumMeta.pageSize;
              final albumLastPage = albumTotal > albumPageSize
                  ? (albumTotal / albumPageSize).ceil().clamp(1, 10000)
                  : 1;
              final isLiveAlbumQueue =
                  player.queueSource == 'album' &&
                  player.sourceAlbumId == effectiveAlbumId &&
                  effectiveAlbumId.isNotEmpty;
              final canJumpAlbumPage =
                  effectiveAlbumId.isNotEmpty &&
                  !(isLiveAlbumQueue &&
                      albumTotal > 0 &&
                      albumTotal <= albumPageSize);
              final countLabel = browsing
                  ? (albumLastPage > 1
                        ? '第 $_browsingPage/$albumLastPage 页 · 共 $albumTotal 集'
                        : (albumTotal > 0
                              ? '共 $albumTotal 集'
                              : '第 $_browsingPage 页 · ${_browsingTracks.length} 集'))
                  : (isLiveAlbumQueue && albumTotal > _tracks.length
                        ? '${_tracks.length}/$albumTotal 集'
                        : '${_tracks.length} 集');
              return Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(
                        0,
                        constraints.maxHeight - _rowExtent - 4,
                      ),
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      AdaptiveText(
                                        '$countLabel · ${player.queueSource == 'album' ? '专辑播放' : player.queueSourceLabel}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                      if (player.queueSource == 'updates') ...[
                                        const SizedBox(height: 4),
                                        AdaptiveText(
                                          player.queueOrderLabel,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                PlaybackModeButton(runtime: widget.runtime),
                                IconButton(
                                  tooltip: '回到当前播放',
                                  onPressed: player.current == null
                                      ? null
                                      : _showCurrent,
                                  icon: const AppIcon(
                                    Icons.my_location_rounded,
                                    size: 20,
                                  ),
                                ),
                                TextButton(
                                  onPressed: _busy || _tracks.isEmpty
                                      ? null
                                      : () {
                                          AppLog.instance.trace(
                                            "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#1",
                                          );

                                          setState(() {
                                            AppLog.instance.trace(
                                              "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#1.closure#1",
                                            );
                                            _confirmClear = true;
                                          });
                                        },
                                  child: const Text('清空'),
                                ),
                              ],
                            ),
                          ),
                          if (_confirmClear)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Wrap(
                                alignment: WrapAlignment.center,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 12,
                                children: [
                                  const Text('清空当前播放列表？'),
                                  TextButton(
                                    onPressed: () {
                                      AppLog.instance.trace(
                                        "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#2",
                                      );

                                      setState(() {
                                        AppLog.instance.trace(
                                          "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#2.closure#1",
                                        );
                                        _confirmClear = false;
                                      });
                                    },
                                    child: const Text('保留列表'),
                                  ),
                                  TextButton(
                                    onPressed: _busy ? null : _clear,
                                    child: const Text('确认清空'),
                                  ),
                                ],
                              ),
                            ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Wrap(
                              spacing: 8,
                              children: [
                                TextButton.icon(
                                  key: const ValueKey('reversePlayerQueue'),
                                  onPressed:
                                      _busy ||
                                          browsing ||
                                          (_tracks.length < 2 &&
                                              player.queueSource != 'album')
                                      ? null
                                      : _reverse,
                                  icon: const AppIcon(
                                    Icons.swap_vert_rounded,
                                    size: 20,
                                  ),
                                  label: const Text('倒序'),
                                ),
                                if (canJumpAlbumPage)
                                  TextButton(
                                    key: const ValueKey('jumpPlayerQueuePage'),
                                    onPressed: _busy
                                        ? null
                                        : _openAlbumPageJump,
                                    child: Text(
                                      albumLastPage > 1
                                          ? '选集 · ${_albumCurrentPage(albumTotal, albumPageSize)}/$albumLastPage 页'
                                          : '选集',
                                    ),
                                  ),
                                if (browsing)
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : _returnToLiveQueue,
                                    child: const Text('返回当前队列'),
                                  ),
                                if (!browsing &&
                                    player.queueSource == 'album' &&
                                    player.sourceAlbumId.isNotEmpty)
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () {
                                            AppLog.instance.trace(
                                              "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#3",
                                            );
                                            _run(() {
                                              AppLog.instance.trace(
                                                "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#3.closure#1",
                                              );
                                              return player.refreshAlbumTail(
                                                player.sourceAlbumId,
                                              );
                                            });
                                          },
                                    child: const Text('检查专辑更新'),
                                  ),
                              ],
                            ),
                          ),
                          if (_error != null)
                            Padding(
                              padding: const EdgeInsets.all(8),
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 4,
                    child: _busy ? const LinearProgressIndicator() : null,
                  ),
                  Expanded(
                    child: displayTracks.isEmpty
                        ? const Center(child: Text('队列为空'))
                        : AppScrollbar(
                            controller: _scroll,
                            child: ReorderableListView.builder(
                              key: const ValueKey('playerQueueScroll'),
                              scrollController: _scroll,
                              padding: EdgeInsets.zero,
                              itemExtent: _rowExtent,
                              itemCount: displayTracks.length,
                              buildDefaultDragHandles: false,
                              onReorderItem: (from, to) {
                                AppLog.instance.trace(
                                  "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#4",
                                );

                                if (_isBrowsing) return;
                                _run(() {
                                  AppLog.instance.trace(
                                    "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#4.closure#1",
                                  );
                                  return player.moveQueueItem(from, to);
                                });
                              },
                              itemBuilder: (context, index) {
                                AppLog.instance.trace(
                                  "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5",
                                );

                                final track = displayTracks[index];
                                final isCurrent = browsing
                                    ? track.id == player.current?.id
                                    : index == player.cursor;
                                final rawOrder =
                                    track.officialPosition ?? track.orderNo;
                                final episodeLabel =
                                    rawOrder != null && rawOrder > 0
                                    ? '$rawOrder'
                                    : '${((_browsingPage ?? 1) - 1) * albumPageSize + index + 1}';
                                return ListTile(
                                  key: ValueKey(
                                    browsing
                                        ? 'browse:$_browsingPage:$index:${track.id}'
                                        : 'queue:$index:${track.id}',
                                  ),
                                  selected: isCurrent,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  selectedTileColor: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHigh,
                                  minTileHeight: _rowExtent,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  minVerticalPadding: 4,
                                  minLeadingWidth: 48,
                                  horizontalTitleGap: 8,
                                  leading: browsing
                                      ? SizedBox(
                                          width: 48,
                                          height: 48,
                                          child: Center(
                                            child: isCurrent
                                                ? const AppIcon(Icons.graphic_eq)
                                                : Text(
                                                    episodeLabel,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .bodySmall,
                                                  ),
                                          ),
                                        )
                                      : ReorderableDragStartListener(
                                          index: index,
                                          enabled: !_busy,
                                          child: Tooltip(
                                            message: '拖动调整顺序',
                                            child: SizedBox(
                                              width: 48,
                                              height: 48,
                                              child: AppIcon(
                                                isCurrent
                                                    ? Icons.graphic_eq
                                                    : Icons.drag_handle,
                                              ),
                                            ),
                                          ),
                                        ),
                                  title: AdaptiveText(
                                    track.title.isEmpty
                                        ? track.id
                                        : track.title,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium,
                                  ),
                                  subtitle: track.album.isEmpty
                                      ? null
                                      : AdaptiveText(
                                          track.album,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        ),
                                  onTap: _busy
                                      ? null
                                      : () {
                                          AppLog.instance.trace(
                                            "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5.closure#1",
                                          );
                                          _run(() {
                                            AppLog.instance.trace(
                                              "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5.closure#1.closure#1",
                                            );
                                            if (browsing) {
                                              return _playBrowsedTrack(track);
                                            }
                                            return player.playQueueItem(index);
                                          });
                                        },
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: '下一集播放',
                                        icon: const AppIcon(Icons.playlist_play),
                                        onPressed: _busy || isCurrent
                                            ? null
                                            : () {
                                                AppLog.instance.trace(
                                                  "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5.closure#2",
                                                );
                                                _run(() {
                                                  AppLog.instance.trace(
                                                    "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5.closure#2.closure#1",
                                                  );
                                                  return player.playNext(track);
                                                });
                                              },
                                      ),
                                      if (!browsing)
                                        IconButton(
                                          tooltip: '移出队列',
                                          icon: const AppIcon(Icons.close),
                                          onPressed: _busy
                                              ? null
                                              : () {
                                                  AppLog.instance.trace(
                                                    "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5.closure#3",
                                                  );
                                                  _run(() {
                                                    AppLog.instance.trace(
                                                      "lib/pages/player_queue_panel.dart::_PlayerQueuePanelState.build.closure#1.closure#1.closure#5.closure#3.closure#1",
                                                    );
                                                    return player.removeQueueItem(
                                                      index,
                                                    );
                                                  });
                                                },
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
