package com.looksee.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import android.widget.RemoteViews
import java.util.Calendar

/**
 * 「今日专注」桌面小部件。
 *
 * 展示三行信息：
 * - 今日使用总时长（UsageStats 轨道，goalId IS NULL，避免与目标记录双算）
 * - 有效时长（打了「有效」语义标签的 UsageStats 记录之和）
 * - 进行中目标与倒计时（读 [UsageCollectorService.GOAL_PREFS_NAME]，
 *   与前台通知同源，MainActivity.setActiveGoal 写入）
 *
 * 刷新时机：
 * - App onResume（数据可能刚同步过）；
 * - 目标开始/结束（setActiveGoal）；
 * - 系统兜底 updatePeriodMillis（30 分钟下限）。
 *
 * 读取方式：小部件与 App 同进程，直接以只读模式打开 Drift 的
 * SQLite 文件跑聚合 SQL——不碰 user_version，只读不写，
 * 与 AppUsageDatabase 的「原生侧不拥有 schema」原则一致。
 * 数据库尚未创建（新装 App 先加了小部件）时显示占位，不崩溃。
 */
class FocusWidgetProvider : AppWidgetProvider() {

    companion object {
        private const val TAG = "FocusWidget"

        /** 让所有已添加的桌面小部件立刻刷新（App 内数据变化后调用） */
        fun requestUpdate(context: Context) {
            try {
                val manager = AppWidgetManager.getInstance(context) ?: return
                val ids = manager.getAppWidgetIds(
                    ComponentName(context, FocusWidgetProvider::class.java)
                )
                if (ids.isEmpty()) return
                val views = buildViews(context)
                for (id in ids) manager.updateAppWidget(id, views)
            } catch (e: Exception) {
                Log.w(TAG, "widget update failed: ${e.message}")
            }
        }

        private fun buildViews(context: Context): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_focus)

            // 点击小部件打开 App
            val launch = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.widget_root, launch)

            val data = readTodayData(context)
            views.setTextViewText(R.id.widget_total, data.totalText)
            views.setTextViewText(R.id.widget_effective, data.effectiveText)
            views.setTextViewText(R.id.widget_goal, data.goalText)
            return views
        }

        private fun readTodayData(context: Context): WidgetData {
            // -1 = 读不到（库里没数据/数据库还没建），显示占位；0 起是真实值
            var totalMin = -1L
            var effectiveMin = -1L

            // 与写入方同口径：date 列存「本地零点 / 1000」（Unix 秒）
            val cal = Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, 0)
                set(Calendar.MINUTE, 0)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }
            val todayZeroSec = cal.timeInMillis / 1000

            try {
                val file = AppUsageDatabase.getDatabaseFile(context)
                if (file.exists()) {
                    val db = SQLiteDatabase.openDatabase(
                        file.absolutePath, null, SQLiteDatabase.OPEN_READONLY,
                    )
                    try {
                        totalMin = db.compileStatement(
                            "SELECT COALESCE(SUM(duration), 0) FROM app_usage_records " +
                                "WHERE goal_id IS NULL AND date = ?",
                        ).use { stmt ->
                            stmt.bindLong(1, todayZeroSec)
                            stmt.simpleQueryForLong() / 60_000
                        }
                        // 有效时长：只统计贴了「有效」语义标签的记录。
                        // 用 id IN (...) 去重，一条记录贴多个有效标签不会翻倍。
                        effectiveMin = db.compileStatement(
                            "SELECT COALESCE(SUM(duration), 0) FROM app_usage_records " +
                                "WHERE goal_id IS NULL AND date = ? AND id IN (" +
                                "  SELECT m.record_id FROM record_label_mappings m" +
                                "  JOIN user_labels l ON l.id = m.label_id" +
                                "  WHERE l.is_effective = 1)",
                        ).use { stmt ->
                            stmt.bindLong(1, todayZeroSec)
                            stmt.simpleQueryForLong() / 60_000
                        }
                    } finally {
                        db.close()
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "read today data failed: ${e.message}")
            }

            val totalText = when {
                totalMin < 0 -> "今日使用 —"
                totalMin >= 60 -> "今日使用 ${totalMin / 60}小时${totalMin % 60}分"
                else -> "今日使用 ${totalMin}分钟"
            }
            val effectiveText = when {
                effectiveMin < 0 -> "有效 —"
                else -> "有效 ${effectiveMin}分钟"
            }

            // 进行中目标与前台通知同源
            val prefs = context.getSharedPreferences(
                UsageCollectorService.GOAL_PREFS_NAME, Context.MODE_PRIVATE,
            )
            val title = prefs.getString(UsageCollectorService.KEY_GOAL_TITLE, null)
            val startTs = prefs.getLong(UsageCollectorService.KEY_GOAL_START_TS, 0L)
            val endTs = prefs.getLong(UsageCollectorService.KEY_GOAL_END_TS, 0L)
            val now = System.currentTimeMillis()
            val goalText = when {
                title.isNullOrEmpty() -> "暂无进行中的目标 · 点击开始"
                endTs <= 0L ->
                    "专注中：$title · 已进行 ${((now - startTs) / 60_000).coerceAtLeast(0)} 分钟"
                now < endTs ->
                    "专注中：$title · 剩余 ${((endTs - now) / 60_000).coerceAtLeast(0)} 分钟"
                else -> "专注中：$title · 已超出计划"
            }
            return WidgetData(totalText, effectiveText, goalText)
        }
    }

    data class WidgetData(
        val totalText: String,
        val effectiveText: String,
        val goalText: String,
    )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val views = buildViews(context)
        for (id in appWidgetIds) appWidgetManager.updateAppWidget(id, views)
    }
}
