import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../playback_previews.dart';
import '../app_scope.dart' show televisionInset;
import 'player_surface.dart' show formatClock;

const _rowGap = 12.0;
const _columns = 4;
final _confirms = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
};

class TvPreviewPanel extends StatefulWidget {
  const TvPreviewPanel({
    super.key,
    required this.previews,
    required this.focusNode,
    required this.onSeek,
    required this.onClose,
  });

  final PlaybackPreviews previews;
  final FocusNode focusNode;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onClose;

  @override
  State<TvPreviewPanel> createState() => _TvPreviewPanelState();
}

class _TvPreviewPanelState extends State<TvPreviewPanel> {
  final _scroll = ScrollController();
  int _selected = 0;
  double _tileHeight = 0;
  double _viewportHeight = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int _total() =>
      widget.previews.items.length + (widget.previews.canAddMore ? 1 : 0);

  void _move(int delta) {
    final total = _total();
    if (total <= 0) return;
    final next = (_selected + delta).clamp(0, total - 1);
    if (next == _selected) return;
    setState(() => _selected = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reveal(next);
    });
  }

  void _reveal(int index) {
    if (!_scroll.hasClients ||
        _columns <= 0 ||
        _tileHeight <= 0 ||
        _viewportHeight <= 0) {
      return;
    }
    final row = index ~/ _columns;
    final top = row * (_tileHeight + _rowGap);
    final bottom = top + _tileHeight;
    final current = _scroll.offset;
    double? target;
    if (top < current) {
      target = top;
    } else if (bottom > current + _viewportHeight) {
      target = bottom - _viewportHeight;
    }
    if (target == null) return;
    final max = _scroll.position.maxScrollExtent;
    unawaited(
      _scroll.animateTo(
        target.clamp(0.0, max),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _activate() {
    final previews = widget.previews;
    final items = previews.items;
    if (items.isEmpty || _selected >= _total()) return;
    if (_selected == items.length) {
      unawaited(previews.addMore());
      return;
    }
    final item = items[_selected];
    if (item.state == PreviewState.ready) {
      widget.onSeek(item.start);
    } else if (item.state == PreviewState.failed) {
      unawaited(previews.retry(item));
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.handled;
    final down = event is KeyDownEvent;
    final repeat = down || event is KeyRepeatEvent;
    final key = event.logicalKey;
    final previews = widget.previews;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (down) widget.onClose();
      return KeyEventResult.handled;
    }
    final items = previews.items;
    if (items.isEmpty) {
      if (down && _confirms.contains(key) && previews.error != null) {
        previews.reload();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (repeat) _move(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (repeat) _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (repeat) _move(-_columns);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (repeat) _move(_columns);
    } else if (_confirms.contains(key)) {
      if (down) _activate();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.previews,
      builder: (context, _) {
        final previews = widget.previews;
        final items = previews.items;
        final total = _total();
        if (items.isNotEmpty && _selected >= total) {
          _selected = total - 1;
        }
        final status = items.isEmpty
            ? null
            : previews.loading
                ? '正在生成 ${previews.readyCount}/${items.length}'
                : previews.dense
                    ? '每 2 分钟'
                    : '每 4 分钟';
        return ColoredBox(
          color: Colors.black.withValues(alpha: .88),
          child: Focus(
            focusNode: widget.focusNode,
            onKeyEvent: _key,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                televisionInset,
                27,
                televisionInset,
                27,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    spacing: 16,
                    children: [
                      const Text(
                        '预览',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                        ),
                      ),
                      if (status != null)
                        Text(
                          status,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: .72),
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      const Spacer(),
                      Text(
                        items.isEmpty ? '返回关闭' : '方向键选择 · OK 跳转 · 返回关闭',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .72),
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: items.isEmpty
                        ? _empty(context)
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              final contentWidth = constraints.maxWidth - 8;
                              final tileWidth =
                                  (contentWidth - _rowGap * (_columns - 1)) /
                                      _columns;
                              _tileHeight = tileWidth * 9 / 16;
                              _viewportHeight = constraints.maxHeight - 8;
                              return GridView.builder(
                                controller: _scroll,
                                padding: const EdgeInsets.all(4),
                                gridDelegate:
                                    const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: _columns,
                                  mainAxisSpacing: _rowGap,
                                  crossAxisSpacing: _rowGap,
                                  childAspectRatio: 16 / 9,
                                ),
                                itemCount: total,
                                itemBuilder: (context, index) => index >=
                                        items.length
                                    ? _TvMoreTile(focused: index == _selected)
                                    : _TvPreviewTile(
                                        item: items[index],
                                        focused: index == _selected,
                                      ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _empty(BuildContext context) {
    final previews = widget.previews;
    final colors = Theme.of(context).colorScheme;
    if (previews.error case final error?) {
      return _TvMessage(
        icon: Icons.image_not_supported_outlined,
        text: error,
        hint: '按 OK 重试',
        color: colors.onSurfaceVariant,
      );
    }
    if (previews.loading) {
      return const _TvMessage(
        icon: Icons.auto_awesome_motion_outlined,
        text: '正在分析视频预览…',
        progress: true,
      );
    }
    return _TvMessage(
      icon: Icons.image_outlined,
      text: '暂无预览',
      color: colors.onSurfaceVariant,
    );
  }
}

class _TvMoreTile extends StatelessWidget {
  const _TvMoreTile({required this.focused});

  final bool focused;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: '更多预览${focused ? '，已选中' : ''}',
      excludeSemantics: true,
      child: AnimatedScale(
        scale: focused ? 1.04 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: focused ? colors.primary : Colors.transparent,
              width: 3,
            ),
            boxShadow: focused
                ? [
                    BoxShadow(
                      color: colors.primary.withValues(alpha: .45),
                      blurRadius: 18,
                      spreadRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Icon(
                    Icons.add_circle_outline_rounded,
                    size: 30,
                    color: focused ? colors.primary : colors.onSurfaceVariant,
                  ),
                  Text(
                    '更多预览',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: focused ? colors.primary : colors.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    '按 OK 生成中间缩略图',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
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

class _TvPreviewTile extends StatelessWidget {
  const _TvPreviewTile({required this.item, required this.focused});

  final PlaybackPreview item;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ready = item.state == PreviewState.ready && item.file != null;
    final failed = item.state == PreviewState.failed;
    return Semantics(
      label: '预览 ${formatClock(item.start)}${focused ? '，已选中' : ''}',
      excludeSemantics: true,
      child: AnimatedScale(
        scale: focused ? 1.04 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: focused ? colors.primary : Colors.transparent,
              width: 3,
            ),
            boxShadow: focused
                ? [
                    BoxShadow(
                      color: colors.primary.withValues(alpha: .45),
                      blurRadius: 18,
                      spreadRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: ColoredBox(
              color: colors.surfaceContainerHigh,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (ready)
                    Image.file(
                      File(item.file!),
                      fit: BoxFit.cover,
                      cacheWidth: 320,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const _TvPlaceholder(
                        icon: Icons.broken_image_outlined,
                      ),
                    )
                  else if (failed)
                    const _TvPlaceholder(
                      icon: Icons.refresh_rounded,
                      label: '失败',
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
                    const _TvPlaceholder(icon: Icons.image_outlined),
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
                              Colors.black.withValues(alpha: .65),
                            ],
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 10, 8, 5),
                          child: Text(
                            formatClock(item.start),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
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

class _TvPlaceholder extends StatelessWidget {
  const _TvPlaceholder({required this.icon, this.label});

  final IconData icon;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(icon, size: 26, color: colors.onSurfaceVariant),
          if (label case final text?)
            Text(
              text,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

class _TvMessage extends StatelessWidget {
  const _TvMessage({
    required this.icon,
    required this.text,
    this.hint,
    this.progress = false,
    this.color,
  });

  final IconData icon;
  final String text;
  final String? hint;
  final bool progress;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          if (progress)
            const SizedBox(
              width: 30,
              height: 30,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            )
          else
            Icon(icon, size: 42, color: color ?? colors.onSurfaceVariant),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              color: color ?? colors.onSurfaceVariant,
            ),
          ),
          if (hint case final label?)
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}
