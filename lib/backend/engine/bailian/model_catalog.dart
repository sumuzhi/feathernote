/// 纪要模型列表：跟随阿里百炼模型 list 接口。
///
/// 使用百炼 OpenAI 兼容端点 `GET {llmBaseUrl}/models`（与对话请求同一个
/// baseUrl 与 Bearer Key），响应 `{"object":"list","data":[{"id":"..."}]}`。
///
/// 兼容端点会返回图像 / 语音 / 向量 / 重排等非对话模型，直接展示会让用户
/// 选到无法生成纪要的模型 → 用 [filterChatModelIds] 过滤掉非文本对话模型，
/// 并让 Qwen 文本模型排在前面（其余保持接口原顺序）。
library;

import 'package:dio/dio.dart';

import '../../../core/config/app_config.dart';

/// 非对话模型 id 特征（命中即排除）。
final RegExp _kNonChatPattern = RegExp(
  r'(image|tts|asr|audio|embedding|rerank|realtime|livetranslate|ocr|speech|video|wan\d|happy|s2s|'
  r'flash-character|intent-detect|deep-research|deep-search|qwen-mt|gui-plus)',
  caseSensitive: false,
);

/// 带日期的快照版本（命中即排除）。
///
/// 兼容端点会同时返回稳定别名（`qwen3.7-plus`）与历史快照
/// （`qwen3.7-plus-2026-05-26`、`qwen-plus-2025-04-28`、`deepseek-v4.1-flash-1214`、
/// `qwen-max-1201` 等），快照属于重复/过期版本，只保留稳定别名。
final RegExp _kDatedVersionPattern = RegExp(
  r'(-\d{4}-\d{2}-\d{2}|-\d{2}-\d{2}$|-(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])$)',
);

/// 带特殊参数/变体后缀的版本（命中即排除）。
///
/// 如 `-latest` / `-preview` / `-character` / `-omni` / `-highspeed` /
/// `-thinking` / `-code` / `-coder` / `-vl` / `-distill` / `-math` /
/// `-longcontext` / `-doc-turbo` / `-analysis` 等，均不是通用纪要模型。
final RegExp _kSpecialVariantPattern = RegExp(
  r'-(latest|preview|character|omni|highspeed|ultraspeed|thinking|think|code|coder|vl|distill|math|'
  r'longcontext|doc-turbo|analysis)(-|$)',
  caseSensitive: false,
);

/// 过滤出可用于纪要生成的文本对话模型 id。
List<String> filterChatModelIds(List<String> ids) {
  final Set<String> seen = <String>{};
  final List<String> result = <String>[];
  for (final String raw in ids) {
    final String id = raw.trim();
    if (id.isEmpty || id.contains('/')) continue;
    if (_kNonChatPattern.hasMatch(id)) continue;
    if (_kDatedVersionPattern.hasMatch(id)) continue;
    if (_kSpecialVariantPattern.hasMatch(id)) continue;
    if (seen.add(id)) result.add(id);
  }
  // 稳定排序：Qwen 文本模型在前（默认推荐），其它厂商保持接口原顺序。
  final List<String> qwen = <String>[];
  final List<String> others = <String>[];
  for (final String id in result) {
    (id.toLowerCase().startsWith('qwen') ? qwen : others).add(id);
  }
  return <String>[...qwen, ...others];
}

/// 从百炼 `/models` 响应体解析模型 id 列表（纯函数，便于单测）。
List<String> parseModelIdsFromResponse(dynamic body) {
  if (body is! Map) return const <String>[];
  final Object? data = body['data'];
  if (data is! List) return const <String>[];
  final List<String> ids = <String>[];
  for (final Object? item in data) {
    if (item is Map) {
      final Object? id = item['id'];
      if (id is String) ids.add(id);
    } else if (item is String) {
      ids.add(item);
    }
  }
  return ids;
}

/// 拉取当前账号可用的纪要模型列表（已过滤、已排序）。
class LlmModelCatalog {
  /// 构造。
  LlmModelCatalog(this.cfg, {Dio? dio}) : _dio = dio ?? Dio();

  /// 应用配置（baseUrl / apiKey 来源）。
  final AppConfig cfg;

  final Dio _dio;

  /// 请求地址：`{llmBaseUrl}/models`。
  String get endpoint {
    final String base = cfg.llmBaseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$base/models';
  }

  /// 拉取模型列表。网络 / HTTP / 解析失败会抛出（由 UI 展示重试）。
  Future<List<String>> fetch() async {
    final Response<dynamic> resp = await _dio.get<dynamic>(
      endpoint,
      options: Options(
        headers: <String, String>{
          'Authorization': 'Bearer ${cfg.dashscopeApiKey}',
          'Accept': 'application/json',
        },
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
        responseType: ResponseType.json,
      ),
    );
    final int status = resp.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw Exception('模型列表请求失败（HTTP $status）');
    }
    final List<String> ids = parseModelIdsFromResponse(resp.data);
    final List<String> filtered = filterChatModelIds(ids);
    if (filtered.isEmpty) {
      throw Exception('模型列表为空');
    }
    return filtered;
  }
}
