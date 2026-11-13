package com.looksee.app

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityManager
import android.widget.Toast
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val USAGE_STATS_CHANNEL = "com.looksee.app/usage_stats"
    private val ACCESSIBILITY_CHANNEL = "com.looksee.app/accessibility"

    companion object {
        private const val PREFS_NAME = "accessibility_prefs"
        private const val KEY_ACTIVE_GOAL = "active_goal_id"
        // 曾经成功开启过无障碍服务。用于区分「第一次还没授权」和
        // 「之前授权过、被系统/MIUI 清掉了」，后者要明确提示用户重新开启，
        // 而不是把它当成普通的未授权状态。
        private const val KEY_ACCESSIBILITY_WAS_ENABLED =
            "accessibility_was_enabled"
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Setup UsageStats channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, USAGE_STATS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasUsageStatsPermission())
                    "requestPermission" -> {
                        requestUsageStatsPermission()
                        result.success(null)
                    }
                    "queryUsageStats" -> {
                        val fromTime = call.argument<Long>("fromTime") ?: 0L
                        val toTime = call.argument<Long>("toTime") ?: System.currentTimeMillis()
                        try {
                            val data = queryUsageStats(fromTime, toTime)
                            Log.i("TimeAnchor", "queryUsageStats returning ${data.size} items")
                            // 转换成 ArrayList<HashMap> 确保序列化正常
                            val resultList = ArrayList<HashMap<String, Any>>()
                            for (map in data) {
                                resultList.add(HashMap(map))
                            }
                            result.success(resultList)
                        } catch (e: Exception) {
                            Log.e("TimeAnchor", "queryUsageStats error: ${e.message}", e)
                            result.error(
                                "USAGE_STATS_FAILED",
                                e.message ?: "读取系统使用统计失败",
                                null
                            )
                        }
                    }
                    // ✅ 基于事件流还原真实的前台会话（不含后台、可重建时间轴）
                    // 返回 {"sessions": [{packageName, appName, startTime, endTime, duration}],
                    //       "excluded": {launcherMs, overlayMs, selfMs, fragmentMs}}
                    "queryUsageSessions" -> {
                        val fromTime = call.argument<Long>("fromTime") ?: 0L
                        val toTime = call.argument<Long>("toTime") ?: System.currentTimeMillis()
                        try {
                            val payload = queryUsageSessions(fromTime, toTime, toTime)
                            result.success(HashMap(payload))
                        } catch (e: Exception) {
                            Log.e("TimeAnchor", "queryUsageSessions error: ${e.message}", e)
                            result.error(
                                "USAGE_EVENTS_FAILED",
                                e.message ?: "读取系统使用事件失败",
                                null
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Setup Accessibility channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ACCESSIBILITY_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkAccessibilityPermission" -> {
                        val enabled = isAccessibilityServiceEnabled()
                        if (enabled) {
                            getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                                .edit()
                                .putBoolean(KEY_ACCESSIBILITY_WAS_ENABLED, true)
                                .apply()
                        }
                        result.success(enabled)
                    }
                    "wasAccessibilityEnabled" -> {
                        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        result.success(
                            prefs.getBoolean(KEY_ACCESSIBILITY_WAS_ENABLED, false)
                        )
                    }
                    "openAccessibilitySettings" -> {
                        openAccessibilitySettings()
                        result.success(null)
                    }
                    "isIgnoringBatteryOptimizations" ->
                        result.success(isIgnoringBatteryOptimizations())
                    "requestIgnoreBatteryOptimizations" -> {
                        requestIgnoreBatteryOptimizations()
                        result.success(null)
                    }
                    "setActiveGoal" -> {
                        val goalId = call.argument<Int>("goalId")
                        val goalTitle = call.argument<String>("goalTitle")
                        val plannedMinutes = call.argument<Int>("plannedMinutes")
                        val startedTs = call.argument<Long>("startedTs")
                        setActiveGoal(goalId, goalTitle, plannedMinutes, startedTs)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // App 启动时尝试启动后台采集服务（有权限时才有意义）
        if (hasUsageStatsPermission()) {
            startCollectorService()
        }
    }

    // App 从后台返回前台时再次检查权限，如果新开启了权限就启动服务
    override fun onResume() {
        super.onResume()
        if (hasUsageStatsPermission()) {
            startCollectorService()
        }
        // 回前台刷一次桌面小部件：后台期间可能刚有目标结束/数据同步
        FocusWidgetProvider.requestUpdate(this)
    }

    // 启动前台采集服务
    private fun startCollectorService() {
        val hasPermission = hasUsageStatsPermission()
        Log.i("TimeAnchor", "startCollectorService called, hasPermission=$hasPermission")

        if (!hasPermission) {
            Log.w("TimeAnchor", "Cannot start service: no permission")
            return
        }

        val intent = Intent(this, UsageCollectorService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Log.i("TimeAnchor", "Starting foreground service (Android O+)")
            startForegroundService(intent)
        } else {
            Log.i("TimeAnchor", "Starting service (pre-Android O)")
            startService(intent)
        }
        Log.i("TimeAnchor", "Service start command issued")
    }

    // 检查是否有 UsageStats 权限
    private fun hasUsageStatsPermission(): Boolean {
        val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            appOps.unsafeCheckOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(),
                packageName
            )
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(),
                packageName
            )
        }
        val hasPermission = mode == AppOpsManager.MODE_ALLOWED
        Log.i("TimeAnchor", "hasUsageStatsPermission check: mode=$mode, result=$hasPermission")
        return hasPermission
    }

    // 跳转系统权限设置页
    private fun requestUsageStatsPermission() {
        startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
    }

    // 查询使用统计数据 + 启动次数
    private fun queryUsageStats(fromTime: Long, toTime: Long): List<Map<String, Any>> {
        val usageStatsManager = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val stats = usageStatsManager.queryUsageStats(
            UsageStatsManager.INTERVAL_DAILY,
            fromTime,
            toTime
        )

        // 获取各应用的启动次数
        val launchCountMap = queryAppLaunchCount(fromTime, toTime)

        val packageManager = packageManager
        return stats
            .filter { it.totalTimeInForeground > 0 }
            .mapNotNull { stat ->
                try {
                    val appInfo = packageManager.getApplicationInfo(stat.packageName, 0)
                    val appName = packageManager.getApplicationLabel(appInfo).toString()
                    val category = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.getApplicationInfo(
                            stat.packageName,
                            0
                        ).category
                    } else {
                        -1
                    }

                    mapOf(
                        "packageName" to stat.packageName,
                        "appName" to appName,
                        "totalTimeInForeground" to stat.totalTimeInForeground,
                        // 日桶边界：Dart 侧用它把「昨天那个桶」过滤掉，
                        // 避免今天的数据把昨天也加进来。
                        "firstTimeStamp" to stat.firstTimeStamp,
                        "lastTimeStamp" to stat.lastTimeStamp,
                        "lastTimeUsed" to stat.lastTimeUsed,
                        "category" to category,
                        "launchCount" to (launchCountMap[stat.packageName] ?: 0)  // ✅ 新增：启动次数
                    )
                } catch (e: Exception) {
                    null // 过滤掉无法获取信息的包
                }
            }
    }

    // ============ 事件流还原前台会话 ============

    /**
     * 用 UsageEvents 还原真实的前台会话。
     *
     * 为什么不继续用 queryUsageStats(INTERVAL_DAILY).totalTimeInForeground：
     * 那是"从当天 00:00 起该应用的累计前台时长"，不是"查询区间内的时长"。
     * 拿它当增量反复写入，会把同一天的时间一层层叠加，越同步数字越大。
     *
     * 这里逐条消费事件，把 RESUMED→PAUSED 配成一段会话 [start, end]，
     * 于是：① 每段都有真实起止时间，可以还原时间轴；
     *      ② 只有处于前台期间才计时，天然不含后台；
     *      ③ 熄屏/锁屏事件会强制收尾，画中画、悬浮窗不会被误算。
     */
    /**
     * 还原 [fromTime, toTime) 的前台会话 + 被排除的时长明细。
     *
     * 事件流遍历与排除核算的实现在 [UsageSessionExtractor]——前台服务的
     * 目标轮询兜底要产出口径完全一致的会话，逻辑不能有两份。
     */
    private fun queryUsageSessions(
        fromTime: Long,
        toTime: Long,
        now: Long,
    ): Map<String, Any> {
        val usageStatsManager = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val extraction = UsageSessionExtractor.extract(
            usageStatsManager = usageStatsManager,
            packageManager = packageManager,
            selfPackage = packageName,
            fromTime = fromTime,
            toTime = toTime,
            now = now,
        )
        return mapOf(
            "sessions" to extraction.sessions.map { s ->
                mapOf(
                    "packageName" to s.packageName,
                    "appName" to s.appName,
                    "startTime" to s.start,
                    "endTime" to s.end,
                    "duration" to s.duration,
                )
            },
            "excluded" to mapOf(
                "lockscreenMs" to extraction.excluded.lockscreenMs,
                "launcherMs" to extraction.excluded.launcherMs,
                "overlayMs" to extraction.excluded.overlayMs,
                "selfMs" to extraction.excluded.selfMs,
                "fragmentMs" to extraction.excluded.fragmentMs,
            ),
        )
    }

    // ✅ 新增：查询各应用的启动次数
    private fun queryAppLaunchCount(fromTime: Long, toTime: Long): Map<String, Int> {        val usageStatsManager = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val events = usageStatsManager.queryEvents(fromTime, toTime)
        
        val launchCountMap = mutableMapOf<String, Int>()
        
        try {
            while (events.hasNextEvent()) {
                val event = android.app.usage.UsageEvents.Event()
                events.getNextEvent(event)
                
                // 只统计 ACTIVITY_RESUMED 事件（应用被打开）
                if (event.eventType == android.app.usage.UsageEvents.Event.ACTIVITY_RESUMED) {
                    val pkg = event.packageName ?: continue
                    launchCountMap[pkg] = (launchCountMap[pkg] ?: 0) + 1
                }
            }
        } catch (e: Exception) {
            Log.w("TimeAnchor", "Error querying app launch count: ${e.message}")
        }

        Log.i("TimeAnchor", "Query app launch counts: ${launchCountMap.size} apps found")
        return launchCountMap
    }

    // ============ Accessibility Service 相关方法 ============

    /**
     * 检查无障碍服务是否已启用。
     *
     * 检测优先级（从最可靠到最不可靠）：
     * 1. `Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES`：系统真实开关状态。
     *    只要用户在设置里打开过，即使进程被清理、服务还没重新连上，这里也
     *    仍然是 true。之前只查 `AccessibilityManager`，部分 MIUI/HyperOS
     *    会返回空列表，App 就误报“权限自动关闭”，用户被迫反复去开关。
     * 2. 进程内静态标志 isRunning（服务已连上，最即时）。
     * 3. 存活时间戳（跨进程重启后兜底，3 分钟内有效）。
     * 4. AccessibilityManager API（最后兜底）。
     */
    private fun isAccessibilityServiceEnabled(): Boolean {
        if (isAccessibilityEnabledInSecureSettings()) {
            Log.d("TimeAnchor", "isAccessibilityServiceEnabled: secure settings=true")
            return true
        }

        if (AppAccessibilityService.isRunning) {
            Log.d("TimeAnchor", "isAccessibilityServiceEnabled: isRunning=true")
            return true
        }

        val prefs = getSharedPreferences(AppAccessibilityService.PREFS_NAME, Context.MODE_PRIVATE)
        val aliveTs = prefs.getLong(AppAccessibilityService.KEY_SERVICE_ALIVE_TS, 0L)
        val ALIVE_TIMEOUT_MS = 3 * 60 * 1000L  // 3 分钟（2min 心跳 + 1min 容错）
        if (aliveTs > 0 && (System.currentTimeMillis() - aliveTs) < ALIVE_TIMEOUT_MS) {
            Log.d("TimeAnchor", "isAccessibilityServiceEnabled: alive_ts PASSED (age=${System.currentTimeMillis() - aliveTs}ms)")
            return true
        }

        val am = getSystemService(Context.ACCESSIBILITY_SERVICE) as AccessibilityManager
        val expectedId = "$packageName/${packageName}.AppAccessibilityService"
        val enabled = am.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
            .any { it.id?.equals(expectedId, ignoreCase = true) == true }
        Log.d("TimeAnchor", "isAccessibilityServiceEnabled: isRunning=false, alive_ts expired, AM=$enabled")
        return enabled
    }

    /**
     * 直接读系统安全设置里的无障碍服务列表。
     *
     * 这是用户在「设置 → 无障碍」里看到的那个开关的真实值。读取不需要
     * 特殊权限，比 AccessibilityManager 在各家 ROM 上稳定得多。
     */
    private fun isAccessibilityEnabledInSecureSettings(): Boolean {
        return try {
            val accessibilityOn = Settings.Secure.getInt(
                contentResolver,
                Settings.Secure.ACCESSIBILITY_ENABLED,
                0
            ) == 1
            if (!accessibilityOn) return false

            val enabledServices = Settings.Secure.getString(
                contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false

            val expectedClass = AppAccessibilityService::class.java.name
            enabledServices.split(':').any { flattened ->
                val component =
                    ComponentName.unflattenFromString(flattened) ?: return@any false
                component.packageName == packageName &&
                    (component.className == expectedClass ||
                        component.className.endsWith(".AppAccessibilityService"))
            }
        } catch (e: Exception) {
            Log.w("TimeAnchor", "read enabled accessibility services failed: ${e.message}")
            false
        }
    }

    /**
     * 打开系统无障碍设置页面
     */
    private fun openAccessibilitySettings() {
        try {
            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            startActivity(intent)
        } catch (e: Exception) {
            Log.e("TimeAnchor", "Failed to open accessibility settings", e)
        }
    }

    /**
     * 请求忽略电池优化。
     *
     * 无障碍/前台服务被系统清理，很多情况下是省电策略造成的；允许后台运行
     * 不能保证 100% 不被清，但能明显降低「退出再进权限就没了」的概率。
     * 如果系统不支持直接弹窗，退回应用详情页，至少给用户一个入口。
     */
    private fun isIgnoringBatteryOptimizations(): Boolean {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            pm.isIgnoringBatteryOptimizations(packageName)
        } catch (e: Exception) {
            Log.w("TimeAnchor", "read battery optimization state failed: ${e.message}")
            false
        }
    }

    private fun requestIgnoreBatteryOptimizations() {
        try {
            if (isIgnoringBatteryOptimizations()) {
                Log.i("TimeAnchor", "Already ignoring battery optimizations")
                Toast.makeText(this, "已允许后台运行", Toast.LENGTH_SHORT).show()
                return
            }
            val intent = Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:$packageName")
            )
            startActivity(intent)
        } catch (e: Exception) {
            Log.w("TimeAnchor", "Direct battery optimization request failed: ${e.message}")
            try {
                startActivity(
                    Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:$packageName")
                    )
                )
            } catch (inner: Exception) {
                Log.e("TimeAnchor", "Failed to open app details", inner)
            }
        }
    }

    /**
     * 设置活跃的 goalId
     * 通过 SharedPreferences 共享给 AccessibilityService，并发送本地广播立即通知
     *
     * 双保险机制：
     * 1. SharedPreferences 用 commit()（同步写盘，确保广播发出时 SP 已落盘）
     * 2. 本地广播（即时通知，Service 立刻更新内存变量）
     *
     * 注意：这里特意用 commit() 而非 apply()
     * 原因：apply() 是异步的，广播发出后 AccessibilityService 的 syncActiveGoalFromPrefs()
     * 可能在 SP 落盘前就读取，读到旧值 (-1)，把广播刚设置的 activeGoalId 错误地清空。
     * commit() 同步写盘，虽然在主线程会有极短阻塞（通常 < 1ms），但彻底解决时序问题。
     */
    private fun setActiveGoal(
        goalId: Int?,
        goalTitle: String? = null,
        plannedMinutes: Int? = null,
        startedTs: Long? = null,
    ) {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val previousGoalId = prefs.getInt(KEY_ACTIVE_GOAL, -1)
        val editor = prefs.edit()
        if (goalId == null) {
            editor.remove(KEY_ACTIVE_GOAL)
        } else {
            editor.putInt(KEY_ACTIVE_GOAL, goalId)
        }
        // ✅ 用 commit() 同步写盘，确保广播发出前 SP 已持久化
        editor.commit()

        // 目标信息持久化给前台服务：常驻通知展示「专注中 + 倒计时」。
        // goalId 为 null（目标结束）时整体清空，通知回到默认文案。
        val goalPrefs = getSharedPreferences(
            UsageCollectorService.GOAL_PREFS_NAME, Context.MODE_PRIVATE)
        val goalEditor = goalPrefs.edit()
        if (goalId == null) {
            goalEditor.clear()
        } else {
            val start = startedTs ?: System.currentTimeMillis()
            goalEditor.putString(
                UsageCollectorService.KEY_GOAL_TITLE, goalTitle ?: "专注中")
            goalEditor.putLong(UsageCollectorService.KEY_GOAL_START_TS, start)
            // plannedMinutes 为 0（自由计时）时结束点记 0，通知显示「已进行」
            goalEditor.putLong(
                UsageCollectorService.KEY_GOAL_END_TS,
                if (plannedMinutes != null && plannedMinutes > 0)
                    start + plannedMinutes * 60_000L
                else 0L
            )
        }
        goalEditor.commit()

        // ✅ 发送本地广播，立即通知 AccessibilityService 更新 goalId
        val intent = Intent(AppAccessibilityService.ACTION_GOAL_CHANGED).apply {
            putExtra(AppAccessibilityService.KEY_ACTIVE_GOAL, goalId ?: -1)
            putExtra(AppAccessibilityService.KEY_PREVIOUS_ACTIVE_GOAL, previousGoalId)
            setPackage(packageName) // 限定本应用内，安全性更好
        }
        sendBroadcast(intent)

        // 让前台服务立刻按新目标状态刷新通知（失败不影响主流程，
        // 服务下次 onStartCommand / 30 秒 tick 时也会刷新）
        try {
            startService(
                Intent(this, UsageCollectorService::class.java)
                    .setAction(UsageCollectorService.ACTION_REFRESH_NOTIFICATION)
            )
        } catch (e: Exception) {
            Log.w("TimeAnchor", "refresh collector notification failed: ${e.message}")
        }

        // 桌面小部件同步更新（目标行 + 今日数据）
        FocusWidgetProvider.requestUpdate(this)

        Log.i(
            "TimeAnchor",
            "Active goal set to: $previousGoalId -> $goalId (SP committed + broadcast sent)"
        )
    }
}
