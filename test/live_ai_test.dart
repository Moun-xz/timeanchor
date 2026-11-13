import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_anchor/core/services/llm_service.dart';

/// 真实大模型连通性冒烟测试。
///
/// 默认**跳过**，避免普通 `flutter test` 依赖网络/Key。需要显式运行：
///
/// ```powershell
/// $env:DEEPSEEK_API_KEY = "sk-..."
/// flutter test test/live_ai_test.dart `
///   --dart-define=DEEPSEEK_API_KEY=$env:DEEPSEEK_API_KEY `
///   --dart-define=LLM_PROVIDER=deepseek
/// ```
///
/// Key 只从编译期环境变量读取，不写进源码。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const hasKey = String.fromEnvironment('DEEPSEEK_API_KEY') != '' ||
      String.fromEnvironment('LLM_API_KEY') != '';

  test(
    '真实 DeepSeek：鉴权、SSE、解析和连接测试',
    () async {
      SharedPreferences.setMockInitialValues({});
      // Flutter test binding 默认拦截所有 HttpClient 并返回 400；
      // 这个用例就是要打真实网络，所以显式恢复。
      HttpOverrides.global = null;
      await LlmService.testConnection();
    },
    skip: hasKey ? false : '需要 --dart-define=DEEPSEEK_API_KEY=... 才运行真实网络测试',
  );
}
