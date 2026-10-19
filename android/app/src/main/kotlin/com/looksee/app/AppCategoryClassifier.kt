package com.looksee.app

/**
 * App 类别判定（Android 原生层）
 *
 * ⚠️ 必须与 Dart 侧 `lib/core/services/app_category.dart` 保持完全一致的规则。
 * 无障碍服务在写入记录时就要落库类别，否则目标窗口内的数据只能落到 other，
 * 后续「专注率」就只能依赖用户手工打标签，无法作为客观指标使用。
 *
 * 修改本文件的关键词表后，务必同步修改 Dart 侧同名表。
 */
object AppCategoryClassifier {

    const val STUDY = "study"
    const val PRODUCTIVITY = "productivity"
    const val SOCIAL = "social"
    const val VIDEO = "video"
    const val GAME = "game"
    const val AUDIO = "audio"
    const val NEWS = "news"
    const val SHOPPING = "shopping"
    const val BROWSER = "browser"
    const val TOOL = "tool"
    const val OTHER = "other"

    /** 精确包名映射，键统一小写 */
    private val EXACT: Map<String, String> = mapOf(
        // 社交
        "com.tencent.mm" to SOCIAL,
        "com.tencent.mobileqq" to SOCIAL,
        "com.tencent.tim" to SOCIAL,
        "com.sina.weibo" to SOCIAL,
        "com.xingin.xhs" to SOCIAL,
        "com.immomo.momo" to SOCIAL,
        "com.tencent.wework" to PRODUCTIVITY,
        "com.alibaba.android.rimet" to PRODUCTIVITY,
        "com.ss.android.lark" to PRODUCTIVITY,
        // 视频
        "com.ss.android.ugc.aweme" to VIDEO,
        "com.ss.android.ugc.aweme.lite" to VIDEO,
        "com.smile.gifmaker" to VIDEO,
        "tv.danmaku.bili" to VIDEO,
        "com.tencent.qqlive" to VIDEO,
        "com.qiyi.video" to VIDEO,
        "com.youku.phone" to VIDEO,
        "com.hunantv.imgo.activity" to VIDEO,
        "com.google.android.youtube" to VIDEO,
        // 游戏
        "com.tencent.tmgp.sgame" to GAME,
        "com.tencent.tmgp.pubgmhd" to GAME,
        "com.tencent.tmgp.cf" to GAME,
        "com.mihoyo.yuanshen" to GAME,
        "com.mihoyo.hkrpg" to GAME,
        "com.netease.g78na.g78na.mi" to GAME,
        // 音频
        "com.netease.cloudmusic" to AUDIO,
        "com.tencent.qqmusic" to AUDIO,
        "com.kugou.android" to AUDIO,
        "com.ximalaya.ting.android" to AUDIO,
        "com.spotify.music" to AUDIO,
        // 资讯
        "com.ss.android.article.news" to NEWS,
        "com.zhihu.android" to NEWS,
        "com.tencent.news" to NEWS,
        "com.netease.newsreader.activity" to NEWS,
        "com.tencent.reading" to NEWS,
        // 学习与办公
        "com.chaoxing.mobile" to STUDY,
        "com.chaoxing.study" to STUDY,
        "com.icourse163.mooc" to STUDY,
        "com.zhihuishu.app" to STUDY,
        "com.youdao.dict" to STUDY,
        "com.eusoft.eudic" to STUDY,
        "com.duolingo.android" to STUDY,
        "cn.wps.moffice_eng" to PRODUCTIVITY,
        "com.microsoft.office.word" to PRODUCTIVITY,
        "com.microsoft.office.excel" to PRODUCTIVITY,
        "com.microsoft.office.powerpoint" to PRODUCTIVITY,
        // 购物
        "com.taobao.taobao" to SHOPPING,
        "com.tmall.wireless" to SHOPPING,
        "com.jingdong.app.mall" to SHOPPING,
        "com.xunmeng.pinduoduo" to SHOPPING,
        "com.achievo.vipshop" to SHOPPING,
        // 浏览器
        "com.android.chrome" to BROWSER,
        "com.tencent.mtt" to BROWSER,
        "com.ucmobile" to BROWSER,
        "com.baidu.searchbox" to BROWSER,
        "org.mozilla.firefox" to BROWSER,
        "com.microsoft.emmx" to BROWSER,
        // 工具
        "com.autonavi.minimap" to TOOL,
        "com.baidu.baidumap" to TOOL,
        "com.tencent.mapsdk" to TOOL,
        "com.eg.android.alipaygphone" to TOOL,
        "com.tencent.wetype" to TOOL,
    )

    /** 关键词兜底规则：首元素是类别码，其余为包名子串（小写） */
    private val RULES: List<List<String>> = listOf(
        listOf(SOCIAL, "weibo", "wechat", "whatsapp", "telegram", "messenger", "discord", "snapchat"),
        listOf(VIDEO, "douyin", "bilibili", "youtube", "iqiyi", "youku", "netflix", "tiktok", "kuaishou"),
        listOf(GAME, "tmgp", "minecraft", "roblox", "pubg", "genshin", "honkai", "supercell"),
        listOf(AUDIO, "cloudmusic", "qqmusic", "kugou", "ximalaya", "spotify", "podcast"),
        listOf(NEWS, "news", "zhihu", "toutiao", "reddit"),
        listOf(STUDY, "chaoxing", "xuetang", "icourse163", "zhihuishu", "duolingo", "ankidroid"),
        listOf(PRODUCTIVITY, "office", "notion", "trello", "evernote", "onedrive", "dropbox"),
        listOf(SHOPPING, "taobao", "tmall", "jingdong", "pinduoduo", "amazon", "ebay", "shopee"),
        listOf(BROWSER, "browser", "chrome", "firefox", "webview"),
    )

    private val LABELS: Map<String, String> = mapOf(
        STUDY to "学习",
        PRODUCTIVITY to "效率办公",
        SOCIAL to "社交",
        VIDEO to "视频",
        GAME to "游戏",
        AUDIO to "音频",
        NEWS to "资讯",
        SHOPPING to "购物",
        BROWSER to "浏览器",
        TOOL to "系统工具",
        OTHER to "未分类",
    )

    /**
     * 根据包名判定类别；判定不出来返回 [OTHER]。
     * 宁可漏判也不误判 —— 未收录的包名一律落到 other。
     */
    fun classify(packageName: String?): String {
        if (packageName.isNullOrEmpty()) return OTHER
        val lower = packageName.lowercase()

        EXACT[lower]?.let { return it }

        for (rule in RULES) {
            val code = rule[0]
            for (i in 1 until rule.size) {
                if (lower.contains(rule[i])) return code
            }
        }
        return OTHER
    }

    /** 类别码 -> 中文名 */
    fun labelOf(code: String?): String = LABELS[code] ?: "未分类"
}
