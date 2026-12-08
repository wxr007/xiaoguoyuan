import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'background_downloads.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'models.dart';
import 'nas_upload.dart';
import 'nas_upload_channel.dart';

enum NasUploadState {
  queued,
  uploading,
  uploaded,
  existing,
  skipped,
  failed,
  cancelled,
}

/// 「上传」列表里的一条：一集视频的上传状态。
class NasUploadItem {
  NasUploadItem(this.id, this.job, {this.skipUploaded = true})
    : drama = job.drama,
      number = job.episode.number;

  final int id;
  final DownloadJob job;
  final Drama drama;
  final int number;

  /// 已上传过的集是否跳过（自动上传用）；手动上传传 false，会重新覆盖。
  final bool skipUploaded;

  /// 点过「重新上传」：不管标记，这一次强制重传。
  bool force = false;
  NasUploadState state = NasUploadState.queued;
  int sent = 0;
  int size = 0;
  String message = '';

  String get title => '${drama.title} 第 $number 集';

  /// 这一集的字节数，没读到文件时退回下载记录里的大小。
  int get bytes => size > 0 ? size : job.bytes;

  bool get finished =>
      state != NasUploadState.queued && state != NasUploadState.uploading;

  bool get succeeded =>
      state == NasUploadState.uploaded || state == NasUploadState.existing;

  double get progress => switch (state) {
    NasUploadState.uploaded || NasUploadState.existing => 1.0,
    NasUploadState.uploading when size > 0 => (sent / size).clamp(0.0, 1.0),
    _ => 0.0,
  };

  String get stateLabel => switch (state) {
    NasUploadState.queued => '等待上传',
    NasUploadState.uploading => '正在上传',
    NasUploadState.uploaded => '已上传',
    NasUploadState.existing => 'NAS 已有',
    NasUploadState.skipped => '已跳过',
    NasUploadState.failed => '上传失败',
    NasUploadState.cancelled => '已中止',
  };
}

/// NAS 上传队列：和下载列表一样逐集显示，上传跑在主 isolate。
///
/// Android 上会拉起前台服务，让息屏或切到后台时进程和网络不被挂起；
/// 进度通过 [NasUploadChannel] 同步给服务，通知栏里能一直看到百分比。
class NasUploadTask extends ChangeNotifier {
  NasUploadTask._();

  static final instance = NasUploadTask._();

  static const _notifyInterval = Duration(milliseconds: 250);

  final _items = <NasUploadItem>[];
  AppRepository? _repository;
  LocalStore? _store;
  bool _running = false;
  bool _cancelled = false;
  bool _disposed = false;
  NasUploadItem? _current;
  String? _error;
  int _nextId = 0;
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPublish = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastServiceCheck = DateTime.fromMillisecondsSinceEpoch(0);

  List<NasUploadItem> get items => _items;
  bool get running => _running;
  bool get cancelled => _cancelled;
  String? get error => _error;

  /// 还没传完的集数（等待中 + 正在上传）。
  int get active => _items.where((item) => !item.finished).length;

  int get finishedCount => _items.where((item) => item.finished).length;

  /// 整个列表的字节进度，用于通知栏和页签。
  double get percent {
    var total = 0;
    var done = 0;
    for (final item in _items) {
      total += item.bytes;
      if (item.succeeded) {
        done += item.bytes;
      } else if (item.state == NasUploadState.uploading) {
        done += item.sent;
      }
    }
    if (total <= 0) return 0.0;
    return (done / total).clamp(0.0, 1.0);
  }

  void enqueue({
    required AppRepository repository,
    required LocalStore store,
    required Iterable<DownloadJob> jobs,
    bool skipUploaded = true,
  }) {
    _repository = repository;
    _store = store;
    final known = {
      for (final item in _items)
        if (!item.finished) item.job.id,
    };
    var added = 0;
    for (final job in jobs) {
      if (!known.add(job.id)) continue;
      _items.add(NasUploadItem(++_nextId, job, skipUploaded: skipUploaded));
      added++;
    }
    if (added == 0) return;
    _notify(force: true);
    unawaited(_pump());
  }

  /// 重新上传：不管本地标记，这一集再传一次。
  void retry(NasUploadItem item) {
    if (!item.finished) return;
    item
      ..state = NasUploadState.queued
      ..force = true
      ..sent = 0
      ..size = 0
      ..message = '';
    _notify(force: true);
    unawaited(_pump());
  }

  /// 中止：当前这一集传完后停下，还没开始的集标记为已中止。
  void cancel() {
    if (!_running || _cancelled) return;
    _cancelled = true;
    _notify(force: true);
  }

  void clearFinished() {
    _items.removeWhere((item) => item.finished);
    _notify(force: true);
  }

  Future<void> _pump() async {
    if (_running || _disposed) return;
    final repository = _repository;
    final store = _store;
    if (repository == null || store == null) return;
    _error = null;
    while (!_disposed) {
      final queued = [
        for (final item in _items)
          if (item.state == NasUploadState.queued) item,
      ];
      if (queued.isEmpty) break;
      _running = true;
      _cancelled = false;
      _notify(force: true);
      if (Platform.isAndroid) {
        try {
          await BackgroundDownloads.ensureStarted();
        } catch (error) {
          DiaryService.add('[NAS] 后台上传服务启动失败：$error');
        }
      }
      try {
        final resend = <NasUploadItem>[];
        final skippable = <NasUploadItem>[];
        for (final item in queued) {
          (item.force || !item.skipUploaded ? resend : skippable).add(item);
        }
        if (resend.isNotEmpty) {
          await uploadToNas(
            repository,
            store,
            [for (final item in resend) item.job],
            skipUploaded: false,
            cancelled: () => _cancelled,
            onProgress: _onProgress,
            onEvent: _onEvent,
          );
        }
        if (!_cancelled && skippable.isNotEmpty) {
          await uploadToNas(
            repository,
            store,
            [for (final item in skippable) item.job],
            skipUploaded: true,
            cancelled: () => _cancelled,
            onProgress: _onProgress,
            onEvent: _onEvent,
          );
        }
      } catch (error) {
        _error = '$error';
        DiaryService.add('[NAS] 上传失败：$error');
        for (final item in queued) {
          if (item.finished) continue;
          item
            ..state = NasUploadState.failed
            ..message = '$error';
        }
      } finally {
        for (final item in queued) {
          if (item.state == NasUploadState.queued ||
              item.state == NasUploadState.uploading) {
            item.state = NasUploadState.cancelled;
          }
        }
        _current = null;
        // 和下载列表一样：传成功（含 NAS 上已有）的直接从列表消失，
        // 只把失败、跳过、中止的留下来。
        _items.removeWhere((item) => item.succeeded);
        _running = false;
        _notify(force: true);
        unawaited(NasUploadChannel.publish(null));
      }
      if (_cancelled) break;
    }
  }

  void _onEvent(
    DownloadJob job,
    NasUploadPhase phase,
    String message,
    int bytes,
  ) {
    final item = _itemFor(job);
    if (item == null) return;
    final size = bytes > 0 ? bytes : item.job.bytes;
    switch (phase) {
      case NasUploadPhase.start:
        item
          ..state = NasUploadState.uploading
          ..sent = 0
          ..message = '';
        if (size > 0) item.size = size;
        _current = item;
      case NasUploadPhase.existing:
      case NasUploadPhase.uploaded:
        item.state = phase == NasUploadPhase.existing
            ? NasUploadState.existing
            : NasUploadState.uploaded;
        item
          ..sent = size
          ..size = size
          ..message = message;
        if (identical(_current, item)) _current = null;
      case NasUploadPhase.skipped:
        item
          ..state = NasUploadState.skipped
          ..message = message;
      case NasUploadPhase.failed:
        item
          ..state = NasUploadState.failed
          ..message = message;
        if (identical(_current, item)) _current = null;
    }
    _notify(force: true);
  }

  void _onProgress(NasUploadProgress progress) {
    final current = _current;
    if (current != null && current.state == NasUploadState.uploading) {
      current.sent = progress.sent;
      if (progress.size > 0) current.size = progress.size;
    }
    final now = DateTime.now();
    if (now.difference(_lastPublish).inMilliseconds >= 1000) {
      _lastPublish = now;
      unawaited(
        NasUploadChannel.publish(
          NasUploadStatus(
            percent: percent,
            label: progress.label,
            done: finishedCount,
            total: _items.length,
            at: now.millisecondsSinceEpoch,
          ),
        ),
      );
    }
    if (now.difference(_lastServiceCheck).inMilliseconds >= 15000) {
      _lastServiceCheck = now;
      unawaited(_keepAlive());
    }
    _notify();
  }

  NasUploadItem? _itemFor(DownloadJob job) {
    for (final item in _items) {
      if (item.job.id == job.id && !item.finished) return item;
    }
    return null;
  }

  /// 保险：上传期间前台服务若被系统回收，就重新拉起来，避免息屏后进度断掉。
  Future<void> _keepAlive() async {
    if (!Platform.isAndroid) return;
    if (await NasUploadChannel.isServiceRunning()) return;
    try {
      await BackgroundDownloads.ensureStarted();
    } catch (error) {
      DiaryService.add('[NAS] 后台上传服务重启失败：$error');
    }
  }

  void _notify({bool force = false}) {
    final now = DateTime.now();
    if (!force && now.difference(_lastNotify) < _notifyInterval) return;
    _lastNotify = now;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
