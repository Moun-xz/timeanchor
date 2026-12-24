# 时光锚 (TimeAnchor)

> 把时间锚定在目标上 — 精确记录每次专注窗口内的应用使用轨迹

当前版本 **v1.3.1+16** · 128 项测试通过 · 1 项跳过 · 最低 Android 7.0（API 24）

[查看 v1.3.1 更新记录](docs/改动记录-20261220-账号找回.md) · [查看 v1.3.0 更新记录](docs/改动记录-20261220.md)

## 产品简介

时光锚是一款 Android 专注力追踪应用，核心逻辑：

**用户设定目标 → 开始监控 → 结束 → 看报告**

精确知道这段时间用了哪些 App、专注了多久、分心了多少次。

区别于手机自带的屏幕时间统计（被动汇总全天），时光锚是**主动的、以目标为粒度**的精确记录。

## 用一次短任务体验时光锚

1. [创建一个目标](docs/screenshots/01-create-goal.jpg)，例如「阅读十分钟」。先检查[使用记录权限](docs/screenshots/06-settings.jpg)，计时期间切换一次应用，再回到阅读。
2. 结束后打开[时间轴](docs/screenshots/02-timeline.jpg)，找出刚才离开阅读的时间段。再看[今日统计](docs/screenshots/03-stats.jpg)，比较单次目标和全天记录。
3. 积累多天记录后，用[热力图](docs/screenshots/04-heatmap.jpg)观察常被打断的时段。首次使用时数据稀疏属于正常情况。

这条体验路径无需开启云备份。公开分享截图前，请检查目标名称和应用列表中是否有私人信息。

## 产品截图

<table>
  <tr>
    <td width="33%" align="center" valign="top">
      <img src="docs/screenshots/01-create-goal.jpg" width="240" alt="创建目标"><br>
      <b>创建目标</b><br>
      <sub>倒计时 / 自由计时，设定目标标题与预计时长；开始后按目标窗口记录。</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <img src="docs/screenshots/02-timeline.jpg" width="240" alt="活动记录时间轴"><br>
      <b>活动记录时间轴</b><br>
      <sub>全天使用概览与应用甘特条，按学习 / 工作 / 网课筛选，支持手动同步最近 7 天。</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <img src="docs/screenshots/03-stats.jpg" width="240" alt="今日应用统计"><br>
      <b>今日应用统计</b><br>
      <sub>应用使用分布与排行，快速看到时间集中在哪些应用。</sub>
    </td>
  </tr>
  <tr>
    <td width="33%" align="center" valign="top">
      <img src="docs/screenshots/04-heatmap.jpg" width="240" alt="分心热力图"><br>
      <b>分心热力图</b><br>
      <sub>按小时与星期聚合分心时长，定位最容易被打断的时段。</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <img src="docs/screenshots/05-ai.jpg" width="240" alt="小智 AI 复盘"><br>
      <b>小智 · 多轮追问</b><br>
      <sub>基于使用数据生成今日洞察，并支持连续追问与应用集中度分析。</sub>
    </td>
    <td width="33%" align="center" valign="top">
      <img src="docs/screenshots/06-settings.jpg" width="240" alt="设置与权限"><br>
      <b>设置与权限</b><br>
      <sub>深色 / 浅色主题、使用记录权限、可选无障碍增强与后台保护状态。</sub>
    </td>
  </tr>
</table>

> 截图使用演示数据，仅用于展示界面与功能路径；实际数据取决于设备授权与使用记录。

## 核心功能

- **目标管理**：创建专注目标，支持自由计时和定时两种模式
- **实时监控**：UsageStats 为主通道重建使用会话，无障碍服务作为可选的秒级增强
- **目标报告**：完成后查看专注分析、分心次数、应用分布饼图
- **时间轴**：每日应用使用甘特图（基于 UsageStats API）
- **趋势统计**：30 天目标完成趋势、智能目标时长建议
- **标签系统**：为应用打标签，区分"高效"和"分心"
- **账号与云备份（可选）**：设置页提供“登录或注册”入口；支持邮箱注册、邮箱或用户名登录、一次性恢复码找回密码；默认仍可使用本机模式

## 技术架构

### 双轨数据来源

| 来源 | 精确度 | 用途 |
|------|--------|------|
| UsageStats API | 会话级，按事件重建 | 主通道：时间轴、目标期间与全天统计 |
| AccessibilityService | 切换事件，秒级 | 可选增强：实时应用切换记录 |

两轨数据严格隔离，通过 `goalId IS NULL / NOT NULL` 区分。

### 账号与云端备份

- 登录/注册入口位于「设置 → 账号与云备份」，本机模式无需登录。
- 新账号使用邮箱注册；已有用户名账号仍可用用户名登录，并可在登录后设置恢复码。
- 邮箱作为账号标识并校验格式；当前版本不发送邮件验证码，找回凭据为一次性恢复码。
- 密码只在设备上用于派生登录凭据与备份密钥（PBKDF2-HMAC-SHA256，600000 次迭代）；服务器不接收原始密码，密码同时用于服务器端 scrypt 校验。
- 注册或设置恢复时会显示一次性恢复码。备份密钥分别用密码和恢复码包裹后上传，服务器只保存密文与恢复码哈希；忘记密码可用恢复码重置密码并继续解密云端备份。恢复码丢失后无法找回加密备份。
- 备份在设备上用 AES-256-GCM 加密后再通过 HTTPS 上传，云端仅保存密文与版本号；备份不含 AI Key 与聊天记录。
- 云端接口：`https://mounlab.cn/timeanchor/v1/`，服务端代码在 `server/timeanchor/`，部署说明见 `server/timeanchor/windows.template.ps1`。
- 用户可主动注销账号并删除云端备份；退出登录保留本机账号历史，可随时返回本机模式。

### 技术栈

- **Flutter** + Dart（跨平台 UI）
- **Drift**（Flutter SQLite ORM）
- **Riverpod**（状态管理）
- **Kotlin**（Android 原生层）

## 权限说明

- **使用情况访问权限（必需）**：读取系统 UsageStats，重建应用使用会话
- **无障碍服务（可选）**：仅检测应用切换事件，提升实时性，不读取任何屏幕内容

使用记录默认保存在设备上。主动注册/登录账号后，应用会向 `mounlab.cn` 发送邮箱或用户名与登录验证信息；主动备份或开启每日自动备份后，应用在本机加密并上传目标、使用记录、标签、统计等数据。主动使用在线 AI 时，应用会把相关的时间汇总、应用名等信息发送给配置的服务方。目标复盘包含目标名称，聊天包含输入的问题和近期对话。请避免在其中填写敏感信息。未配置在线服务时，小智可基于本地统计提供摘要。详见[隐私政策](docs/privacy_policy.html)。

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

当前 `android/app/build.gradle.kts` 的 release 构建沿用 debug 证书，适用于开发和演示。正式分发前需在 Gradle 中接入独立的发布签名配置。请将签名文件和密钥保存在仓库之外。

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
