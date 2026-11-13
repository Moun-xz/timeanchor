# 修复记录：AI 对话、使用时长同步与显示

> 日期：2026-10-21
> 范围：AI 请求链路、UsageStats 同步/聚合、时间轴读取与显示、目标监控原生写入
> 验证：`flutter test` 45 个用例通过（live_ai_test.dart 默认跳过 1 个）；`dart analyze lib test` 无诊断；`flutter build apk --release` 在本机中文路径下受 AOT/CMake 路径编码影响，需在 ASCII 路径构建（见文末）

---

## 一、AI 无法对话

### 根因（按影响排序）

1. **默认服务商与 Key 不匹配**
   - `LlmService.getProvider()` 原默认返回 `bailian`，而实际提供的是 DeepSeek Key。
   - 用户只填 Key、不改服务商时，请求会发到 DashScope，返回 401。
   - 错误提示只说“API Key 无效”，没有指出“Key 与服务商不匹配”。

2. **内置 Key 优先级高于用户 Key**
   - `_streamChatMessages` 原来先判断 `_builtinApiKey`，演示包里用户填的 Key 会被静默忽略；
   - 设置页却显示“使用你填写的 Key”，造成“改了配置不生效”。

3. **SSE 返回 200 但无内容时没有兜底**
   - 部分网络/代理会缓冲或截断 `text/event-stream`，客户端收到 200、0 个内容块；
   - `AiAssistantPage` 的 `onDone` 只把 `_sending` 设为 false，留下一个空气泡；用户看到的是“AI 不回话”，没有任何错误提示。
   - `AiInsightCard` / `_AiReviewSection` 同样会把空结果当成功。

4. **错误链缺少可执行信息**
   - 所有异常都被包成“网络连接失败”，401/400/404 无法区分；
   - 400（模型名/参数错误）的响应体被丢弃。

### 涉及文件与函数

| 文件 | 函数 |
|---|---|
| `lib/core/services/llm_service.dart` | `getProvider`、`_resolveEndpoint`、`_streamChatMessages`、`_streamSse`、`_complete`、`_statusError`、`parseChatCompletionBody` |
| `lib/features/ai/ai_assistant_page.dart` | `_send` 的 `onDone` / `onError` |
| `lib/features/ai/ai_insight_card.dart` | `_generate` 的 `onDone` |
| `lib/features/goals/goal_report_page.dart` | `_AiReviewSection._startReview`、`_showApiKeyDialog` |
| `lib/features/settings/settings_page.dart` | `_AiServiceCard._editKey` / `_statusText` |

### 修改内容

- 新增 `DEEPSEEK_API_KEY` 构建变量；只注入它时强制使用 DeepSeek，避免默认百炼导致 401。
- 默认服务商改为 DeepSeek；用户已保存的选择仍然优先。
- 通道优先级改为：**用户 Key > 代理 > 内置 Key**，与设置页状态文案一致。
- 流式失败/空响应时自动降级为非流式 `stream:false` 再请求一次；已经输出过内容则不再重试，避免重复拼接。
- 新增 `parseChatCompletionBody` 解析非流式响应，空内容明确抛 `LlmException`。
- 401/400/404/429/5xx 分开提示；401 明确提示“DeepSeek Key 不能用于百炼，反之亦然”。
- 对话历史过滤空消息并限制最近 20 轮，避免上下文无限增长。
- 三个 AI 入口的 `onDone` 都检查空内容，进入错误态而不是显示空白。
- 目标复盘页的临时 Key 弹窗补上服务商选择，不再写死“阿里云百炼”。

### 验证

```powershell
# 1) MockClient 回归：鉴权头、地址、请求参数、SSE、401、空流降级
flutter test test/llm_service_test.dart

# 2) 真实 DeepSeek Key（只通过环境变量，不写入源码）
$env:DEEPSEEK_API_KEY = "sk-..."
flutter test test/live_ai_test.dart `
  --dart-define=DEEPSEEK_API_KEY=$env:DEEPSEEK_API_KEY `
  --dart-define=LLM_PROVIDER=deepseek

# 3) 构建
./tool/build_deepseek.ps1
```

本次实际执行了 1) 和 2)，`LlmService.testConnection()` 对真实 DeepSeek 返回成功。

---

## 二、同步手机使用时长数据错误

### 根因：按天查询用了闭区间，删除时把次日数据一起删掉

`AppDatabase` 中多处使用：

```dart
final start = DateTime(date.year, date.month, date.day);
final end = start.add(const Duration(days: 1));
..where((t) => t.date.isBetweenValues(start, end))
```

Drift 的 `isBetweenValues` 是 **两端都包含**。而所有记录的 `date` 都被归一化到当天 00:00，于是：

- 查询 10-20 日：`BETWEEN 10-20 00:00 AND 10-21 00:00` 会把 10-21 日的记录也算进来；
- `clearUsageStatsRecordsForDate(10-20)` 会删除 10-21 日的记录；
- “同步最近 7 天”从今天开始倒着重建，每重建一天就把前一天刚写好的数据删掉，最终只剩最旧一天。

这解释了“同步后时长不对/前几天数据消失/时间轴和统计对不上”。

### 涉及文件与函数

| 文件 | 函数 |
|---|---|
| `lib/core/database/app_database.dart` | `getRecordsByDate`、`getUsageStatsRecordsByDate`、`clearRecordsForDate`、`clearUsageStatsRecordsForDate`、`getAllLabelMappingsForDate`、`getDurationByLabel`、`getDailyStatsRange`、`autoTagRecords`、`insertRecords` |
| `lib/core/utils/day_range.dart` | 新增 `startOfDay` / `startOfNextDay` / `endOfDayExclusive` |
| `lib/features/timeline/timeline_page.dart` | `_rebuildDay`、`_backfillRecentDays`、`_manualBackfill` |
| `lib/core/services/usage_stats_service.dart` | `queryDailyAppTotals`、`convertSessionsToRecords` |
| `lib/features/stats/stats_page.dart` | 事件流 fallback 的日边界 |

### 修改内容

- 统一为 **左闭右开** `[dayStart, nextDayStart)`：
  - `date >= start & date < end`
  - `startTime >= startMs & startTime < endMs`
- 用 `DateTime(y, m, d + 1)` 构造次日零点，而不是固定 `+24h`，避免夏令时偏移。
- `insertRecords` 不再拿“今天”的记录做去重参照（补历史日期时参照集完全错误）；只做批次内去重。
- `_rebuildDay` 在“没有事件”或“事件全被过滤”时保留已有数据，不再用空列表清空；
- 历史回填/手动同步完成后刷新全部 7 天的 provider，而不是只刷新今天。
- 新增同步失败提示条，展示具体错误并可重试。

### 回归测试

`test/day_range_test.dart` 覆盖：

- 查 10-21 不会带出 10-22 00:00 的记录；
- 清空 10-21 不会删掉 10-22 的记录；
- 标签映射/按标签统计不跨日；
- 每日汇总范围包含完整结束日。

---

## 三、无法读取/正确显示使用时长

### 根因

1. 上面的日界 bug 会让历史日期读到次日数据，或同步后数据被删。
2. 同步失败只显示“同步失败”小胶囊，没有具体原因，用户无法区分“没授权/平台通道异常/系统没返回事件”。
3. `formatDuration()` 对 1–59 秒显示“0 分钟”，短时记录看起来像没记上。
4. 空 SSE/空响应会让 AI 卡片显示空白，而不是错误。

### 修改内容

- 时间轴权限条下方新增 `_SyncErrorBanner`，显示 `PlatformException` 首行并提供“重试”。
- `formatDuration()`：`<=0` 返回“0 分钟”，`<1 分钟` 返回“不足 1 分钟”。
- AI 三个入口空内容检查（见第一节）。
- 设置页“未配置”文案改为“将使用本地数据摘要”，与实际本地兜底一致。

### 验证

- `flutter test`：45 个普通用例全部通过（新增 AI/日期/统计/时间轴回归）；`live_ai_test.dart` 默认跳过，单独带 Key 运行时通过。
- `dart analyze lib test`：无诊断输出。
- 时间轴手工冒烟：
  1. 授权“使用情况访问”；
  2. 时间轴右上角“同步最近 7 天”；
  3. 切换到昨天/前天，确认每天只显示当天记录；
  4. 统计页“系统使用”与时间轴概览数字一致；
  5. 故意关闭权限，确认出现权限提示而不是空白。

---

## 四、同类模块的查缺补漏

### 1. 原生数据库 schema 版本冲突（会导致目标记录一条都写不进去）

- `AppUsageDatabase` 原来继承 `SQLiteOpenHelper(..., 7)`，而 Drift `schemaVersion = 8`。
- SQLite 库版本 8 > 7 时走 `onDowngrade`，默认实现抛 `SQLiteException`；`saveUsageRecord` 只打日志，表现是“目标能建、计时能走、记录为空”。
- 改为 `SQLiteDatabase.openDatabase(path, null, OPEN_READWRITE)`，原生侧完全不碰 `user_version`，不再参与 schema 版本管理。

### 2. 目标监控漏记 Chrome / 把锁屏和桌面时间算到上一个 App

- 从无障碍服务的忽略列表移除 `com.android.chrome`（它是浏览器主包，不是 WebView）。
- 注册 `ACTION_SCREEN_OFF` / `ACTION_SCREEN_ON`：
  - 熄屏立即结算当前片段，并清零计时起点；
  - 亮屏后从当前时刻继续，锁屏时间不计入。
- 回桌面/打开时光锚时结算上一段并清空追踪，不再把离开后的时间继续记到上一个 App。
- 键盘、通知面板等覆盖层仍然不打断计时。

### 3. 重复点击/状态未刷新

- 手动回填完成刷新 7 天 provider。
- AI 重新生成前取消旧订阅。
- 对话历史限制长度，避免上下文超限后突然不可用。

### 4. 真机截图反馈：AI 报 kotlin/Result、时间轴碎片、统计偏大、两个“其他”

- **AI `ClassNotFoundException: kotlin/Result`**：R8 把 Kotlin 的 inline/value class 删掉了。已在 `proguard-rules.pro` 增加 `kotlin.Result` / `kotlin.Result$*` / 成员的 keep 规则；重新构建后 `classes.dex` 中确认存在 `Lkotlin/Result;` 类定义。
- **时间轴碎片点开不足 1 分钟**：
  - 显示合并阈值从 90 秒提高到 5 分钟，同一次连续使用不再被切成几十根细条；
  - 合并结果改为 `TimelineSegment`，携带全部原始记录；点击/长按/打标签都作用于整段，时长按各原始记录求和，不再只取第一段；
  - 色块宽度最小从 6px 降到 2px，视觉长度更接近真实时长；点击热区单独保持 12px。
- **统计比系统数字健康大**：`queryUsageStats(INTERVAL_DAILY)` 可能同时返回昨天和今天的日桶，旧实现把所有 `totalTimeInForeground` 相加。现按 `firstTimeStamp`/`lastTimeUsed` 过滤到当天，并对同一包名重复行取最大值而不是相加。
- **环形图两个“其他”**：上游 Top7 已经生成一个聚合“其他”，饼图 `_topEntries` 又追加了一个。现在先把已有“其他”合并进聚合值，再生成唯一一个“其他”。
- **锁屏后同 App 续计时**：`handleAppSwitch` 增加同包名、计时起点为 0 时补起点，避免 `ACTION_USER_PRESENT` 未送达时解锁后不计时。

---

## 五、构建说明（本机中文路径）

本机 `flutter build apk --release` 在 `E:\我的\大创\code`（中文路径）下会因 AOT snapshotter/CMake 读取路径失败（`Unable to read app.dill`、`libdartjni.so` 缺失）。复制到 ASCII 路径 `C:\ta_build` 后，使用以下命令已成功产出 release APK（`dist/TimeAnchor-v1.0.0-fixed.apk`，SHA256 `6303C2AD21DE52AA8AF6B41F4575521EEF08545EEB68C1CF223E67A335BF9650`）：

```powershell
# 在 ASCII 路径构建，例如 C:\ta_build
flutter build apk --release --no-tree-shake-icons
```

或在系统级设置 `JAVA_TOOL_OPTIONS=-Dfile.encoding=UTF-8` 后重试。若仍失败，优先怀疑 Gradle daemon 缓存，执行 `flutter clean` / `gradlew --stop` 后重试。

> 不要把 `DEEPSEEK_API_KEY` 写进 `lib/`、`pubspec.yaml` 或任何会提交的文件；只通过 `--dart-define` / 环境变量注入，演示结束撤销。
## 六、交付 APK

- 文件：`code/dist/TimeAnchor-v1.0.0-fixed.apk`（67,637,795 字节）
- SHA256：`6303C2AD21DE52AA8AF6B41F4575521EEF08545EEB68C1CF223E67A335BF9650`
- 该包**不包含 API Key**。首次打开后到「设置 → AI 复盘服务」选择 DeepSeek、粘贴 Key 并保存即可。
- 如需内置 Key 的演示包，用 `tool/build_deepseek.ps1` 自行构建；任何拿到 APK 的人都能提取其中的 Key，不要公开分发。
