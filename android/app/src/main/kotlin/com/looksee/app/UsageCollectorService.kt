package com.looksee.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.app.usage.UsageStatsManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.Calendar
import java.util.concurrent.Executors

/**
 * 前台采集服务 —— 三个职责：
 *
 * 1. **把进程保活**：一个常驻通知 + START_STICKY，让系统在用户切走后
 *    不会立刻回收进程，从而让 Flutter 侧（无障碍事件的接收、回到前台时
 *    的补同步）继续可用。
 * 2. **目标倒计时通知**：有活跃目标时，常驻通知显示「专注中：目标名 ·
 *    剩余 N 分钟」，每 30 秒刷新一次。前台服务通知本来就要一直挂着，
 *    把它从一句无信息的「时间记录中...」变成有用的专注提醒是零成本的。
 *    通知不点击不弹响（IMPORTANCE_LOW + silent），不会打断用户。
 * 3. **目标记录的 UsageStats 轮询通道**：无障碍服务权限敏感，且在
 *    MIUI/HyperOS 上经常被系统自动关闭（有的是用户手动关，有的是系统
 *    静默撤销）。因此目标记录**不绑定**在无障碍上：无障碍生效时由它
 *    实时写入，一旦检测到它不生效，本服务就从 UsageEvents 事件流还原
 *    目标窗口内的前台会话并写入同一条目标轨道（goalId 非空）。
 *    换通道不影响时长精度——事件自带毫秒时间戳，轮询只决定「多久入库
 *    一次」（≤[POLL_INTERVAL_MS]），不改变会话的起止时刻。
 *
 * 目标信息的写入方是 MainActivity.setActiveGoal（Dart 在创建/结束目标时
 * 调用），通过 [GOAL_PREFS_NAME] 共享；goal 结束时 MainActivity 会清空
 * 这些字段并发 [ACTION_REFRESH_NOTIFICATION] 让通知立刻回到默认文案。
 */
class UsageCollectorService : Service() {

    companion object {
        const val CHANNEL_ID = "looksee_collector"
        const val NOTIFICATION_ID = 1001

        /** MainActivity 通知服务刷新通知的 action */
        const val ACTION_REFRESH_NOTIFICATION = "com.looksee.app.REFRESH_NOTIFICATION"

        const val GOAL_PREFS_NAME = "goal_notification_prefs"
        const val KEY_GOAL_TITLE = "goal_title"
        const val KEY_GOAL_START_TS = "goal_start_ts"
        // 0 = 自由计时（没有计划结束点），通知显示「已进行 N 分钟」
        const val KEY_GOAL_END_TS = "goal_end_ts"

        private const val TICK_INTERVAL_MS = 30_000L

        /** 目标记录轮询兜底的周期与水位键 */
        private const val POLL_INTERVAL_MS = 3_000L
        private const val KEY_POLL_WATERMARK = "poll_watermark_ts"

        /** 水位独立存放：goal_notification_prefs 会在目标结束时被 clear() */
        private const val POLL_PREFS_NAME = "goal_poll_prefs"
        private const val KEY_WATERMARK_GOAL_START = "poll_watermark_goal_start"

        /** 与无障碍一致：目标记录只写 ≥2s 的使用段 */
        private const val MIN_GOAL_RECORD_MS = 2_000L
    }

    private val tickHandler = Handler(Looper.getMainLooper())

    // ==================== 目标记录轮询兜底 ====================

    private val pollHandler = Handler(Looper.getMainLooper())
    private val pollExecutor = Executors.newSingleThreadExecutor()
    private var pollLoopRunning = false
    private var goalDatabase: AppUsageDatabase? = null

    /** 增量会话追踪器：持有跨轮询的会话状态，每轮只处理新事件。
     *  键是它建立时的目标开始时间——新目标开始时重建。 */
    private var goalTracker: UsageSessionTracker? = null
    private var trackerGoalStart = 0L

    /** 最近一次成功轮询看到的目标 id / 开始时间。目标结束时 Dart 会先清掉
     *  SharedPreferences，退出冲刷（flushOpen）比清空晚一步执行，那时
     *  prefs 里已经读不到目标了——没有这份缓存，目标结束瞬间仍打开的
     *  会话（往往是最后一段完整使用）就会整段丢失。 */
    private var lastKnownGoalId = -1
    private var lastKnownGoalStart = 0L

    private val pollTick = object : Runnable {
        override fun run() {
            // 无障碍已接管（用户重新开启服务）或目标已结束：兜底退出。
            // 退出前最后冲刷一次：把仍在进行中的会话以当前时刻收尾写库，
            // 否则目标结束瞬间打开着的那段使用会丢。
            if (!hasActiveGoal() || isAccessibilityActive()) {
                pollLoopRunning = false
                if (goalTracker != null) {
                    pollExecutor.execute { pollGoalSessionsOnce(flushOpen = true) }
                }
                return
            }
            pollExecutor.execute { pollGoalSessionsOnce() }
            pollHandler.postDelayed(this, POLL_INTERVAL_MS)
        }
    }

    /** 有活跃目标且无障碍未生效时，启动轮询通道；否则不做任何事。 */
    private fun startPollingIfNeeded() {
        if (pollLoopRunning) return
        if (!hasActiveGoal()) return
        if (isAccessibilityActive()) return
        pollLoopRunning = true
        Log.i("LookSee", "Goal poll channel started (accessibility not active)")
        pollHandler.post(pollTick)
    }

    private fun stopPolling() {
        pollLoopRunning = false
        pollHandler.removeCallbacks(pollTick)
    }

    /**
     * 无障碍服务当前是否**真的在生效**。
     *
     * 不能只看 [AppAccessibilityService.isRunning]：那是进程内标志，只在
     * onServiceConnected / onDestroy 时变化。MIUI / HyperOS 上系统或用户
     * 直接从「设置 → 无障碍」撤掉授权时，进程未必收到回调，isRunning 会
     * 一直停在 true，而窗口事件早就不来了。原来所有「该不该走轮询」的
     * 判断都用 isRunning，于是这种情况下轮询永远不接管，目标后半段整段
     * 空白——用户看到的就是「无障碍好像没关，但报告少了一半」。
     *
     * 以系统安全设置里的真实开关为准：读它不需要权限，在各家 ROM 上
     * 也比 AccessibilityManager 稳定。isRunning 为 false 时直接短路，
     * 省掉每 3 秒一次的系统查询。
     */
    private fun isAccessibilityActive(): Boolean {
        if (!AppAccessibilityService.isRunning) return false
        return try {
            val enabledServices = Settings.Secure.getString(
                contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            val expectedClass = AppAccessibilityService::class.java.name
            enabledServices.split(':').any { flattened ->
                val component = ComponentName.unflattenFromString(flattened)
                    ?: return@any false
                component.packageName == packageName &&
                    (component.className == expectedClass ||
                        component.className.endsWith(".AppAccessibilityService"))
            }
        } catch (e: Exception) {
            // 读不到就别把「正常在用」误判成断开——宁可少跑一轮轮询
            Log.w("LookSee", "read enabled accessibility services failed: ${e.message}")
            true
        }
    }

    /**
     * 跑一轮增量会话还原与写库。在 pollExecutor 线程执行。
     *
     * 去重设计：会话由 [UsageSessionTracker] 增量还原（状态跨轮询保持，
     * 只产出新完结的会话；进行中的尾部由 flushOpen 收尾），写入侧只用
     * 「end > 水位」把关——水位是已写会话的最大 end，服务重启后追踪器
     * 状态丢失、会从目标窗口重新还原一遍，已写过的会话（end ≤ 水位）
     * 在这里被挡掉，不会重复入库。水位按目标开始时间重置。
     */
    private fun pollGoalSessionsOnce(flushOpen: Boolean = false) {
        try {
            val prefs = goalPrefs()
            var goalId = getSharedPreferences(
                AppAccessibilityService.PREFS_NAME, Context.MODE_PRIVATE
            ).getInt(AppAccessibilityService.KEY_ACTIVE_GOAL, -1)
            var goalStart = prefs.getLong(KEY_GOAL_START_TS, 0L)

            // 目标刚结束时 prefs 已被清空，冲刷路径退回缓存值
            if (flushOpen) {
                if (goalId <= 0) goalId = lastKnownGoalId
                if (goalStart <= 0L) goalStart = lastKnownGoalStart
            }
            if (goalId <= 0) return
            if (goalStart <= 0L) return
            lastKnownGoalId = goalId
            lastKnownGoalStart = goalStart

            val now = System.currentTimeMillis()
            // 水位单独存一份 prefs：目标结束/开始时 MainActivity 会 clear()
            // goal_prefs，水位留在里面会被一起清掉，重启后的追踪器从目标
            // 开始重新全量还原，已写过的会话要么重复入库、要么被新水位误挡。
            val pollPrefs = pollPrefs()
            var watermark = pollPrefs.getLong(KEY_POLL_WATERMARK, 0L)
            if (pollPrefs.getLong(KEY_WATERMARK_GOAL_START, 0L) != goalStart) {
                // 新目标：水位从目标开始前一刻起算。
                // 原来取 now-2s，服务晚启动几十秒时目标最初那段会被整段挡掉。
                watermark = goalStart - 1
                pollPrefs.edit()
                    .putLong(KEY_POLL_WATERMARK, watermark)
                    .putLong(KEY_WATERMARK_GOAL_START, goalStart)
                    .apply()
            }

            // 新目标（或服务重启后首个目标）→ 重建追踪器。
            // 首查从目标开始前 24h 起，还原跨目标边界仍在进行的会话；
            // 之后每轮只处理新事件。
            if (goalTracker == null || trackerGoalStart != goalStart) {
                goalTracker = UsageSessionTracker(
                    usageStatsManager = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager,
                    packageManager = packageManager,
                    selfPackage = packageName,
                    clipStart = goalStart,
                    initialFrom = (goalStart - 24 * 60 * 60 * 1000L).coerceAtLeast(0L),
                )
                trackerGoalStart = goalStart
            }

            val feed = goalTracker!!.feed(now, flushOpenAt = if (flushOpen) now else -1L)

            val db = goalDatabase ?: AppUsageDatabase(this).also { goalDatabase = it }
            var maxWrittenEnd = watermark
            for (session in feed.sessions) {
                if (session.end <= watermark) continue
                // 这里原来还有一条「end > now-2s 就跳过」的护栏，本意是别写
                // 还在进行中的尾部会话。但追踪器本来就只在会话真正 PAUSED
                // 时把它 emit 一次（openSessions 里已移除），被这条护栏挡下
                // 的会话下一轮不会再出现——轮询间隔 3 秒，等于约 2/3 的已完结
                // 会话被永久丢弃。护栏已删除，尾部由追踪器的 flushOpen 负责。
                if (PackageFilters.isIgnoredPackage(session.packageName, packageName)) continue
                // 与无障碍通道一致：目标记录只写 ≥2s 的使用段
                if (session.duration < MIN_GOAL_RECORD_MS) continue

                val calendar = Calendar.getInstance().apply {
                    timeInMillis = session.start
                    set(Calendar.HOUR_OF_DAY, 0)
                    set(Calendar.MINUTE, 0)
                    set(Calendar.SECOND, 0)
                    set(Calendar.MILLISECOND, 0)
                }
                // Drift 的 DateTimeColumn 以 Unix 秒存储，date 必须写秒
                db.insertUsageRecord(
                    packageName = session.packageName,
                    appName = session.appName,
                    appCategory = AppCategoryClassifier.classify(session.packageName),
                    startTime = session.start,
                    endTime = session.end,
                    duration = session.duration,
                    date = calendar.timeInMillis / 1000,
                    goalId = goalId,
                )
                if (session.end > maxWrittenEnd) maxWrittenEnd = session.end
            }
            if (maxWrittenEnd > watermark) {
                pollPrefs.edit().putLong(KEY_POLL_WATERMARK, maxWrittenEnd).apply()
            }
        } catch (e: Exception) {
            // 兜底通道的失败只记日志，绝不能影响前台服务本身
            Log.w("LookSee", "Goal poll failed: ${e.message}")
        }
    }

    private val tickRunnable = object : Runnable {
        override fun run() {
            val goalActive = hasActiveGoal()
            if (goalActive) {
                // 倒计时以分钟展示，30 秒的刷新粒度足够且省电
                showNotification(buildNotification())
                // 「无障碍被系统悄悄关掉」的兜底体检。
                //
                // 轮询通道原来只在 onStartCommand 判一次「无障碍在不在」：
                // 目标开始时无障碍还活着，就一直认为它活着；中途被系统撤销
                // 授权后没有任何人去把轮询拉起来。这里让 30 秒的心跳顺带
                // 复查一次，断开就切通道。
                //
                // 断档期间的数据不会丢：轮询首轮会重建追踪器，从目标开始
                // 前 24h 起全量还原，水位挡掉已写过的会话，其余全部补写，
                // 只是入库晚一点（≤30s）。
                if (!isAccessibilityActive()) startPollingIfNeeded()
                tickHandler.postDelayed(this, TICK_INTERVAL_MS)
            }
            // 没有目标时不再续期：通知保持最后一次刷新的默认文案，
            // 下次 setActiveGoal 会重新拉起循环。
            // 注意这里**不能**顺手 stopPolling()：轮询循环自己会在下一跳
            // 发现目标已结束并做 flushOpen 收尾，提前 removeCallbacks 会把
            // 那次尾部冲刷跳过，目标最后一段使用就丢了。
        }
    }

    override fun onCreate() {
        super.onCreate()
        Log.i("LookSee", "UsageCollectorService.onCreate() called")
        createNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())
        Log.i("LookSee", "UsageCollectorService started with foreground notification")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Log.i("LookSee", "UsageCollectorService.onStartCommand() called")
        // 无论哪种入口（启动 / 刷新通知 / 系统重启后 START_STICKY 拉起），
        // 都按当前目标状态重建通知并重置刷新循环
        tickHandler.removeCallbacks(tickRunnable)
        showNotification(buildNotification())
        if (hasActiveGoal()) {
            tickHandler.postDelayed(tickRunnable, TICK_INTERVAL_MS)
        }
        // 目标进行中且无障碍未连接时，启动 UsageStats 轮询兜底
        startPollingIfNeeded()
        // 服务被系统杀死后自动重启
        return START_STICKY
    }

    override fun onDestroy() {
        tickHandler.removeCallbacks(tickRunnable)
        stopPolling()
        // shutdown() 让已排队的轮询任务跑完；不 close 数据库——
        // 在飞任务可能还在写，连接随进程回收，主动 close 会与它竞态。
        pollExecutor.shutdown()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun goalPrefs(): SharedPreferences =
        getSharedPreferences(GOAL_PREFS_NAME, Context.MODE_PRIVATE)

    /** 轮询水位专用 prefs：不随目标结束被清空 */
    private fun pollPrefs(): SharedPreferences =
        getSharedPreferences(POLL_PREFS_NAME, Context.MODE_PRIVATE)

    private fun hasActiveGoal(): Boolean {
        val title = goalPrefs().getString(KEY_GOAL_TITLE, null)
        return !title.isNullOrEmpty()
    }

    /** 只在通知内容真的变化时才 notify，避免每 30 秒毫无意义地抖动通知栏 */
    private var lastNotificationText: String? = null

    private fun showNotification(notification: Notification) {
        val text = notification.extras.getCharSequence(
            NotificationCompat.EXTRA_TEXT
        )?.toString()
        if (text == lastNotificationText) return
        lastNotificationText = text
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, notification)
    }

    private fun buildNotification(): Notification {
        val prefs = goalPrefs()
        val title = prefs.getString(KEY_GOAL_TITLE, null)
        val startTs = prefs.getLong(KEY_GOAL_START_TS, 0L)
        val endTs = prefs.getLong(KEY_GOAL_END_TS, 0L)
        val now = System.currentTimeMillis()

        val text = if (title.isNullOrEmpty()) {
            "时间记录中..."
        } else {
            when {
                endTs <= 0L ->
                    "专注中：$title · 已进行 ${((now - startTs) / 60_000).coerceAtLeast(0)} 分钟"
                now < endTs ->
                    "专注中：$title · 剩余 ${((endTs - now) / 60_000).coerceAtLeast(0)} 分钟"
                else ->
                    "专注中：$title · 已超出计划 ${(now - endTs) / 60_000} 分钟"
            }
        }

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("时光锚")
            .setContentText(text)
            .setSmallIcon(R.drawable.ic_notification)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true) // 设为持续通知，防止被滑动删除
            .setSilent(true)
            .setOnlyAlertOnce(true)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "时间记录服务",
                NotificationManager.IMPORTANCE_LOW // 改为 LOW，避免被小米隐藏
            ).apply {
                description = "看一看正在后台记录您的使用时间"
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(channel)
            Log.i("LookSee", "Notification channel created with IMPORTANCE_LOW")
        }
    }
}
