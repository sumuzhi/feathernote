/// 本地向量库的向量数学：小端 float32 编解码、L2 归一化、余弦相似度。
///
/// 设计：不引入任何外部向量数据库或原生扩展（Android 侧无 sqlite-vec 等扩展），
/// 向量以 float32 BLOB 存进既有 SQLite（`kb_vectors` 表），检索时在内存里做
/// 暴力余弦计算 —— 个人会议量级（几千个片段）毫秒级完成。
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// 把向量归一化为单位长度（返回新列表；零向量原样返回零向量）。
Float32List normalizeVector(Float32List input) {
  double sumSq = 0;
  for (int i = 0; i < input.length; i++) {
    final double v = input[i];
    sumSq += v * v;
  }
  final Float32List out = Float32List(input.length);
  if (sumSq <= 0 || !sumSq.isFinite) return out;
  final double inv = 1.0 / math.sqrt(sumSq);
  for (int i = 0; i < input.length; i++) {
    out[i] = input[i] * inv;
  }
  return out;
}

/// 余弦相似度（自动按实际模长归一化，不要求输入已归一化）。
///
/// 维度不一致或含 NaN / 零向量时返回 0（调用方按「不相关」处理）。
double cosineSimilarity(Float32List a, Float32List b) {
  if (a.length != b.length || a.isEmpty) return 0;
  double dot = 0;
  double normA = 0;
  double normB = 0;
  for (int i = 0; i < a.length; i++) {
    final double x = a[i];
    final double y = b[i];
    dot += x * y;
    normA += x * x;
    normB += y * y;
  }
  if (normA <= 0 || normB <= 0) return 0;
  final double cos = dot / (math.sqrt(normA) * math.sqrt(normB));
  if (cos.isNaN || cos.isInfinite) return 0;
  return cos;
}

/// 编码为小端 float32 字节（SQLite BLOB）。长度 = dim × 4。
Uint8List encodeVector(Float32List vector) {
  final ByteData data = ByteData(vector.length * 4);
  for (int i = 0; i < vector.length; i++) {
    data.setFloat32(i * 4, vector[i], Endian.little);
  }
  return data.buffer.asUint8List();
}

/// 从小端 float32 字节解码；长度不是 4 的倍数时截断到整数个 float。
Float32List decodeVector(Uint8List bytes) {
  final int count = bytes.length ~/ 4;
  final Float32List out = Float32List(count);
  final ByteData data = ByteData.sublistView(bytes);
  for (int i = 0; i < count; i++) {
    out[i] = data.getFloat32(i * 4, Endian.little);
  }
  return out;
}
