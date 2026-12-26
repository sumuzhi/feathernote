/// 纪要模型选择持久化（用户切换后本机记住，下次生成纪要生效）。
///
/// 存储形态与 `summary_prompts.dart` 一致：应用文档目录下的一个小 JSON 文件
/// `llm_model.json`（`{"model": "<id>"}`），原子写（tmp + rename）。
///
/// 选择语义：**仅影响下一次生成**——`MinutesService` 在生成启动瞬间读取当前
/// 选择并写入本次请求；生成进行中切换不影响在途任务；每场会议使用的模型随
/// 纪要落库（`meetings.minutes_model`），纪要页按各自记录的模型展示。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 存储文件名。
const String kLlmModelFileName = 'llm_model.json';

/// 读取当前选中的纪要模型；未选择 / 文件缺失 / 读取失败返回 null
/// （调用方回落到 `AppConfig.llmModel` 默认模型）。
Future<String?> loadSelectedLlmModel() async {
  try {
    final Directory dir = await getApplicationDocumentsDirectory();
    final File file = File(p.join(dir.path, kLlmModelFileName));
    if (!file.existsSync()) return null;
    final dynamic decoded = jsonDecode(file.readAsStringSync());
    if (decoded is Map<String, dynamic>) {
      final Object? value = decoded['model'];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
  } catch (_) {
    // 测试环境无平台通道 / 文件损坏：回落默认模型，不阻断生成。
  }
  return null;
}

/// 保存当前选中的纪要模型（原子写）。
Future<void> saveSelectedLlmModel(String model) async {
  final String value = model.trim();
  if (value.isEmpty) return;
  final Directory dir = await getApplicationDocumentsDirectory();
  final String path = p.join(dir.path, kLlmModelFileName);
  final String payload = jsonEncode(<String, dynamic>{'model': value});
  final File tmp = File('$path.tmp');
  await tmp.writeAsString(payload, flush: true);
  try {
    await tmp.rename(path);
  } on FileSystemException {
    // 个别 ROM 不允许 rename 覆盖 → 直接覆盖写兜底。
    await File(path).writeAsString(payload, flush: true);
    if (tmp.existsSync()) tmp.deleteSync();
  }
}
