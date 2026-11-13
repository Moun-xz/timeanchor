# 时光锚 · 深蓝视觉升级记录

> 目标：参考「Your Focus」的深海蓝、玻璃卡片、蓝紫渐变按钮，但保留时光锚现有的中文文案、业务逻辑、本地数据库、Riverpod 状态和 Android 原生监控。

## 一、实际改动

### 主题基座

- 文件：`lib/core/theme/app_theme.dart`
- 深色主题改为深海蓝渐变语义色：
  - 背景 `#0B1030 → #101A4C → #1B2472`
  - 主色 `#625BFF`，次色 `#75A7FF`，薄荷绿 `#62E6A7`
  - 卡片 `#172252` 半透明 + 12% 白色描边
  - 深色文字 `#F4F6FF` / `#A9B9E8`
- 浅色主题保留，但同步新的圆角、按钮和卡片规范。
- 默认主题改为深色；新增一次性迁移标记 `ui_v2_dark_default`，老用户升级后第一次启动也会进入新视觉，之后仍可在设置中切回浅色/跟随系统。

### 全局背景与底部导航

- 新增 `lib/core/widgets/app_background.dart`：深海蓝渐变 + 两处低透明度光晕 + 极淡网格。
- 新增 `lib/core/widgets/app_bottom_nav.dart`：悬浮式深蓝玻璃面板，中央「小智」蓝紫渐变圆钮，左右各两个线性图标入口。
- `lib/main.dart`：页面顺序调整为「目标 / 时间轴 / 小智 / 统计 / 设置」，默认落在小智；底部导航改为浮动面板，内容增加底部安全间距。

### 按钮与页头

- 新增 `lib/core/widgets/app_gradient_button.dart`：渐变主按钮 + 柔和外发光 + 0.98 按压反馈。
- `lib/core/widgets/page_header.dart`：快捷按钮改为玻璃拟态圆角方块；主按钮使用蓝紫渐变。
- 目标页首屏卡片改为品牌渐变 + 光晕。

### 小智与今日洞察

- `lib/features/ai/ai_assistant_page.dart`：标题改为「小智」，副标题「你的专注力伙伴 · 基于真实使用数据」，输入提示改为「问问小智…」。
- `lib/features/ai/ai_insight_card.dart`：
  - 标题「小智 · 今日洞察」；
  - 长文默认折叠为 4 行，提供「展开全文 / 收起」，避免一屏被洞察占满；
  - 「生成今日洞察」改为渐变主按钮。
- `lib/features/settings/settings_page.dart`、`lib/features/goals/goal_report_page.dart`：AI 配置弹窗增加 `scrollable` 和 inset，键盘弹起时「清除/取消/保存」不再与正文重叠。

## 二、文件清单

| 文件 | 作用 |
|---|---|
| `lib/core/theme/app_theme.dart` | 深蓝主题、卡片、输入框、按钮、弹窗规范 |
| `lib/core/widgets/app_background.dart` | 全局渐变背景 |
| `lib/core/widgets/app_bottom_nav.dart` | 悬浮底部导航 + 中央小智按钮 |
| `lib/core/widgets/app_gradient_button.dart` | 渐变主按钮 |
| `lib/core/widgets/page_header.dart` | 玻璃拟态页头操作按钮 |
| `lib/main.dart` | 页面顺序、背景、底部导航 |
| `lib/providers/theme_provider.dart` | 深色默认 + 一次性迁移 |
| `lib/features/ai/ai_assistant_page.dart` | 小智命名与文案 |
| `lib/features/ai/ai_insight_card.dart` | 洞察折叠、渐变按钮 |
| `lib/features/settings/settings_page.dart` | AI 配置弹窗键盘适配 |
| `lib/features/goals/goal_report_page.dart` | 同上 |
| `lib/features/goals/goal_tracking_page.dart` | 首屏目标卡渐变 |

## 三、验证

- `dart analyze lib test`：exit 0，无诊断。
- `flutter test`：45 个普通用例通过，`live_ai_test.dart` 默认跳过 1 个。
- `flutter build apk --release --no-tree-shake-icons`：成功。
- APK：`dist/TimeAnchor-v1.0.0-fixed.apk`
  - 大小：67,637,795 字节
  - SHA256：`6303C2AD21DE52AA8AF6B41F4575521EEF08545EEB68C1CF223E67A335BF9650`

## 四、说明

- 该 APK 不含 API Key；首次到「设置 → AI 复盘服务」配置 DeepSeek Key。
- 深色主题下的颜色、卡片层次和底部导航已做静态与组件测试；仍建议在真机上确认不同 ROM 的状态栏、手势导航区域和字体渲染。
