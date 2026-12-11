package com.lvguo.video.data

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import com.lvguo.video.BuildConfig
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
 *
 * 自动更新（用户定：自动下载）：除 tag/发布页外再解析
 * assets[] 与发布说明 body，按设备形态（tv flavor 或
 * TV 设备 → 名字含 tv 的 .apk；手机 → 不含 tv 的 .apk）
 * 选安装包资产，下载/校验/安装在 UpdateDownloader，
 * 界面流程在 ui/UpdateFlow。资产下载地址只认本仓库
 * releases/download 前缀，防发布数据被篡改时下到外站。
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
    private const val DOWNLOAD_PREFIX =
        "https://github.com/chengbut/lvguo-video" +
            "/releases/download/"

    /** 发布资产里的一个安装包（GitHub assets[] 一项）。 */
    data class Asset(
        val name: String,
        val downloadUrl: String,
        val size: Long,
        /** "sha256:<hex>" 解析出的小写 hex；无则 null。 */
        val sha256: String?,
    )

    data class Update(
        val version: String,
        /** 发布页地址（无匹配安装包时的兜底入口）。 */
        val url: String,
        /** 发布说明（body 原文，截断防超长）。 */
        val notes: String = "",
        /** 按设备形态选中的安装包；无匹配资产时 null。 */
        val asset: Asset? = null,
    )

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
        } catch (e: HttpStatusException) {
            return Result.Failed(
                if (e.code == 403 || e.code == 429) {
                    "检查更新被 GitHub 限流（HTTP ${e.code}），" +
                        "稍后再试"
                } else {
                    "检查更新失败：HTTP ${e.code}"
                },
            )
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
        val notes = json.optString("body").trim()
            .take(MAX_NOTES_CHARS)
        return Result.Available(
            Update(
                version = version,
                url = url,
                notes = notes,
                asset = pickAsset(context, parseAssets(json)),
            ),
        )
    }

    private const val MAX_NOTES_CHARS = 4000

    private class HttpStatusException(val code: Int) :
        Exception("HTTP $code")

    /** 解析 assets[]：只留 .apk 且下载地址属本仓库的项，坏项跳过不崩。 */
    private fun parseAssets(json: JSONObject): List<Asset> {
        val array = json.optJSONArray("assets") ?: return emptyList()
        val assets = mutableListOf<Asset>()
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            val name = item.optString("name").trim()
            if (!name.lowercase().endsWith(".apk")) continue
            val downloadUrl =
                item.optString("browser_download_url").trim()
            if (!isTrustedDownloadUrl(downloadUrl)) continue
            val digest = item.optString("digest").trim()
                .lowercase()
                .removePrefix("sha256:")
                .takeIf { it.matches(Regex("[0-9a-f]{64}")) }
            assets += Asset(
                name = name,
                downloadUrl = downloadUrl,
                size = item.optLong("size", 0L),
                sha256 = digest,
            )
        }
        return assets
    }

    /** 下载地址只认本仓库 releases/download 前缀（https + github.com）。 */
    fun isTrustedDownloadUrl(url: String): Boolean {
        if (!url.startsWith(DOWNLOAD_PREFIX)) return false
        val parsed = runCatching { URL(url) }.getOrNull()
            ?: return false
        return parsed.protocol == "https" &&
            parsed.host == "github.com" &&
            parsed.path.startsWith(
                "/chengbut/lvguo-video/releases/download/",
            )
    }

    /**
     * 按设备形态选包：TV（tv flavor 或 TV 设备）→ 名字含
     * tv 的 .apk；手机 → 不含 tv 的 .apk（优先名字含
     * phone、其次 android）。命名形如
     * lvguo-<版本>-android-phone.apk / -android-tv.apk。
     * 无匹配返回 null，界面回退到打开发布页。
     */
    private fun pickAsset(
        context: Context,
        assets: List<Asset>,
    ): Asset? {
        if (assets.isEmpty()) return null
        return if (isTvFormFactor(context)) {
            assets.filter { it.name.lowercase().contains("tv") }
                .minByOrNull { it.name.length }
        } else {
            assets.filter { !it.name.lowercase().contains("tv") }
                .minWithOrNull(
                    compareBy<Asset>(
                        { asset: Asset ->
                            val lower = asset.name.lowercase()
                            when {
                                lower.contains("phone") -> 0
                                lower.contains("android") -> 1
                                else -> 2
                            }
                        },
                        { it.name.length },
                    ),
                )
        }
    }

    /** tv flavor 或 TV 设备（UiMode 电视模式 / leanback 特性，同 ui.isTvDevice 口径）。 */
    private fun isTvFormFactor(context: Context): Boolean {
        if (BuildConfig.FLAVOR == "tv") return true
        val appContext = context.applicationContext
        val uiMode = appContext
            .getSystemService(Context.UI_MODE_SERVICE)
            as? UiModeManager
        if (uiMode?.currentModeType ==
            Configuration.UI_MODE_TYPE_TELEVISION
        ) {
            return true
        }
        return appContext.packageManager
            .hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    /**
     * 取最新发布 JSON。直连 api.github.com 在部分网络
     * 下超时（用户实测 github.com 直连超时），直连短
     * 超时失败后自动换公共镜像（与 UpdateDownloader
     * 同批，2026-12-11 实测 gh-proxy.com / gh.noki.icu
     * 可代理 API）。镜像返回内容仍走下方 tag/资产
     * 地址白名单校验，安装包另有 size+sha256 校验。
     */
    private fun fetchLatest(): String {
        val urls = listOf(LATEST_URL) + listOf(
            "https://gh-proxy.com/",
            "https://gh.noki.icu/",
            "https://ghproxy.vip/",
        ).map { it + LATEST_URL }
        var lastError: Exception? = null
        for ((index, url) in urls.withIndex()) {
            try {
                return fetchLatestFrom(url, direct = index == 0)
            } catch (e: Exception) {
                lastError = e
            }
        }
        throw lastError ?: Exception("网络错误")
    }

    private fun fetchLatestFrom(
        url: String,
        direct: Boolean,
    ): String {
        // 走全局代理设置（9.8 同口径）；只 GET 版本信息
        val conn = ProxySettings.openHttp(url)
        conn.connectTimeout = if (direct) 8_000 else 15_000
        conn.readTimeout = 15_000
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "LvguoVideo Android")
        try {
            val code = conn.responseCode
            if (code != HttpURLConnection.HTTP_OK) {
                throw HttpStatusException(code)
            }
            // 含发布说明 + assets 列表，64K 可能截断 JSON
            val body = conn.inputStream.use {
                it.readBytes().take(512 * 1024)
                    .toByteArray().toString(Charsets.UTF_8)
            }
            // 镜像限流时可能 200 回错误 JSON，验 tag 再认
            val tag = runCatching {
                JSONObject(body).optString("tag_name")
            }.getOrDefault("")
            if (tag.isBlank()) {
                throw Exception("更新服务器没有返回有效数据")
            }
            return body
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
