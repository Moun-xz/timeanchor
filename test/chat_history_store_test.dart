import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_anchor/core/services/chat_history_store.dart';
import 'package:time_anchor/core/services/llm_service.dart';

/// 小智聊天持久化的单测。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('save 后 load 能完整恢复对话', () async {
    const messages = [
      ChatTurn(role: 'user', content: '我今天用了多久手机？'),
      ChatTurn(role: 'assistant', content: '今天共使用 132 分钟。'),
    ];

    await ChatHistoryStore.save(messages);
    final loaded = await ChatHistoryStore.load();

    expect(loaded.length, 2);
    expect(loaded[0].role, 'user');
    expect(loaded[0].content, '我今天用了多久手机？');
    expect(loaded[1].content, '今天共使用 132 分钟。');
  });

  test('超出上限时只保留最近的消息', () async {
    final messages = <ChatTurn>[
      for (var i = 0; i < 60; i++)
        ChatTurn(role: 'user', content: '消息 $i'),
    ];

    await ChatHistoryStore.save(messages);
    final loaded = await ChatHistoryStore.load();

    expect(loaded.length, ChatHistoryStore.maxTurns);
    expect(loaded.first.content, '消息 ${60 - ChatHistoryStore.maxTurns}');
    expect(loaded.last.content, '消息 59');
  });

  test('空内容和非法 role 会被过滤', () async {
    const messages = [
      ChatTurn(role: 'assistant', content: ''),
      ChatTurn(role: 'system', content: '不该出现'),
      ChatTurn(role: 'user', content: '正常消息'),
    ];

    await ChatHistoryStore.save(messages);
    final loaded = await ChatHistoryStore.load();

    expect(loaded.length, 1);
    expect(loaded.first.content, '正常消息');
  });

  test('超过 7 天的历史整段作废', () async {
    await ChatHistoryStore.save([
      const ChatTurn(role: 'user', content: '上周的问题'),
    ]);
    // 把保存时间改到 8 天前
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      'ai_chat_history_saved_at_v1',
      DateTime.now()
          .subtract(const Duration(days: 8))
          .millisecondsSinceEpoch,
    );

    final loaded = await ChatHistoryStore.load();
    expect(loaded, isEmpty);
  });

  test('损坏的数据不会抛异常，返回空列表', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ai_chat_history_v1', '不是 JSON{{{');

    final loaded = await ChatHistoryStore.load();
    expect(loaded, isEmpty);
  });
}
