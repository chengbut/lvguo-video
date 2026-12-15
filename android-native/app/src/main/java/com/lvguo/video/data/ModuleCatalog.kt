package com.lvguo.video.data

import com.lvguo.video.module.ModuleException
import com.lvguo.video.module.ModuleJson
import com.lvguo.video.module.ModuleStore
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.security.MessageDigest
import java.util.concurrent.Callable
import java.util.concurrent.Executors

/**
 * 287 模块源商店数据层：软件不再内置模块包，模块清单与包
 * 都放本项目仓库 module-config/，App 内置仓库索引链接，
 * 拉索引展示商店、一键下载安装/更新（安装走 AppState
 * 现有 downloadPackage + ModuleStore.installPackage 链）。
 *
 * 索引格式（module-config/modules.json）：
 * { "modules": [ { id, name, version, description, adult,
 *                  url, sha256, size }, ... ] }
 * url 指向仓库内模块 zip（raw 链接）；sha256 为 zip 本体
 * 的小写 hex，下载后校验，镜像篡改/截断会被拦下并换
 * 下一条线路重试。sha256 为空表示索引还没补校验值，
 * 此时只能靠包内 manifest 校验兜底（不拦安装，见
 * verifySha256）。
 *
 * 线路口径与检查更新一致：直连 raw + 公共 GitHub 镜像
 * （UpdateChecker.MIRROR_PREFIXES 同一份清单）并行竞速、
 * 首个有效响应胜出；国内直连 raw 常超时，镜像是主路。
 */

/** 商店索引里的一条模块。 */
data class CatalogModule(
    val id: String,
    val name: String,
    val version: String,
    val description: String = "",
    val adult: Boolean = false,
    /** 模块 zip 下载地址（仓库 raw 链接）。 */
    val url: String,
    /** zip 本体 sha256 小写 hex；空 = 索引未提供校验值。 */
    val sha256: String = "",
    /** zip 字节数；0 = 索引未提供。 */
    val sizeBytes: Long = 0L,
)

/** 商店条目相对本机已装模块的状态。 */
enum class CatalogModuleState {
    /** 未安装，可一键安装。 */
    NOT_INSTALLED,

    /** 已安装且版本不低于商店版。 */
    INSTALLED,

    /** 已安装但商店有更新版本，可一键更新。 */
    UPDATE_AVAILABLE,
}

/**
 * 商店一行（AppState 发布给 UI 的完整状态）：索引条目 +
 * 本机已装版本 + 安装态。installing/error 是本次会话的
 * 操作状态，失败保留 error 供 UI 展示并重试。
 */
data class CatalogModuleItem(
    val module: CatalogModule,
    /** 本机已装版本；未装为空串。 */
    val installedVersion: String = "",
    val state: CatalogModuleState = CatalogModuleState.NOT_INSTALLED,
    /** 正在下载/安装这一条（UI 禁用按钮、防连点）。 */
    val installing: Boolean = false,
    /** 上次安装/更新失败原因；空 = 无失败。 */
    val error: String = "",
    /** 341 本机目录存在但 manifest/main.js 损坏，需自动重装自愈。 */
    val broken: Boolean = false,
)

object ModuleCatalog {
    /** 内置仓库索引链接（native-rewrite 分支 module-config）。 */
    const val INDEX_URL =
        "https://raw.githubusercontent.com/chengbut/lvguo-video" +
            "/native-rewrite/module-config/modules.json"

    private const val MAX_INDEX_BYTES = 512 * 1024

    /** 索引全部候选线路：直连在前，镜像随后（竞速用）。 */
    fun indexUrls(): List<String> =
        listOf(INDEX_URL) +
            UpdateChecker.MIRROR_PREFIXES.map { it + INDEX_URL }

    /**
     * 模块包全部候选线路：索引 url 本身 + 镜像前缀版。
     * 只给 GitHub 域名的地址加镜像前缀，外站地址原样
     * 一条（镜像只代理 GitHub，给外站加前缀只会 404）。
     */
    fun packageUrls(module: CatalogModule): List<String> {
        val raw = module.url.trim()
        if (!isGithubUrl(raw)) return listOf(raw)
        // 341 同名 zip（lvguo.zip）会被镜像/CDN 旧缓存
        // 固化：清单已是新版、包却回旧版，size/sha 校验
        // 全线失败，用户只看到「模块出错」。仓库同时有
        // 不可变的版本包（lvguo-4.0.15.zip），优先竞速
        // 版本包，再竞速同名包；两类都带时间戳防缓存。
        val bases = ArrayList<String>()
        val version = module.version.trim()
        if (version.matches(Regex("[0-9]+(\\.[0-9]+)*")) &&
            raw.endsWith("/" + module.id + ".zip")
        ) {
            bases += raw.removeSuffix(".zip") + "-" + version + ".zip"
        }
        bases += raw
        val bust = "?lvguo_ts=" + System.currentTimeMillis()
        return bases.flatMap { base ->
            val url = base + bust
            listOf(url) +
                UpdateChecker.MIRROR_PREFIXES.map { it + url }
        }.distinct()
    }

    private fun isGithubUrl(url: String): Boolean =
        url.startsWith("https://raw.githubusercontent.com/") ||
            url.startsWith("https://github.com/")

    /**
     * 拉取并解析商店索引（同步阻塞，调用方放 IO 线程）。
     * 直连与镜像并行竞速、宽限收集后合并取新（同
     * UpdateChecker.fetchLatest 口径）；全部失败
     * 抛 ModuleException，message 可直接展示，UI 给重试。
     */
    fun fetch(): List<CatalogModule> {
        // 317 不再首个响应胜出：镜像/CDN 会回旧缓存
        // modules.json，首胜时商店看不到新版模块（用户
        // 实测模块没更新）。同更新检查 302 口径：URL 带
        // 时间戳防缓存，首个有效响应后宽限 1.5s 收集
        // 其余线路，按 id 合并取最高版本条目。
        val bust = "?lvguo_ts=" + System.currentTimeMillis()
        val urls = indexUrls().map { it + bust }
        val executor = Executors.newFixedThreadPool(urls.size)
        try {
            val futures = urls.mapIndexed { index, url ->
                executor.submit(
                    Callable { fetchFrom(url, direct = index == 0) },
                )
            }
            val deadline = System.currentTimeMillis() + 20_000
            var graceDeadline = Long.MAX_VALUE
            var lastError: Exception? = null
            val lists = mutableListOf<List<CatalogModule>>()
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
                        lists += future.get()
                        if (graceDeadline == Long.MAX_VALUE) {
                            graceDeadline =
                                System.currentTimeMillis() + 1_500
                        }
                    } catch (e: Exception) {
                        lastError = e.cause as? Exception ?: e
                    }
                }
                if (pending.isNotEmpty() && !progressed) {
                    Thread.sleep(50)
                }
            }
            if (lists.isEmpty()) {
                throw ModuleException(
                    "模块商店加载失败：" +
                        "${lastError?.message ?: "网络错误"}" +
                        "（可点重试）",
                )
            }
            return mergeFreshest(lists)
        } finally {
            executor.shutdownNow()
        }
    }

    /**
     * 多线路清单合并：同 id 取版本最高的一条（任一线路
     * 拿到新清单，新版即出现）；条目顺序按各清单首次
     * 出现序。只合并本仓库地址的条目，防坏镜像塞假
     * 高版本外站包；全不合规时回落第一份清单。
     */
    private fun mergeFreshest(
        lists: List<List<CatalogModule>>,
    ): List<CatalogModule> {
        val best = LinkedHashMap<String, CatalogModule>()
        for (list in lists) {
            for (module in list) {
                if (!module.url.contains(
                        "/chengbut/lvguo-video/",
                    )
                ) {
                    continue
                }
                val current = best[module.id]
                if (current == null ||
                    compareVersions(
                        module.version, current.version,
                    ) > 0
                ) {
                    best[module.id] = module
                }
            }
        }
        return if (best.isEmpty()) lists.first()
        else best.values.toList()
    }

    private fun fetchFrom(
        url: String,
        direct: Boolean,
    ): List<CatalogModule> {
        // 走全局代理设置（与检查更新/模块包下载同口径）
        val conn = ProxySettings.openHttp(url)
        conn.connectTimeout = if (direct) 8_000 else 15_000
        conn.readTimeout = 15_000
        conn.instanceFollowRedirects = true
        conn.setRequestProperty("Accept", "application/json")
        conn.setRequestProperty("User-Agent", "LvguoVideo Android")
        conn.setRequestProperty("Cache-Control", "no-cache")
        try {
            val code = conn.responseCode
            if (code != HttpURLConnection.HTTP_OK) {
                throw ModuleException("HTTP $code")
            }
            // 流式限读：故障镜像大响应不许 OOM（同更新检查）
            val body = conn.inputStream.use { input ->
                val buf = ByteArray(MAX_INDEX_BYTES)
                var total = 0
                while (total < buf.size) {
                    val n = input.read(buf, total, buf.size - total)
                    if (n < 0) break
                    total += n
                }
                String(buf, 0, total, Charsets.UTF_8)
            }
            // 镜像限流时可能 200 回错误页/错误 JSON，
            // 解析出非空模块列表才认这一路
            val modules = parse(body)
            if (modules.isEmpty()) {
                throw ModuleException("商店索引没有返回有效数据")
            }
            return modules
        } finally {
            conn.disconnect()
        }
    }

    /**
     * 解析索引 JSON：根对象 {modules:[...]}，也容忍根
     * 直接是数组。缺 id/url 的条目跳过（装不了不展示）；
     * 同 id 只留第一条。解析不了返回空表（竞速里判负）。
     */
    fun parse(body: String): List<CatalogModule> {
        val array: JSONArray = try {
            val trimmed = body.trim()
            if (trimmed.startsWith("[")) {
                JSONArray(trimmed)
            } else {
                JSONObject(trimmed).optJSONArray("modules")
                    ?: return emptyList()
            }
        } catch (e: Exception) {
            return emptyList()
        }
        val seen = HashSet<String>()
        val result = ArrayList<CatalogModule>()
        for (i in 0 until array.length()) {
            val item = array.optJSONObject(i) ?: continue
            val id = ModuleJson.str(item.opt("id")).trim()
            val url = ModuleJson.str(item.opt("url")).trim()
            if (id.isEmpty() || url.isEmpty()) continue
            if (!seen.add(id)) continue
            result.add(
                CatalogModule(
                    id = id,
                    name = ModuleJson.str(item.opt("name")).trim()
                        .ifEmpty { id },
                    version = ModuleJson.str(item.opt("version")).trim(),
                    description = ModuleJson.str(
                        item.opt("description"),
                    ).trim(),
                    adult = item.optBoolean("adult", false),
                    url = url,
                    sha256 = ModuleJson.str(item.opt("sha256"))
                        .trim().lowercase(),
                    sizeBytes = item.optLong("size", 0L)
                        .coerceAtLeast(0L),
                ),
            )
        }
        return result
    }

    /** 条目相对本机已装版本的状态（installedVersion 空 = 未装）。 */
    fun stateFor(
        module: CatalogModule,
        installedVersion: String?,
    ): CatalogModuleState {
        if (installedVersion.isNullOrEmpty()) {
            return CatalogModuleState.NOT_INSTALLED
        }
        return if (compareVersions(module.version, installedVersion) > 0) {
            CatalogModuleState.UPDATE_AVAILABLE
        } else {
            CatalogModuleState.INSTALLED
        }
    }

    /**
     * 模块版本比较：按点分数字段逐段比（2.1.5 / 1.0.11 /
     * 4.0.0，段数不限、缺段按 0，+build 后缀作末段）。
     * 任一侧含非数字段时退回字符串比较，保证有结果。
     * 返回 >0 表示 a 比 b 新。
     */
    fun compareVersions(a: String, b: String): Int {
        val left = versionParts(a)
        val right = versionParts(b)
        if (left == null || right == null) {
            return a.trim().compareTo(b.trim())
        }
        for (i in 0 until maxOf(left.size, right.size)) {
            val l = left.getOrElse(i) { 0 }
            val r = right.getOrElse(i) { 0 }
            if (l != r) return l.compareTo(r)
        }
        return 0
    }

    private fun versionParts(raw: String): List<Int>? {
        val text = raw.trim().removePrefix("v").removePrefix("V")
        if (text.isEmpty()) return null
        val parts = text.replace('+', '.').split('.')
        val numbers = ArrayList<Int>(parts.size)
        for (part in parts) {
            numbers.add(part.toIntOrNull() ?: return null)
        }
        return numbers
    }

    /**
     * 下载包 sha256 校验：索引给了校验值就必须对上
     * （镜像篡改/截断在此拦下，调用方换下一条线路）；
     * 索引没给（空串）时无从校验、放行，包内 manifest
     * 校验仍在 installPackage 里兜底。
     */
    fun verifySha256(bytes: ByteArray, expected: String): Boolean {
        val want = expected.trim().lowercase()
        if (want.isEmpty()) return true
        if (bytes.size > ModuleStore.PACKAGE_LIMIT) return false
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString("") { "%02x".format(it) }
        return digest == want
    }
}
