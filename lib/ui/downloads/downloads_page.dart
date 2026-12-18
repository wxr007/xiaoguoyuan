import 'dart:async';

import 'package:flutter/material.dart';

import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../nas_upload_task.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../nas/nas_library_page.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'download_actions.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

typedef _View = ({
  List<DownloadJob> pending,
  List<DownloadedDrama> downloaded,
  List<SourceSite> sources,
  String source,
  Set<String>? selection,
});

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 4, vsync: this)
    ..addListener(_tabChanged);
  final _sources = ['', '', '', ''];
  Set<String>? _selection;
  bool _busy = false;
  final _enteredJobs = <Object>{};

  bool get _pendingTab => _tabs.index == 0;
  bool get _downloadedTab => _tabs.index == 1;
  bool get _uploadTab => _tabs.index == 2;
  bool get _mergeTab => _tabs.index == 3;

  @override
  void initState() {
    super.initState();
    widget.downloads.refresh();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(AppScope.of(context).repository.ensureDownloadCovers());
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) return;
    setState(() => _selection = null);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showMessage(context, error.toString());
    } finally {
      await widget.downloads.refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _control(DownloadJob job) async {
    final repository = AppScope.of(context).repository;
    if (job.active) {
      await _run(() => repository.controlDownloads('pause', id: job.id));
      return;
    }
    if (job.restartReason.isNotEmpty && mounted) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('需要从头下载'),
          content: Text(
            '${job.restartReason}。\n\n继续将从 0 开始，之前下载的内容会被清除。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('从头下载'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await _run(() => repository.controlDownloads('restart', id: job.id));
      return;
    }
    await _run(() => repository.controlDownloads('resume', id: job.id));
  }

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final repository = AppScope.of(context).repository;
    final result = await controlDownloadJobs(repository, command, [
      for (final job in jobs) job.id,
    ]);
    if (result.failures.isNotEmpty && mounted) {
      showMessage(
        context,
        '${result.failures.length} 集未能处理：${result.failures.values.first}',
      );
    }
  });

  Future<void> _cancel(Set<String> ids) async {
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: '取消下载 ${ids.length} 集？',
          message: '已下载的部分会一起删除。',
          action: '取消下载',
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids.toList(), done: '已取消下载'));
    if (mounted) setState(() => _selection = null);
  }

  _View _viewFor(int index) {
    final jobs = widget.downloads.jobs;
    final sources = index >= 2
        ? const <SourceSite>[]
        : downloadSources(
            index == 0
                ? pendingDownloads(jobs)
                : [
                    for (final job in jobs)
                      if (job.completed) job,
                  ],
          );
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = [
      for (final job in pendingDownloads(jobs))
        if (shown(job.drama)) job,
    ];
    final downloaded = [
      for (final drama in downloadedDramas(jobs))
        if (shown(drama.drama)) drama,
    ];
    return (
      pending: pending,
      downloaded: downloaded,
      sources: sources,
      source: source,
      selection: index != _tabs.index
          ? null
          : _selection?.intersection(
              index == 0
                  ? {for (final job in pending) job.id}
                  : {for (final item in downloaded) item.drama.id},
            ),
    );
  }

  Widget _page(BuildContext context, int index, _View view) => switch (index) {
    0 => _pendingList(context, view),
    1 => _downloadedGrid(context, view),
    2 => _uploadList(context),
    _ => _mergeList(context),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      widget.downloads,
      widget.converter,
      widget.merges,
      NasUploadTask.instance,
      _tabs,
    ]),
    builder: (context, _) {
      final index = _tabs.index;
      final view = _viewFor(index);
      final body = !widget.downloads.available
          ? const StatusView(
              title: '当前用户没有下载权限',
              icon: Icons.lock_outline_rounded,
            )
          : _page(context, index, view);
      final touch = switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.pad => true,
        FormFactor.window || FormFactor.television => false,
      };
      final swiped = touch && widget.downloads.available
          ? TabBarView(
              controller: _tabs,
              physics: _selection == null
                  ? null
                  : const NeverScrollableScrollPhysics(),
              children: [
                for (var page = 0; page < _tabs.length; page++)
                  _page(context, page, page == index ? view : _viewFor(page)),
              ],
            )
          : body;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: AppScope.formFactorOf(context) == FormFactor.phone
            ? _phone(context, view, swiped)
            : _wide(context, view, swiped),
      );
    },
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) =>
      FocusRing(
        radius: 20,
        child: icon == null
            ? TextButton(onPressed: onPressed, child: Text(label))
            : TextButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(label),
              ),
      );

  Widget _pauseAll(_View view, {bool icon = true}) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    return _textButton(
      '全部暂停',
      active.isEmpty || _busy ? null : () => _controlAll('pause', active),
      icon: icon ? Icons.pause_rounded : null,
    );
  }

  Widget _resumeAll(_View view, {bool icon = true}) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    return _textButton(
      '全部继续',
      paused.isEmpty || _busy ? null : () => _controlAll('resume', paused),
      icon: icon ? Icons.play_arrow_rounded : null,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view, {bool icon = true}) => _textButton(
    '编辑',
    _editable(view) ? () => setState(() => _selection = {}) : null,
    icon: icon ? Icons.check_box_outlined : null,
  );

  String _selectedTitle(Set<String> selection) =>
      '已选择 ${selection.length} ${_downloadedTab ? '部' : '集'}';

  Widget _clearMerges({bool icon = true}) => _textButton(
    '清除已结束',
    widget.merges.tasks.any((task) => task.finished)
        ? widget.merges.clearFinished
        : null,
    icon: icon ? Icons.clear_all_rounded : null,
  );

  /// 把已完成的成品按「站源/剧名/第N集.mp4」重新摆放，下载记录同步更新。
  Future<void> _organize() async {
    if (_busy) return;
    if (!await confirmRemoval(
          context,
          title: '整理已下载的视频？',
          message:
              '会把已完成的视频挪到「站源/剧名/第N集.mp4」，下载记录同步更新；'
              '正在下载或转换的集不受影响。之后的新下载也会按站源分目录。',
          action: '开始整理',
        ) ||
        !mounted) {
      return;
    }
    final repository = AppScope.of(context).repository;
    setState(() => _busy = true);
    try {
      final result = await repository.organizeDownloads();
      if (!mounted) return;
      final parts = <String>[
        if (result.moved > 0) '已整理 ${result.moved} 集',
        if (result.existing > 0) '${result.existing} 集已在分类目录',
        if (result.pruned > 0) '清理旧文件夹 ${result.pruned} 个',
        if (result.skipped > 0) '跳过 ${result.skipped} 集',
        if (result.failures.isNotEmpty) '失败 ${result.failures.length} 集',
      ];
      final message = parts.isEmpty ? '没有需要整理的集' : parts.join('，');
      showMessage(
        context,
        result.failures.isEmpty
            ? message
            : '$message：${result.failures.values.first}',
      );
      await widget.downloads.refresh();
    } catch (error) {
      if (mounted) showMessage(context, '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _organizeButton({bool icon = true}) => _textButton(
    '整理',
    _busy ? null : _organize,
    icon: icon ? Icons.drive_file_move_outline : null,
  );

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final ids = [
      for (final item in items)
        for (final job in item.episodes) job.id,
    ];
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: '删除 ${items.length} 部剧？',
          message: '共 ${ids.length} 集，视频文件会一起删除。',
          action: '删除',
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids, done: '已删除'));
    if (mounted) setState(() => _selection = null);
  }

  List<Widget> _selectionActions(_View view) => _downloadedTab
      ? [
          _convertSelectedButton(view),
          _uploadSelectedButton(view),
          _mergeSelectedButton(view),
          _removeSelectedButton(view),
        ]
      : [_cancelButton(view)];

  Widget _actionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    Color? background,
    Color? foreground,
  }) => FocusRing(
    radius: 20,
    child: Tooltip(
      message: tooltip,
      child: FilledButton(
        style: background == null
            ? null
            : FilledButton.styleFrom(
                backgroundColor: background,
                foregroundColor: foreground,
              ),
        onPressed: onPressed,
        child: Icon(icon, size: 20),
      ),
    ),
  );

  Widget _convertSelectedButton(_View view) {
    final selection = view.selection!;
    return _actionButton(
      icon: Icons.movie_creation_outlined,
      tooltip: '转换成 MP4',
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _convertSelected(view),
    );
  }

  Widget _uploadSelectedButton(_View view) {
    final selection = view.selection!;
    return _actionButton(
      icon: Icons.cloud_upload_outlined,
      tooltip: '上传到 NAS',
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _uploadSelected(view),
    );
  }

  Future<void> _convertSelected(_View view) async {
    final ids = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id))
          for (final job in item.episodes) job.id,
    ];
    if (ids.isEmpty) return;
    setState(() => _busy = true);
    try {
      final result = await AppScope.of(
        context,
      ).repository.queueConversions(ids);
      if (!mounted) return;
      final message = result.queued == 0
          ? '没有可转换的分集，可能已转换、文件不完整或站源未安装'
          : '已加入 ${result.queued} 集，切换到「下载中」查看进度'
                '${result.skipped > 0 ? '；跳过 ${result.skipped} 集' : ''}';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      await widget.downloads.refresh();
      if (result.queued > 0 && mounted) setState(() => _selection = null);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _uploadSelected(_View view) {
    final jobs = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) ...item.episodes,
    ];
    if (jobs.isEmpty) return;
    if (!widget.store.nasConfigured) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先在 设置 › NAS 中填写地址')),
      );
      return;
    }
    NasUploadTask.instance.enqueue(
      repository: AppScope.of(context).repository,
      store: widget.store,
      jobs: jobs,
      // 手动上传一律重新传，本地标记只用来省掉逐集查询。
      skipUploaded: false,
    );
    setState(() => _selection = null);
    _tabs.animateTo(2);
  }

  Widget _clearUploads({bool icon = true}) {
    final task = NasUploadTask.instance;
    return _textButton(
      '清除已结束',
      task.items.any((item) => item.finished) ? task.clearFinished : null,
      icon: icon ? Icons.clear_all_rounded : null,
    );
  }

  Widget _stopUploads({bool icon = true}) {
    final task = NasUploadTask.instance;
    return _textButton(
      task.cancelled ? '正在停止…' : '中止',
      task.running && !task.cancelled ? task.cancel : null,
      icon: icon ? Icons.stop_circle_outlined : null,
    );
  }

  Widget _uploadList(BuildContext context) {
    final task = NasUploadTask.instance;
    if (task.items.isEmpty) {
      return const StatusView(
        title: '没有上传任务',
        message: '在「已下载」点「编辑」，选中剧集后点云朵按钮上传到 NAS',
        icon: Icons.cloud_upload_outlined,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    final counts = <NasUploadState, int>{};
    for (final item in task.items) {
      counts[item.state] = (counts[item.state] ?? 0) + 1;
    }
    final summary = [
      if (task.running) '${(task.percent * 100).round()}%',
      for (final (state, label) in const [
        (NasUploadState.uploading, '上传中'),
        (NasUploadState.queued, '等待'),
        (NasUploadState.uploaded, '已上传'),
        (NasUploadState.existing, 'NAS 已有'),
        (NasUploadState.skipped, '跳过'),
        (NasUploadState.failed, '失败'),
        (NasUploadState.cancelled, '中止'),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    // 正在排队/上传的按顺序排在前面，已结束的放后面、最新的在上面。
    final items = [
      ...task.items.where((item) => !item.finished),
      ...task.items.where((item) => item.finished).toList().reversed,
    ];
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
      itemCount: items.length + 1,
      separatorBuilder: (_, index) => SizedBox(height: index == 0 ? 4 : 8),
      itemBuilder: (context, index) => index == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (task.running)
                    LinearProgressIndicator(
                      value: task.percent,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(2),
                    ),
                ],
              ),
            )
          : _UploadRow(
              key: ValueKey(items[index - 1].id),
              item: items[index - 1],
              onRetry: items[index - 1].finished
                  ? () => task.retry(items[index - 1])
                  : null,
            ),
    );
  }

  Widget _removeSelectedButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return _actionButton(
      icon: Icons.delete_outline_rounded,
      tooltip: '删除',
      background: colors.error,
      foreground: colors.onError,
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _removeSelected(view),
    );
  }

  Widget _mergeSelectedButton(_View view) {
    final selection = view.selection!;
    return _actionButton(
      icon: Icons.merge_rounded,
      tooltip: selection.length <= 1 ? '合并' : '合并 ${selection.length} 部',
      onPressed: selection.isEmpty || _busy
          ? null
          : () => _mergeSelected(view),
    );
  }

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? '取消全选' : '全选',
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _cancelButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy ? null : () => _cancel(selection),
        icon: const Icon(Icons.close_rounded, size: 18),
        label: const Text('取消下载'),
      ),
    );
  }

  Widget _tabBar(double inset) {
    final pending = pendingDownloads(widget.downloads.jobs).length;
    final downloaded = downloadedDramas(widget.downloads.jobs).length;
    final uploading = NasUploadTask.instance.active;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        tabs: [
          Tab(text: pending == 0 ? '下载中' : '下载中 $pending'),
          Tab(text: downloaded == 0 ? '已下载' : '已下载 $downloaded'),
          Tab(text: uploading == 0 ? '上传' : '上传 $uploading'),
          Tab(
            text: widget.merges.active == 0
                ? '合并'
                : '合并 ${widget.merges.active}',
          ),
        ],
      ),
    );
  }

  Widget _phone(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    return Scaffold(
      appBar: selection == null
          ? AppBar(
              title: const Text('下载'),
              actions: [
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  IconButton(
                    tooltip: '全部暂停',
                    onPressed: view.pending.any((job) => job.active) && !_busy
                        ? () => _controlAll('pause', [
                            for (final job in view.pending)
                              if (job.active) job,
                          ])
                        : null,
                    icon: const Icon(Icons.pause_rounded),
                  ),
                  IconButton(
                    tooltip: '全部继续',
                    onPressed:
                        view.pending.any((job) => job.resumable) && !_busy
                        ? () => _controlAll('resume', [
                            for (final job in view.pending)
                              if (job.resumable) job,
                          ])
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                  _editButton(view, icon: false),
                ],
                if (_downloadedTab) ...[
                  IconButton(
                    tooltip: 'NAS 媒体库',
                    onPressed: () => Navigator.of(context)
                        .push(
                          MaterialPageRoute<void>(
                            builder: (_) => NasLibraryPage(store: widget.store),
                          ),
                        )
                        .ignore(),
                    icon: const Icon(Icons.cloud_outlined),
                  ),
                  if (view.downloaded.isNotEmpty) ...[
                    IconButton(
                      tooltip: '整理到站源目录',
                      onPressed: _busy ? null : _organize,
                      icon: const Icon(Icons.drive_file_move_outline),
                    ),
                    _editButton(view, icon: false),
                  ],
                ],
                if (_mergeTab) _clearMerges(icon: false),
                if (_uploadTab) ...[
                  if (NasUploadTask.instance.running)
                    IconButton(
                      tooltip: '中止上传',
                      onPressed: NasUploadTask.instance.cancelled
                          ? null
                          : NasUploadTask.instance.cancel,
                      icon: const Icon(Icons.stop_circle_outlined),
                    ),
                  _clearUploads(icon: false),
                ],
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(4),
              ),
            )
          : AppBar(
              leading: IconButton(
                tooltip: '退出编辑',
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(_selectedTitle(selection)),
              actions: [_selectAll(view), const SizedBox(width: 8)],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _chipsSlot(context, _sourceChips(view, inset: 16, scroll: true)),
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    spacing: 12,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in _selectionActions(view))
                        Expanded(child: action),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view, Widget body) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 8,
                children: [
                  ToggleIconSwitcher(
                    child: view.selection == null
                        ? const BackButton(key: ValueKey('back'))
                        : IconButton(
                            key: const ValueKey('close'),
                            tooltip: '退出编辑',
                            onPressed: () => setState(() => _selection = null),
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: FadeSwitcher(
                        duration: Motion.short,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          view.selection == null
                              ? '下载'
                              : _selectedTitle(view.selection!),
                          key: ValueKey(view.selection == null),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (view.selection != null ||
                      _editable(view) ||
                      _mergeTab ||
                      _uploadTab && NasUploadTask.instance.items.isNotEmpty)
                    FadeSwitcher(
                      duration: Motion.short,
                      alignment: AlignmentDirectional.centerEnd,
                      child: view.selection != null
                          ? Row(
                              key: const ValueKey('editing'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _selectAll(view),
                                ..._selectionActions(view),
                                _textButton(
                                  '完成',
                                  () => setState(() => _selection = null),
                                ),
                              ],
                            )
                          : _pendingTab && view.pending.isNotEmpty
                          ? Row(
                              key: const ValueKey('normal'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _pauseAll(view),
                                _resumeAll(view),
                                _editButton(view),
                              ],
                            )
                          : _downloadedTab && view.downloaded.isNotEmpty
                          ? Row(
                              key: const ValueKey('downloaded'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _organizeButton(),
                                _editButton(view),
                              ],
                            )
                          : _uploadTab
                          ? Row(
                              key: const ValueKey('uploads'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                if (NasUploadTask.instance.running)
                                  _stopUploads(),
                                _clearUploads(),
                              ],
                            )
                          : _mergeTab
                          ? KeyedSubtree(
                              key: const ValueKey('merges'),
                              child: _clearMerges(),
                            )
                          : const SizedBox.shrink(key: ValueKey('none')),
                    ),
                ],
              ),
            ),
          ),
          _tabBar(24),
          const SizedBox(height: 8),
          _chipsSlot(context, _sourceChips(view, inset: 24)),
          Expanded(child: body),
        ],
      ),
    ),
  );

  Widget _chipsSlot(BuildContext context, Widget? chips) => AnimatedSize(
    duration: Motion.of(context, Motion.short),
    curve: Motion.standard,
    alignment: Alignment.topCenter,
    child: chips ?? const SizedBox(width: double.infinity),
  );

  Widget? _sourceChips(
    _View view, {
    required double inset,
    bool scroll = false,
  }) {
    if (view.sources.length < 2) return null;
    Widget chip(String id, String label) => FocusRing(
      radius: 8,
      child: ChoiceChip(
        key: ValueKey('download-source-$id'),
        label: Text(label),
        showCheckmark: false,
        selected: view.source == id,
        onSelected: (_) => setState(() => _sources[_tabs.index] = id),
      ),
    );
    final chips = [
      chip('', '全部'),
      for (final site in view.sources) chip(site.id, site.name),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _pendingList(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.pending.isEmpty),
      child: _pendingBody(context, view),
    ),
  );

  Widget _pendingBody(BuildContext context, _View view) {
    if (view.pending.isEmpty) {
      return StatusView(
        title: '没有正在下载的剧集',
        message: _missingHint(context),
        icon: Icons.download_rounded,
      );
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final inset = phone ? 16.0 : 24.0;
    final counts = <String, int>{};
    for (final job in view.pending) {
      counts[job.state] = (counts[job.state] ?? 0) + 1;
    }
    final summary = [
      for (final (state, label) in const [
        ('downloading', '下载中'),
        ('converting', '处理中'),
        ('queued', '等待'),
        ('paused', '已暂停'),
        ('failed', '失败'),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 32),
      itemCount: view.pending.length + 1,
      separatorBuilder: (_, index) => SizedBox(height: index == 0 ? 4 : 8),
      itemBuilder: (context, index) => index == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                summary,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : EnterOnce(
              key: ValueKey(view.pending[index - 1].id),
              id: view.pending[index - 1].id,
              played: _enteredJobs,
              index: index - 1,
              child: _JobRow(
                key: ValueKey(view.pending[index - 1].id),
                job: view.pending[index - 1],
                speed: widget.downloads.speedOf(view.pending[index - 1].id),
                conversion: widget.converter.progressOf(
                  view.pending[index - 1].id,
                ),
                selected: view.selection?.contains(view.pending[index - 1].id),
                busy: _busy,
                onToggle: () => _toggle(view.pending[index - 1].id),
                onSelect: () =>
                    setState(() => _selection = {view.pending[index - 1].id}),
                onControl: () => _control(view.pending[index - 1]),
              ),
            ),
    );
  }

  String? _missingHint(BuildContext context) => missingSourceHint(
    AppScope.of(context).repository.missingSourceDownloads(),
    '集下载',
  );

  Widget _mergeList(BuildContext context) {
    final tasks = widget.merges.tasks.reversed.toList();
    if (tasks.isEmpty) {
      return const StatusView(
        title: '没有合并任务',
        message: '在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧',
        icon: Icons.merge_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _MergeRow(
        key: ValueKey(tasks[index].id),
        task: tasks[index],
        onCancel: () => widget.merges.cancel(tasks[index]),
      ),
    );
  }

  (int, double, double) _grid(
    BuildContext context,
    double width, {
    bool landscape = false,
  }) {
    final form = AppScope.formFactorOf(context);
    if (form == FormFactor.phone) {
      return (landscape ? 2 : 3, 10, 20);
    }
    if (form == FormFactor.television && landscape) {
      return (4, 20, 24);
    }
    final desktop = form == FormFactor.window;
    final minimum = (desktop ? 140.0 : 120.0) * (landscape ? 1.5 : 1.0);
    final gap = desktop ? 18.0 : 16.0;
    final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
    return (columns, gap, desktop ? 22 : 20);
  }

  Widget _downloadedGrid(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.downloaded.isEmpty),
      child: _downloadedBody(context, view),
    ),
  );

  Widget _downloadedBody(BuildContext context, _View view) {
    if (view.downloaded.isEmpty) {
      return StatusView(
        title: '没有下载完成的剧集',
        message: _missingHint(context),
        icon: Icons.download_done_rounded,
      );
    }
    final inset = AppScope.formFactorOf(context) == FormFactor.phone
        ? 16.0
        : 24.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - inset * 2;
        final landscape = widget.store.landscapeCover(view.source);
        final (columns, gap, runGap) = _grid(
          context,
          width,
          landscape: landscape,
        );
        final tile = (width - gap * (columns - 1)) / columns;
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(inset, 12, inset, 32),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: runGap,
            mainAxisExtent: ProgressPoster.extentFor(
              context,
              tile,
              landscape: landscape,
            ),
          ),
          itemCount: view.downloaded.length,
          itemBuilder: (context, index) {
            final item = view.downloaded[index];
            final uploaded = widget.store.nasUploadedCount(item.episodes);
            return Focus(
              key: ValueKey(item.drama.id),
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) =>
                  wrapGridRow(index, columns, view.downloaded.length, event),
              child: ProgressPoster(
                drama: item.drama,
                width: tile,
                landscape: landscape,
                progress: null,
                caption:
                    '${item.episodes.length} 集 · ${formatBytes(item.bytes)}',
                tag: SourceSite.byId(item.drama.source).name,
                corner: uploaded > 0
                    ? NasUploadBadge(
                        uploaded: uploaded,
                        total: item.episodes.length,
                        compact: true,
                      )
                    : null,
                badge: item.pending > 0 ? '${item.pending} 集下载中' : null,
                selected: view.selection?.contains(item.drama.id),
                onTap: view.selection != null
                    ? () => _toggle(item.drama.id)
                    : () => openPage<void>(
                        context,
                        (_) => DownloadedDramaPage(
                          store: widget.store,
                          downloads: widget.downloads,
                          merges: widget.merges,
                          drama: item.drama,
                        ),
                      ),
                onMore: view.selection == null
                    ? () => setState(() => _selection = {item.drama.id})
                    : null,
              ),
            );
          },
        );
      },
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.conversion,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onControl,
    this.speed = 0,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onControl;
  final double speed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
              '${speed > 0 ? ' · ${formatBytes(speed.round())}/s' : ''}'
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => job.error,
      'queued' || 'converting' => '',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final title = '${job.drama.title} 第 ${job.episode.number} 集';
    return Semantics(
      label: '$title，$state${detail.isEmpty ? '' : '，$detail'}',
      checked: selected,
      child: FocusRing(
        radius: 16,
        child: Material(
          color: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: selected == true
                ? BorderSide(color: colors.primary, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: selected == null ? null : onToggle,
            onLongPress: selected == null ? onSelect : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 16,
                children: [
                  if (selected case final selected?)
                    Checkbox(value: selected, onChanged: (_) => onToggle()),
                  SizedBox(
                    width: 48,
                    height: 72,
                    child: DramaCover(
                      drama: job.drama,
                      radius: 8,
                      details: false,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Flexible(
                                child: Text(
                                  job.drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                '第 ${job.episode.number} 集',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              SourceTag(job.drama.source),
                            ],
                          ),
                          LinearProgressIndicator(
                            value: job.converting ? converted : job.progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            color: downloading || job.converting
                                ? null
                                : colors.outline,
                          ),
                          Row(
                            spacing: 12,
                            children: [
                              Text(
                                state,
                                style: secondary.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: failed
                                      ? colors.error
                                      : downloading || job.converting
                                      ? colors.primary
                                      : null,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (selected == null && !job.converting)
                    FocusRing(
                      radius: 20,
                      child: IconButton.filledTonal(
                        tooltip: failed
                            ? '重试'
                            : job.active
                            ? '暂停'
                            : '继续',
                        onPressed: busy ? null : onControl,
                        icon: ToggleIconSwitcher(
                          child: Icon(
                            key: ValueKey((failed, job.active)),
                            failed
                                ? Icons.refresh_rounded
                                : job.active
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return '约剩 $seconds 秒';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '约剩 $minutes 分 ${seconds % 60} 秒';
  return '约剩 ${minutes ~/ 60} 小时 ${minutes % 60} 分';
}

class _MergeRow extends StatelessWidget {
  const _MergeRow({super.key, required this.task, required this.onCancel});
  final MergeTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = task.state == MergeState.running;
    final failed = task.state == MergeState.failed;
    final progress = task.progress;
    final state = switch (task.state) {
      MergeState.queued => '等待合并',
      MergeState.running when progress != null =>
        '${task.status} ${(progress * 100).floor()}%',
      MergeState.running => task.status,
      MergeState.done => '已完成',
      MergeState.failed => '失败',
      MergeState.cancelled => '已取消',
    };
    final detail = switch (task.state) {
      MergeState.running => switch (task.remaining) {
        final remaining? => _remainingLabel(remaining),
        null => '',
      },
      MergeState.queued => '${task.jobs.length} 集',
      _ => task.message,
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return Semantics(
      label: '${task.fileName}，$state${detail.isEmpty ? '' : '，$detail'}',
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(drama: task.drama, radius: 8, details: false),
              ),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      LinearProgressIndicator(
                        value: switch (task.state) {
                          MergeState.running => progress,
                          MergeState.done => 1,
                          _ => 0,
                        },
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                        color: running ? null : colors.outline,
                      ),
                      Row(
                        spacing: 12,
                        children: [
                          Text(
                            state,
                            style: secondary.copyWith(
                              fontWeight: FontWeight.w600,
                              color: failed
                                  ? colors.error
                                  : running
                                  ? colors.primary
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              detail,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                FocusRing(
                  radius: 20,
                  child: IconButton.filledTonal(
                    tooltip: '取消合并',
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UploadRow extends StatelessWidget {
  const _UploadRow({super.key, required this.item, required this.onRetry});

  final NasUploadItem item;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final uploading = item.state == NasUploadState.uploading;
    final failed = item.state == NasUploadState.failed;
    final retryable =
        failed ||
        item.state == NasUploadState.cancelled ||
        item.succeeded;
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final detail = item.message.isNotEmpty
        ? item.message
        : item.size > 0 && item.state != NasUploadState.queued
        ? '${formatBytes(item.sent)} / ${formatBytes(item.size)}'
        : item.job.bytes > 0
        ? formatBytes(item.job.bytes)
        : '';
    return Semantics(
      label: '${item.title}，${item.stateLabel}'
          '${detail.isEmpty ? '' : '，$detail'}',
      child: FocusRing(
        radius: 16,
        child: Material(
          color: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              spacing: 16,
              children: [
                SizedBox(
                  width: 48,
                  height: 72,
                  child: DramaCover(
                    drama: item.drama,
                    radius: 8,
                    details: false,
                  ),
                ),
                Expanded(
                  child: ExcludeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 6,
                      children: [
                        Row(
                          spacing: 8,
                          children: [
                            Flexible(
                              child: Text(
                                item.drama.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Text(
                              '第 ${item.number} 集',
                              style: TextStyle(
                                fontSize: 14,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            SourceTag(item.drama.source),
                          ],
                        ),
                        LinearProgressIndicator(
                          value: item.progress,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(2),
                          color: uploading
                              ? null
                              : item.succeeded
                              ? colors.primary
                              : colors.outline,
                        ),
                        Row(
                          spacing: 12,
                          children: [
                            Text(
                              uploading && item.size > 0
                                  ? '${item.stateLabel} '
                                        '${(item.progress * 100).round()}%'
                                  : item.stateLabel,
                              style: secondary.copyWith(
                                fontWeight: FontWeight.w600,
                                color: failed
                                    ? colors.error
                                    : uploading ||
                                          item.state ==
                                              NasUploadState.uploaded
                                    ? colors.primary
                                    : null,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                detail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: secondary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if (retryable && onRetry != null)
                  FocusRing(
                    radius: 20,
                    child: IconButton.filledTonal(
                      tooltip: '重新上传',
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
