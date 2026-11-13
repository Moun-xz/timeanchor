package com.looksee.app

/**
 * 包名过滤的单一事实来源。
 *
 * 无障碍服务（目标记录首选通道）与前台服务的 UsageStats 轮询兜底
 * 必须用同一套「忽略 / 离开」判定，否则两条目标记录路径会写出口径
 * 不一致的数据。
 */
object PackageFilters {

    /**
     * 判断是否需要忽略的系统/Launcher/输入法/助理包名。
     * 这些包名出现在前台只是辅助性弹层，不代表用户真正在使用它们。
     */
    fun isIgnoredPackage(packageName: String, selfPackage: String): Boolean {
        if (packageName == selfPackage) return true

        // ── 精确匹配（系统核心 / 常见输入法 / 弹窗）──
        val ignoredExact = setOf(
            "android",
            "com.android.systemui",
            // WebView 内核（小程序跳转时会触发）。
            // 注意不要把 com.android.chrome 放进来：它是浏览器主包，
            // 目标期间用 Chrome 查资料必须被记录；放进来的结果是整段丢失，
            // 甚至把时间记到上一个 App 头上。
            "com.android.webview",
            "com.google.android.webview",
            "org.chromium.webview_shell",
            // 系统弹窗 / 对话框
            "com.android.server.telecom",
            "com.android.phone",
            "com.android.dialer",
            // AOSP 输入法
            "com.android.inputmethod.latin",
            "com.google.android.inputmethod.latin",
            // 小米 / 百度 / 搜狗 / 讯飞 / 微软输入法
            "com.baidu.input_mi",
            "com.baidu.input",
            "com.sohu.inputmethod.sogou",
            "com.sohu.inputmethod.sogou.xiaomi",
            "com.iflytek.inputmethod",
            "com.microsoft.swiftkey",
            // MIUI 系统组件
            "com.miui.home",
            "com.miui.securitycenter",
            "com.miui.securityadd",
            "com.miui.voiceassist",          // 小爱同学
            "com.miui.personalassistant",    // 小米智能助理（负一屏）
            "com.xiaomi.aiasst.service",
            "com.xiaomi.aiasst.vision",
            // 华为
            "com.huawei.android.launcher",
            "com.huawei.intelligent",        // 华为智慧助手
            // OPPO / OnePlus
            "com.oppo.launcher",
            "com.oneplus.launcher",
            // Vivo
            "com.vivo.launcher",
            "com.vivo.assistant",
            // 三星
            "com.sec.android.app.launcher",
            // Android 通用系统弹窗
            "com.android.packageinstaller",
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
        )
        if (ignoredExact.contains(packageName)) return true

        // ── 模式匹配 ──
        // 所有含 "launcher" 的包名（覆盖所有厂商桌面）
        if (packageName.contains("launcher", ignoreCase = true)) return true
        // 输入法（包名含 "inputmethod" 或 "keyboard"）
        if (packageName.contains("inputmethod", ignoreCase = true)) return true
        if (packageName.contains("keyboard", ignoreCase = true)) return true
        // 语音助手 / 智能助理
        if (packageName.contains("voiceassist", ignoreCase = true)) return true
        if (packageName.contains("assistant", ignoreCase = true)) return true
        // WebView / 浏览器内核（小程序跳转时可能触发）
        if (packageName.contains("webview", ignoreCase = true)) return true
        // 系统通知面板 / 控制中心（下拉时会触发）
        if (packageName.contains("systemui", ignoreCase = true)) return true

        return false
    }

    /**
     * 是否是「用户离开了当前 App」的目标（桌面/本 App），
     * 而不是键盘、通知面板这类覆盖层。
     */
    fun isAppExitPackage(packageName: String, selfPackage: String): Boolean {
        if (packageName == selfPackage) return true
        if (packageName.contains("launcher", ignoreCase = true)) return true
        return packageName in setOf(
            "com.miui.home",
            "com.huawei.android.launcher",
            "com.oppo.launcher",
            "com.oneplus.launcher",
            "com.vivo.launcher",
            "com.sec.android.app.launcher",
        )
    }
}
