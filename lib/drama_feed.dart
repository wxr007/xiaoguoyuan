import 'package:flutter/foundation.dart';

import 'models.dart';

typedef PageLoader = Future<CatalogPage> Function(int page, bool force);

class _FeedPage {
  _FeedPage({
    required this.items,
    required this.total,
    required this.hasMore,
  });
  List<Drama> items;
  final int total;
  final bool hasMore;
}

class DramaFeed extends ChangeNotifier {
  DramaFeed({
    required this.load,
    this.cached,
    this.cumulative = false,
    bool paged = false,
  }) : _paged = paged;
  final PageLoader load;
  final Future<CatalogPage> Function()? cached;
  final bool cumulative;

  List<Drama> _items = const [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  int _next = 1;
  int _generation = 0;
  bool _disposed = false;
  bool _paged;
  final List<_FeedPage> _pages = [];
  int _pageIndex = 0;

  List<Drama> get items => _items;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  String get error => _error;
  bool get paged => _paged;
  int get pageNumber => _pageIndex + 1;
  bool get canLoadMore =>
      _hasMore && !_loading && !_loadingMore && _error.isEmpty;
  bool get canPreviousPage =>
      _paged && _pageIndex > 0 && !_loading && !_loadingMore;
  bool get canNextPage {
    if (!_paged || _loading || _loadingMore || _pages.isEmpty) return false;
    if (_pageIndex + 1 < _pages.length) return true;
    return _pages[_pageIndex].hasMore;
  }

  Future<void> setPaged(bool value) async {
    if (_paged == value) return;
    _paged = value;
    if (value && _pages.isNotEmpty) {
      _items = _pages[_pageIndex].items;
    }
    _notify();
    await reload();
  }

  Future<void> reload({bool force = false}) async {
    final generation = ++_generation;
    _loading = true;
    _loadingMore = false;
    _error = '';
    _notify();
    if (!force && cached != null) {
      try {
        final page = await cached!();
        if (generation != _generation) return;
        if (page.items.isNotEmpty) {
          _accept(page, more: false, requested: page.page);
          if (page.fresh && page.warning.isEmpty) {
            _loading = false;
            _notify();
            return;
          }
          _notify();
        }
      } catch (_) {}
    }
    await _fetch(generation, page: 1, force: force, more: false);
  }

  Future<void> loadMore() async {
    if (_paged || _loading || _loadingMore || !_hasMore) return;
    final generation = ++_generation;
    _loadingMore = true;
    _error = '';
    _notify();
    await _fetch(generation, page: _next, force: false, more: true);
  }

  Future<void> previousPage() async {
    if (!canPreviousPage) return;
    _pageIndex--;
    _items = _pages[_pageIndex].items;
    _error = '';
    _notify();
  }

  Future<void> nextPage() async {
    if (!canNextPage) return;
    if (_pageIndex + 1 < _pages.length) {
      _pageIndex++;
      _items = _pages[_pageIndex].items;
      _error = '';
      _notify();
      return;
    }
    final generation = ++_generation;
    _loadingMore = true;
    _error = '';
    _notify();
    await _fetch(generation, page: _next, force: false, more: true);
  }

  void update(Drama drama) {
    var changed = false;
    List<Drama> merge(List<Drama> source) {
      if (!source.any((item) => item.id == drama.id)) return source;
      changed = true;
      return [
        for (final item in source)
          item.id == drama.id ? item.merge(drama) : item,
      ];
    }

    final nextItems = merge(_items);
    for (final page in _pages) {
      page.items = merge(page.items);
    }
    if (!changed) return;
    _items = _paged && _pages.isNotEmpty
        ? _pages[_pageIndex].items
        : nextItems;
    _notify();
  }

  Future<void> _fetch(
    int generation, {
    required int page,
    required bool force,
    required bool more,
  }) async {
    try {
      final result = await load(page, force);
      if (generation != _generation) return;
      _accept(result, more: more, requested: page);
    } catch (error) {
      if (generation != _generation) return;
      _error = error.toString();
    }
    _loading = _loadingMore = false;
    _notify();
  }

  void _accept(CatalogPage page, {required bool more, required int requested}) {
    final failed = page.warning.isNotEmpty;
    final append = more && _pages.isNotEmpty;
    final previous = append ? _pages.last.total : 0;
    final cumulativePage = cumulative && append;
    final items = cumulativePage
        ? (page.items.length >= previous
              ? page.items.sublist(previous)
              : page.items)
        : page.items;
    final snapshot = _FeedPage(
      items: items,
      total: cumulativePage ? page.items.length : items.length,
      hasMore: page.hasMore || failed,
    );
    if (append) {
      _pages.add(snapshot);
    } else {
      _pages
        ..clear()
        ..add(snapshot);
    }
    _pageIndex = _pages.length - 1;
    if (_paged) {
      _items = _pages[_pageIndex].items;
    } else if (cumulative || !append) {
      _items = page.items;
    } else {
      final known = {for (final item in _items) item.id};
      _items = [
        ..._items,
        for (final item in page.items)
          if (known.add(item.id)) item,
      ];
    }
    _next = failed ? requested : page.page + 1;
    _hasMore = page.hasMore || failed;
    _error = page.warning;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
