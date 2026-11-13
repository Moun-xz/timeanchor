import 'package:flutter_test/flutter_test.dart';
import 'package:time_anchor/core/services/llm_service.dart';

void main() {
  group('parseSseContentLine', () {
    test('正常增量文本', () {
      final line = 'data: {"choices":[{"delta":{"content":"你好"}}]}';
      expect(parseSseContentLine(line), '你好');
    });

    test('非 data: 行一律忽略', () {
      expect(parseSseContentLine('event: message'), isNull);
      expect(parseSseContentLine('id: 3'), isNull);
      expect(parseSseContentLine(''), isNull);
    });

    test('[DONE] 与空 data 返回 null', () {
      expect(parseSseContentLine('data: [DONE]'), isNull);
      expect(parseSseContentLine('data:'), isNull);
      expect(parseSseContentLine('data:    '), isNull);
    });

    test('choices 为空 / delta 无 content → null', () {
      expect(parseSseContentLine('data: {"choices":[]}'), isNull);
      expect(parseSseContentLine('data: {"choices":[{"delta":{}}]}'), isNull);
      expect(
          parseSseContentLine('data: {"choices":[{"delta":{"content":""}}]}'),
          isNull);
    });

    test('role-only delta（首轮）不产生文本', () {
      expect(
        parseSseContentLine(
            'data: {"choices":[{"delta":{"role":"assistant"}}]}'),
        isNull,
      );
    });

    test('坏 JSON 不抛异常，返回 null', () {
      expect(parseSseContentLine('data: {不是合法 json'), isNull);
      expect(parseSseContentLine('data: [1,2,3]'), isNull);
    });

    test('多行连续解析：每行独立，不丢字', () {
      final lines = [
        'data: {"choices":[{"delta":{"content":"今"}}]}',
        'data: {"choices":[{"delta":{"content":"天"}}]}',
        'data: {"choices":[{"delta":{"content":"天气"}}]}',
        'data: [DONE]',
      ];
      final buf = StringBuffer();
      for (final l in lines) {
        buf.write(parseSseContentLine(l) ?? '');
      }
      expect(buf.toString(), '今天天气');
    });
  });
}
