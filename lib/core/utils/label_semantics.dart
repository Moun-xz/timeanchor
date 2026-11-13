import '../database/app_database.dart';

/// 标签语义判定。
///
/// 全项目原来有 5 处写着 `label.name == '娱乐' || label.name == '刷视频'`，
/// 靠**标签名字**来判断「这是不是分心」。这有个很难查的问题：
/// 用户可以在设置里删掉预设「娱乐」，自己建一个「打游戏」——
/// 之后娱乐时长会永久算成 0，界面不报错、也不提示，只是数字不对。
///
/// 改成按标签的语义字段推：
/// - `isEffective == true` → 有效（学习/工作/网课/运动）
/// - 「休息」「其他」→ 中性，不计入任何一侧
/// - 其余非有效标签 → 分心（娱乐、刷视频、社交、购物、以及用户自建的游戏类等）
///
/// 这样无论用户怎么改名、增删标签，判定都跟着走。
/// 对应的界面措辞也从「娱乐时间」改成「休闲时间」——因为口径确实覆盖了
/// 娱乐之外的社交、购物这类非有效使用。
extension LabelSemantics on UserLabel {
  /// 中性标签：既不算有效，也不算分心
  bool get isNeutral => name == '休息' || name == '其他';

  /// 有效时间（做正事）
  bool get isProductive => isEffective;

  /// 休闲/分心：会拉低专注度
  bool get isLeisure => !isEffective && !isNeutral;
}
