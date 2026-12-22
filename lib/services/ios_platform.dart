import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'app_log.dart';

/// iOS platform operations bridged to native UIKit/Foundation APIs.
class IosPlatform {
  static const _channel = MethodChannel('teikengstudio.xmplus/platform');
  static const _mediaChannel = MethodChannel('teikengstudio.xmplus/media');

  static Future<Uri?> exportLogSnapshot(LogSnapshot snapshot, String fileName) {
    AppLog.instance.trace(
      'lib/services/ios_platform.dart::IosPlatform.exportLogSnapshot',
    );
    return AppLog.instance.runWithErrorScope(() async {
      AppLog.instance.trace(
        'lib/services/ios_platform.dart::IosPlatform.exportLogSnapshot.closure#1',
      );

      if (!RegExp(r'^XMPlus-[A-Za-z0-9_-]+\.log$').hasMatch(fileName)) {
        throw const FormatException('日志文件名无效');
      }
      if (snapshot.tailLength > 1024 * 1024) {
        throw StateError('日志保留片段超过安全上限');
      }
      final header = snapshot.warningHeader;
      final warningPrefix = header.isEmpty
          ? ''
          : '${AppLog.redact(utf8.decode(header))}\n';
      if (utf8.encode(warningPrefix).length > 64 * 1024) {
        throw StateError('日志写入失败说明超过安全上限');
      }
      File? tail;
      var tailCreated = false;
      try {
        if (snapshot.totalBytes > snapshot.length + header.length) {
          final cache = await getTemporaryDirectory();
          tail = File(
            p.join(cache.path, 'xmplus-log-export-${const Uuid().v4()}.tmp'),
          );
          await tail.create(exclusive: true);
          tailCreated = true;
          final output = tail.openWrite(mode: FileMode.writeOnlyAppend);
          var suffixFailed = false;
          try {
            var count = 0;
            await for (final bytes in snapshot.openSuffix()) {
              count += bytes.length;
              if (count > 1024 * 1024 + 64 * 1024) {
                throw StateError('日志保留片段超过安全上限');
              }
              output.add(bytes);
            }
            await output.flush();
          } catch (_) {
            suffixFailed = true;
            rethrow;
          } finally {
            try {
              await output.close();
            } catch (error, stack) {
              AppLog.instance.write(
                AppLogLevel.warning,
                'log_export',
                'Closing iOS log export fragment failed',
                error: error,
                stackTrace: stack,
                promptUser: false,
              );
              if (!suffixFailed) rethrow;
            }
          }
        }
        final uri = await _invoke<String>('exportLogSnapshot', {
          'sourcePath': snapshot.sourcePath,
          'length': snapshot.length,
          'tailPath': tail?.path,
          'fileName': fileName,
          'warningPrefix': warningPrefix,
        });
        if (uri == null || uri.isEmpty) return null;
        return Uri.tryParse(uri);
      } finally {
        if (tailCreated && tail != null) {
          try {
            await tail.delete();
          } catch (error, stack) {
            AppLog.instance.write(
              AppLogLevel.warning,
              'platform',
              '日志导出临时片段清理失败',
              error: error,
              stackTrace: stack,
              promptUser: false,
            );
          }
        }
      }
    });
  }

  static Future<T?> _invoke<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) {
    AppLog.instance.trace('lib/services/ios_platform.dart::IosPlatform._invoke');
    return AppLog.instance.runWithErrorScope(() async {
      AppLog.instance.trace(
        'lib/services/ios_platform.dart::IosPlatform._invoke.closure#1',
      );

      if (AppLog.instance.level == AppLogLevel.debug) {
        AppLog.instance.write(
          AppLogLevel.debug,
          'platform',
          'MethodChannel call',
          data: {
            'channel': _channel.name,
            'method': method,
            'arguments': arguments,
          },
        );
      }
      try {
        final result = await _channel.invokeMethod<T>(method, arguments);
        if (AppLog.instance.level == AppLogLevel.debug) {
          AppLog.instance.write(
            AppLogLevel.debug,
            'platform',
            'MethodChannel result',
            data: {
              'channel': _channel.name,
              'method': method,
              'result': result,
            },
          );
        }
        return result;
      } catch (error, stack) {
        AppLog.instance.write(
          AppLogLevel.error,
          'platform',
          'MethodChannel failed',
          data: {
            'channel': _channel.name,
            'method': method,
            'arguments': arguments,
          },
          error: error,
          stackTrace: stack,
        );
        rethrow;
      }
    });
  }

  static Future<int> availableBytes(String path) {
    AppLog.instance.trace(
      'lib/services/ios_platform.dart::IosPlatform.availableBytes',
    );
    return AppLog.instance.runWithErrorScope(() async {
      AppLog.instance.trace(
        'lib/services/ios_platform.dart::IosPlatform.availableBytes.closure#1',
      );

      final bytes = await _invoke<int>('availableBytes', {'path': path});
      if (bytes == null || bytes < 0) throw const FormatException('无法查询可用空间');
      return bytes;
    });
  }

  static Future<void> excludeFromBackup(String path) {
    AppLog.instance.trace(
      'lib/services/ios_platform.dart::IosPlatform.excludeFromBackup',
    );
    return AppLog.instance.runWithErrorScope(() async {
      AppLog.instance.trace(
        'lib/services/ios_platform.dart::IosPlatform.excludeFromBackup.closure#1',
      );
      try {
        await _invoke<bool>('excludeFromBackup', {'path': path});
      } catch (error, stack) {
        AppLog.instance.write(
          AppLogLevel.warning,
          'platform',
          'Excluding iOS path from backup failed',
          error: error,
          stackTrace: stack,
          promptUser: false,
        );
      }
    });
  }

  static Future<void> openAudioFile(String path) {
    AppLog.instance.trace(
      'lib/services/ios_platform.dart::IosPlatform.openAudioFile',
    );
    return _invoke<void>('openAudioFile', {'path': path});
  }

  static Future<Map<String, dynamic>> probeAudio(String path) async {
    AppLog.instance.trace(
      'lib/services/ios_platform.dart::IosPlatform.probeAudio',
    );
    final raw = await _mediaChannel.invokeMethod<Object?>('probe', {
      'path': path,
    });
    if (raw is! Map) {
      throw const FormatException('无法识别本机音频');
    }
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String) continue;
      final value = entry.value;
      if (value is Map) {
        result[key] = Map<String, dynamic>.from(value);
      } else if (value is List) {
        final items = <dynamic>[];
        for (final item in value) {
          items.add(item is Map ? Map<String, dynamic>.from(item) : item);
        }
        result[key] = items;
      } else {
        result[key] = value;
      }
    }
    return result;
  }

  static Future<void> exportM4a({
    required String sourcePath,
    required String targetPath,
    required Map<String, String> tags,
    bool passthrough = false,
    String? coverPath,
  }) async {
    AppLog.instance.trace(
      'lib/services/ios_platform.dart::IosPlatform.exportM4a',
    );
    await _mediaChannel.invokeMethod<void>('exportM4a', {
      'sourcePath': sourcePath,
      'targetPath': targetPath,
      'tags': tags,
      'passthrough': passthrough,
      if (coverPath != null) 'coverPath': coverPath,
    });
  }
}
