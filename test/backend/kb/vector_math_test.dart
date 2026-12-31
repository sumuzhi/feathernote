/// 本地向量数学：归一化、余弦、float32 BLOB 编解码。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_minutes_flutter/backend/kb/vector_math.dart';

void main() {
  test('normalizeVector 归一化到单位长度，零向量保持为零', () {
    final Float32List v = normalizeVector(Float32List.fromList(<double>[3, 4]));
    expect(v[0], closeTo(0.6, 1e-6));
    expect(v[1], closeTo(0.8, 1e-6));
    final Float32List zero = normalizeVector(Float32List.fromList(<double>[0, 0]));
    expect(zero[0], 0);
    expect(zero[1], 0);
  });

  test('cosineSimilarity：同向 1、正交 0、反向 -1、维度不符 0', () {
    final Float32List a = Float32List.fromList(<double>[1, 0]);
    final Float32List b = Float32List.fromList(<double>[1, 1]);
    final Float32List c = Float32List.fromList(<double>[-1, 0]);
    final Float32List d = Float32List.fromList(<double>[0, 1]);
    expect(cosineSimilarity(a, b), closeTo(0.7071, 1e-3));
    expect(cosineSimilarity(a, d), closeTo(0, 1e-6));
    expect(cosineSimilarity(a, c), closeTo(-1, 1e-6));
    expect(cosineSimilarity(a, Float32List.fromList(<double>[1, 0, 0])), 0);
    expect(cosineSimilarity(Float32List(0), Float32List(0)), 0);
  });

  test('encodeVector / decodeVector 小端 float32 往返一致', () {
    final Float32List v = Float32List.fromList(<double>[0.25, -1.5, 3.125]);
    final Uint8List bytes = encodeVector(v);
    expect(bytes.length, 12);
    final Float32List back = decodeVector(bytes);
    expect(back.length, 3);
    for (int i = 0; i < v.length; i++) {
      expect(back[i], closeTo(v[i], 1e-6));
    }
    // 字节长度非 4 的倍数时按整数个 float 截断，不抛异常。
    expect(decodeVector(Uint8List.fromList(<int>[1, 2, 3, 4, 5])).length, 1);
  });
}
