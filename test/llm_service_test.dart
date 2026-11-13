import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_anchor/core/services/llm_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('DeepSeek 直连：鉴权头、地址、请求参数和 SSE 解析', () async {
    SharedPreferences.setMockInitialValues({
      'bailian_api_key': 'sk-test-deepseek',
      'llm_provider': 'deepseek',
    });

    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        'data: {"choices":[{"delta":{"role":"assistant","content":""}}]}\n\n'
        'data: {"choices":[{"delta":{"content":"你"}}]}\n\n'
        'data: {"choices":[{"delta":{"content":"好"}}]}\n\n'
        'data: [DONE]\n\n',
        200,
        headers: {'content-type': 'text/event-stream; charset=utf-8'},
      );
    });

    final chunks = await http.runWithClient(
      () => LlmService.streamChat(
        history: const [ChatTurn(role: 'user', content: '在吗')],
      ).toList(),
      () => client,
    );

    expect(chunks.join(), '你好');
    expect(
      captured.url.toString(),
      'https://api.deepseek.com/chat/completions',
    );
    expect(captured.headers['Authorization'], 'Bearer sk-test-deepseek');
    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(body['model'], 'deepseek-chat');
    expect(body['stream'], true);
    final messages = body['messages'] as List<dynamic>;
    expect(messages.first['role'], 'system');
    expect(messages.last['content'], '在吗');
  });

  test('401 会明确提示 Key 与服务商不匹配，而不是笼统网络错误', () async {
    SharedPreferences.setMockInitialValues({
      'bailian_api_key': 'sk-wrong-provider',
      'llm_provider': 'deepseek',
    });

    final client = MockClient(
      (_) async => http.Response(
        '{"error":{"message":"Authentication Fails"}}',
        401,
      ),
    );

    await expectLater(
      http.runWithClient(
        () => LlmService.streamChat(
          history: const [ChatTurn(role: 'user', content: 'hi')],
        ).toList(),
        () => client,
      ),
      throwsA(
        isA<LlmException>()
            .having((e) => e.statusCode, 'statusCode', 401)
            .having((e) => e.message, 'message', contains('鉴权失败'))
            .having((e) => e.message, 'provider hint', contains('DeepSeek')),
      ),
    );
  });

  test('SSE 返回 200 但无内容时自动降级为非流式', () async {
    SharedPreferences.setMockInitialValues({
      'bailian_api_key': 'sk-test',
      'llm_provider': 'deepseek',
    });

    var calls = 0;
    final bodies = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      calls++;
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      if (calls == 1) {
        return http.Response(
          'data: [DONE]\n\n',
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      }
      return http.Response(
        '{"choices":[{"message":{"role":"assistant","content":"兜底回答"}}]}',
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final chunks = await http.runWithClient(
      () => LlmService.streamChat(
        history: const [ChatTurn(role: 'user', content: 'hi')],
      ).toList(),
      () => client,
    );

    expect(chunks.join(), '兜底回答');
    expect(calls, 2);
    expect(bodies[0]['stream'], true);
    expect(bodies[1]['stream'], false);
  });

  test('非流式响应解析：正常 / 空 / 坏 JSON', () {
    expect(
      parseChatCompletionBody(
        '{"choices":[{"message":{"content":"OK"}}]}',
      ),
      'OK',
    );
    expect(
      parseChatCompletionBody('{"choices":[{"message":{"content":""}}]}'),
      isNull,
    );
    expect(parseChatCompletionBody('not-json'), isNull);
  });

  test('用户 Key 优先于代理，避免设置不生效', () async {
    SharedPreferences.setMockInitialValues({
      'bailian_api_key': 'sk-user',
      'llm_provider': 'deepseek',
      'llm_proxy_url': 'https://proxy.example/v1/chat/completions',
    });

    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        'data: {"choices":[{"delta":{"content":"OK"}}]}\n\ndata: [DONE]\n\n',
        200,
      );
    });

    await http.runWithClient(
      () => LlmService.streamChat(
        history: const [ChatTurn(role: 'user', content: 'hi')],
      ).toList(),
      () => client,
    );

    expect(
      captured.url.toString(),
      'https://api.deepseek.com/chat/completions',
    );
    expect(captured.headers['Authorization'], 'Bearer sk-user');
  });
}
