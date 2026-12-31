/// 知识库问答页（压栈页，入口在「设置 → 数据与存储 → 知识库」）。
///
/// 能力（用户 2026-12-31 拍板「两者都做」）：
/// - 本地向量索引状态卡（索引进度 / 重建索引 / 降级提示）；
/// - 基于全部会议纪要与逐字稿的 RAG 问答：检索 Top-K 片段 → 流式生成回答，
///   回答下方列出来源片段（纪要 / 逐字稿），点击来源跳转对应会议详情；
/// - 示例问题（无历史问答时展示）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../backend/kb/kb_service.dart';
import '../../backend/kb/kb_store.dart';
import '../providers/app_providers.dart';
import '../theme/app_theme.dart';
import '../widgets/app_toast.dart';
import '../widgets/app_top_bar.dart';

/// 知识库问答页。
class KbPage extends ConsumerStatefulWidget {
  /// 构造知识库问答页。
  const KbPage({super.key});

  @override
  ConsumerState<KbPage> createState() => _KbPageState();
}

/// 一轮问答（请求 + 流式答案 + 来源）。
class _KbTurn {
  _KbTurn({required this.question});

  final String question;
  List<KbSearchHit> hits = const <KbSearchHit>[];
  String answer = '';
  String? error;
  bool streaming = true;
}

class _KbPageState extends ConsumerState<KbPage> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<_KbTurn> _turns = <_KbTurn>[];
  final List<String> _suggestions = const <String>[
    '最近会议有哪些待办事项？',
    '有哪些关键决策？',
    '提到了哪些风险或问题？',
  ];

  KbService? _service;
  KbIndexStats? _stats;
  KbIndexProgress? _progress;
  bool _booting = true;
  bool _syncing = false;
  bool _asking = false;
  String? _bootError;
  StreamSubscription<KbAskEvent>? _askSub;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _askSub?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      final KbService service = await ref.read(kbProvider.future);
      if (!mounted) return;
      setState(() {
        _service = service;
        _booting = false;
      });
      await _refreshStats();
      await _syncIndex();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _booting = false;
        _bootError = '$error';
      });
    }
  }

  Future<void> _refreshStats() async {
    final KbService? service = _service;
    if (service == null) return;
    try {
      final KbIndexStats stats = await service.stats();
      if (!mounted) return;
      setState(() => _stats = stats);
    } catch (_) {
      // 统计失败不影响问答主流程。
    }
  }

  Future<void> _syncIndex({bool force = false}) async {
    final KbService? service = _service;
    if (service == null || _syncing) return;
    setState(() {
      _syncing = true;
      _progress = null;
    });
    try {
      await service.syncIndex(
        force: force,
        onProgress: (KbIndexProgress progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );
    } catch (_) {
      if (mounted) {
        ref.read(toastProvider.notifier).show('索引失败，请稍后重试', tone: ToastTone.warning);
      }
    } finally {
      if (mounted) {
        setState(() {
          _syncing = false;
          _progress = null;
        });
      }
      await _refreshStats();
    }
  }

  void _ask([String? preset]) {
    final KbService? service = _service;
    if (service == null || _asking) return;
    final String question = (preset ?? _input.text).trim();
    if (question.isEmpty) return;
    _input.clear();
    final _KbTurn turn = _KbTurn(question: question);
    setState(() {
      _turns.add(turn);
      _asking = true;
    });
    _scrollToBottom();
    _askSub?.cancel();
    _askSub = service.askStream(question).listen(
      (KbAskEvent event) {
        if (!mounted) return;
        setState(() {
          if (event is KbAskSources) {
            turn.hits = event.hits;
          } else if (event is KbAskDelta) {
            turn.answer += event.text;
          } else if (event is KbAskDone) {
            turn.answer = event.answer;
            turn.streaming = false;
            _asking = false;
          } else if (event is KbAskFailed) {
            turn.error = event.message;
            turn.streaming = false;
            _asking = false;
          }
        });
        _scrollToBottom();
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          turn.error = '生成回答失败：$error';
          turn.streaming = false;
          _asking = false;
        });
      },
      onDone: () {
        if (!mounted || !turn.streaming) return;
        setState(() {
          turn.streaming = false;
          _asking = false;
        });
      },
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent + 120,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  String _subtitle(KbIndexStats? stats) {
    if (stats == null) return '本地向量检索 · 会议问答';
    final String? semanticModel = stats.semanticModel;
    final String mode;
    if (semanticModel == null) {
      mode = '本地哈希';
    } else if (stats.indexedMeetings == 0 || stats.semanticMeetings >= stats.indexedMeetings) {
      mode = '语义 $semanticModel';
    } else if (stats.semanticMeetings == 0) {
      mode = '本地哈希（语义降级）';
    } else {
      mode = '语义 ${stats.semanticMeetings}/${stats.indexedMeetings}';
    }
    return '已索引 ${stats.indexedMeetings}/${stats.meetingCount} 场 · ${stats.chunkCount} 块 · $mode';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: <Widget>[
            AppTopBar(
              title: '知识库',
              subtitle: _subtitle(_stats),
              leadingIcon: Icons.chevron_left_rounded,
              onLeading: () =>
                  context.canPop() ? context.pop() : context.go('/profile'),
            ),
            Expanded(child: _buildBody()),
            _buildInputBar(),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_booting) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_bootError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.page),
          child: Text('知识库暂时不可用：$_bootError', style: AppTextStyles.meta),
        ),
      );
    }
    final KbIndexStats? stats = _stats;
    final bool noMeetings = stats != null && stats.meetingCount == 0;
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(AppSpacing.page, 12, AppSpacing.page, 20),
      children: <Widget>[
        _buildStatusCard(stats),
        const SizedBox(height: 14),
        if (noMeetings)
          _buildEmptyCard()
        else ...<Widget>[
          if (_turns.isEmpty) _buildSuggestions(),
          for (final _KbTurn turn in _turns) _TurnView(
            turn: turn,
            onOpenMeeting: (String meetingId) => context.push('/meeting/$meetingId'),
          ),
        ],
      ],
    );
  }

  Widget _buildStatusCard(KbIndexStats? stats) {
    final KbService? service = _service;
    final String? embeddingError = service?.embeddingError;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppRadius.card2),
        boxShadow: AppShadow.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.hub_rounded, size: 18, color: AppColors.orange),
              const SizedBox(width: 8),
              Text('本地向量索引', style: AppTextStyles.subHead),
              const Spacer(),
              if (_syncing)
                Text(
                  '索引中 ${_progress?.processed ?? 0}/${_progress?.total ?? '…'}',
                  style: AppTextStyles.metaSmall,
                )
              else
                TextButton(
                  onPressed: () => _syncIndex(force: true),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.orange,
                    minimumSize: const Size(44, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text('重建索引', style: AppTextStyles.action),
                ),
            ],
          ),
          if (_syncing) ...<Widget>[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: LinearProgressIndicator(
                minHeight: 5,
                value: _progress?.fraction,
                backgroundColor: AppColors.orangeSoft,
                color: AppColors.orange,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _progress?.currentTitle == null || _progress!.currentTitle!.isEmpty
                  ? '正在扫描会议记录…'
                  : '正在处理：${_progress!.currentTitle}',
              style: AppTextStyles.metaSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ] else ...<Widget>[
            const SizedBox(height: 6),
            Text(
              stats == null
                  ? '正在读取索引状态…'
                  : stats.meetingCount == 0
                  ? '完成录音或导入后，纪要与逐字稿会自动分块并写入本地向量库。'
                  : '共 ${stats.indexedMeetings} 场会议 · ${stats.chunkCount} 个文本块 · '
                        '${stats.vectorCount} 条向量（纪要 + 逐字稿）',
              style: AppTextStyles.metaSmall,
            ),
          ],
          if (embeddingError != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              '语义向量暂不可用，已自动降级为本地哈希检索：$embeddingError',
              style: AppTextStyles.metaSmall.copyWith(color: AppColors.toastSub),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppRadius.card2),
        boxShadow: AppShadow.card,
      ),
      child: Column(
        children: <Widget>[
          const Icon(Icons.inbox_rounded, size: 36, color: AppColors.faint),
          const SizedBox(height: 10),
          Text('还没有可检索的会议', style: AppTextStyles.itemTitle),
          const SizedBox(height: 6),
          Text(
            '完成一次录音或导入后，纪要与逐字稿会自动进入知识库，之后就能在这里提问。',
            style: AppTextStyles.metaSmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text('试着这样问', style: AppTextStyles.meta),
        ),
        for (final String suggestion in _suggestions)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _asking ? null : () => _ask(suggestion),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: AppColors.line),
                ),
                child: Row(
                  children: <Widget>[
                    const Icon(Icons.chat_bubble_outline_rounded,
                        size: 16, color: AppColors.orange),
                    const SizedBox(width: 8),
                    Expanded(child: Text(suggestion, style: AppTextStyles.body15)),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildInputBar() {
    final bool canSend = _service != null && !_asking;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(AppSpacing.page, 8, AppSpacing.page, 10),
        decoration: const BoxDecoration(color: AppColors.bg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: AppColors.line),
                  boxShadow: AppShadow.card,
                ),
                child: TextField(
                  controller: _input,
                  enabled: _service != null,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _ask(),
                  style: AppTextStyles.input,
                  decoration: InputDecoration(
                    hintText: '基于会议纪要与逐字稿提问…',
                    hintStyle: AppTextStyles.input.copyWith(color: AppColors.faint),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Semantics(
              button: true,
              label: '发送',
              child: GestureDetector(
                onTap: canSend ? () => _ask() : null,
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: canSend ? AppColors.orange : AppColors.disabled,
                    shape: BoxShape.circle,
                    boxShadow: canSend ? AppShadow.orangeButton : null,
                  ),
                  child: const Icon(Icons.arrow_upward_rounded, size: 22, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单轮问答视图（问题气泡 + 回答卡 + 来源列表）。
class _TurnView extends StatelessWidget {
  const _TurnView({required this.turn, required this.onOpenMeeting});

  final _KbTurn turn;
  final ValueChanged<String> onOpenMeeting;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.orangeSoft,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Text(turn.question, style: AppTextStyles.body15.copyWith(color: AppColors.ink)),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(AppRadius.card2),
            boxShadow: AppShadow.card,
          ),
          child: _buildAnswer(),
        ),
      ],
    );
  }

  Widget _buildAnswer() {
    final bool noHits = !turn.streaming && turn.error == null && turn.hits.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (turn.answer.isNotEmpty)
          Text(turn.answer, style: AppTextStyles.body15.copyWith(height: 1.7))
        else if (turn.streaming)
          Row(
            children: <Widget>[
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.orange),
              ),
              const SizedBox(width: 10),
              Text(
                turn.hits.isEmpty ? '正在检索相关会议片段…' : '正在结合 ${turn.hits.length} 条片段生成回答…',
                style: AppTextStyles.metaSmall,
              ),
            ],
          )
        else if (noHits)
          Text('没有在会议记录中找到相关内容，换个问法试试。', style: AppTextStyles.body15),
        if (turn.error != null) ...<Widget>[
          if (turn.answer.isNotEmpty) const SizedBox(height: 8),
          Text(
            turn.error!,
            style: AppTextStyles.metaSmall.copyWith(color: AppColors.red),
          ),
        ],
        if (turn.hits.isNotEmpty && !turn.streaming) ...<Widget>[
          const SizedBox(height: 12),
          const Divider(height: 1, color: AppColors.line),
          const SizedBox(height: 10),
          Text('参考来源（点击查看会议）', style: AppTextStyles.metaSmall),
          const SizedBox(height: 6),
          for (int i = 0; i < turn.hits.length; i++) _buildSourceRow(i, turn.hits[i]),
        ],
      ],
    );
  }

  Widget _buildSourceRow(int index, KbSearchHit hit) {
    final String timeLabel = hit.fromMinutes || hit.chunk.endMs <= 0
        ? ''
        : ' · ${_formatMs(hit.chunk.startMs)}';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onOpenMeeting(hit.chunk.meetingId),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.orangeSoft,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text('[${index + 1}]', style: AppTextStyles.badge),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '《${hit.meetingTitle}》${hit.sourceLabel}$timeLabel',
                    style: AppTextStyles.metaSmall.copyWith(color: AppColors.body),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hit.chunk.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
                    style: AppTextStyles.metaSmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.faint),
          ],
        ),
      ),
    );
  }

  static String _formatMs(int ms) {
    final int totalSeconds = ms ~/ 1000;
    final int minutes = totalSeconds ~/ 60;
    final int seconds = totalSeconds % 60;
    final String mm = minutes.toString().padLeft(2, '0');
    final String ss = seconds.toString().padLeft(2, '0');
    return '$mm:$ss';
  }
}
