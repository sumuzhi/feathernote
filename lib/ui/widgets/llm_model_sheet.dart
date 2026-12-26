/// 纪要模型选择底部弹层：列表来自阿里百炼模型 list 接口。
///
/// 交互：搜索过滤 → 点击某个模型 → 返回其 id（由调用方持久化并 toast）；
/// 接口失败展示错误与「重试」，不阻断设置页其它功能。
library;

import 'package:flutter/material.dart';

import '../../backend/engine/bailian/model_catalog.dart';
import '../theme/app_theme.dart';

/// 弹出模型选择弹层；返回选中的模型 id（取消返回 null）。
Future<String?> showLlmModelSheet(
  BuildContext context, {
  required LlmModelCatalog catalog,
  required String currentModel,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.card)),
    ),
    builder: (BuildContext ctx) => _LlmModelSheet(
      catalog: catalog,
      currentModel: currentModel,
    ),
  );
}

class _LlmModelSheet extends StatefulWidget {
  const _LlmModelSheet({required this.catalog, required this.currentModel});

  final LlmModelCatalog catalog;
  final String currentModel;

  @override
  State<_LlmModelSheet> createState() => _LlmModelSheetState();
}

class _LlmModelSheetState extends State<_LlmModelSheet> {
  late Future<List<String>> _future;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _future = widget.catalog.fetch();
  }

  void _reload() {
    setState(() => _future = widget.catalog.fetch());
  }

  @override
  Widget build(BuildContext context) {
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.78;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.line,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text('纪要模型', style: AppTextStyles.sectionTitle),
              const SizedBox(height: 2),
              Text(
                '切换后下一次生成生效 · 每场纪要记录各自所用模型',
                style: AppTextStyles.metaSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 10),
              TextField(
                onChanged: (String value) => setState(() => _query = value.trim().toLowerCase()),
                style: AppTextStyles.input,
                decoration: InputDecoration(
                  hintText: '搜索模型',
                  hintStyle: AppTextStyles.input.copyWith(color: AppColors.faint),
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 18, color: AppColors.muted),
                  filled: true,
                  fillColor: AppColors.bg,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: FutureBuilder<List<String>>(
                  future: _future,
                  builder: (BuildContext ctx, AsyncSnapshot<List<String>> snap) {
                    if (snap.connectionState == ConnectionState.waiting) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 40),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (snap.hasError || snap.data == null) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text('模型列表获取失败', style: AppTextStyles.meta),
                            const SizedBox(height: 10),
                            TextButton(onPressed: _reload, child: const Text('重试')),
                          ],
                        ),
                      );
                    }
                    final List<String> all = snap.data!;
                    final List<String> shown = _query.isEmpty
                        ? all
                        : all.where((String id) => id.toLowerCase().contains(_query)).toList();
                    if (shown.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(child: Text('没有匹配的模型', style: AppTextStyles.meta)),
                      );
                    }
                    return ListView.separated(
                      shrinkWrap: true,
                      itemCount: shown.length,
                      separatorBuilder: (BuildContext context, int index) =>
                          const Divider(height: 1, color: AppColors.line),
                      itemBuilder: (BuildContext context, int i) {
                        final String id = shown[i];
                        final bool selected = id == widget.currentModel;
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                          title: Text(
                            id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.settingTitle.copyWith(
                              color: selected ? AppColors.orange : AppColors.ink,
                            ),
                          ),
                          trailing: selected
                              ? const Icon(Icons.check_rounded, size: 18, color: AppColors.orange)
                              : null,
                          onTap: () => Navigator.of(context).pop(id),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
