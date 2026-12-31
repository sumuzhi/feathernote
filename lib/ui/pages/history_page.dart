/// 历史记录页（屏 04 / 08 / 09 / 10）。
///
/// 变体由数据推导：
/// - 无记录 → 空态（08）；
/// - 有搜索词但零命中 → 搜索无结果（10）；
/// - 记录数 ≥ 12 → 超长列表，按日分组并带「正在加载更多」（09）；
/// - 其余 → 普通列表（04）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../backend/kb/kb_service.dart';
import '../../domain/enums.dart';
import '../../domain/history_filter.dart';
import '../../domain/meeting.dart';
import '../providers/app_providers.dart';
import '../screens/history_screen.dart';
import '../utils/formatters.dart';
import '../widgets/history_card.dart';

/// 历史记录页。
class HistoryPage extends ConsumerStatefulWidget {
  /// 构造历史页。
  const HistoryPage({super.key});

  @override
  ConsumerState<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends ConsumerState<HistoryPage> {
  static const int _longListThreshold = 12;

  final TextEditingController _search = TextEditingController();
  final ScrollController _listScroll = ScrollController();
  final FocusNode _compactSearchFocus = FocusNode();
  final FocusNode _fullSearchFocus = FocusNode();
  HistoryFilter _filter = const HistoryFilter();
  String _query = '';

  /// 收起态搜索锁定：在收起态搜索框输入后保持紧凑头部，避免回到顶部时
  /// 头部瞬间展开导致闪烁与输入框失焦。
  bool _compactHeaderLocked = false;

  /// 滚动位置是否已恢复（数据异步到达前不跳，避免 clamp 到 0）。
  bool _scrollRestored = false;

  /// 语义召回（本地向量库）结果与防抖状态。
  ///
  /// 只做「增量叠加」：子串命中始终优先展示，语义命中作为补充追加在后面；
  /// 语义不可用 / 失败一律静默降级，不影响原有本地过滤。
  List<KbSearchHit> _semanticHits = const <KbSearchHit>[];
  String _semanticQuery = '';
  Timer? _semanticDebounce;
  int _semanticSeq = 0;
  bool _kbInitialSyncTried = false;

  @override
  void initState() {
    super.initState();
    // 恢复上次的筛选 / 搜索 / 滚动位置（go_router 的 go() 会销毁本页 State）。
    final HistoryUiCache cache = ref.read(historyUiCacheProvider);
    _filter = cache.filter;
    _query = cache.query;
    _search.text = cache.query;
    _compactSearchFocus.addListener(_handleCompactSearchFocusChanged);
    _listScroll.addListener(() {
      if (_listScroll.hasClients) {
        ref.read(historyUiCacheProvider).scrollOffset = _listScroll.offset;
      }
    });
    _restoreScrollWhenReady();
    // 缓存里若恢复了上次未清空的搜索词，重新触发一次语义召回。
    if (_query.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _query.trim().isNotEmpty) _scheduleSemanticSearch(_query.trim());
      });
    }
  }

  /// 收起态搜索框失焦：若关键词已清空则退出搜索态并恢复展开头部。
  void _handleCompactSearchFocusChanged() {
    if (!mounted) return;
    if (_compactSearchFocus.hasFocus) return;
    if (!_compactHeaderLocked) return;
    if (_query.isNotEmpty) return;
    if (_listScroll.hasClients) _listScroll.jumpTo(0);
    setState(() => _compactHeaderLocked = false);
  }

  /// 清空关键词退出搜索态时，把焦点交回展开态搜索框，避免键盘闪退。
  void _transferFocusToExpandedSearch() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_fullSearchFocus.hasFocus) _fullSearchFocus.requestFocus();
    });
  }

  /// 数据 / 列表就绪后恢复滚动位置（逐帧重试直到可滚动）。
  void _restoreScrollWhenReady() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scrollRestored) return;
      if (!_listScroll.hasClients) {
        _restoreScrollWhenReady();
        return;
      }
      final double target = ref.read(historyUiCacheProvider).scrollOffset;
      if (target <= 0) {
        _scrollRestored = true;
        return;
      }
      final double max = _listScroll.position.maxScrollExtent;
      if (max <= 0) {
        // 数据尚未加载（列表为空），等下一帧再试。
        _restoreScrollWhenReady();
        return;
      }
      _listScroll.jumpTo(target.clamp(0.0, max));
      _scrollRestored = true;
    });
  }

  /// 搜索输入：收起态搜索时锁定紧凑头部（回到顶部也不展开），避免闪烁；
  /// 关键词被删空时立即恢复展开正常模式（焦点交给展开态搜索框保持键盘）。
  void _onSearchChanged(String value) {
    final bool hadCompactFocus = _compactSearchFocus.hasFocus;
    _semanticDebounce?.cancel();
    _semanticSeq++;
    if (value.isEmpty && _compactHeaderLocked) {
      setState(() {
        _query = '';
        _compactHeaderLocked = false;
        _semanticHits = const <KbSearchHit>[];
        _semanticQuery = '';
      });
      _persistAndResetScroll();
      if (hadCompactFocus) _transferFocusToExpandedSearch();
      return;
    }
    final bool lockNow =
        value.isNotEmpty && (hadCompactFocus || _compactHeaderLocked);
    setState(() {
      _query = value;
      if (lockNow) _compactHeaderLocked = true;
      // 关键词变了先清掉旧语义结果，避免与新关键词错配。
      _semanticHits = const <KbSearchHit>[];
      _semanticQuery = '';
    });
    _persistAndResetScroll();
    final String trimmed = value.trim();
    if (trimmed.isNotEmpty) _scheduleSemanticSearch(trimmed);
  }

  /// 清除搜索：清空关键词并恢复展开正常模式；收起态输入时保持键盘焦点。
  void _onSearchClear() {
    final bool hadCompactFocus = _compactSearchFocus.hasFocus;
    final bool wasLocked = _compactHeaderLocked;
    _search.clear();
    _semanticDebounce?.cancel();
    _semanticSeq++;
    setState(() {
      _query = '';
      _compactHeaderLocked = false;
      _semanticHits = const <KbSearchHit>[];
      _semanticQuery = '';
    });
    _persistAndResetScroll();
    if (wasLocked && hadCompactFocus) _transferFocusToExpandedSearch();
  }

  /// 防抖调度语义召回（仅当后端已装配时启用；失败静默）。
  void _scheduleSemanticSearch(String query) {
    _semanticDebounce?.cancel();
    // 只在后端 / 知识库服务已存在时走语义召回：避免在仅注入 meetingsProvider 的
    // 单测 / 未初始化环境里触发真实后端创建。
    if (!ref.exists(backendBundleProvider) && !ref.exists(kbProvider)) return;
    final int seq = ++_semanticSeq;
    _semanticDebounce = Timer(const Duration(milliseconds: 350), () {
      _runSemanticSearch(query, seq);
    });
  }

  Future<void> _runSemanticSearch(String query, int seq) async {
    try {
      final KbService kb = await ref.read(kbProvider.future);
      if (!mounted || seq != _semanticSeq) return;
      if (!_kbInitialSyncTried) {
        // 首次搜索时把索引补齐（增量：已索引且内容未变的会议会跳过）。
        await kb.syncIndex();
        _kbInitialSyncTried = true;
        if (!mounted || seq != _semanticSeq) return;
      }
      final List<KbSearchHit> hits = await kb.search(query);
      if (!mounted || seq != _semanticSeq) return;
      setState(() {
        _semanticHits = hits;
        _semanticQuery = query;
      });
    } catch (_) {
      // 语义召回失败静默降级：本地子串过滤结果照常展示。
    }
  }

  /// 写回缓存并回到顶部（内容已变，原位置无意义）。
  void _persistAndResetScroll() {
    final HistoryUiCache cache = ref.read(historyUiCacheProvider);
    cache.filter = _filter;
    cache.query = _query;
    cache.scrollOffset = 0;
    if (_listScroll.hasClients) _listScroll.jumpTo(0);
  }

  /// 变更筛选：写回缓存并回到顶部（内容已变，原位置无意义）。
  void _setFilterState(VoidCallback mutate) {
    setState(mutate);
    _persistAndResetScroll();
  }

  @override
  void dispose() {
    _semanticDebounce?.cancel();
    _compactSearchFocus.removeListener(_handleCompactSearchFocusChanged);
    _compactSearchFocus.dispose();
    _fullSearchFocus.dispose();
    _listScroll.dispose();
    _search.dispose();
    super.dispose();
  }

  List<MeetingSummary> _filtered(List<MeetingSummary> source, DateTime now) {
    final String rawQuery = _query.trim();
    final String query = rawQuery.toLowerCase();
    if (query.isEmpty) {
      return source
          .where((MeetingSummary item) => _filter.matches(item, now))
          .toList(growable: false);
    }
    final List<MeetingSummary> direct = <MeetingSummary>[];
    for (final MeetingSummary item in source) {
      if (!_filter.matches(item, now)) continue;
      if (item.title.toLowerCase().contains(query) ||
          item.minutesExcerpt.toLowerCase().contains(query) ||
          item.minutesContent.toLowerCase().contains(query)) {
        direct.add(item);
      }
    }
    if (_semanticHits.isEmpty || _semanticQuery != rawQuery) return direct;
    final Map<String, MeetingSummary> byId = <String, MeetingSummary>{
      for (final MeetingSummary item in source) item.id: item,
    };
    final Set<String> seen = direct.map((MeetingSummary e) => e.id).toSet();
    final List<MeetingSummary> semantic = <MeetingSummary>[];
    for (final KbSearchHit hit in _semanticHits) {
      final MeetingSummary? item = byId[hit.chunk.meetingId];
      if (item == null || seen.contains(item.id)) continue;
      if (!_filter.matches(item, now)) continue;
      seen.add(item.id);
      semantic.add(item);
    }
    return <MeetingSummary>[...direct, ...semantic];
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<MeetingSummary>> asyncMeetings = ref.watch(meetingsProvider);
    final List<MeetingSummary> all = asyncMeetings.value ?? const <MeetingSummary>[];
    final DateTime now = DateTime.now();
    final List<MeetingSummary> filtered = _filtered(all, now);

    final HistoryVariant variant;
    if (all.isEmpty) {
      variant = HistoryVariant.empty;
    } else if (_query.trim().isNotEmpty && filtered.isEmpty) {
      variant = HistoryVariant.searchEmpty;
    } else if (filtered.length >= _longListThreshold) {
      variant = HistoryVariant.longList;
    } else {
      variant = HistoryVariant.list;
    }

    final List<HistoryGroupView> groups = <HistoryGroupView>[
      for (final _DayBucket bucket in _groupByDay(filtered, now))
        HistoryGroupView(
          day: bucket.day,
          items: <HistoryItemView>[
            for (int i = 0; i < bucket.items.length; i++)
              _toView(
                bucket.items[i],
                now,
                cut: i == bucket.items.length - 1 && bucket.isLastBucket,
              ),
          ],
        ),
    ];

    return HistoryScreen(
      variant: variant,
      filter: _filter,
      onFilterChanged: (HistoryFilter next) =>
          _setFilterState(() => _filter = next),
      onTabTap: (int index) {
        switch (index) {
          case 0:
            context.go('/');
          case 2:
            context.go('/profile');
          default:
            break;
        }
      },
      onStartRecording: () => context.go('/'),
      searchController: _search,
      scrollController: _listScroll,
      searchFocusNode: _fullSearchFocus,
      compactHeaderLocked: _compactHeaderLocked,
      compactSearchFocusNode: _compactSearchFocus,
      onSearchChanged: _onSearchChanged,
      onSearchClear: _onSearchClear,
      keyword: _query.trim(),
      items: <HistoryItemView>[
        for (final MeetingSummary item in filtered) _toView(item, now),
      ],
      groups: groups,
      subtitle: variant == HistoryVariant.longList
          ? '共 ${filtered.length} 条 · 约 ${_totalHours(filtered)} 小时'
          : null,
      loadMoreText: '正在加载更多 · 已显示 ${filtered.length} / ${all.length}',
      onClearFilters: () {
        _semanticDebounce?.cancel();
        _semanticSeq++;
        _setFilterState(() {
          _filter = const HistoryFilter();
          _search.clear();
          _query = '';
          _compactHeaderLocked = false;
          _semanticHits = const <KbSearchHit>[];
          _semanticQuery = '';
        });
      },
      onSearchAllTime: () => _setFilterState(
        () => _filter = _filter.copyWith(timeRange: HistoryTimeRange.all),
      ),
      selectedTab: 1,
    );
  }

  HistoryItemView _toView(MeetingSummary item, DateTime now, {bool cut = false}) {
    // 导入会议：badge「导入」/「导入失败」+ 处理中角标（设计 §8.1）。
    final bool imported = item.source == MeetingSource.imported;
    final bool importProcessing = imported &&
        (item.importStatus == ImportStatus.importPending ||
            item.importStatus == ImportStatus.extracting ||
            item.importStatus == ImportStatus.transcribing ||
            item.importStatus == ImportStatus.minutes);
    final bool importFailed = imported && item.importStatus == ImportStatus.failed;
    return HistoryItemView(
      title: item.title,
      description: item.minutesExcerpt.isEmpty
          ? (importFailed
              ? '导入失败，可进入详情页重试'
              : (imported ? '来自视频 / 音频导入' : '暂无纪要，停止录音后自动生成'))
          : item.minutesExcerpt,
      meta:
          '${formatDurationCn(item.durationMs)} · ${formatDayTime(item.createdAt, now: now)} · ${formatPeople(item.speakerCount)}',
      badge: importFailed
          ? HistoryBadge.importFailed
          : (imported ? HistoryBadge.imported : (item.hasMinutes ? HistoryBadge.summarized : HistoryBadge.done)),
      processing: importProcessing,
      cut: cut,
      dimBadge: cut,
      onTap: () => context.push('/meeting/${item.id}'),
      onMore: () => _showMoreMenu(item),
      // 左滑删除：稳定 key（会议 ID）+ 确认框 + 确认后真删。
      dismissKey: item.id,
      confirmDismiss: () => _confirmDeleteDialog(item),
      onDismissed: () => _deleteConfirmed(item),
    );
  }

  /// 删除确认框：返回 true = 用户确认删除。
  Future<bool> _confirmDeleteDialog(MeetingSummary item) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除这条记录？'),
        content: Text('「${item.title}」及其纪要与转写将一并删除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// 已确认删除：调后端并解除可能的首页生成锁。
  Future<void> _deleteConfirmed(MeetingSummary item) async {
    final backend = await ref.read(backendProvider.future);
    await backend.deleteMeeting(item.id);
  }

  Future<void> _showMoreMenu(MeetingSummary item) async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      builder: (BuildContext context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('重命名'),
              onTap: () => Navigator.of(context).pop('rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('删除'),
              onTap: () => Navigator.of(context).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      await _rename(item);
    } else {
      await _delete(item);
    }
  }

  Future<void> _rename(MeetingSummary item) async {
    final TextEditingController controller = TextEditingController(text: item.title);
    final String? next = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: controller, autofocus: true),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted || next == null || next.isEmpty) return;
    final backend = await ref.read(backendProvider.future);
    await backend.updateMeeting(item.id, title: next);
  }

  Future<void> _delete(MeetingSummary item) async {
    if (!mounted) return;
    final bool ok = await _confirmDeleteDialog(item);
    if (!mounted || !ok) return;
    await _deleteConfirmed(item);
  }

  int _totalHours(List<MeetingSummary> list) {
    int totalMs = 0;
    for (final MeetingSummary item in list) {
      totalMs += item.durationMs;
    }
    return totalMs ~/ 3600000;
  }
}

class _DayBucket {
  const _DayBucket({required this.day, required this.items, required this.isLastBucket});

  final String day;
  final List<MeetingSummary> items;
  final bool isLastBucket;
}

List<_DayBucket> _groupByDay(List<MeetingSummary> list, DateTime now) {
  final List<_DayBucket> buckets = <_DayBucket>[];
  String? currentDay;
  List<MeetingSummary> current = <MeetingSummary>[];
  for (final MeetingSummary item in list) {
    final String day = formatDayLabel(item.createdAt, now: now);
    if (currentDay != day) {
      if (currentDay != null) {
        buckets.add(_DayBucket(day: currentDay, items: current, isLastBucket: false));
      }
      currentDay = day;
      current = <MeetingSummary>[item];
    } else {
      current.add(item);
    }
  }
  if (currentDay != null) {
    buckets.add(_DayBucket(day: currentDay, items: current, isLastBucket: true));
  }
  return buckets;
}
