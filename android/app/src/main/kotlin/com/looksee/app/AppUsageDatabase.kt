package com.looksee.app

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import java.io.File

/**
 * 原生侧对 Drift 数据库的只写辅助类。
 *
 * ⚠️ 重要：必须和 Flutter Drift 打开完全相同的文件
 *
 * drift_flutter 0.1.0 的 native.dart 源码：
 *   val dbFolder = await getApplicationDocumentsDirectory()  // Android: /data/data/<pkg>/app_flutter/
 *   val file = File(p.join(dbFolder.path, '$name.sqlite'))   // looksee_db.sqlite
 *
 * 因此实际路径是：/data/data/com.looksee.app/app_flutter/looksee_db.sqlite
 *
 * 为什么不再继承 SQLiteOpenHelper：
 * Drift 用 SQLite 的 `PRAGMA user_version` 保存 schema 版本（当前为 8）。
 * SQLiteOpenHelper 会用构造参数里的版本去比对，一旦它比库里的版本小，
 * 就会走 onDowngrade；默认实现直接抛 SQLiteException，导致目标记录
 * **静默写不进去**。反过来，如果原生先打开旧库并把版本改成新值，Drift
 * 又会跳过真正的迁移。原生侧不拥有 schema，就不应该参与版本管理，
 * 这里直接 openDatabase，完全不碰 user_version。
 */
class AppUsageDatabase(private val context: Context) {

    companion object {
        private const val TAG = "AppUsageDatabase"
        private const val TABLE_APP_USAGE = "app_usage_records"

        /** 写库重试：Drift 侧的写事务通常几十毫秒内结束，2 次重试足够 */
        private const val MAX_INSERT_ATTEMPTS = 3
        private const val INSERT_RETRY_DELAY_MS = 60L

        /**
         * 计算与 drift_flutter driftDatabase(name: 'looksee_db') 完全一致的数据库文件路径
         *
         * drift_flutter native.dart:
         *   getApplicationDocumentsDirectory() on Android
         *   → context.getFilesDir().parentFile + "/app_flutter"
         *   file = dbFolder + "/looksee_db.sqlite"
         */
        fun getDatabaseFile(context: Context): File {
            // Android 上 Flutter 的 getApplicationDocumentsDirectory() 返回 /data/data/<pkg>/app_flutter
            // 这和 context.filesDir.parentFile + "/app_flutter" 等价
            val appFlutterDir = File(context.filesDir.parentFile, "app_flutter")
            if (!appFlutterDir.exists()) {
                appFlutterDir.mkdirs()
            }
            val id = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getString("flutter.timeanchor_profile", "").orEmpty()
            val suffix = if (id.matches(Regex("[a-f0-9]{64}"))) "_$id" else ""
            return File(appFlutterDir, "looksee_db$suffix.sqlite")
        }
    }

    private var database: SQLiteDatabase? = null

    /**
     * 懒打开。数据库文件由 Flutter/Drift 创建；这里只用读写模式打开，
     * 不创建、不升级、不改 user_version。
     */
    @Synchronized
    private fun db(): SQLiteDatabase {
        val file = getDatabaseFile(context)
        database?.let {
            if (it.isOpen && it.path == file.absolutePath) return it
            it.close()
            database = null
        }
        Log.d(TAG, "Opening database: ${file.absolutePath}")
        val opened = SQLiteDatabase.openDatabase(
            file.absolutePath,
            null,
            SQLiteDatabase.OPEN_READWRITE
        )
        // 这个文件和 Flutter 侧的 Drift 共用：Drift 做「清库+重建」写事务时，
        // 原生这条连接的 insert 会拿到 SQLITE_BUSY。SQLite 默认 busy timeout
        // 是 0（立刻失败），而 SQLiteDatabase.insert() 失败时只返回 -1、不抛
        // 异常——记录就此静默消失。等锁 + 重试，两层兜住。
        try {
            opened.execSQL("PRAGMA busy_timeout = 5000")
        } catch (e: Exception) {
            Log.w(TAG, "Failed to set busy_timeout: ${e.message}")
        }
        database = opened
        return opened
    }

    /**
     * 插入使用记录。
     *
     * 注意：Drift 的 DateTimeColumn 默认以 Unix 秒存储，所以 date 参数
     * 必须是「当天零点 / 1000」；startTime/endTime 仍是毫秒。
     */
    fun insertUsageRecord(
        packageName: String,
        appName: String,
        appCategory: String,
        startTime: Long,
        endTime: Long,
        duration: Long,
        date: Long,
        goalId: Int
    ): Long {
        val values = ContentValues().apply {
            put("package_name", packageName)
            put("app_name", appName)
            put("app_category", appCategory.ifEmpty { "other" })
            put("start_time", startTime)
            put("end_time", endTime)
            put("duration", duration)
            put("date", date)
            put("launch_count", 0)
            put("goal_id", if (goalId > 0) goalId else null)
        }

        val rowId = insertWithRetry(values)
        if (rowId < 0) {
            Log.e(TAG, "Insert failed after retries, pkg=$packageName, goalId=$goalId")
        } else {
            Log.d(TAG, "Inserted record rowId=$rowId, pkg=$packageName, goalId=$goalId")
        }
        return rowId
    }

    /**
     * 带重试的插入。
     *
     * [SQLiteDatabase.insert] 内部会把异常吞成 -1，所以「返回 -1」与
     * 「抛 SQLiteException」都要当作可重试处理——数据库被 Drift 的事务
     * 短暂锁住是正常现象（每天重建时间轴、清库时都会发生），重试两次
     * 基本都能落库，比静默丢一段目标记录好得多。
     */
    private fun insertWithRetry(values: ContentValues): Long {
        var lastError: String? = null
        repeat(MAX_INSERT_ATTEMPTS) { attempt ->
            try {
                val rowId = db().insert(TABLE_APP_USAGE, null, values)
                if (rowId >= 0) return rowId
                lastError = "insert() returned -1"
            } catch (e: Exception) {
                lastError = e.message
            }
            if (attempt < MAX_INSERT_ATTEMPTS - 1) {
                try {
                    Thread.sleep(INSERT_RETRY_DELAY_MS)
                } catch (_: InterruptedException) {
                }
            }
        }
        Log.w(TAG, "insertWithRetry gave up: $lastError")
        return -1L
    }

    /**
     * 查询目标信息
     */
    fun getGoalById(goalId: Int): GoalInfo? {
        val query = "SELECT id, title, status FROM goals WHERE id = ? LIMIT 1"
        db().rawQuery(query, arrayOf(goalId.toString())).use { cursor ->
            return if (cursor.moveToFirst()) {
                GoalInfo(
                    id = cursor.getInt(0),
                    title = cursor.getString(1),
                    status = cursor.getString(2)
                )
            } else {
                null
            }
        }
    }

    @Synchronized
    fun close() {
        database?.close()
        database = null
    }
}

/**
 * 目标信息数据类
 */
data class GoalInfo(
    val id: Int,
    val title: String,
    val status: String
)
