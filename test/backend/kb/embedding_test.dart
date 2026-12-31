/// Embedding：分词、本地哈希向量、百炼响应解析与请求组装。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/kb/embedding.dart';
import 'package:smart_minutes_flutter/backend/kb/vector_math.dart';
import 'package:smart_minutes_flutter/core/config/app_config.dart';

void main() {
  group('tokenizeForKb', () {
    test('中文切 unigram + bigram 并过滤停用词', () {
      final List<String> tokens = tokenizeForKb('市场预算');
      expect(tokens, containsAll(<String>['市', '场', '预', '算', '市场', '场预', '预算']));
      expect(tokens, isNot(contains('的')));
    });

    test('纯停用词返回空', () {
      expect(tokenizeForKb('的了是在我们'), isEmpty);
      expect(tokenizeForKb(''), isEmpty);
    });

    test('拉丁字母小写化为整词', () {
      final List<String> tokens = tokenizeForKb('Roadmap 和 Budget');
      expect(tokens, containsAll(<String>['roadmap', 'budget']));
      expect(tokens, isNot(contains('Roadmap')));
    });
  });

  group('LocalHashEmbeddingProvider', () {
    const LocalHashEmbeddingProvider provider = LocalHashEmbeddingProvider();

    test('确定性：同一文本向量完全一致，且已归一化', () {
      final Float32List a = provider.embedText('确认 Q4 市场预算追加 20%');
      final Float32List b = provider.embedText('确认 Q4 市场预算追加 20%');
      expect(a.length, 512);
      expect(a, orderedEquals(b));
      double norm = 0;
      for (final double v in a) {
        norm += v * v;
      }
      expect(norm, closeTo(1.0, 1e-3));
    });

    test('相关文本相似度高于无关文本', () {
      final Float32List q = provider.embedText('市场预算追加');
      final Float32List related = provider.embedText('本次会议确认市场预算追加 20%');
      final Float32List unrelated = provider.embedText('客户满意度回访续约意向明确');
      expect(cosineSimilarity(q, related), greaterThan(cosineSimilarity(q, unrelated)));
      expect(cosineSimilarity(q, related), greaterThan(0.3));
    });

    test('空文本 / 纯停用词为零向量', () {
      final Float32List v = provider.embedText('的了吗呢');
      expect(v.every((double x) => x == 0), isTrue);
      expect(provider.modelId, kLocalHashModelId);
    });
  });

  group('parseEmbeddingResponse', () {
    test('按 index 排序、归一化并支持 JSON 字符串', () {
      final Map<String, Object> body = <String, Object>{
        'data': <Map<String, Object>>[
          <String, Object>{
            'index': 1,
            'embedding': <double>[0, 3, 4],
          },
          <String, Object>{
            'index': 0,
            'embedding': <double>[1, 0, 0],
          },
        ],
      };
      final List<Float32List> parsed = parseEmbeddingResponse(
        jsonEncode(body),
        expectedCount: 2,
        expectedDim: 3,
      );
      expect(parsed.length, 2);
      expect(parsed[0][0], closeTo(1, 1e-6));
      expect(parsed[1][1], closeTo(0.6, 1e-6));
      expect(parsed[1][2], closeTo(0.8, 1e-6));
    });

    test('条数不符 / 维度不符 / 非数值元素抛 FormatException', () {
      Map<String, Object> single(int dim) => <String, Object>{
        'data': <Map<String, Object>>[
          <String, Object>{
            'index': 0,
            'embedding': List<double>.filled(dim, 1.0),
          },
        ],
      };
      expect(
        () => parseEmbeddingResponse(single(3), expectedCount: 2, expectedDim: 3),
        throwsFormatException,
      );
      expect(
        () => parseEmbeddingResponse(single(3), expectedCount: 1, expectedDim: 4),
        throwsFormatException,
      );
      expect(
        () => parseEmbeddingResponse(
          <String, Object>{
            'data': <Map<String, Object>>[
              <String, Object>{
                'index': 0,
                'embedding': <Object>['x'],
              },
            ],
          },
          expectedCount: 1,
          expectedDim: 1,
        ),
        throwsFormatException,
      );
      expect(() => parseEmbeddingResponse('not-json', expectedCount: 1, expectedDim: 1), throwsFormatException);
    });
  });

  group('BailianEmbeddingProvider', () {
    test('端点与请求体使用配置中的模型与 1024 维', () {
      final AppConfig cfg = AppConfig.defaults();
      final BailianEmbeddingProvider provider = BailianEmbeddingProvider(cfg);
      expect(provider.modelId, cfg.embeddingModel);
      expect(provider.dim, kBailianEmbeddingDim);
      expect(provider.endpoint, endsWith('/compatible-mode/v1/embeddings'));
      final Map<String, dynamic> body = provider.buildRequestBody(<String>['a', 'b']);
      expect(body['model'], cfg.embeddingModel);
      expect(body['input'], <String>['a', 'b']);
      expect(body['dimensions'], kBailianEmbeddingDim);
      expect(body['encoding_format'], 'float');
    });
  });
}
