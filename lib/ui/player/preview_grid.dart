import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../playback_previews.dart';
import '../app_scope.dart';
import 'player_surface.dart' show formatClock;

class PreviewGrid extends StatefulWidget {
  const PreviewGrid({
    super.key,
    required this.previews,
    required this.onSeek,
    this.touch = false,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 24),
  });

  final PlaybackPreviews previews;
  final ValueChanged<Duration> onSeek;
  final bool touch;
  final EdgeInsets padding;

  @override
  State<PreviewGrid> createState() => _PreviewGridState();
}

class _PreviewGridState extends State<PreviewGrid> {
  PlaybackPreview? _active;
  PlaybackPreview? _hoverPending;
  Timer? _hoverTimer;

  PlaybackPreviews get previews => widget.previews;
  bool get _desktop => desktopPlatform;

  @override
  void dispose() {
    _hoverTimer?.cancel();
    super.dispose();
  }

  void _ensureClip(PlaybackPreview item) {
    if (item.state != PreviewState.ready) return;
    if (item.clipState == PreviewClipState.ready && item.clip != null) return;
    unawaited(previews.ensureClip(item));
  }

  void _hover(PlaybackPreview item, bool hovering) {
    if (!_desktop) return;
    if (hovering) {
      _hoverTimer?.cancel();
      _hoverPending = item;
      _hoverTimer = Timer(const Duration(milliseconds: 150), () {
        if (!mounted || _hoverPending != item) return;
        _hoverPending = null;
        if (_active == item) return;
        setState(() => _active = item);
        _ensureClip(item);
      });
      return;
    }
    if (_hoverPending == item) {
      _hoverPending = null;
      _hoverTimer?.cancel();
    }
    if (_active == item) setState(() => _active = null);
  }

  void _tap(PlaybackPreview item) {
    if (_desktop) {
      widget.onSeek(item.start);
      return;
    }
    if (_active == item) {
      if (item.clipState == PreviewClipState.failed) {
        _ensureClip(item);
        return;
      }
      setState(() => _active = null);
      return;
    }
    setState(() => _active = item);
    _ensureClip(item);
  }

  void _doubleTap(PlaybackPreview item) {
    if (_desktop) return;
    if (_active == item) setState(() => _active = null);
    widget.onSeek(item.start);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: previews,
      builder: (context, _) {
        final items = previews.items;
        if (_active != null && !items.any((item) => identical(item, _active))) {
          _active = null;
          _hoverPending = null;
        }
        if (items.isEmpty) {
          if (previews.error case final error?) {
            return _Message(
              icon: Icons.image_not_supported_outlined,
              text: error,
              action: '重试',
              onAction: previews.reload,
            );
          }
          if (previews.loading) {
            return const _Message(
              icon: Icons.auto_awesome_motion_outlined,
              text: '正在分析视频预览…',
              progress: true,
            );
          }
          return const _Message(icon: Icons.image_outlined, text: '暂无预览');
        }
        return CustomScrollView(
          physics: widget.touch
              ? const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                )
              : null,
          slivers: [
            if (previews.loading || previews.error != null)
              SliverToBoxAdapter(child: _Status(previews: previews)),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                widget.padding.left,
                widget.padding.top,
                widget.padding.right,
                previews.canAddMore ? 4 : widget.padding.bottom,
              ),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 200,
                  childAspectRatio: 16 / 9,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final item = items[index];
                    return _PreviewTile(
                      item: item,
                      active: identical(item, _active),
                      desktop: _desktop,
                      onTap: () => _tap(item),
                      onDoubleTap: () => _doubleTap(item),
                      onHover: (hovering) => _hover(item, hovering),
                      onRetry: () => unawaited(previews.retry(item)),
                    );
                  },
                  childCount: items.length,
                ),
              ),
            ),
            if (previews.canAddMore)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Center(
                    child: TextButton.icon(
                      onPressed: previews.loading
                          ? null
                          : () => unawaited(previews.addMore()),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('更多预览'),
                    ),
                  ),
                ),
              ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  0,
                  16,
                  previews.canAddMore ? 12 : widget.padding.bottom,
                ),
                child: Text(
                  _desktop ? '悬停播放动态预览，点击跳转' : '轻点播放动态预览，双击跳转',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.previews});
  final PlaybackPreviews previews;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (previews.error case final error?) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
        child: Row(
          children: [
            Expanded(
              child: Text(
                error,
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ),
            TextButton(onPressed: previews.reload, child: const Text('重试')),
          ],
        ),
      );
    }
    final total = previews.items.length;
    final ready = previews.readyCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '正在生成预览 $ready/$total',
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: total > 0 ? ready / total : null,
              minHeight: 3,
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.text,
    this.action,
    this.onAction,
    this.progress = false,
  });

  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  final bool progress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            if (progress)
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            else
              Icon(icon, size: 32, color: colors.onSurfaceVariant),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
            ),
            if (action case final label?)
              TextButton(onPressed: onAction, child: Text(label)),
          ],
        ),
      ),
    );
  }
}

class _PreviewTile extends StatelessWidget {
  const _PreviewTile({
    required this.item,
    required this.active,
    required this.desktop,
    required this.onTap,
    required this.onDoubleTap,
    required this.onHover,
    required this.onRetry,
  });

  final PlaybackPreview item;
  final bool active;
  final bool desktop;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final ValueChanged<bool> onHover;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ready = item.state == PreviewState.ready && item.file != null;
    final failed = item.state == PreviewState.failed;
    final playing = ready &&
        active &&
        item.clipState == PreviewClipState.ready &&
        item.clip != null;
    final clipLoading =
        ready && active && item.clipState == PreviewClipState.loading;
    final clipFailed =
        ready && active && item.clipState == PreviewClipState.failed;
    final tap = ready
        ? onTap
        : failed
            ? onRetry
            : null;
    final label = failed
        ? '预览 ${formatClock(item.start)}，生成失败，点击重试'
        : ready
            ? '预览 ${formatClock(item.start)}，${desktop ? '悬停播放，点击跳转' : '轻点播放，双击跳转'}'
            : '预览 ${formatClock(item.start)}';
    final stack = Stack(
      fit: StackFit.expand,
      children: [
        if (playing)
          Image.file(
            File(item.clip!),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _staticImage(colors),
          )
        else if (ready)
          _staticImage(colors)
        else if (failed)
          _Placeholder(
            colors: colors,
            icon: Icons.refresh_rounded,
            label: '重试',
          )
        else if (item.state == PreviewState.loading)
          const Center(
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else
          _Placeholder(colors: colors, icon: Icons.image_outlined),
        if (clipLoading)
          Center(
            child: Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
            ),
          )
        else if (clipFailed)
          const Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(6),
                child: Icon(
                  Icons.refresh_rounded,
                  size: 18,
                  color: Colors.white,
                ),
              ),
            ),
          )
        else if (ready && !playing)
          const Positioned(
            top: 6,
            right: 6,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(4),
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: 14,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        if (ready)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: .62),
                  ],
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 10, 8, 5),
                child: Text(
                  formatClock(item.start),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    final material = Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: desktop
          ? InkWell(
              onTap: tap,
              onHover: ready ? onHover : null,
              child: stack,
            )
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: tap,
              onDoubleTap: ready ? onDoubleTap : null,
              child: stack,
            ),
    );
    return Semantics(
      button: ready || failed,
      label: label,
      excludeSemantics: true,
      child: material,
    );
  }

  Widget _staticImage(ColorScheme colors) => Image.file(
        File(item.file!),
        fit: BoxFit.cover,
        cacheWidth: 320,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) =>
            _Placeholder(colors: colors, icon: Icons.broken_image_outlined),
      );
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.colors, required this.icon, this.label});

  final ColorScheme colors;
  final IconData icon;
  final String? label;

  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            Icon(icon, size: 22, color: colors.onSurfaceVariant),
            if (label case final text?)
              Text(
                text,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
          ],
        ),
      );
}
