import 'dart:convert';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// 上传进度的简要状态，用于和后台服务（另一个 isolate）同步。
class NasUploadStatus {
  const NasUploadStatus({
    required this.percent,
    required this.label,
    this.done = 0,
    this.total = 0,
    this.at = 0,
  });

  final double percent;
  final String label;
  final int done;
  final int total;

  /// 最后一次更新的时间戳；进程被杀后留下的旧状态靠它判断过期。
  final int at;

  Map<String, Object?> toJson() => {
    'percent': percent,
    'label': label,
    'done': done,
    'total': total,
    'at': at,
  };

  static NasUploadStatus? fromJson(Object? value) {
    if (value is! Map) return null;
    final percent = value['percent'];
    return NasUploadStatus(
      percent: percent is num ? percent.toDouble().clamp(0.0, 1.0) : 0.0,
      label: '${value['label'] ?? ''}',
      done: value['done'] is num ? (value['done'] as num).toInt() : 0,
      total: value['total'] is num ? (value['total'] as num).toInt() : 0,
      at: value['at'] is num ? (value['at'] as num).toInt() : 0,
    );
  }
}

/// 主 isolate 与前台服务 isolate 之间共享的上传状态。
///
/// 上传本身跑在主 isolate，前台服务只负责让进程和网络在息屏后继续存活；
/// 服务里的任务处理器通过这里的数据知道上传还没结束，并把进度写进通知。
class NasUploadChannel {
  static const key = 'nasUpload';

  static Future<bool> isServiceRunning() async {
    try {
      return await FlutterForegroundTask.isRunningService;
    } catch (_) {
      return false;
    }
  }

  static Future<void> publish(NasUploadStatus? status) async {
    try {
      if (status == null) {
        await FlutterForegroundTask.removeData(key: key);
        return;
      }
      await FlutterForegroundTask.saveData(
        key: key,
        value: jsonEncode(status.toJson()),
      );
    } catch (_) {}
  }

  static Future<NasUploadStatus?> read() async {
    try {
      final raw = await FlutterForegroundTask.getData<Object>(key: key);
      if (raw is Map) return NasUploadStatus.fromJson(raw);
      if (raw is String && raw.trim().isNotEmpty) {
        return NasUploadStatus.fromJson(jsonDecode(raw));
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 读取仍在进行中的上传状态；超过 5 分钟没有更新就当作遗留状态清掉。
  static Future<NasUploadStatus?> readActive() async {
    final status = await read();
    if (status == null) return null;
    final age = DateTime.now().millisecondsSinceEpoch - status.at;
    if (status.at > 0 && age > 5 * 60 * 1000) {
      await publish(null);
      return null;
    }
    return status;
  }
}
