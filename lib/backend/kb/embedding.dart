/// 向量化（Embedding）提供方：百炼云端语义向量 + 本地哈希降级。
///
/// 策略（用户 2026-12-31 拍板）：**百炼 embedding 为主、自动降级本地哈希**。
/// - [BailianEmbeddingProvider]：调百炼 OpenAI 兼容 `POST {llmBaseUrl}/embeddings`
///   （默认 `text-embedding-v4`，1024 维，单批最多 10 条）；
/// - [LocalHashEmbeddingProvider]：纯 Dart 字符 n-gram 哈希向量（512 维），
///   零网络零依赖 —— 无 Key / 网络失败 / Mock 引擎时仍可做词法级检索。
///
/// ⚠️ 两套模型维度不同、向量空间不通用：每条向量都带 `model` 维度标识存入
/// `kb_vectors`，检索时只有**同一模型**的向量互相比余弦。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/config/app_config.dart';
import '../../core/log/log.dart';
import 'vector_math.dart';

/// Embedding 提供方抽象。
abstract class EmbeddingProvider {
  /// 模型标识（向量存储的命名空间；变更模型 = 旧向量不可混用）。
  String get modelId;

  /// 向量维度。
  int get dim;

  /// 批量向量化（返回顺序与 [inputs] 一一对应）。
  Future<List<Float32List>> embed(List<String> inputs);
}

// ── 本地哈希向量 ──────────────────────────────────────────────────────────

/// 中文停用词（高频虚词，参与检索只引入噪声；与原 Node 版 `STOPWORDS` 一致）。
const Set<String> kKbStopwords = <String>{
  '的', '了', '是', '在', '我', '你', '他', '她', '它', '和', '就', '也', '都', '这', '那', '们',
  '有', '个', '上', '中', '下', '与', '及', '对', '把', '被', '为', '会', '要', '到', '着', '过',
  '而', '但', '或', '很', '还', '只', '不', '没', '呢', '吧', '啊', '呀', '嘛', '哦', '嗯', '吗',
  '我们', '你们', '他们', '咱们', '这个', '那个', '一个', '一下', '然后', '所以', '因为', '但是',
  '如果', '可以', '就是', '还有', '什么', '怎么', '现在', '这里', '那里',
  'a', 'an', 'the', 'of', 'to', 'is', 'are', 'and', 'or', 'for', 'in', 'on', 'at', 'it', 'this',
};

/// 把文本切成检索词元：CJK 连续段 → unigram + bigram；拉丁/数字 → 小写整词。
///
/// 纯函数（分块 / 检索 / 测试共用）。
List<String> tokenizeForKb(String text) {
  final List<String> tokens = <String>[];
  if (text.isEmpty) return tokens;
  for (final RegExpMatch m in RegExp(r'[\u4e00-\u9fff]+|[a-zA-Z]+|[0-9]+').allMatches(text)) {
    final String chunk = m.group(0)!;
    final bool cjk = RegExp(r'^[\u4e00-\u9fff]+$').hasMatch(chunk);
    if (cjk) {
      final List<String> chars = chunk.split('');
      for (int i = 0; i < chars.length; i++) {
        final String uni = chars[i];
        if (!kKbStopwords.contains(uni)) tokens.add(uni);
        if (i + 1 < chars.length) {
          final String next = chars[i + 1];
          // 任一字是停用词都不组成 bigram（「的了」「的报」这类跨虚词组合是纯噪声）。
          if (!kKbStopwords.contains(uni) && !kKbStopwords.contains(next)) {
            tokens.add(uni + next);
          }
        }
      }
    } else {
      final String word = chunk.toLowerCase();
      if (!kKbStopwords.contains(word)) tokens.add(word);
    }
  }
  return tokens;
}

/// FNV-1a 32 位哈希（对 UTF-16 code unit）。
int _fnv1a(String s, {int seed = 0x811c9dc5}) {
  int hash = seed;
  for (final int c in s.codeUnits) {
    hash ^= c & 0xff;
    hash = (hash * 0x01000193) & 0xffffffff;
    hash ^= (c >> 8) & 0xff;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash & 0xffffffff;
}

/// 本地哈希模型 ID（向量存储的命名空间；与 [LocalHashEmbeddingProvider.modelId] 一致）。
const String kLocalHashModelId = 'local-hash-v1';

/// 纯本地词法 Embedding：字符 n-gram 哈希到固定维度（512 维），L2 归一化。
///
/// 特点：确定性（同一文本永远同一向量）、零网络/零成本；相似度来自**字面词元
/// 重合**（同义不同词召回弱），作为百炼语义向量的离线降级与混合检索的一路。
class LocalHashEmbeddingProvider implements EmbeddingProvider {
  /// 构造。
  const LocalHashEmbeddingProvider({this.dim = 512});

  @override
  String get modelId => kLocalHashModelId;

  @override
  final int dim;

  @override
  Future<List<Float32List>> embed(List<String> inputs) async =>
      inputs.map(embedText).toList(growable: false);

  /// 单条文本 → 归一化哈希向量。
  Float32List embedText(String text) {
    final Float32List vec = Float32List(dim);
    final List<String> tokens = tokenizeForKb(text);
    if (tokens.isEmpty) return vec;
    // 词频统计（次线性 TF 权重：1 + ln(tf)）。
    final Map<String, int> tf = <String, int>{};
    for (final String t in tokens) {
      tf[t] = (tf[t] ?? 0) + 1;
    }
    tf.forEach((String token, int count) {
      final double weight = 1.0 + _ln(count);
      final int h = _fnv1a(token);
      final int idx = h % dim;
      // 用另一段哈希决定符号（有符号哈希，避免碰撞单边累积）。
      final int signHash = _fnv1a(token, seed: 0x9e3779b9);
      final double sign = (signHash & 1) == 0 ? 1.0 : -1.0;
      vec[idx] += sign * weight;
    });
    return normalizeVector(vec);
  }

  static double _ln(int x) {
    // x >= 1；避免引入 dart:math 仅为此。
    double sum = 0;
    double term = (x - 1) / (x + 1);
    final double t2 = term * term;
    double factor = term;
    for (int k = 1; k <= 9; k += 2) {
      sum += factor / k;
      factor *= t2;
    }
    return 2 * sum;
  }
}

// ── 百炼语义向量 ──────────────────────────────────────────────────────────

/// 百炼 embedding 默认维度（`text-embedding-v4` / `qwen3.7-text-embedding` 均支持 1024）。
const int kBailianEmbeddingDim = 1024;

/// 百炼单批最大条数（`text-embedding-v4` 上限 10）。
const int kBailianEmbeddingBatchSize = 10;

/// 单条输入最大字符数（模型单行上限 8192 token；保守裁剪防超限报错）。
const int kEmbeddingMaxChars = 2000;

/// 百炼 Embedding 提供方（OpenAI 兼容 `/embeddings`）。
class BailianEmbeddingProvider implements EmbeddingProvider {
  /// 构造。
  BailianEmbeddingProvider(this.cfg, {Dio? dio}) : _dio = dio ?? Dio();

  /// 应用配置（baseUrl / apiKey / 模型名来源）。
  final AppConfig cfg;

  final Dio _dio;

  @override
  String get modelId => cfg.embeddingModel;

  @override
  int get dim => kBailianEmbeddingDim;

  /// 请求地址：`{llmBaseUrl}/embeddings`。
  String get endpoint {
    final String base = cfg.llmBaseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$base/embeddings';
  }

  /// 组装单批请求体（纯函数，便于单测）。
  Map<String, dynamic> buildRequestBody(List<String> batch) => <String, dynamic>{
        'model': modelId,
        'input': batch,
        'dimensions': dim,
        'encoding_format': 'float',
      };

  @override
  Future<List<Float32List>> embed(List<String> inputs) async {
    if (inputs.isEmpty) return const <Float32List>[];
    final List<Float32List> out = <Float32List>[];
    for (int start = 0; start < inputs.length; start += kBailianEmbeddingBatchSize) {
      final int end = (start + kBailianEmbeddingBatchSize).clamp(0, inputs.length);
      final List<String> batch = inputs
          .sublist(start, end)
          .map(_clipForEmbedding)
          .toList(growable: false);
      final List<Float32List> vectors = await _embedBatch(batch);
      out.addAll(vectors);
    }
    return out;
  }

  Future<List<Float32List>> _embedBatch(List<String> batch) async {
    Object? lastError;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final Response<dynamic> resp = await _dio.post<dynamic>(
          endpoint,
          data: buildRequestBody(batch),
          options: Options(
            headers: <String, String>{
              'Authorization': 'Bearer ${cfg.dashscopeApiKey}',
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 30),
            responseType: ResponseType.json,
          ),
        );
        final int status = resp.statusCode ?? 0;
        if (status < 200 || status >= 300) {
          throw FormatException('Embedding 请求失败（HTTP $status）');
        }
        return parseEmbeddingResponse(
          resp.data,
          expectedCount: batch.length,
          expectedDim: dim,
          normalize: true,
        );
      } catch (error) {
        lastError = error;
      }
    }
    throw StateError('Embedding 请求失败：$lastError');
  }

  static String _clipForEmbedding(String text) {
    if (text.length <= kEmbeddingMaxChars) return text;
    return text.substring(0, kEmbeddingMaxChars);
  }
}

/// 解析 OpenAI 兼容 embeddings 响应：`{"data":[{"index":0,"embedding":[...]}]}`。
///
/// - 支持 `data` 乱序（按 `index` 排序）；
/// - 校验条数与维度，不合法抛 [FormatException]（调用方据此降级本地哈希）。
List<Float32List> parseEmbeddingResponse(
  dynamic body, {
  required int expectedCount,
  required int expectedDim,
  bool normalize = true,
}) {
  final Object? raw = body is String ? jsonDecode(body) : body;
  if (raw is! Map) throw const FormatException('Embedding 响应不是 JSON 对象');
  final Object? data = raw['data'];
  if (data is! List || data.length != expectedCount) {
    throw FormatException(
      'Embedding 响应条数不符：期望 $expectedCount，实际 ${data is List ? data.length : 0}',
    );
  }
  final List<MapEntry<int, List<double>>> parsed = <MapEntry<int, List<double>>>[];
  for (int i = 0; i < data.length; i++) {
    final Object? item = data[i];
    if (item is! Map) throw const FormatException('Embedding 条目格式错误');
    final Object? emb = item['embedding'];
    if (emb is! List) throw const FormatException('Embedding 条目缺少 embedding');
    final List<double> values = <double>[];
    for (final Object? v in emb) {
      if (v is num) {
        values.add(v.toDouble());
      } else {
        throw const FormatException('Embedding 向量含非数值元素');
      }
    }
    if (values.length != expectedDim) {
      throw FormatException('Embedding 维度不符：期望 $expectedDim，实际 ${values.length}');
    }
    final Object? idxRaw = item['index'];
    final int idx = idxRaw is num ? idxRaw.toInt() : i;
    parsed.add(MapEntry<int, List<double>>(idx, values));
  }
  parsed.sort((MapEntry<int, List<double>> a, MapEntry<int, List<double>> b) => a.key.compareTo(b.key));
  return parsed.map((MapEntry<int, List<double>> e) {
    final Float32List v = Float32List.fromList(e.value);
    return normalize ? normalizeVector(v) : v;
  }).toList(growable: false);
}

/// 便捷日志：记录一次降级（仅在真正发生降级时调用，避免刷屏）。
void logEmbeddingFallback(Object error) {
  logWarn('kb', '百炼 Embedding 不可用，已降级本地哈希向量：$error');
}
