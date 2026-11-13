/// App 类别判定（Dart 侧统一入口）
///
/// ⚠️ 与 Android 原生层 `AppCategoryClassifier.kt` 使用同一套规则。
/// 两边任何一侧新增/调整关键词，另一侧必须同步，否则同一张表里会出现
/// 两种分类口径（例如同一条记录在写入时是 video、导出时被判成 other）。
///
/// 设计原则：
/// 1. 精确包名表优先 —— 主流 App 用全限定包名直接命中，避免关键词误伤；
/// 2. 关键词兜底 —— 未收录的 App 用较长的包名片段判断，不使用 "qq"、"mail"
///    这类过短的片段，防止把无关应用卷进来；
/// 3. 判定不出来一律落到 [other]，宁可漏判也不误判。
class AppCategory {
  const AppCategory._();

  static const String study = 'study';
  static const String productivity = 'productivity';
  static const String social = 'social';
  static const String video = 'video';
  static const String game = 'game';
  static const String audio = 'audio';
  static const String news = 'news';
  static const String shopping = 'shopping';
  static const String browser = 'browser';
  static const String tool = 'tool';
  static const String other = 'other';

  /// 被视为「容易造成分心」的类别。
  /// 论文与产品里的客观分心时长，都以这个集合为口径，
  /// 后续如需调整，只改这里，不要在业务代码里判断字符串。
  static const Set<String> distractionCategories = {
    video,
    game,
    social,
    news,
    shopping,
  };

  /// 类别码 -> 中文名（导出、报表展示用）
  static const Map<String, String> _labels = {
    study: '学习',
    productivity: '效率办公',
    social: '社交',
    video: '视频',
    game: '游戏',
    audio: '音频',
    news: '资讯',
    shopping: '购物',
    browser: '浏览器',
    tool: '系统工具',
    other: '未分类',
  };

  /// 精确包名映射（键统一小写）
  static const Map<String, String> _exact = {
    // 社交
    'com.tencent.mm': social,
    'com.tencent.mobileqq': social,
    'com.tencent.tim': social,
    'com.sina.weibo': social,
    'com.xingin.xhs': social,
    'com.immomo.momo': social,
    'com.tencent.wework': productivity,
    'com.alibaba.android.rimet': productivity,
    'com.ss.android.lark': productivity,
    // 视频
    'com.ss.android.ugc.aweme': video,
    'com.ss.android.ugc.aweme.lite': video,
    'com.smile.gifmaker': video,
    'tv.danmaku.bili': video,
    'com.tencent.qqlive': video,
    'com.qiyi.video': video,
    'com.youku.phone': video,
    'com.hunantv.imgo.activity': video,
    'com.google.android.youtube': video,
    // 游戏
    'com.tencent.tmgp.sgame': game,
    'com.tencent.tmgp.pubgmhd': game,
    'com.tencent.tmgp.cf': game,
    'com.mihoyo.yuanshen': game,
    'com.mihoyo.hkrpg': game,
    'com.netease.g78na.g78na.mi': game,
    // 音频
    'com.netease.cloudmusic': audio,
    'com.tencent.qqmusic': audio,
    'com.kugou.android': audio,
    'com.ximalaya.ting.android': audio,
    'com.spotify.music': audio,
    // 资讯
    'com.ss.android.article.news': news,
    'com.zhihu.android': news,
    'com.tencent.news': news,
    'com.netease.newsreader.activity': news,
    'com.tencent.reading': news,
    // 学习
    'com.chaoxing.mobile': study,
    'com.chaoxing.study': study,
    'com.icourse163.mooc': study,
    'com.zhihuishu.app': study,
    'com.youdao.dict': study,
    'com.eusoft.eudic': study,
    'com.duolingo.android': study,
    'cn.wps.moffice_eng': productivity,
    'com.microsoft.office.word': productivity,
    'com.microsoft.office.excel': productivity,
    'com.microsoft.office.powerpoint': productivity,
    // 购物
    'com.taobao.taobao': shopping,
    'com.tmall.wireless': shopping,
    'com.jingdong.app.mall': shopping,
    'com.xunmeng.pinduoduo': shopping,
    'com.achievo.vipshop': shopping,
    // 浏览器
    'com.android.chrome': browser,
    'com.tencent.mtt': browser,
    'com.ucmobile': browser,
    'com.baidu.searchbox': browser,
    'org.mozilla.firefox': browser,
    'com.microsoft.emmx': browser,
    // 工具
    'com.autonavi.minimap': tool,
    'com.baidu.baidumap': tool,
    'com.tencent.mapsdk': tool,
    'com.eg.android.alipaygphone': tool,
    'com.tencent.wetype': tool,
  };

  /// 关键词兜底规则，格式：[类别码, 关键词1, 关键词2, ...]
  /// 关键词均为小写，匹配包名子串。
  static const List<List<String>> _rules = [
    [
      social,
      'weibo',
      'wechat',
      'whatsapp',
      'telegram',
      'messenger',
      'discord',
      'snapchat'
    ],
    [
      video,
      'douyin',
      'bilibili',
      'youtube',
      'iqiyi',
      'youku',
      'netflix',
      'tiktok',
      'kuaishou'
    ],
    [
      game,
      'tmgp',
      'minecraft',
      'roblox',
      'pubg',
      'genshin',
      'honkai',
      'supercell'
    ],
    [audio, 'cloudmusic', 'qqmusic', 'kugou', 'ximalaya', 'spotify', 'podcast'],
    [news, 'news', 'zhihu', 'toutiao', 'reddit'],
    [
      study,
      'chaoxing',
      'xuetang',
      'icourse163',
      'zhihuishu',
      'duolingo',
      'ankidroid'
    ],
    [
      productivity,
      'office',
      'notion',
      'trello',
      'evernote',
      'onedrive',
      'dropbox'
    ],
    [
      shopping,
      'taobao',
      'tmall',
      'jingdong',
      'pinduoduo',
      'amazon',
      'ebay',
      'shopee'
    ],
    [browser, 'browser', 'chrome', 'firefox', 'webview'],
  ];

  /// 根据包名判定类别
  static String classify(String packageName) {
    if (packageName.isEmpty) return other;
    final lower = packageName.toLowerCase();

    final exact = _exact[lower];
    if (exact != null) return exact;

    for (final rule in _rules) {
      final code = rule.first;
      for (var i = 1; i < rule.length; i++) {
        if (lower.contains(rule[i])) return code;
      }
    }
    return other;
  }

  /// 类别码 -> 中文名
  static String labelOf(String code) => _labels[code] ?? '未分类';

  /// 是否为容易分心的类别
  static bool isDistraction(String code) =>
      distractionCategories.contains(code);

  /// 全部分类的键值对，供筛选器/图例使用
  static const Map<String, String> allLabels = _labels;
}
