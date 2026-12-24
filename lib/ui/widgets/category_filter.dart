import 'package:flutter/material.dart';

import '../theme/motion.dart';
import 'focus_ring.dart';

class CategoryFilterItem<T> {
  const CategoryFilterItem(this.value, this.label, this.count);
  final T? value;
  final String label;
  final int count;
}

class CategoryFilterBar<T> extends StatefulWidget {
  const CategoryFilterBar({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.backgroundColor,
  });
  final List<CategoryFilterItem<T>> options;
  final T? selected;
  final ValueChanged<T?> onSelected;
  final Color? backgroundColor;

  @override
  State<CategoryFilterBar<T>> createState() => _CategoryFilterBarState<T>();
}

class _CategoryFilterBarState<T> extends State<CategoryFilterBar<T>> {
  final _scroll = ScrollController();
  final _keys = <Object?, GlobalKey>{};
  bool _overflows = false;

  @override
  void initState() {
    super.initState();
    if (widget.selected != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void didUpdateWidget(covariant CategoryFilterBar<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    final target = _keys[widget.selected]?.currentContext;
    if (target == null || !mounted) return;
    Scrollable.ensureVisible(
      target,
      alignment: 0.5,
      duration: Motion.reduced(context)
          ? Duration.zero
          : Motion.of(context, Motion.medium),
      curve: Motion.standard,
    );
  }

  bool _metricsChanged(ScrollMetricsNotification notification) {
    final overflows = notification.metrics.maxScrollExtent > 0;
    if (overflows != _overflows) setState(() => _overflows = overflows);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final options = widget.options;
    if (options.length < 2) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final background = widget.backgroundColor ?? colors.surface;
    _keys.removeWhere(
      (value, _) => !options.any((option) => option.value == value),
    );
    final keys = [
      for (final option in options)
        _keys.putIfAbsent(option.value, GlobalKey.new),
    ];
    return SizedBox(
      width: double.infinity,
      child: Stack(
        children: [
          NotificationListener<ScrollMetricsNotification>(
            onNotification: _metricsChanged,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 8,
                children: [
                  for (final (index, option) in options.indexed)
                    KeyedSubtree(
                      key: keys[index],
                      child: _CategoryChip(
                        item: option,
                        selected: option.value == widget.selected,
                        onTap: () => widget.onSelected(option.value),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_overflows)
            Positioned(
              top: 0,
              right: 0,
              bottom: 0,
              width: 28,
              child: IgnorePointer(
                child: ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, child) =>
                      _scroll.hasClients &&
                          _scroll.position.hasContentDimensions &&
                          _scroll.position.extentAfter <= 0
                      ? const SizedBox.shrink()
                      : child!,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [background.withValues(alpha: 0), background],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CategoryChip<T> extends StatelessWidget {
  const _CategoryChip({
    required this.item,
    required this.selected,
    required this.onTap,
  });
  final CategoryFilterItem<T> item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FocusRing(
      radius: 8,
      child: ChoiceChip(
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(item.label),
            const SizedBox(width: 5),
            Text(
              '${item.count}',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: selected
                    ? colors.onSecondaryContainer
                    : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        showCheckmark: false,
        selected: selected,
        onSelected: (_) => onTap(),
      ),
    );
  }
}

class CategorySectionHeader extends StatelessWidget {
  const CategorySectionHeader({
    super.key,
    required this.title,
    required this.count,
    this.trailing,
  });
  final String title;
  final int count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '$count',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}
