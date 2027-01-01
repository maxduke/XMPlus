import 'package:pub_semver/pub_semver.dart';

import '../storage/app_storage.dart';
import 'app_log.dart';
import 'update_service.dart';

class Announcement {
  const Announcement._(
    this.id,
    this.title,
    this.markdown,
    this.minReadSeconds,
    this.once,
  );

  final String id, title, markdown;
  final int minReadSeconds;
  final bool once;

  static List<Announcement> pending(
    Object? feed,
    String? version,
    Set<String> read,
  ) {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::Announcement.pending',
    );
    if (feed is! List || feed.isEmpty) return const [];
    final current = _version(version);
    final seen = <String>{};
    final result = <Announcement>[];
    for (final item in feed) {
      if (item is! Map) {
        AppLog.instance.write(
          AppLogLevel.warning,
          'announcements',
          '公告字段格式无效，已跳过',
          localOnly: true,
        );
        continue;
      }
      final id = item['id'];
      final mode = item['mode'];
      final title = item['title'] ?? '公告';
      final markdown = item['markdown'];
      final seconds = item['minReadSeconds'] ?? 0;
      if (id is! String ||
          id.trim().isEmpty ||
          (mode != 'once' && mode != 'always') ||
          title is! String ||
          title.trim().isEmpty ||
          markdown is! String ||
          markdown.trim().isEmpty ||
          seconds is! int ||
          seconds < 0) {
        AppLog.instance.write(
          AppLogLevel.warning,
          'announcements',
          '公告字段格式无效，已跳过',
          localOnly: true,
        );
        continue;
      }
      if (!_matches(current, item['minVersion'], item['maxVersion']) ||
          !seen.add(id) ||
          mode == 'once' && read.contains(id)) {
        continue;
      }
      // A unit mistake in a remote feed must not lock the startup dialog.
      if (seconds > 60) {
        AppLog.instance.write(
          AppLogLevel.warning,
          'announcements',
          '公告阅读等待时间超过上限，已限制为 60 秒',
          localOnly: true,
        );
      }
      result.add(
        Announcement._(
          id,
          title,
          markdown,
          seconds > 60 ? 60 : seconds,
          mode == 'once',
        ),
      );
    }
    return result;
  }

  static Version? _version(Object? text) {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::Announcement._version',
    );
    if (text is! String) return null;
    try {
      return UpdateRelease.precedence(UpdateRelease.parseVersion(text));
    } on FormatException {
      return null;
    }
  }

  static bool _matches(Version? current, Object? min, Object? max) {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::Announcement._matches',
    );
    // Invalid bounds must not silently broaden the audience.
    if (min == null && max == null) return true;
    if (current == null) return false;
    if (min != null) {
      final lower = _version(min);
      if (lower == null) {
        AppLog.instance.write(
          AppLogLevel.warning,
          'announcements',
          '公告最低版本格式无效，已跳过',
          localOnly: true,
        );
        return false;
      }
      if (current < lower) return false;
    }
    if (max == null) return true;
    final upper = _version(max);
    if (upper == null) {
      AppLog.instance.write(
        AppLogLevel.warning,
        'announcements',
        '公告最高版本格式无效，已跳过',
        localOnly: true,
      );
      return false;
    }
    return current <= upper;
  }
}

class AnnouncementService {
  AnnouncementService(this.storage) {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::AnnouncementService.new',
    );
  }

  final AppStorage storage;

  // Remote startup announcements/promotions are disabled in this fork.
  Future<List<Announcement>> fetch(Future<String?> installedVersion) async {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::AnnouncementService.fetch',
    );
    return const <Announcement>[];
  }

  Future<void> acknowledge(Announcement announcement) async {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::AnnouncementService.acknowledge',
    );
  }

  void dispose() {
    AppLog.instance.trace(
      'lib/services/announcement_service.dart::AnnouncementService.dispose',
    );
  }
}
