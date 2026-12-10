package com.lvguo.video.data

import android.content.Context
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * 检查更新真实现（9.10/12.6，对齐 Flutter
 * lib/app_update.dart + lib/ui/update_prompt.dart 的
 * 语义）：Flutter 版端点由 Go 核心构建注入
 * （native/core/app_update.go 的 nativeUpdateServer，
 * 仓库内为空、未配置即报错），Android 原生版改查
 * 本项目 GitHub Releases 最新发布——只发一个 GET
 * 取 tag 与发布页地址，不带任何设备/账号数据
 * （同 Flutter「只取版本」口径）。版本比较按
 * 语义化三段数字（tag 可带 v 前缀与 +build 后缀，
 * 后缀只在三段相等时作 tie-break）；忽略此版本 /
 * 不再提醒两档持久化同 Flutter local_store 的
 * ignoredUpdate / checkUpdates。
 */
object UpdateChecker {
    private const val PREFS = "app_update"
    private const val KEY_IGNORED = "ignoredUpdate"
    private const val KEY_ENABLED = "checkUpdates"
    private const val LATEST_URL =
        "https://api.github.com/repos/chengbut/lvguo-video" +
            "/releases/latest"
    private const val RELEASE_PREFIX =
        "https://github.com/chengbut/lvguo-video/releases/"

    data class Update(val version: String, val url: String)

    sealed class Result {
        data class Available(val update: Update) : Result()
        object UpToDate : Result()
        data class Failed(val message: String) : Result()
    }

    fun currentVersion(context: Context): String =
        runCatching {
            context.applicationContext.packageManager
                .getPackageInfo(
                    context.applicationContext.packageName, 0,
                ).versionName ?: ""
        }.getOrDefault("")

    fun checkEnabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY_ENABLED, true)

    fun setCheckEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
    }

    fun ignoredVersion(context: Context): String =
        prefs(context).getString(KEY_IGNORED, "") ?: ""

    fun ignoreVersion(context: Context, version: String) {
        prefs(context).edit().putString(KEY_IGNORED, version).apply()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(
            PREFS, Context.MODE_PRIVATE,
        )

    /**
     * 同步检查（调用方放 IO 线程）。manual=false 时
     * 尊重「不再提醒」与「忽略此版本」（同 Flutter
     * 启动检查）；手动检查恒查、恒报。
     */
    fun check(context: Context, manual: Boolean): Result {
        if (!manual && !checkEnabled(context)) return Result.UpToDate
        val current = currentVersion(context)
        if (parseVersion(current) == null) {
            return Result.Failed("应用版本号无效")
        }
        val body = try {
            fetchLatest()
        } catch (e: Exception) {
            return Result.Failed(
                "检查更新失败：${e.message ?: "网络错误"}",
            )
        }
        val json = runCatching { JSONObject(body) }.getOrNull()
            ?: return Result.Failed("更新服务器没有返回有效数据")
        val tag = json.optString("tag_name").trim()
        val version = tag.removePrefix("v").removePrefix("V")
        if (parseVersion(version) == null) {
            return Result.Failed("更新服务器没有返回有效的版本号")
        }
        if (compareVersions(version, current) <= 0) {
            return Result.UpToDate
        }
        val url = json.optString("html_url").trim()
        if (!url.startsWith(RELEASE_PREFIX)) {
            return Result.Failed(
                "更新服务器返回的发布页不属于本项目，已忽略",
            )
        }
        if (!manual && version == ignoredVersion(context)) {
            return Result.UpToDate
        }
        return Result.Available(Update(version, url))
    }

    private fun fetchLatest(): String {
        // 走全局代理设置（9.8 同口径）；只 GET 版本信息
        val conn = ProxySettings.openHttp(LATEST_URL)
        conn.connectTimeout = 10_000
        conn.readTimeout = 10_000
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "LvguoVideo Android")
        try {
            val code = conn.responseCode
            if (code != HttpURLConnection.HTTP_OK) {
                throw Exception("HTTP $code")
            }
            return conn.inputStream.use {
                it.readBytes().take(64 * 1024)
                    .toByteArray().toString(Charsets.UTF_8)
            }
        } finally {
            conn.disconnect()
        }
    }

    /** "2.4.4" / "2.4.4+12" → [2,4,4,12]；无效返回 null。 */
    fun parseVersion(raw: String): List<Int>? {
        val match = Regex("""^(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$""")
            .matchEntire(raw.trim()) ?: return null
        return listOf(
            match.groupValues[1].toInt(),
            match.groupValues[2].toInt(),
            match.groupValues[3].toInt(),
            match.groupValues[4].toIntOrNull() ?: 0,
        )
    }

    fun compareVersions(a: String, b: String): Int {
        val left = parseVersion(a) ?: return -1
        val right = parseVersion(b) ?: return 1
        for (i in left.indices) {
            if (left[i] != right[i]) return left[i] - right[i]
        }
        return 0
    }
}
