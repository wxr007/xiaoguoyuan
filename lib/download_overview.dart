import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'local_store.dart';
import 'models.dart';

class DownloadOverview extends ChangeNotifier {
  DownloadOverview(this.repository, this.store, {this.interval = _interval}) {
    store.addListener(_sync);
    _sync();
  }

  static const _interval = Duration(seconds: 2);
  final AppRepository repository;
  final LocalStore store;
  final Duration interval;
  Timer? _timer;
  int? _epoch;
  int _request = 0;
  bool _loading = false;
  bool _disposed = false;
  List<DownloadJob> _jobs = const [];
  final completedCounts = ValueNotifier<Map<String, int>>(const {});
  final _speeds = <String, double>{};
  final _samples = <String, (int, DateTime)>{};

  double speedOf(String id) => _speeds[id] ?? 0;

  bool get available => store.canDownload && repository.supportsDownloads;
  List<DownloadJob> get jobs => _jobs;
  int get active => _jobs.where((job) => job.active || job.converting).length;
  int get completed => _jobs.where((job) => job.completed).length;
  int get completedBytes => _jobs
      .where((job) => job.completed)
      .fold(0, (total, job) => total + job.bytes);
  DownloadJob? get current =>
      _jobs.where((job) => job.state == 'downloading').firstOrNull ??
      _jobs.where((job) => job.active).firstOrNull;

  void _sync() {
    if (!available) {
      _stop();
      return;
    }
    if (_epoch != store.profileEpoch) {
      _epoch = store.profileEpoch;
      _request++;
      _loading = false;
      _replace(const []);
    }
    if (_timer == null) {
      _timer = Timer.periodic(interval, (_) => refresh());
      refresh();
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _epoch = null;
    _request++;
    _loading = false;
    _replace(const []);
  }

  static String _signature(List<DownloadJob> jobs) => [
    for (final job in jobs)
      '${job.id}|${job.state}|${job.progress}|${job.bytes}|${job.total}|'
          '${job.actualQuality}|${job.error}|${job.drama.title}',
  ].join('\n');

  void _sample(List<DownloadJob> jobs) {
    final now = DateTime.now();
    final active = <String>{};
    for (final job in jobs) {
      if (job.state != 'downloading') continue;
      active.add(job.id);
      final previous = _samples[job.id];
      _samples[job.id] = (job.bytes, now);
      if (previous == null) continue;
      final seconds = now.difference(previous.$2).inMilliseconds / 1000;
      if (seconds < 0.4) continue;
      final delta = job.bytes - previous.$1;
      _speeds[job.id] = delta > 0 ? delta / seconds : 0;
    }
    _speeds.removeWhere((id, _) => !active.contains(id));
    _samples.removeWhere((id, _) => !active.contains(id));
  }

  void _replace(List<DownloadJob> jobs) {
    if (identical(jobs, _jobs) || _signature(jobs) == _signature(_jobs)) {
      return;
    }
    _jobs = jobs;
    _syncCompletedCounts(jobs);
    if (!_disposed) notifyListeners();
  }

  void _syncCompletedCounts(List<DownloadJob> jobs) {
    final next = <String, int>{};
    for (final job in jobs) {
      if (!job.completed) continue;
      next.update(job.drama.id, (count) => count + 1, ifAbsent: () => 1);
    }
    final current = completedCounts.value;
    if (next.length == current.length &&
        next.entries.every((entry) => current[entry.key] == entry.value)) {
      return;
    }
    completedCounts.value = Map.unmodifiable(next);
  }

  Future<void> refresh() async {
    if (_loading || !available) return;
    _loading = true;
    final request = _request;
    try {
      final jobs = await repository.downloads();
      if (!_disposed && request == _request) {
        _sample(jobs);
        _replace(jobs);
      }
    } catch (_) {
    } finally {
      if (request == _request) _loading = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    completedCounts.dispose();
    store.removeListener(_sync);
    super.dispose();
  }
}
