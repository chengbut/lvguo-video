package com.lvguo.video.data

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import com.lvguo.video.BuildConfig
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Callable
import java.util.concurrent.Executors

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
    private const val KEY_IGNORED_DIGEST = "ignoredUpdateDigest"
    private const val KEY_ENABLED = "checkUpdates"
    // 同 versionName 更新（tag 不变、资产换包，如 2.5.2/252→253）：
    // 已安装资产的 sha256 指纹，安装拉起时由 UpdateDownloader 写入；
    // 无记录时用本机已装 APK 自哈希比对（见 ownApkDigest）。
    private const val KEY_INSTALLED_DIGEST = "installedAssetDigest"
    private const val KEY_INSTALLED_VERSION = "installedAssetVersion"
    private const val KEY_OWN_DIGEST = "ownApkDigest"
    private const val KEY_OWN_STAMP = "ownApkStamp"
    // 全线路校验都不过的资产 digest：自动检查不再反复
    // 自动下载同一坏包（手动检查仍可重试）。
    private const val KEY_REJECTED_DIGEST = "rejectedAssetDigest"
    private const val LATEST_URL =
        "https://api.github.com/repos/chengbut/lvguo-video" +
            "/releases/latest"
    // TV 独立版本号/独立 tag（tv-v<版本>）：TV 更新查
    // releases 列表找最新 tv-v*；手机保持 latest（发布脚本
    // --latest 只标手机 tag），latest 若被误标成 tv tag
    // 再回退列表找手机 tag。两边互不误读对方版本。
    // 列表分页查（见 fetchFromList）：per_page=100、
    // 最多翻 3 页找本形态 tag，手机发布再密也不会把
    // tv-v* 挤出可查范围；每页限读 LIST_MAX_BYTES，
    // 总读量有界，查不到 fail-closed 不凑对方版本。
    private const val LIST_URL =
        "https://api.github.com/repos/chengbut/lvguo-video" +
            "/releases?per_page=100"
    private const val LIST_PAGE_SIZE = 100
    private const val LIST_MAX_PAGES = 3
    private const val RELEASE_PREFIX =
        "https://github.com/chengbut/lvguo-video/releases/"
    private const val DOWNLOAD_PREFIX =
        "https://github.com/chengbut/lvguo-video" +
            "/releases/download/"

    /**
     * 公共 GitHub 镜像前缀（检查与下载共用这一份，防
     * 两处清单漂移）。GitHub 直连在部分网络下会超时
     * （用户实测 github.com:443 连接 15s 超时），镜像
     * 只作传输：检查结果仍走 tag/资产地址白名单，安装
     * 包另有 size+sha256+包信息校验，镜像篡改/截断会
     * 被拦下。303（2026-12-15）实测换线：gh.ddlc.top
     * DNS 死、ghproxy.net 超时、mirror.ghproxy.com
     * 断连、ghps.cc 403，四条死线全删；换入实测
     * API+APK Range 双通的 gh-proxy.org，及 APK
     * Range 通的 gh.idayer.com、ghproxy.xyz。检查/
     * 下载/模块商店共用本表多线竞速，任一失效自动
     * 切其余线路，原有更新不依赖单镜像。
     * 2026-12-16 复测（tv-v1.0.4 资产 Range + API）：
     * gh-proxy.com/.org 双通最快排前；ghproxy.vip、
     * ghproxy.xyz APK 通（API 分别限流透传/无效）；
     * gh.noki.icu 只通 API、APK 超时，垫底只供检查
     * 竞速；ghfast.top 双死、gh.idayer.com 双 429，
     * 两条死线删除，免得串行兜底在死线上耗超时。
     */
    val MIRROR_PREFIXES = listOf(
        "https://gh-proxy.com/",
        "https://gh-proxy.org/",
        "https://ghproxy.vip/",
        "https://ghproxy.xyz/",
        "https://gh.noki.icu/",
    )

    /** 发布资产里的一个安装包（GitHub assets[] 一项）。 */
    data class Asset(
        val name: String,
        val downloadUrl: String,
        val size: Long,
        /** "sha256:<hex>" 解析出的小写 hex；无则 null。 */
        val sha256: String?,
        /** 资产 updated_at（ISO8601）；判镜像新旧用。 */
        val updatedAt: String = "",
    )

    data class Update(
        val version: String,
        /** 发布页地址（无匹配安装包时的兜底入口）。 */
        val url: String,
        /** 发布说明（body 只截本次变动段，见 currentReleaseNotes）。 */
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

    fun currentVersionCode(context: Context): Long =
        runCatching {
            val info = context.applicationContext.packageManager
                .getPackageInfo(
                    context.applicationContext.packageName, 0,
                )
            if (Build.VERSION.SDK_INT >= 28) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION") info.versionCode.toLong()
            }
        }.getOrDefault(0L)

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

    /**
     * 忽略一个具体更新：带资产时按 sha256 记（同 versionName
     * 换包后 digest 变了还会再提醒，不会被旧忽略误杀）；
     * 无资产时退回按版本号记。
     */
    fun ignoreUpdate(context: Context, update: Update) {
        val digest = update.asset?.sha256
        if (digest != null) {
            prefs(context).edit()
                .putString(KEY_IGNORED_DIGEST, digest).apply()
        } else {
            ignoreVersion(context, update.version)
        }
    }

    /**
     * 记录「这个资产已拉起安装」（UpdateDownloader.installApk
     * 校验通过并拉起系统安装器后调用）。装完后同 versionName
     * 检查比对到同一 digest 即不再提醒，防同版本 nag 循环。
     * 只下载未安装不记——否则用户取消安装后就再也收不到提醒。
     */
    fun recordRejectedAsset(context: Context, update: Update) {
        val digest = update.asset?.sha256 ?: return
        prefs(context).edit()
            .putString(KEY_REJECTED_DIGEST, digest).apply()
    }

    fun recordInstalledAsset(context: Context, update: Update) {
        val digest = update.asset?.sha256 ?: return
        prefs(context).edit()
            .putString(KEY_INSTALLED_DIGEST, digest)
            .putString(KEY_INSTALLED_VERSION, update.version)
            .apply()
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
    /** 检查更新入口（260 日记覆盖：结果必记一条，更新
     *  问题在日记里可查，不再静默）。 */
    fun check(context: Context, manual: Boolean): Result {
        if (manual) {
            // 手动检查即用户明确要更新：清掉坏包抑制，
            // 免得自动检查一直被旧记录压住不提醒。
            prefs(context).edit()
                .remove(KEY_REJECTED_DIGEST).apply()
        }
        lastCheckDetail = ""
        val result = checkInternal(context, manual)
        DiaryStore.add(
            "检查更新（${if (manual) "手动" else "自动"}）" +
                "当前 ${currentVersion(context)}" +
                "(${currentVersionCode(context)})：" +
                when (result) {
                    is Result.Available ->
                        "有新包 ${result.update.version}" +
                            "（资产 ${result.update.asset?.name ?: "无"}" +
                            " digest=" +
                            "${result.update.asset?.sha256?.take(12) ?: "无"}）"
                    is Result.Failed -> "失败 ${result.message}"
                    else -> "已是最新" +
                        if (lastCheckDetail.isNotEmpty()) {
                            "（$lastCheckDetail）"
                        } else {
                            ""
                        }
                },
        )
        return result
    }

    @Volatile
    private var lastCheckDetail: String = ""

    private fun checkInternal(context: Context, manual: Boolean): Result {
        if (!manual && !checkEnabled(context)) return Result.UpToDate
        val current = currentVersion(context)
        if (parseVersion(current) == null) {
            return Result.Failed("应用版本号无效")
        }
        val body = try {
            fetchRelease(context)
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
        val version = tagVersion(tag)
        if (parseVersion(version) == null) {
            return Result.Failed("更新服务器没有返回有效的版本号")
        }
        val cmp = compareVersions(version, current)
        if (cmp < 0) {
            lastCheckDetail = "远端 tag $version 低于当前"
            return Result.UpToDate
        }
        val url = json.optString("html_url").trim()
        if (!url.startsWith(RELEASE_PREFIX)) {
            return Result.Failed(
                "更新服务器返回的发布页不属于本项目，已忽略",
            )
        }
        val asset = pickAsset(context, parseAssets(json), version)
        if (!manual && asset?.sha256 != null &&
            prefs(context).getString(KEY_REJECTED_DIGEST, null) ==
            asset.sha256
        ) {
            lastCheckDetail = "该包此前校验失败被抑制，手动检查可重试"
            return Result.UpToDate
        }
        if (cmp == 0) {
            // 同 versionName：tag 不变但资产可能已换包
            // （versionCode 递增，如 2.5.2 的 252→253）。
            // 按资产 sha256 指纹与已装包比对判定，见
            // sameVersionUpdateAvailable；判定不了时
            // 自动检查不打扰、手动检查给一次重装机会。
            if (!sameVersionUpdateAvailable(
                    context, version, asset, manual,
                )
            ) {
                lastCheckDetail =
                    "同版本资产 digest=" +
                        "${asset?.sha256?.take(12) ?: "无"}" +
                        " 与已装包一致或无法判定"
                return Result.UpToDate
            }
        } else if (!manual && version == ignoredVersion(context)) {
            // 按版本号的忽略只管更高版本；同 versionName
            // 换包走 digest 忽略，旧忽略记录不误杀。
            return Result.UpToDate
        }
        // 只展示本次变动：先截段再限长，此前整段截头
        // 显示的全是累积的旧条目、新的反而被砍掉。
        val notes = currentReleaseNotes(
            json.optString("body"), version,
        ).take(MAX_NOTES_CHARS)
        return Result.Available(
            Update(
                version = version,
                url = url,
                notes = notes,
                asset = asset,
            ),
        )
    }


    /**
     * 同 versionName 是否有换包更新。判定链（fail-closed）：
     * - 无匹配资产或资产无 sha256 → 无法校验，不报更新；
     * - 用户忽略过这个 digest → 自动检查不报（手动仍报）；
     * - 已装指纹 == 资产 digest → 就是这一包，不报；
     * - 已装指纹 != 资产 digest → 换包了，报更新（自动/手动都报）；
     * - 指纹取不到（自哈希失败等）→ 自动不报防 nag 循环，
     *   手动报一次给重装机会（装完 recordInstalledAsset 落指纹）。
     */
    private fun sameVersionUpdateAvailable(
        context: Context,
        version: String,
        asset: Asset?,
        manual: Boolean,
    ): Boolean {
        val digest = asset?.sha256 ?: return false
        if (!manual &&
            prefs(context).getString(KEY_IGNORED_DIGEST, null) ==
            digest
        ) {
            return false
        }
        // 任一指纹与资产一致即已是这一包（记录指纹可能
        // 落后于手动安装，自哈希可纠正）；两个都取不到
        // 才走手动兜底。
        // 261: recorded 是拉起安装器时记的，用户取消安装
        // 后不能据此判已最新（同版本换包永不再提醒）。
        // 自哈希可取时只认自哈希；split 包自哈希为空才
        // 退回 recorded。
        val recorded = recordedFingerprint(context, version)
        val own = ownApkDigest(context)
        if (own == digest) return false
        if (own == null && recorded == digest) return false
        if (recorded == null && own == null) return manual
        return true
    }

    private fun recordedFingerprint(
        context: Context,
        version: String,
    ): String? {
        val store = prefs(context)
        val recorded = store.getString(KEY_INSTALLED_DIGEST, null)
            ?: return null
        return recorded.takeIf {
            store.getString(KEY_INSTALLED_VERSION, null) == version
        }
    }

    /**
     * 已装包指纹：优先安装时记录的资产 digest（版本须与
     * 当前 tag 一致）；无记录（手动装的/老版本升上来的）
     * 则哈希本机已装 APK 本体——侧载 universal 包的
     * base.apk 与发布资产逐字节相同，哈希可直接比。
     * 结果按 versionCode+lastUpdateTime+大小缓存，只算一次。
     * split 安装（sourceDir 只是 base 分片）时自哈希无意义，
     * 返回 null 走手动兜底。
     */
    private fun ownApkDigest(context: Context): String? {
        val store = prefs(context)
        val app = context.applicationContext
        val info = runCatching {
            app.packageManager.getPackageInfo(app.packageName, 0)
        }.getOrNull() ?: return null
        val appInfo = info.applicationInfo ?: return null
        if (!appInfo.splitSourceDirs.isNullOrEmpty()) return null
        val apk = File(appInfo.sourceDir ?: return null)
        if (!apk.isFile) return null
        val code = if (Build.VERSION.SDK_INT >= 28) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION") info.versionCode.toLong()
        }
        val stamp = "$code:${info.lastUpdateTime}:${apk.length()}"
        if (store.getString(KEY_OWN_STAMP, null) == stamp) {
            store.getString(KEY_OWN_DIGEST, null)?.let { return it }
        }
        val digest = runCatching { sha256Hex(apk) }.getOrNull()
            ?: return null
        store.edit()
            .putString(KEY_OWN_DIGEST, digest)
            .putString(KEY_OWN_STAMP, stamp)
            .apply()
        return digest
    }

    private fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered(256 * 1024).use { input ->
            val buffer = ByteArray(256 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest()
            .joinToString("") { "%02x".format(it) }
    }

    private const val MAX_NOTES_CHARS = 4000

    // 「- 同版本构建285：…」「- 同版本优化构建253：…」条目头
    private val BUILD_ENTRY_REGEX = Regex(
        """^\s*(?:[-*+]\s+)?(?:同版本\S{0,4}?)?""" +
            """(?:构建|build)\s*(\d{1,6})\s*[:：]""",
        RegexOption.IGNORE_CASE,
    )

    // 简写「- 285：…」条目头（仅作兜底，见 latestBuildEntries）
    private val BARE_BUILD_ENTRY_REGEX = Regex(
        """^\s*[-*+]\s+(\d{2,6})\s*[:：]""",
    )

    private val HEADING_REGEX = Regex("""^(#{1,6})\s+(.+)$""")

    private val HEADING_BUILD_REGEX = Regex(
        """(?:构建|build)\s*(\d{1,6})|\+(\d{1,6})""",
        RegexOption.IGNORE_CASE,
    )

    private val HEADING_VERSION_REGEX = Regex(
        """\d+\.\d+\.\d+(?:\+\d+)?""",
    )

    /**
     * 发布说明只留本次变动（用户定：老的消失）。现行
     * body 是同 tag 累积条目：「- 同版本构建253：…」
     * 逐条往下加，旧条目全在里面。截取顺序：
     * 1. 有与 tag 版本对应的标题段（CHANGELOG 式
     *    「## 2.5.2+285」）→ 只取该段（同版本多段取
     *    构建号最大者，无构建号取第一段，最新在前）；
     * 2. 段内/全文有「构建NNN」条目 → 只留构建号最大
     *    的条目（同构建多条全留，含续行/子条目）；
     * 3. 多个版本标题段但无一对上 tag → 取版本最高段；
     * 4. 都没有（单版说明）→ 原文。
     * GitHub 自动生成的 Full Changelog 行一律去掉。
     */
    private fun currentReleaseNotes(
        body: String,
        version: String,
    ): String {
        val text = body.replace("\r\n", "\n")
            .replace('\r', '\n')
            .lines()
            .filterNot {
                it.trim().startsWith("**Full Changelog**")
            }
            .joinToString("\n")
            .trim()
        if (text.isEmpty()) return ""
        val section = versionSection(text, version)
        if (section != null) {
            return latestBuildEntries(section) ?: section
        }
        return latestBuildEntries(text) ?: text
    }

    /**
     * 按 Markdown 标题切段，取当前版本段。每段延伸
     * 到下一个同级或更高级标题为止（子标题留在段内，
     * 「# 更新日志」这类总标题不吞版本段）。无版本段
     * 可判时返回 null，交回全文处理。
     */
    private fun versionSection(
        text: String,
        version: String,
    ): String? {
        val lines = text.lines()
        data class Heading(
            val index: Int,
            val level: Int,
            val title: String,
        )

        data class Section(val title: String, val body: String)
        val headings = lines.mapIndexedNotNull { index, line ->
            val match = HEADING_REGEX.matchEntire(line.trim())
                ?: return@mapIndexedNotNull null
            Heading(
                index,
                match.groupValues[1].length,
                match.groupValues[2].trim(),
            )
        }
        if (headings.isEmpty()) return null
        val sections = headings.map { heading ->
            val end = headings.firstOrNull {
                it.index > heading.index &&
                    it.level <= heading.level
            }?.index ?: lines.size
            Section(
                heading.title,
                lines.subList(heading.index + 1, end)
                    .joinToString("\n").trim(),
            )
        }
        val core = version.substringBefore('+')
        val matching = sections.filter {
            nameContainsVersion(it.title, core)
        }
        val chosen = if (matching.isNotEmpty()) {
            // maxByOrNull 取首个最大值：无构建号时即
            // 最新在前的第一段
            matching.maxByOrNull {
                headingBuild(it.title) ?: -1
            }
        } else {
            val versioned = sections.filter {
                headingVersion(it.title) != null
            }
            if (versioned.size < 2) return null
            versioned.maxWithOrNull { a, b ->
                compareVersionLists(
                    headingVersion(a.title) ?: emptyList(),
                    headingVersion(b.title) ?: emptyList(),
                )
            }
        } ?: return null
        return chosen.body.ifEmpty { chosen.title }
    }

    /** 标题里的构建号（「构建285」/「+285」），无则 null。 */
    private fun headingBuild(title: String): Int? {
        val match = HEADING_BUILD_REGEX.find(title) ?: return null
        return match.groupValues[1].toIntOrNull()
            ?: match.groupValues[2].toIntOrNull()
    }

    /** 标题里的版本号（「2.5.2+285」→ [2,5,2,285]），无则 null。 */
    private fun headingVersion(title: String): List<Int>? =
        HEADING_VERSION_REGEX.find(title)?.value
            ?.let { parseVersion(it) }

    private fun compareVersionLists(
        a: List<Int>,
        b: List<Int>,
    ): Int {
        for (i in 0 until maxOf(a.size, b.size)) {
            val left = a.getOrElse(i) { 0 }
            val right = b.getOrElse(i) { 0 }
            if (left != right) return left.compareTo(right)
        }
        return 0
    }

    /**
     * 只留构建号最大的条目。条目续行（缩进子条目、紧跟
     * 的普通行）归该条目；顶格新条目/标题/空行后的普通
     * 行与构建无关，断开归属不展示。无「构建NNN」条目
     * 时兜底认简写「- 285：…」：须至少两条且最大号
     * ≥100，防把编号步骤误当构建累积截掉。都没有
     * 返回 null。
     */
    private fun latestBuildEntries(text: String): String? {
        val entries = collectBuildEntries(text, BUILD_ENTRY_REGEX)
            .ifEmpty {
                collectBuildEntries(text, BARE_BUILD_ENTRY_REGEX)
                    .takeIf { bare ->
                        bare.size >= 2 &&
                            bare.maxOf { it.first } >= 100
                    } ?: emptyList()
            }
        if (entries.isEmpty()) return null
        val latest = entries.maxOf { it.first }
        val chosen = entries.filter { it.first == latest }
        return chosen.joinToString("\n") { (_, entryLines) ->
            val stripped = entryLines.joinToString("\n").trim()
                .replaceFirst(Regex("""^[-*+]\s+"""), "")
            if (chosen.size > 1) "- $stripped" else stripped
        }.trim().ifEmpty { null }
    }

    /** 按条目头正则收集 (构建号, 条目行) 列表。 */
    private fun collectBuildEntries(
        text: String,
        entryRegex: Regex,
    ): List<Pair<Int, List<String>>> {
        val entries = mutableListOf<Pair<Int, MutableList<String>>>()
        var current: MutableList<String>? = null
        var separated = false
        for (raw in text.lines()) {
            val line = raw.trimEnd()
            val build = entryRegex.find(line)
                ?.groupValues?.get(1)?.toIntOrNull()
            when {
                build != null -> {
                    val entryLines = mutableListOf(line.trim())
                    entries += build to entryLines
                    current = entryLines
                    separated = false
                }
                line.isBlank() -> {
                    current?.add("")
                    separated = true
                }
                current != null &&
                    (raw.startsWith(" ") || raw.startsWith("\t")) -> {
                    current.add(line)
                    separated = false
                }
                current != null && !separated &&
                    !line.trimStart().startsWith("-") &&
                    !line.trimStart().startsWith("*") &&
                    !line.trimStart().startsWith("+") &&
                    !line.trimStart().startsWith("#") -> {
                    current.add(line.trim())
                }
                else -> current = null
            }
        }
        return entries
    }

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
                updatedAt = item.optString("updated_at").trim(),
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
     * 按设备形态 + ABI 选包（token 精确匹配，不做子串
     * 猜测，防 "native"/"atv" 之类误判）：
     * - 资产名必须含 tag 版本（核心三段，边界匹配），
     *   防发布里混入旧版/异版包被误选；
     * - TV（tv flavor 或 TV 设备）→ token 含 tv 的包，
     *   无则退到无形态 token 的通用包；手机 → 排除 tv
     *   token，优先 phone token，其次通用包；
     * - 名字带 ABI（arm64-v8a 等）时按
     *   Build.SUPPORTED_ABIS 顺序优先，不支持的 ABI
     *   直接排除；无 ABI / universal 通用包兜底。
     * 现命名手机 lvguo-<手机版本>-android-phone.apk、
     * TV lvguo-tv-<TV版本>.apk（通用包）照常命中：
     * TV 资产含 tv token，手机资产含 phone token 且
     * tag 已按形态分流，双保险。无匹配返回
     * null，界面回退到浏览器/发布页。
     */
    private fun pickAsset(
        context: Context,
        assets: List<Asset>,
        version: String,
    ): Asset? {
        if (assets.isEmpty()) return null
        val tv = isTvFormFactor(context)
        val supportedAbis = Build.SUPPORTED_ABIS?.toList()
            ?: emptyList()
        data class Scored(
            val asset: Asset,
            val formRank: Int,
            val abiRank: Int,
        )
        val scored = assets.mapNotNull { asset ->
            if (!nameContainsVersion(asset.name, version)) {
                return@mapNotNull null
            }
            val tokens = asset.name.lowercase()
                .split(Regex("[^a-z0-9]+"))
                .filter { it.isNotEmpty() }
                .toSet()
            val formRank = when {
                tv && "tv" in tokens -> 0
                tv && "phone" !in tokens -> 1
                !tv && "phone" in tokens -> 0
                !tv && "tv" !in tokens -> 1
                else -> return@mapNotNull null
            }
            val abi = assetAbi(asset.name, tokens)
            val abiRank = when {
                abi == null -> UNIVERSAL_ABI_RANK
                else -> supportedAbis.indexOf(abi)
                    .takeIf { it >= 0 }
                    ?: return@mapNotNull null
            }
            Scored(asset, formRank, abiRank)
        }
        return scored.minWithOrNull(
            compareBy<Scored>(
                { it.formRank },
                { it.abiRank },
                { it.asset.name.length },
            ),
        )?.asset
    }

    private const val UNIVERSAL_ABI_RANK = 100

    /**
     * 资产名是否含 tag 核心版本（数字/点边界匹配，容 v
     * 前缀与 +build）。尾界只挡数字或「.数字」（版本延续，
     * 如 1.0.10 / 1.0.1.2），不挡裸点：TV 资产
     * lvguo-tv-1.0.1.apk 版本后紧跟 .apk，旧尾界
     * (?![0-9.]) 把扩展名点误判为版本延续，TV 包被
     * 误杀、更新弹窗报「没有适合本设备的安装包」
     * （手机包版本后是 -android-phone 故未中招）。
     */
    private fun nameContainsVersion(
        name: String,
        version: String,
    ): Boolean {
        val core = version.substringBefore('+')
        if (parseVersion(core) == null) return false
        return Regex(
            "(?<![0-9.])" + Regex.escape(core) +
                "(?![0-9]|\\.[0-9])",
        ).containsMatchIn(name)
    }

    /**
     * 资产名里的 ABI（归一到 Android ABI 名）；通用包
     * （无 ABI / universal / all token）返回 null。
     * 长名先查，防 x86 误吞 x86_64。
     */
    private fun assetAbi(
        name: String,
        tokens: Set<String>,
    ): String? {
        if ("universal" in tokens || "all" in tokens) return null
        val lower = name.lowercase()
        val patterns = listOf(
            "arm64-v8a" to "arm64-v8a",
            "armeabi-v7a" to "armeabi-v7a",
            "armeabi" to "armeabi",
            "x86_64" to "x86_64",
            "x86" to "x86",
            "aarch64" to "arm64-v8a",
            "arm64" to "arm64-v8a",
            "armv7" to "armeabi-v7a",
        )
        for ((pattern, abi) in patterns) {
            val regex = Regex(
                "(?<![a-z0-9])" + Regex.escape(pattern) +
                    "(?![a-z0-9])",
            )
            if (regex.containsMatchIn(lower)) return abi
        }
        return null
    }

    /** tag -> 版本号：手机 v2.7.0 / TV tv-v1.0.0 都剥到三段数字。 */
    private fun tagVersion(tag: String): String =
        tag.trim().removePrefix("tv-")
            .removePrefix("v").removePrefix("V")

    private fun isTvTag(tag: String): Boolean =
        tag.trim().startsWith("tv-v")

    /**
     * tv flavor 或 TV 设备。设备信号：UiMode 电视模式 /
     * leanback 特性 / 无触摸屏（国产盒子常不声明 leanback、
     * UiMode 也不是 television，但没有触摸屏；手机必有
     * 触摸屏，不误判）。phone 包误装盒子时据此切 TV 更新
     * 线（tv-v* tag + tv 资产）。UpdateDownloader 复用本判定。
     */
    internal fun isTvFormFactor(context: Context): Boolean {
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
        val pm = appContext.packageManager
        if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) {
            return true
        }
        return !pm.hasSystemFeature(
            PackageManager.FEATURE_TOUCHSCREEN,
        )
    }

    /**
     * 取本形态的最新发布 JSON（单个 release 对象）。
     * TV：查 releases 列表选最新 tv-v* tag（独立版本号，
     * 不读手机版本）；手机：保持 releases/latest 原路，
     * latest 若被误标成 tv tag 才回退列表选最新手机 tag，
     * 绝不把 TV 版本报给手机、也不把手机版本报给 TV。
     * 直连 api.github.com 在部分网络下超时（用户实测
     * github.com 直连超时），直连短超时失败后自动换
     * 公共镜像（与下载共用 [MIRROR_PREFIXES] 一份清单）。
     * 镜像返回内容仍走 tag/资产地址白名单校验，
     * 安装包另有 size+sha256+包信息校验。
     */
    private fun fetchRelease(context: Context): String {
        if (isTvFormFactor(context)) {
            return fetchFromList(tv = true)
        }
        val latest = fetchRaced(LATEST_URL, LATEST_MAX_BYTES) {
            it.takeIf { body -> isValidRelease(body) }
        }
        val tag = runCatching {
            JSONObject(latest).optString("tag_name")
        }.getOrDefault("")
        if (!isTvTag(tag)) return latest
        return fetchFromList(tv = false)
    }

    /**
     * 分页查 releases 列表选本形态最新一条：per_page=100
     * 最多翻 [LIST_MAX_PAGES] 页（300 条），手机 tag 再密
     * 也挤不掉 tv-v*。每页走 fetchRaced 竞速：某线路本页
     * 无匹配但列表有效时回哨兵（带本页条数），新鲜度排序
     * 里真发布恒胜哨兵，镜像旧缓存缺 tv tag 时不会误判
     * 无更新；全线路都无匹配才按条数决定翻页/收尾。
     * 翻完仍无匹配抛错 fail-closed，不拿对方形态凑数。
     * 总读量上限 = 页数 × [LIST_MAX_BYTES]，逐页释放。
     */
    private fun fetchFromList(tv: Boolean): String {
        for (page in 1..LIST_MAX_PAGES) {
            val body = fetchRaced(
                "$LIST_URL&page=$page",
                LIST_MAX_BYTES,
            ) { raw ->
                selectFromList(raw, tv) ?: pageSentinel(raw)
            }
            val json = runCatching { JSONObject(body) }
                .getOrNull()
            if (json != null &&
                json.optString("tag_name").isNotEmpty()
            ) {
                return body
            }
            val count = json?.optInt("lvguo_page_count", -1)
                ?: -1
            if (count < LIST_PAGE_SIZE) break
        }
        throw Exception(
            if (tv) {
                "未找到 TV 版发布（tv-v*），稍后再试"
            } else {
                "未找到手机版发布，稍后再试"
            },
        )
    }

    /**
     * 本页无本形态匹配时的哨兵：列表 JSON 有效才回，
     * 带本页条数供翻页判定；无效响应回 null 被竞速滤掉。
     * 哨兵无 tag_name，新鲜度键为空，恒输给真发布。
     */
    private fun pageSentinel(body: String): String? {
        val array = runCatching { JSONArray(body) }
            .getOrNull() ?: return null
        return JSONObject()
            .put("lvguo_page_count", array.length())
            .toString()
    }

    private const val LATEST_MAX_BYTES = 512 * 1024
    // 列表一页 100 条发布说明+assets，512K 必截断；每页
    // 限读 4MB 防故障镜像大响应 OOM（261 口径），截断
    // 致 JSON 无效时该线路被滤、查不到 fail-closed，
    // 不会误报版本。正常一页远小于此。
    private const val LIST_MAX_BYTES = 4 * 1024 * 1024

    /** 单 release 响应是否可信：tag 版本可解析 + 发布页属本仓库。 */
    private fun isValidRelease(body: String): Boolean {
        val json = runCatching { JSONObject(body) }
            .getOrNull() ?: return false
        return parseVersion(
            tagVersion(json.optString("tag_name")),
        ) != null &&
            json.optString("html_url").trim()
                .startsWith(RELEASE_PREFIX)
    }

    /**
     * 从 releases 列表选本形态最新一条（跳 draft/prerelease，
     * 同 releases/latest 口径；tag 形态严格分流，版本可解析、
     * 发布页属本仓库才有资格）。无匹配返回 null（fail-closed，
     * 不拿对方形态的版本凑数）。
     */
    private fun selectFromList(body: String, tv: Boolean): String? {
        val array = runCatching { JSONArray(body) }
            .getOrNull() ?: return null
        var best: JSONObject? = null
        var bestVersion = ""
        var bestPublished = ""
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            if (item.optBoolean("draft") ||
                item.optBoolean("prerelease")
            ) {
                continue
            }
            val tag = item.optString("tag_name").trim()
            if (isTvTag(tag) != tv) continue
            if (!tv && !tag.startsWith("v") &&
                !tag.startsWith("V")
            ) {
                continue
            }
            val version = tagVersion(tag)
            if (parseVersion(version) == null) continue
            if (!item.optString("html_url").trim()
                    .startsWith(RELEASE_PREFIX)
            ) {
                continue
            }
            val published = item.optString("published_at")
            val cmp = if (best == null) {
                1
            } else {
                compareVersions(version, bestVersion)
            }
            if (cmp > 0 ||
                (cmp == 0 && published > bestPublished)
            ) {
                best = item
                bestVersion = version
                bestPublished = published
            }
        }
        return best?.toString()
    }

    /**
     * 直连+镜像并行竞速取发布 JSON，[select] 把每条线路的
     * 原始响应归一成单个 release 对象（无效返回 null 滤掉）。
     * 不再首个响应就胜出：镜像可能回旧缓存（同 tag 旧
     * 资产），首胜会误判已是最新、用户更新不了（302 修）。
     * 改为首个有效响应后宽限 1.5s 收集其余线路，按 tag
     * 版本 + 资产 updated_at 取最新一份；URL 带时间戳防
     * 镜像/CDN 缓存旧 JSON。
     */
    private fun fetchRaced(
        baseUrl: String,
        maxBytes: Int,
        select: (String) -> String?,
    ): String {
        val sep = if ('?' in baseUrl) "&" else "?"
        val bust = sep + "lvguo_ts=" + System.currentTimeMillis()
        val urls = listOf(baseUrl + bust) +
            MIRROR_PREFIXES.map { it + baseUrl + bust }
        val executor = Executors.newFixedThreadPool(urls.size)
        try {
            val futures = urls.mapIndexed { index, url ->
                executor.submit(
                    Callable {
                        fetchLatestFrom(
                            url,
                            direct = index == 0,
                            maxBytes = maxBytes,
                        )
                    },
                )
            }
            // 坏镜像快速失败：总竞速上限 12s（旧 20s），
            // 首个有效响应后仍宽限 1.5s 比新鲜度。
            val deadline = System.currentTimeMillis() + 12_000
            var graceDeadline = Long.MAX_VALUE
            var lastError: Exception? = null
            val bodies = mutableListOf<String>()
            val pending = futures.toMutableList()
            while (pending.isNotEmpty() &&
                System.currentTimeMillis() <
                minOf(deadline, graceDeadline)
            ) {
                val iterator = pending.iterator()
                var progressed = false
                while (iterator.hasNext()) {
                    val future = iterator.next()
                    if (!future.isDone) continue
                    progressed = true
                    iterator.remove()
                    try {
                        val selected = select(future.get())
                        if (selected != null) {
                            bodies += selected
                            if (graceDeadline == Long.MAX_VALUE) {
                                graceDeadline =
                                    System.currentTimeMillis() + 1_500
                            }
                        }
                    } catch (e: Exception) {
                        lastError =
                            e.cause as? Exception ?: e
                    }
                }
                if (pending.isNotEmpty() && !progressed) {
                    Thread.sleep(50)
                }
            }
            if (bodies.isEmpty()) {
                throw lastError
                    ?: Exception("更新服务器没有返回有效数据")
            }
            return bodies.maxWithOrNull(
                compareBy<String> { freshnessVersion(it) }
                    .thenBy { freshnessUpdatedAt(it) },
            ) ?: bodies.first()
        } finally {
            executor.shutdownNow()
        }
    }

    /** 响应新鲜度键一：tag 版本（解析不了记空串垫底）。 */
    private fun freshnessVersion(body: String): String {
        val tag = runCatching {
            tagVersion(JSONObject(body).optString("tag_name"))
        }.getOrDefault("")
        val parsed = parseVersion(tag) ?: return ""
        // 补零拼串使字典序=版本序
        return parsed.joinToString(".") {
            it.toString().padStart(8, '0')
        }
    }

    /** 响应新鲜度键二：assets 里最晚的 updated_at。 */
    private fun freshnessUpdatedAt(body: String): String {
        val array = runCatching {
            JSONObject(body).optJSONArray("assets")
        }.getOrNull() ?: return ""
        var latest = ""
        for (i in 0 until array.length()) {
            val at = array.optJSONObject(i)
                ?.optString("updated_at")?.trim() ?: continue
            if (at > latest) latest = at
        }
        return latest
    }

    private fun fetchLatestFrom(
        url: String,
        direct: Boolean,
        maxBytes: Int,
    ): String {
        // 走全局代理设置（9.8 同口径）；只 GET 版本信息
        val conn = ProxySettings.openHttp(url)
        // 镜像挂死快速失败切换（旧镜像连接/读各 15s，
        // 一条死线能拖满整个竞速窗口）；直连同理收紧。
        conn.connectTimeout = 6_000
        conn.readTimeout = 8_000
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "LvguoVideo Android")
        conn.setRequestProperty("Cache-Control", "no-cache")
        try {
            val code = conn.responseCode
            if (code != HttpURLConnection.HTTP_OK) {
                throw HttpStatusException(code)
            }
            // 含发布说明 + assets 列表，64K 可能截断 JSON
            // 261: 流式限读，旧版全量 readBytes 再截断，
            // 故障镜像大响应可 OOM
            val body = conn.inputStream.use { input ->
                val buf = ByteArray(maxBytes)
                var total = 0
                while (total < buf.size) {
                    val n = input.read(buf, total, buf.size - total)
                    if (n < 0) break
                    total += n
                }
                String(buf, 0, total, Charsets.UTF_8)
            }
            // 镜像限流时可能 200 回错误 JSON：不在这里认，
            // 交 fetchRaced 的 select 层按 tag/白名单滤掉
            return body
        } finally {
            conn.disconnect()
        }
    }

    /** "2.4.4" / "2.4.4+12" → [2,4,4,12]；无效返回 null。 */
    fun parseVersion(raw: String): List<Int>? {
        val match = Regex("""^(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$""")
            .matchEntire(raw.trim()) ?: return null
        // toIntOrNull：镜像返回超大数字段时判无效，不抛异常崩检查
        return listOf(
            match.groupValues[1].toIntOrNull() ?: return null,
            match.groupValues[2].toIntOrNull() ?: return null,
            match.groupValues[3].toIntOrNull() ?: return null,
            match.groupValues[4].toIntOrNull() ?: 0,
        )
    }

    fun compareVersions(a: String, b: String): Int {
        val left = parseVersion(a) ?: return -1
        val right = parseVersion(b) ?: return 1
        for (i in left.indices) {
            if (left[i] != right[i]) return left[i].compareTo(right[i])
        }
        return 0
    }
}
