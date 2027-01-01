import 'dart:async';

import 'package:flutter/services.dart';

import 'app_log.dart';
import 'audio_driver.dart';

/// Native AVPlayer-backed AudioDriver for iOS.
/// Keeps media playback, audio session focus, and interruption recovery inside
/// iOS system frameworks while leaving PlayerService unchanged.
class IosAudioDriver implements AudioDriver {
  IosAudioDriver() {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.new',
    );
  }

  static const _commandsChannel = MethodChannel('teikengstudio.xmplus/audio');
  static const _eventsChannel = EventChannel(
    'teikengstudio.xmplus/audio-events',
  );

  final _events = StreamController<AudioSnapshot>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  Future<void> _commands = Future<void>.value();
  int _epoch = 0;
  bool _closed = false;

  @override
  Stream<AudioSnapshot> get snapshots {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.snapshots.get',
    );
    _ensureListening();
    return _events.stream;
  }

  void _ensureListening() {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver._ensureListening',
    );
    if (_subscription != null || _closed) return;
    _subscription = _eventsChannel.receiveBroadcastStream().listen(
      (value) {
        AppLog.instance.trace(
          'lib/services/ios_audio_driver.dart::IosAudioDriver._ensureListening.closure#1',
        );
        if (_closed || _events.isClosed || value is! Map) return;
        final state = Map<Object?, Object?>.from(value);
        final epoch = state['epoch'];
        final position = state['position'];
        final duration = state['duration'];
        if (epoch is! int || position is! num || duration is! num) return;
        final error = state['error'] as String?;
        final detail = state['errorDetail'] as String?;
        if (error != null) {
          AppLog.instance.write(
            AppLogLevel.warning,
            'audio',
            'iOS audio playback failed',
            data: {
              'epoch': epoch,
              'error': error,
              if (detail != null && detail.isNotEmpty) 'detail': detail,
            },
            localOnly: true,
          );
        }
        _events.add(
          AudioSnapshot(
            epoch: epoch,
            playing: state['playing'] == true,
            buffering: state['buffering'] == true,
            completed: state['completed'] == true,
            position: position.toDouble(),
            duration: duration.toDouble(),
            error: error,
          ),
        );
      },
      onError: (Object error, StackTrace stack) {
        AppLog.instance.trace(
          'lib/services/ios_audio_driver.dart::IosAudioDriver._ensureListening.closure#2',
        );
        AppLog.instance.write(
          AppLogLevel.error,
          'audio',
          'iOS audio event stream failed',
          error: error,
          stackTrace: stack,
          promptUser: true,
        );
        if (!_closed && !_events.isClosed) {
          _events.add(
            AudioSnapshot(
              epoch: _epoch,
              error: '音频播放失败，请重试',
              failure: error,
              stackTrace: stack,
              failureRecorded: true,
            ),
          );
        }
      },
    );
  }

  Future<T> _run<T>(Future<T> Function() action) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver._run',
    );
    final result = _commands.then<T>((_) async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver._run.closure#1',
      );
      return action();
    });
    _commands = result.then<void>(
      (_) {
        AppLog.instance.trace(
          'lib/services/ios_audio_driver.dart::IosAudioDriver._run.closure#2',
        );
      },
      onError: (Object _, StackTrace __) {
        AppLog.instance.trace(
          'lib/services/ios_audio_driver.dart::IosAudioDriver._run.closure#3',
        );
      },
    );
    return result;
  }

  @override
  Future<void> open(
    Uri localUri, {
    required int epoch,
    bool retainFocus = false,
    double startPosition = 0,
  }) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.open',
    );
    requireLocalAudio(localUri);
    _ensureListening();
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.open.closure#1',
      );
      if (_closed) return;
      _epoch = epoch;
      await _commandsChannel.invokeMethod<void>('open', {
        'uri': localUri.toString(),
        'epoch': epoch,
        'start': startPosition,
      });
    });
  }

  @override
  Future<AudioPlayResult> play() {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.play',
    );
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.play.closure#1',
      );
      if (_closed) return AudioPlayResult.cancelled;
      final outcome = await _commandsChannel.invokeMethod<String>('play');
      if (_closed) return AudioPlayResult.cancelled;
      if (outcome == 'focusDenied') return AudioPlayResult.focusDenied;
      return AudioPlayResult.started;
    });
  }

  @override
  Future<void> pause({bool retainFocus = false}) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.pause',
    );
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.pause.closure#1',
      );
      if (_closed) return;
      await _commandsChannel.invokeMethod<void>('pause', retainFocus);
    });
  }

  @override
  Future<void> stop({bool retainFocus = false}) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.stop',
    );
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.stop.closure#1',
      );
      if (_closed) return;
      await _commandsChannel.invokeMethod<void>('stop', retainFocus);
    });
  }

  @override
  Future<void> seek(double seconds) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.seek',
    );
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.seek.closure#1',
      );
      if (_closed) return;
      await _commandsChannel.invokeMethod<void>('seek', seconds);
    });
  }

  @override
  Future<void> setRate(double rate) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.setRate',
    );
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.setRate.closure#1',
      );
      if (_closed) return;
      await _commandsChannel.invokeMethod<void>('rate', rate);
    });
  }

  @override
  Future<void> setVolume(double volume) {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.setVolume',
    );
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.setVolume.closure#1',
      );
      if (_closed) return;
      await _commandsChannel.invokeMethod<void>(
        'volume',
        volume.clamp(0.0, 1.0).toDouble(),
      );
    });
  }

  @override
  Future<void> close() {
    AppLog.instance.trace(
      'lib/services/ios_audio_driver.dart::IosAudioDriver.close',
    );
    _closed = true;
    return _run(() async {
      AppLog.instance.trace(
        'lib/services/ios_audio_driver.dart::IosAudioDriver.close.closure#1',
      );
      try {
        await _commandsChannel.invokeMethod<void>('close');
      } catch (error, stack) {
        AppLog.instance.write(
          AppLogLevel.warning,
          'audio',
          'Closing iOS audio player failed',
          error: error,
          stackTrace: stack,
          promptUser: false,
        );
      }
      await _subscription?.cancel();
      _subscription = null;
      if (!_events.isClosed) {
        await _events.close();
      }
    });
  }
}
