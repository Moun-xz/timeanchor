package com.looksee.app

import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.pm.PackageManager
import android.util.Log

/**
 * 从系统 UsageEvents 事件流还原前台会话，并统计被刻意排除的时长明细。
 *
 * MainActivity 的 queryUsageSessions（日常数据轨）和前台服务的目标轮询
 * 兜底共用本文件——两条路径必须产出口径完全一致的会话。
 *
 * 两种用法：
 * - [extract]：一次性全量还原（MainActivity，查询窗口大，无状态）；
 * - [UsageSessionTracker]：增量追踪（前台服务轮询，每 3 秒只处理新事件，
 *   会话状态跨轮询保持）。轮询兜底绝不能用无状态全量版——那会每 3 秒
 *   从目标开始前 24 小时重新遍历事件流，整场目标持续高耗电。
 *
 * 还原规则（与历史版本保持一致）：
 * - 桌面 / 本 App 是「离开当前应用」的信号，先结算打开中的会话，本身不产生会话；
 * - 输入法、通知面板等覆盖层不打断当前应用；
 * - 熄屏/锁屏立即收尾；解锁后若系统不重发 RESUMED，恢复熄屏前的应用
 *   （增量模式下该状态跨轮询保持，比无状态版更可靠）；
 * - 事件流分块查询，避免部分 ROM 对单次 queryEvents 静默截断；
 * - <[MIN_SESSION_MS] 的碎片丢弃。
 *
 * 排除时长核算（[Excluded]，供「与系统屏幕时间的口径差」说明使用）：
 * 系统统计会计入桌面、系统界面、本应用与微小碎片，而这些被本产品刻意
 * 排除——把差额逐项记下来，用户对比两边的数字时看到的不再是「少了一截」，
 * 而是一份可解释的清单。各项互斥，只覆盖事件流可见的停留段，锁屏时间
 * 两边都不计，因此核算值是近似下限（界面文案用「约」）。
 */
object UsageSessionExtractor {

    private const val TAG = "UsageSessionExtractor"

    /** 500ms 以下才丢弃。原来 1s 会把快速切换 App 的大量碎片全部扔掉，
     *  一天累计下来会比系统时长少几分钟。 */
    const val MIN_SESSION_MS = 500L

    /** 全量还原时多查 24 小时，用于还原在 fromTime 前已经开始的前台会话。 */
    private const val LOOKBACK_MS = 24 * 60 * 60 * 1000L

    /** 分块查询步长：部分 ROM 对单次 queryEvents 的返回事件数有上限，
     *  一次性查太久会静默截断，早期会话整段丢失。 */
    private const val CHUNK_MS = 12 * 60 * 60 * 1000L

    /** 一段前台会话（已裁剪到 [clipStart, 本轮查询上限]）。 */
    data class Session(
        val packageName: String,
        val appName: String,
        val start: Long,
        val end: Long,
        val duration: Long,
    )

    /** 被刻意排除、但系统屏幕时间会计入的时长（毫秒）。 */
    class Excluded {
        var lockscreenMs = 0L
        var launcherMs = 0L
        var selfMs = 0L
        var overlayMs = 0L
        var fragmentMs = 0L
    }

    class Result(val sessions: List<Session>, val excluded: Excluded)

    /** 一次增量 feed 的产出：本轮完结的会话 + 累计排除明细。 */
    class Feed(val sessions: List<Session>, val excluded: Excluded)

    /** 一次性还原 [fromTime, toTime]，内部委托给无状态的一次性 tracker。 */
    fun extract(
        usageStatsManager: UsageStatsManager,
        packageManager: PackageManager,
        selfPackage: String,
        fromTime: Long,
        toTime: Long,
        now: Long,
    ): Result {
        val tracker = UsageSessionTracker(
            usageStatsManager = usageStatsManager,
            packageManager = packageManager,
            selfPackage = selfPackage,
            clipStart = fromTime,
            initialFrom = (fromTime - LOOKBACK_MS).coerceAtLeast(0L),
        )
        val feed = tracker.feed(toTime, flushOpenAt = now)
        Log.i(
            TAG,
            "extracted ${feed.sessions.size} sessions in [$fromTime, $toTime], " +
                "excluded lockscreen=${feed.excluded.lockscreenMs}ms " +
                "launcher=${feed.excluded.launcherMs}ms self=${feed.excluded.selfMs}ms " +
                "overlay=${feed.excluded.overlayMs}ms fragment=${feed.excluded.fragmentMs}ms"
        )
        return Result(feed.sessions, feed.excluded)
    }
}

/**
 * 有状态的会话追踪器。
 *
 * 状态（打开中的会话、熄屏前最后前台应用、排除时长）跨 [feed] 调用保持，
 * 每次只处理上一轮之后的新事件。目标轮询兜底持有同一个实例直到目标结束
 * 或无障碍接管；实例销毁后重建时，已写库的会话由调用方的水位去重兜底。
 */
class UsageSessionTracker(
    private val usageStatsManager: UsageStatsManager,
    private val packageManager: PackageManager,
    private val selfPackage: String,
    /** 会话起点裁剪线：早于它的部分不算（MainActivity 传当天零点，轮询传目标开始）。 */
    private val clipStart: Long,
    /** 首次 feed 的事件查询起点。轮询兜底传「目标开始 - 24h」以还原
     *  跨目标边界仍在进行的会话；之后每轮只从上次处理位置继续。 */
    private val initialFrom: Long,
) {
    companion object {
        private const val TAG = "UsageSessionTracker"
        private const val MIN_SESSION_MS = UsageSessionExtractor.MIN_SESSION_MS
        private const val CHUNK_MS = 12 * 60 * 60 * 1000L
        /** 同一块事件连续查询失败多少次后放弃（避免追踪器永久卡死）。 */
        private const val MAX_CHUNK_RETRIES = 3
    }

    private val openSessions = HashMap<String, Long>()
    private var lastForegroundPackage: String? = null
    private val excluded = UsageSessionExtractor.Excluded()
    private val appNameCache = HashMap<String, String?>()
    private val event = UsageEvents.Event()

    /** 桌面 / 本应用 / 独立系统界面的停留起点（互斥，任意时刻至多一个） */
    private var launcherSince = -1L
    private var selfSince = -1L
    private var overlaySince = -1L

    /** 锁屏可见（时钟/AOD）的起点：KEYGUARD_SHOWN/SCREEN_NON_INTERACTIVE 起，
     *  KEYGUARD_HIDDEN 或下一个前台事件止。MIUI 的屏幕时间把这段计入总数，
     *  口径对照里必须单列，否则差值永远有一块解释不掉。 */
    private var lockscreenSince = -1L

    /** 已处理到的最大事件时间戳；-1 表示尚未处理任何事件 */
    private var lastEventTs = -1L
    /** 上一次查询失败的分块起点与连续失败次数（用于决定重试还是跳过） */
    private var failedChunkStart = -1L
    private var chunkRetryCount = 0
    /** 本轮事件的去重下限：部分 ROM 对 queryEvents 的 begin 边界是闭区间，
     *  上一轮已处理过的边界事件可能被重复返回；重复的 RESUMED 会把会话
     *  在边界处人为劈成两段，这里按时间戳跳过。 */
    private var feedFloorTs = -1L

    /**
     * 处理 (上次位置, [toMs]] 的新事件，返回本轮**新完结**的会话。
     * 仍在进行的尾部会话不产出（等它真正 PAUSED 的那一轮）；
     * [flushOpenAt] > 0 时（目标结束的最后一次喂入），把打开中的会话
     * 以该时刻收尾产出。
     */
    fun feed(toMs: Long, flushOpenAt: Long = -1L): UsageSessionExtractor.Feed {
        feedFloorTs = lastEventTs
        val completed = ArrayList<UsageSessionExtractor.Session>()

        fun emit(pkg: String, start: Long, end: Long) {
            val clippedStart = maxOf(start, clipStart)
            val clippedEnd = minOf(end, toMs)
            val span = clippedEnd - clippedStart
            if (span < MIN_SESSION_MS) {
                if (span > 0) excluded.fragmentMs += span
                return
            }
            // 名称解析失败（已卸载/被冻结的应用）不再丢弃整段会话——
            // 用包名兜底，时长不能因为拿不到显示名就蒸发。
            val name = appNameOf(pkg) ?: pkg
            completed.add(
                UsageSessionExtractor.Session(
                    packageName = pkg,
                    appName = name,
                    start = clippedStart,
                    end = clippedEnd,
                    duration = span,
                )
            )
        }

        /** 停留时长记账：只统计 [clipStart, toMs] 内的部分。 */
        fun endIdle(at: Long) {
            if (lockscreenSince >= 0) {
                excluded.lockscreenMs += maxOf(
                    0L, minOf(at, toMs) - maxOf(lockscreenSince, clipStart)
                )
                lockscreenSince = -1L
            }
            if (launcherSince >= 0) {
                excluded.launcherMs += maxOf(
                    0L, minOf(at, toMs) - maxOf(launcherSince, clipStart)
                )
                launcherSince = -1L
            }
            if (selfSince >= 0) {
                excluded.selfMs += maxOf(
                    0L, minOf(at, toMs) - maxOf(selfSince, clipStart)
                )
                selfSince = -1L
            }
            if (overlaySince >= 0) {
                excluded.overlayMs += maxOf(
                    0L, minOf(at, toMs) - maxOf(overlaySince, clipStart)
                )
                overlaySince = -1L
            }
        }

        fun closeAll(at: Long) {
            if (openSessions.isEmpty()) return
            for ((pkg, start) in openSessions) {
                emit(pkg, start, at)
            }
            openSessions.clear()
        }

        fun handleEvent(event: UsageEvents.Event) {
            val ts = event.timeStamp
            if (ts <= feedFloorTs) return // 上一轮已处理的边界事件，跳过
            when (event.eventType) {
                // 熄屏 / 锁屏：所有前台会话立即收尾
                // SCREEN_NON_INTERACTIVE = 16, KEYGUARD_SHOWN = 17（API 28+ 才会下发）
                16, 17 -> {
                    lastForegroundPackage =
                        openSessions.keys.firstOrNull() ?: lastForegroundPackage
                    endIdle(ts)
                    closeAll(ts)
                    // 锁屏可见开始。只认 KEYGUARD_SHOWN（亮屏锁屏）：MIUI 的
                    // 「锁屏」分类计的是锁屏可见时间，熄屏黑屏不计——从
                    // SCREEN_NON_INTERACTIVE 起算会把揣在兜里的黑屏也算进去，
                    // 口径合计反而高过系统。
                    if (event.eventType == 17 && lockscreenSince < 0) {
                        lockscreenSince = ts
                    }
                }
                // KEYGUARD_HIDDEN = 18：解锁。部分 ROM 解锁后不会重新发
                // ACTIVITY_RESUMED，如果不在这里恢复，亮屏后的使用会丢到
                // 下一次 App 切换，整体时长就会「总是短一点」。
                // 解锁即锁屏可见结束；之后用户先落在桌面：仅当没有任何
                // 应用会话打开时才开始桌面停留记账（有会话打开说明恢复
                // 的是应用，不是桌面）。
                18 -> {
                    endIdle(ts)
                    val pkg = lastForegroundPackage
                    if (pkg != null && openSessions.isEmpty()) {
                        openSessions[pkg] = ts
                    } else if (openSessions.isEmpty()) {
                        launcherSince = ts
                    }
                }
                // ACTIVITY_RESUMED (与 MOVE_TO_FOREGROUND 同值 = 1)
                1 -> {
                    val pkg = event.packageName ?: return
                    // 任何新的前台信号都结束上一段独立停留（锁屏/桌面/
                    // 本应用/系统界面）。个别 ROM 漏发解锁事件时，
                    // RESUMED 本身就是锁屏结束的信号。
                    endIdle(ts)
                    // 桌面 / 本 App：用户已经离开上一个应用。先结算，
                    // 再为桌面/本应用本身开始停留记账。
                    if (isExitPackage(pkg)) {
                        closeAll(ts)
                        lastForegroundPackage = null
                        if (pkg == selfPackage) selfSince = ts else launcherSince = ts
                        return
                    }
                    // 输入法、通知面板等覆盖层不结束当前 App 的使用。
                    // 仅当没有任何应用会话时，覆盖层才算独立停留
                    // （覆盖在应用上的键盘/通知面板属于应用使用时段）。
                    if (isOverlayPackage(pkg)) {
                        if (openSessions.isEmpty()) overlaySince = ts
                        return
                    }
                    // 别的应用还在前台却没收到 PAUSED，说明事件丢失，就地收尾
                    val iter = openSessions.iterator()
                    while (iter.hasNext()) {
                        val entry = iter.next()
                        if (entry.key != pkg) {
                            emit(entry.key, entry.value, ts)
                            iter.remove()
                        }
                    }
                    // 同一个应用重新 resume，说明上一段中间断过
                    openSessions.remove(pkg)?.let { emit(pkg, it, ts) }
                    openSessions[pkg] = ts
                    lastForegroundPackage = pkg
                }
                // ACTIVITY_PAUSED (与 MOVE_TO_BACKGROUND 同值 = 2)
                // ACTIVITY_STOPPED = 23（API 29+）：部分 ROM 只发 STOPPED
                // 不发 PAUSED，不处理的话会话会一直挂到查询结束，
                // 表现为某条记录被拉长到整点/午夜。
                2, 23 -> {
                    val pkg = event.packageName ?: return
                    // 先判「离开」（桌面/本应用）：PackageFilters 里本应用同时
                    // 也算忽略包，顺序颠倒会走到覆盖层分支。
                    if (isExitPackage(pkg)) return
                    if (isOverlayPackage(pkg)) {
                        // 覆盖层收起：结束它的独立停留记账
                        if (overlaySince >= 0) endIdle(ts)
                        return
                    }
                    val start = openSessions.remove(pkg)
                    if (start != null) emit(pkg, start, ts)
                }
            }
        }

        val queryFrom = if (lastEventTs >= 0) lastEventTs + 1 else initialFrom
        if (queryFrom < toMs) {
            // 分块查询，避免部分 ROM 对单次 queryEvents 返回的事件数量设上限
            var chunkStart = queryFrom
            while (chunkStart < toMs) {
                val chunkEnd = minOf(chunkStart + CHUNK_MS, toMs)
                var failed = false
                try {
                    val events = usageStatsManager.queryEvents(chunkStart, chunkEnd)
                    while (events.hasNextEvent()) {
                        events.getNextEvent(event)
                        handleEvent(event)
                    }
                } catch (e: Exception) {
                    Log.w(
                        TAG,
                        "Error iterating usage events [$chunkStart, $chunkEnd]: ${e.message}"
                    )
                    failed = true
                }
                if (failed) {
                    // 查询失败时绝不能推进 lastEventTs。无状态版下一轮会重查整个
                    // 窗口，增量版不会——推进了就等于把这一整块（最长 12 小时）
                    // 的事件永久跳过，目标记录会整段消失。
                    if (chunkStart == failedChunkStart) {
                        chunkRetryCount++
                    } else {
                        failedChunkStart = chunkStart
                        chunkRetryCount = 1
                    }
                    if (chunkRetryCount < MAX_CHUNK_RETRIES) {
                        break // 本轮放弃，下次 feed 从同一位置重查
                    }
                    // 连续失败到上限：宁可跳过也不能让追踪器永久卡死在这一块。
                    Log.w(
                        TAG,
                        "chunk [$chunkStart, $chunkEnd) failed $chunkRetryCount times, skipping"
                    )
                    chunkRetryCount = 0
                } else {
                    chunkRetryCount = 0
                }
                lastEventTs = chunkEnd - 1
                chunkStart = chunkEnd
            }
        }

        if (flushOpenAt > 0) {
            // 目标结束：打开中的会话以该时刻真实收尾，否则这段使用会丢
            endIdle(flushOpenAt)
            closeAll(flushOpenAt)
        }

        return UsageSessionExtractor.Feed(completed, excluded)
    }

    private fun appNameOf(pkg: String): String? {
        if (appNameCache.containsKey(pkg)) return appNameCache[pkg]
        val name = try {
            val info = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(info).toString()
        } catch (e: Exception) {
            null // 已卸载的包
        }
        appNameCache[pkg] = name
        return name
    }

    /**
     * 覆盖层（输入法 / 通知面板 / 系统弹窗 / 语音助理）。
     *
     * 判定委托给 [PackageFilters]。此前这里自建了一份子串规则，和
     * PackageFilters 的精确包名表对不上——小米上的百度输入法
     * （com.baidu.input_mi）两个子串都不含，于是它进了时间轴、却进不了
     * 目标报告，两条轨道的口径直接分叉。
     */
    private fun isOverlayPackage(pkg: String): Boolean =
        PackageFilters.isIgnoredPackage(pkg, selfPackage)

    /**
     * 桌面 / 本 App 是「离开当前应用」的信号，不是覆盖层。
     *
     * 之前把本 App 当成 overlay 直接 continue，用户打开时光锚时上一个
     * App 的会话不会结束，会一直算到下一次切换；桌面也没有显式收尾。
     * 这里把两者都当成 exit：先结算所有打开中的会话，再忽略它们本身。
     */
    private fun isExitPackage(pkg: String): Boolean =
        PackageFilters.isAppExitPackage(pkg, selfPackage)
}
