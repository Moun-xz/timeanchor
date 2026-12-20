import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import '../accounts/profile.dart';

import 'llm_service.dart';

/// 小智聊天记录的持久化。
///
/// Android 后台进程被系统回收是常态，聊天原来只存在内存里，用户配置好
/// AI、聊了十几轮，切出去回个微信回来全部消失——与「多维追问」的产品
/// 定位直接冲突。这里把对话存进 SharedPreferences：
///
/// - 整段 JSON 存单条 key（消息量级小，不值得建表）；
/// - 上限 [_maxTurns] 条，与发给模型的 20 轮历史同量级偏宽；
/// - 距上次保存超过 [_expiry] 整段作废：上下文数据是按天刷新的，
///   一周前的对话继续挂着只会诱导模型引用过期数字。
class ChatHistoryStore {
  ChatHistoryStore._();

  static String get _key => Profile.key('ai_chat_history_v1');
  static String get _savedAtKey => Profile.key('ai_chat_history_saved_at_v1');
  static const int maxTurns = 40;
  static const Duration expiry = Duration(days: 7);

  /// 读取历史；过期/损坏/无记录一律返回空列表，绝不抛异常。
  static Future<List<ChatTurn>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedAt = prefs.getInt(_savedAtKey) ?? 0;
      if (savedAt > 0 &&
          DateTime.now().millisecondsSinceEpoch - savedAt > expiry.inMilliseconds) {
        await prefs.remove(_key);
        await prefs.remove(_savedAtKey);
        return const [];
      }
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List<dynamic>;
      final turns = <ChatTurn>[];
      for (final item in list) {
        if (item is! Map) continue;
        final role = item['r'];
        final content = item['c'];
        // 用 is! 做类型收窄，保证后面拿到的一定是非空 String
        if (role is! String || content is! String) continue;
        if (role != 'user' && role != 'assistant') continue;
        if (content.trim().isEmpty) continue;
        turns.add(ChatTurn(role: role, content: content));
      }
      return turns;
    } catch (_) {
      return const [];
    }
  }

  /// 保存当前对话（超出上限时只保留最近 [_maxTurns] 条）。
  static Future<void> save(List<ChatTurn> messages) async {
    final usable = messages
        .where((m) =>
            (m.role == 'user' || m.role == 'assistant') &&
            m.content.trim().isNotEmpty)
        .toList();
    if (usable.isEmpty) return;
    final trimmed = usable.length > maxTurns
        ? usable.sublist(usable.length - maxTurns)
        : usable;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode([
          for (final m in trimmed)
            {'r': m.role, 'c': m.content},
        ]),
      );
      await prefs.setInt(_savedAtKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {
      // 持久化失败只影响下次恢复，不打断当前对话
    }
  }

  /// 清空对话（带历史一起删）。
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
      await prefs.remove(_savedAtKey);
    } catch (_) {
      // ignore
    }
  }
}
