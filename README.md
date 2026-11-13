# 时光锚 (TimeAnchor)

> 把时间锚定在目标上 — 精确记录每次专注窗口内的应用使用轨迹

当前版本：**v1.2.0+13** · 108 项测试通过 · Android 8.0+

## 产品简介

时光锚是一款 Android 专注力追踪应用，核心逻辑：

**用户设定目标 → 开始监控 → 结束 → 看报告**

精确知道这段时间用了哪些 App、专注了多久、分心了多少次。

区别于手机自带的屏幕时间统计（被动汇总全天），时光锚是**主动的、以目标为粒度**的精确记录。

## 核心功能

- **目标管理**：创建专注目标，支持自由计时和定时两种模式
- **实时监控**：UsageStats 为主通道重建使用会话，无障碍服务作为可选的秒级增强
- **目标报告**：完成后查看专注分析、分心次数、应用分布饼图
- **时间轴**：每日应用使用甘特图（基于 UsageStats API）
- **趋势统计**：30 天目标完成趋势、智能目标时长建议
- **标签系统**：为应用打标签，区分"高效"和"分心"

## 技术架构

### 双轨数据来源

| 来源 | 精确度 | 用途 |
|------|--------|------|
| UsageStats API | 会话级，按事件重建 | 主通道：时间轴、目标期间与全天统计 |
| AccessibilityService | 切换事件，秒级 | 可选增强：实时应用切换记录 |

两轨数据严格隔离，通过 `goalId IS NULL / NOT NULL` 区分。

### 技术栈

- **Flutter** + Dart（跨平台 UI）
- **Drift**（Flutter SQLite ORM）
- **Riverpod**（状态管理）
- **Kotlin**（Android 原生层）

## 权限说明

- **使用情况访问权限（必需）**：读取系统 UsageStats，重建应用使用会话
- **无障碍服务（可选）**：仅检测应用切换事件，提升实时性，不读取任何屏幕内容

**所有数据仅存储在设备本地，我们不会将数据上传到自建服务器。**

唯一的例外是 AI 功能：主动使用「AI 复盘」「今日洞察」或「AI 助手」时，会把对应的时间汇总与应用名称发送给大模型服务方，不包含应用包名、聊天内容、屏幕内容或个人身份信息。不配置 AI 服务就不会产生这类外发请求。详见[隐私政策](docs/privacy_policy.html)。

## 隐私政策

[查看隐私政策](docs/privacy_policy.html)（也可在 App 内「设置 → 隐私政策」查看）

## 构建运行

```bash
flutter pub get
flutter run
```

发布构建：
```bash
flutter build apk --release --no-tree-shake-icons
```

正式分发前需在 `android/key.properties` 配置自己的 release keystore；仓库不包含签名文件、`local.properties` 和构建出的 APK。

### AI 服务配置（不要把 Key 写进源码）

推荐用构建期环境变量注入，源码/仓库里不出现 Key：

```powershell
$env:DEEPSEEK_API_KEY = "sk-..."
flutter run --dart-define=DEEPSEEK_API_KEY=$env:DEEPSEEK_API_KEY --dart-define=LLM_PROVIDER=deepseek
```

或者直接构建本机演示包：

```powershell
$env:DEEPSEEK_API_KEY = "sk-..."
./tool/build_deepseek.ps1
```

也可以在 App 内「设置 → AI 复盘服务」填 Key，并选择对应服务商（DeepSeek / 阿里云百炼）。
`--dart-define` 只适合本机演示：Key 会进入 APK，可被反编译提取，演示完应撤销。

## License

[MIT](LICENSE)
