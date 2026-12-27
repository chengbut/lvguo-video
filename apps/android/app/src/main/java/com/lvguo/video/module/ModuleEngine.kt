package com.lvguo.video.module

import android.content.Context as AndroidContext
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Log
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import com.lvguo.video.data.LowEndTier
import com.lvguo.video.ui.isTvDevice
import org.json.JSONArray
import org.json.JSONObject
import org.mozilla.javascript.Context
import org.mozilla.javascript.JavaScriptException
import org.mozilla.javascript.ContextFactory
import org.mozilla.javascript.RhinoException
import org.mozilla.javascript.ScriptableObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.math.BigInteger
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import java.util.zip.GZIPOutputStream
import java.util.zip.Inflater
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** 326 历史回推结构化结果：accepted 是模块合并后总条数，
 *  pushed 是实际写回账号侧条数，两者不能混报。 */
data class PushHistoryResult(
    val accepted: Int,
    val pushed: Int? = null,
    val reason: String = "",
)

/**
 * 模块 JS 引擎（对齐 iOS ModuleRunner + ModuleProvider）。
 *
 * 运行时选型：Rhino（org.mozilla:rhino），不用 WebView——WebView 的 JS 是异步
 * evaluateJavascript，模块协议是同步 host.fetch 阻塞语义（同 Go goja / iOS
 * JavaScriptCore），WebView 无法同步回值。QuickJS 需 JNI 绑定库、构建更重；
 * Rhino 纯 Java、解释模式（optimizationLevel=-1，Android 无字节码生成）可直接构建。
 * 注意：Rhino 的 ES6 支持不完整（let/const/箭头函数/模板串可用，可选链 ?. 等
 * 新语法可能解析失败），模块代码须按 ES5/ES6 子集写，这点与 iOS JSC 有差距。
 *
 * 线程模型（8.5 运行时池，对齐 iOS ModuleRuntimePool / Go
 * moduleInstanceLimit=4）：常态同模块至多 4 个实例并行，每实例一条
 * 专用单线程执行器、自己的 JS 上下文（模块顶层状态互不串扰，同
 * iOS 每实例一份 JSContext）；仅切集/快速滑动峰时 resolve/detail
 * 排队超过 BURST_WAIT_MS 仍借不到实例，才临时扩到至多 8 个，
 * 峰后空闲实例超过常态上限即回收销毁（见 acquire/releaseInstance），
 * 正常播放/加载不增线程。285 协调口径：AppState 准入闸 4 为
 * 主协调，扩 8 只兜底闸外旁路占池，且累计加载未暖满 4 前
 * 不扩容，防首开预热未完时冷建 WebView 拖首帧。provider 级状态（host 缓存/票据/日志/
 * exclusive 锁/状态文件）由一份共享 HostBridge 持有（同 iOS
 * ModuleSharedState）。公开 API 全部同步阻塞，调用方须在后台线程调用
 * （不要在主线程）；借不到实例时排队等待至多 60 秒。单次调用 60 秒
 * 超时（对齐 Go moduleCallTimeout；账号慢动作 180 秒，见
 * accountTimeoutMs）：Rhino 靠指令计数观察器在 JS 层
 * 中断（deadline 按线程隔离，见 DeadlineContextFactory）；超时实例
 * 报废不回池、腾名额新建顶上（同 iOS），卡在网络请求里的线程靠请求
 * 自身超时收口后自毁。
 *
 * 引擎双通道：先 Rhino 加载；加载失败（语法/顶层运行错误）自动改走
 * WebView 的 V8 引擎——Rhino 任何版本都不支持 class，1.7.15 也不
 * 支持可选链/空合并/展开/默认参数/正则 u 标志，现代模块（如绿果
 * 4.0.0）在 Rhino 里整份解析失败、分类都出不来；iOS 的 JSC 无此
 * 问题。WebView 通道里 host.* 经 @JavascriptInterface 同步桥直达同一
 * 份 HostBridge（桥方法在 JavaBridge 线程阻塞跑网络，与 Rhino 通道
 * 语义一致）；页面自身网络被封死（blockNetworkLoads + 拦截 +
 * 删除 window.fetch/XHR/WebSocket），模块只能经 host.* 出网、仍受
 * 清单 hosts 声明约束。Rhino 能加载的模块不走 WebView，行为不变。
 */
class ModuleEngine(
    val manifest: ModuleManifest,
    private val code: String,
    /** host.loadState/saveState 落盘目录（filesDir/module-state）。 */
    private val stateDirectory: File,
    /** WebView 后备引擎用（applicationContext 即可，WebView 在主线程建）。 */
    private val appContext: AndroidContext,
) {
    /** provider 级共享状态：缓存/票据/日志/exclusive 锁（同 iOS ModuleSharedState）。 */
    private val bridge = HostBridge(manifest, stateDirectory, appContext)

    /** Rhino 加载已确认失败：后续实例直接走 WebView，不再重复解析报错。 */
    @Volatile private var rhinoLoadFailed = false
    @Volatile private var rhinoLoadError = ""

    /** 一个实例：自己的执行器线程 + JS 上下文，JS 执行只在该线程串行。 */
    private inner class Instance {
        val executor = Executors.newSingleThreadExecutor { r ->
            Thread(r, "lvguo-module-${manifest.id}").apply { isDaemon = true }
        }
        @Volatile var loadError: String? = null
        @Volatile var loadErrorAt: Long = 0L
        var scope: ScriptableObject? = null // Rhino 通道，只在 executor 线程读写
        @Volatile var webView: WebView? = null // WebView 通道，主线程建/毁
        val consoleErrors = ArrayDeque<String>()
        // 285 验线B：本实例是否已计入 loadedInstanceCount
        // （只在 executor 线程读写，同 scope 口径）
        var loadedCounted = false
    }

    /**
     * 285 验线B 累计成功加载过的实例数（单调不减）：池扩容
     * 的暖池门槛。AppState 准入闸上限 4 为主协调，闸内
     * resolve 链与常态池 4 对齐、正常不触发扩容；扩 8 只
     * 兜底闸外旁路（detail 预取/进详情、force 重试重复链）
     * 占池。首开预热 4 实例未加载完时竞速链在池内排队，
     * 若此时扩容会再冷建第 5–8 个 WebView（主线程建 +
     * 模块 JS 求值）拖首帧，故未暖满常态上限不扩容，等
     * 预热实例回池复用暖实例。暖满后峰时扩容照常。
     */
    private val loadedInstanceCount = AtomicInteger(0)

    private val poolLock = ReentrantLock()
    private val poolChanged = poolLock.newCondition()
    private val idleInstances = ArrayDeque<Instance>()
    // 271 模块池真优先级：日记 resolve 14-19s 是低优先
    // 调用（seasons/search/catalog）先占满 4 实例、当前页
    // resolve 无优先级排队。等待者按优先级排队，实例
    // 释放先给最高优先（同级先到先得）。
    private class PoolWaiter(
        val priority: Int,
        val seq: Long,
        val enqueuedAtMs: Long,
    )
    private val poolWaiters = ArrayList<PoolWaiter>()
    private var poolSeq = 0L
    private var createdInstances = 0
    @Volatile private var poolClosed = false

    // 低端档（按内存分档，见 LowEndTier）：实例池常态/峰值
    // 4/8 -> 2/4。每实例可能是一份 WebView（渲染进程量级），
    // 低端盒子内存第一大头；正常档口径不变。与 AppState
    // 准入闸（并发 4）同步口径：低端峰值上限 4 与闸同宽，
    // 常态 2 时闸内多放的链在池内按优先级排队（可插队
    // 语义在闸内、池内队首优先），不冷建第 3/4 个 WebView
    // 抢内存；暖池门槛用 instanceLimit 派生，随档同步。
    private val lowEnd = LowEndTier.isLowEnd(appContext)
    // TV 每实例一份 WebView 抢主线程建/求值/销毁，池
    // 常态/峰值都压到 2 禁扩容；排队靠优先级，不冷建
    // 第 3 个 WebView 与首屏/播放抢 CPU 内存
    private val tvDevice = appContext.isTvDevice()
    private val instanceLimit =
        if (lowEnd || tvDevice) 2 else INSTANCE_LIMIT
    private val burstInstanceLimit = when {
        tvDevice -> 3 // TV 峰时扩 1 临时实例，detail/resolve 不排队超时，峰后回收
        lowEnd -> 4
        else -> BURST_INSTANCE_LIMIT
    }


    // MARK: - 模块导出函数（对齐 iOS ModuleProvider）

    /** categories(force) → 分类数组或 {items, incomplete}。 */
    fun categories(force: Boolean = false): List<CatalogCategory> {
        val result = call(
            "categories", JSONArray().put(force),
            timeoutMs = 20_000L, priority = PRIORITY_DETAIL,
        ) // 343 类别同搜索：DETAIL可扩容，60s NORMAL会卡骨架
        return CatalogCategory.parseList(result)
            .filter { it.id.isNotEmpty() }
            .map { it.copy(name = it.name.ifEmpty { it.id }) }
    }

    /**
     * catalogPage(page, category, options?) → {items, hasMore, warning}。
     * 362 抖音源 1.0.15：options 原样透传第三参（下拉刷新
     * {refresh:true, seen:[sourceId]} 绕缓存换批+去重，官方顺序
     * 不洗牌）；无 options 时不传第三参，旧模块签名不变、
     * 普通进入仍走源缓存秒开。
     */
    fun catalogPage(
        page: Int, category: String, options: JSONObject? = null,
    ): DramaPage {
        val args = JSONArray().put(page).put(category)
        if (options != null) args.put(options)
        return DramaPage.parse(
            call(
                "catalogPage", args,
                timeoutMs = 20_000L, priority = PRIORITY_DETAIL,
            ), manifest.id,
        )
    }

    /**
     * recommendations(genre, cursor, seen) → {items, hasMore, cursor}。
     * 362 抖音短视频官方推荐：首屏下拉刷新 cursor={refresh:true}、
     * seen=已看 sourceId 数组，源绕缓存换批、去重不足补拉；
     * loadMore cursor={offset} 续拉。仅声明 recommendations
     * 能力的源走这里，调用方先看 manifest.capabilities。
     */
    fun recommendations(
        genre: String, cursor: JSONObject, seen: JSONArray,
    ): DramaPage = DramaPage.parse(
        call(
            "recommendations",
            JSONArray().put(genre).put(cursor).put(seen),
            timeoutMs = 20_000L, priority = PRIORITY_DETAIL,
        ), manifest.id,
    )

    /** search(page, query) → 同 catalogPage 的分页结构。 */
    fun search(page: Int, query: String): DramaPage =
        // 305 搜索卡：原默认 NORMAL 优先级+60s 超时，排在
        // 过期建议/feed 预取后面且不能扩容。用户显式搜索
        // 提 DETAIL（可扩容），超时 20s 快速失败可重试
        DramaPage.parse(
            call(
                "search", JSONArray().put(page).put(query),
                timeoutMs = 20_000L, priority = PRIORITY_DETAIL,
            ),
            manifest.id,
        )

    /**
     * 选季标题搜索专用 search：非必需的选季行不许与播放
     * 抢池——最低优先排队（resolve/detail 先借实例）、
     * 单次至多 8s（用户显式搜索仍走 [search] 的
     * DETAIL/20s 不变）。超时由调用方按选季总预算再收窄。
     */
    fun searchForSeasons(
        page: Int, query: String, timeoutMs: Long,
    ): DramaPage = DramaPage.parse(
        call(
            "search", JSONArray().put(page).put(query),
            timeoutMs = timeoutMs.coerceIn(1L, 8_000L),
            priority = PRIORITY_LOW,
        ),
        manifest.id,
    )

    /** detail(sourceId) → {drama, chapters}。 */
    fun detail(sourceId: String): DramaDetail {
        val result = call(
            "detail", JSONArray().put(sourceId),
            // TV 双实例池排队+冷加载吃预算，15s 易误报模块超时
            timeoutMs = if (tvDevice) 20_000L else 15_000L,
            priority = PRIORITY_DETAIL,
        ) as? JSONObject
            ?: throw ModuleException("模块详情格式无效")
        val drama = DramaItem.parse(
            result.optJSONObject("drama") ?: JSONObject(), manifest.id
        )
        val array = result.optJSONArray("chapters") ?: JSONArray()
        val chapters = ArrayList<ChapterItem>()
        for (i in 0 until minOf(array.length(), 10000)) {
            val dict = array.optJSONObject(i) ?: continue
            chapters.add(ChapterItem.parse(dict, i))
        }
        return DramaDetail(drama, chapters)
    }

    /**
     * resolveMedia(task) → 播放计划。task 字段与 Go Task 一致：
     * dramaId / dramaTitle / chapter（原样回传）/ index（0 基）/ total。
     */
    fun resolveMedia(
        drama: DramaItem,
        chapter: ChapterItem,
        index: Int,
        total: Int,
        // 491 恢复链重取址：带 forceRefresh/playbackFailed
        // 让模块清自身取流缓存（红果 4.0.38 起备好入口，
        // 宿主此前从未传，force 只绕宿主缓存、模块 10 分钟
        // 缓存原样返回死主机计划，日记 #694）
        forceRefresh: Boolean = false,
        // 504 播放反馈契约：失败变体的 siteId/纯线路名随
        // forceRefresh 一并回传，模块据此记线路健康账、
        // 本次排行降权坏线。只在 forceRefresh 时写 task，
        // 非空才写（源未给 siteId 不写空串盖模块判断）；
        // 普通取流绝不带，避免误记健康账。
        failedSiteId: String = "",
        failedLineName: String = "",
    ): MediaPlan {
        // 376 task 顶层补齐标识：爱优腾 parseTask 只读
        // 顶层 videoUrl/sourceId/platform/pageUrl，旧版
        // 只给 chapter 原样回传，平台识别靠章节字段兜底，
        // 占位/合成章节一丢字段就抛无法识别进播放器报错
        val task = JSONObject()
            .put("dramaId", drama.id)
            .put("dramaTitle", drama.title)
            .put("sourceId", drama.sourceId)
            .put("platform", chapter.raw.optString("platform"))
            .put("pageUrl", chapter.raw.optString("pageUrl"))
            .put("videoUrl", chapter.raw.optString("videoUrl"))
            .put("chapter", chapter.raw)
            .put("index", index)
            .put("total", total)
            .put("outPath", "")
            .put("releaseStatus", "")
            .apply {
                if (forceRefresh) {
                    put("forceRefresh", true)
                    put("playbackFailed", true)
                    if (failedSiteId.isNotBlank()) {
                        put("failedSiteId", failedSiteId)
                    }
                    if (failedLineName.isNotBlank()) {
                        put("failedLineName", failedLineName)
                    }
                }
            }
        val result = call(
            "resolveMedia", JSONArray().put(task),
            timeoutMs = if (tvDevice) 18_000L else 15_000L,
            priority = PRIORITY_RESOLVE,
        ) as? JSONObject
            ?: throw ModuleException("模块播放结果格式无效")
        return MediaPlan.parse(result)
    }

    /** account(command, payload) → 账号命令（登录入口/历史同步走这里）。 */
    fun account(command: String, payload: Any?): Any? = call(
        "account",
        JSONArray().put(command).put(payload ?: JSONObject.NULL),
        accountTimeoutMs(command),
        priority = accountPriority(command),
    )

    /** accountEntry(action, payload)：单入口账号通道（status/history/pullSession）。 */
    fun accountEntry(action: String, payload: JSONObject = JSONObject()): Any? =
        call(
            "accountEntry",
            JSONArray().put(action).put(payload),
            accountTimeoutMs(action),
            priority = accountPriority(action),
        )

    /**
     * 10115 源状态验证不占池：status/profile/vipStatus/
     * keepAlive/dailySync 是后台核验，TV 双实例池里
     * 以 NORMAL 优先级+180 秒预算占满实例，首页分类/
     * 详情/取流排队超时、界面跟着卡（老板真机源验证
     * 超时）。核验降 LOW 优先（resolve/detail/分类
     * 先借实例），TV 超时封顶 20 秒，超时保留旧资料
     * 下轮再验，不假报未登录。登录/拉会话/历史同步
     * 等用户动作保持原优先级与慢动作预算；降优先
     * 三端同口径，20 秒封顶只 TV。
     */
    private fun accountPriority(action: String): Int =
        if (action in VERIFY_ACCOUNT_ACTIONS) {
            PRIORITY_LOW
        } else {
            PRIORITY_NORMAL
        }

    /**
     * 账号慢动作超时：pullSession/loginPage/history 等在模块
     * 内部还要拉会话+同步历史，60 秒会在会话已落地的路上
     * 误报超时；放宽到 180 秒。status/logout 等快查保持
     * 60 秒，模块真卡死时不拖住状态刷新。loginEntry/
     * historySyncEntry 是清单自报的命令名，一并认。
     * TV 状态核验类封顶 20 秒（见 accountPriority）。
     */
    private fun accountTimeoutMs(action: String): Long =
        when {
            tvDevice && action in VERIFY_ACCOUNT_ACTIONS ->
                TV_VERIFY_TIMEOUT_MS
            action in SLOW_ACCOUNT_ACTIONS ||
                (manifest.loginEntry.isNotEmpty() &&
                    action == manifest.loginEntry) ||
                (manifest.historySyncEntry.isNotEmpty() &&
                    action == manifest.historySyncEntry) ->
                ACCOUNT_CALL_TIMEOUT_MS
            else -> CALL_TIMEOUT_MS
        }

    /** 模块是否声明榜单能力（manifest capabilities 含 rankings）。 */
    val supportsRankings: Boolean
        get() = manifest.capabilities.contains("rankings")

    /** 模块是否声明搜索建议能力（manifest capabilities 含 suggestions）。 */
    val supportsSuggestions: Boolean
        get() = manifest.capabilities.contains("suggestions")

    /** 清单声明的榜单板（1.14；未声明 rankings 能力时为空，同 Go descriptor）。 */
    fun rankingBoards(): List<RankingBoard> =
        if (supportsRankings) manifest.rankings else emptyList()

    /**
     * rankingPage(boardId, page) → RankingPage（对齐 Go Ranker：
     * 参数是板 id 字符串 + 页码）。未声明能力直接抛错，调用方先看
     * supportsRankings / rankingBoards。
     */
    fun rankingPage(boardId: String, page: Int): RankingPage {
        if (!supportsRankings) throw ModuleException("该模块未声明榜单能力")
        return RankingPage.parse(
            call("rankingPage", JSONArray().put(boardId).put(page)),
            manifest.id, page,
        )
    }

    /**
     * suggestions(query) → 建议词数组（2.6，对齐 Go Suggester）。
     * 未声明能力/空查询返回空表不抛错（同 Go app_suggestions 口径）；
     * 模块返回非字符串项丢弃、上限 32 条。
     */
    fun suggestions(query: String): List<String> {
        if (!supportsSuggestions || query.isBlank()) return emptyList()
        // 305 建议最低优先+3s 短超时：过期建议不许占池堵搜索
        val result = call(
            "suggestions", JSONArray().put(query),
            timeoutMs = 3_000L, priority = PRIORITY_LOW,
        )
        val array = when (result) {
            is JSONArray -> result
            is JSONObject -> result.optJSONArray("items") ?: return emptyList()
            else -> return emptyList()
        }
        val out = ArrayList<String>()
        for (i in 0 until minOf(array.length(), 32)) {
            val text = ModuleJson.str(array.opt(i)).trim()
            if (text.isNotEmpty() && text !in out) out.add(text)
        }
        return out
    }

    /**
     * 历史回推（6.6，对齐 iOS ModuleProvider.pushHistory）：本地全量
     * 经 accountEntry("pushHistory", {items}) 推给模块；模块未实现/
     * 返回错误/缺 accepted 字段一律返回 null 不抛错，推送失败绝不
     * 影响拉取结果。返回模块接受的条数。
     */
    fun pushHistory(items: JSONArray): PushHistoryResult? {
        val raw = runCatching {
            accountEntry("pushHistory", JSONObject().put("items", items))
        }.getOrNull() ?: return null
        val dict = raw as? JSONObject ?: return null
        val ok = dict.opt("ok")
        if (ok is Boolean && !ok) return null
        val data = dict.optJSONObject("data") ?: dict
        if (!data.has("accepted") || data.opt("accepted") === JSONObject.NULL) {
            return null
        }
        return PushHistoryResult(
            accepted = ModuleJson.int(data.opt("accepted")),
            pushed = if (data.has("pushed") &&
                data.opt("pushed") !== JSONObject.NULL
            ) {
                ModuleJson.int(data.opt("pushed"))
            } else {
                null
            },
            reason = ModuleJson.str(data.opt("reason"))
                .ifEmpty { ModuleJson.str(data.opt("pushReason")) },
        )
    }

    /** 模块是否声明弹幕能力（manifest capabilities 含 danmaku）。 */
    val supportsDanmaku: Boolean
        get() = manifest.capabilities.contains("danmaku")

    /** 模块是否声明分季能力（manifest capabilities 含 seasons）。 */
    val supportsSeasons: Boolean
        get() = manifest.capabilities.contains("seasons")

    /**
     * seasons(sourceId) → 季列表原始项（选季约定，移植 iOS
     * ModuleProvider.fetchSeasons）：每项保留完整 drama 并补扁平
     * 字段 id/dramaId/sourceId/title/cover/remark/totalEpisode，
     * 建菜单见 Models.buildSeasonEntries。返回 null = 模块未声明
     * 能力、调用失败或形状不对（调用方回退标题搜索）；返回空
     * 列表 = 模块说无季（调用方同样回退，空本身不是错误）。
     * 信封 {ok,data}、data.items 或直接数组都认。同步阻塞，
     * 调用方须在后台线程调用（同本类其他 API）。
     */
    fun fetchSeasons(
        sourceId: String, timeoutMs: Long = 8_000L,
    ): List<JSONObject>? {
        if (!supportsSeasons) return null
        val result = runCatching {
            call(
                "seasons", JSONArray().put(sourceId),
                // 选季行非必需：单次至多 8s、最低优先，
                // 不许久占 TV 双实例池堵 resolve 取流
                timeoutMs = timeoutMs.coerceIn(1L, 8_000L),
                priority = PRIORITY_LOW,
            )
        }
        if (result.isFailure) return null
        // 模块返回 null = 无季（空列表），与调用失败（null 返回）区分，同 iOS
        val raw = result.getOrNull() ?: return emptyList()
        var payload: Any? = raw
        if (raw is JSONObject) {
            val ok = raw.opt("ok")
            if (ok is Boolean && !ok) return null
            payload = if (raw.has("data") && raw.opt("data") !== JSONObject.NULL) {
                raw.opt("data")
            } else {
                raw
            }
        }
        val array = when (payload) {
            is JSONObject -> payload.optJSONArray("items") ?: return null
            is JSONArray -> payload
            else -> return null
        }
        val out = ArrayList<JSONObject>()
        for (i in 0 until minOf(array.length(), 256)) {
            array.optJSONObject(i)?.let { out.add(it) }
        }
        return out
    }

    /**
     * danmakuIds(task) → {series, video}（对齐 iOS ModuleProvider）：
     * 任何失败都按「无弹幕」返回 null，不打断播放。
     */
    fun danmakuIds(task: JSONObject): Pair<String, String>? {
        if (!supportsDanmaku) return null
        val result = runCatching {
            call("danmakuIds", JSONArray().put(task)) as? JSONObject
        }.getOrNull() ?: return null
        val series = ModuleJson.str(result.opt("series"))
        val video = ModuleJson.str(result.opt("video"))
        if (series.isEmpty() || video.isEmpty()) return null
        return series to video
    }

    /**
     * danmaku(series, video, startMs, durationMs) → DanmakuPage
     * （{items[{id,text,timeMs}], nextMs, total}，对齐 iOS）。
     */
    fun danmaku(
        series: String, video: String, startMs: Long, durationMs: Long,
    ): DanmakuPage {
        val result = call(
            "danmaku",
            JSONArray().put(series).put(video).put(startMs).put(durationMs),
        ) as? JSONObject ?: throw ModuleException("模块弹幕格式无效")
        val array = result.optJSONArray("items") ?: JSONArray()
        val items = ArrayList<DanmakuItem>()
        for (i in 0 until minOf(array.length(), 20000)) {
            val entry = array.optJSONObject(i) ?: continue
            val text = ModuleJson.str(entry.opt("text")).take(500)
            if (text.isEmpty()) continue
            val timeMs = ModuleJson.long(entry.opt("timeMs"))
            val id = ModuleJson.str(entry.opt("id")).ifEmpty { "$timeMs-$text" }
            items.add(DanmakuItem(id = id, text = text, timeMs = timeMs))
        }
        return DanmakuPage(
            items = items,
            nextMs = ModuleJson.long(result.opt("nextMs")),
            total = ModuleJson.long(result.opt("total")),
        )
    }

    /** 取流/弹幕共用任务（字段与 Go Task 一致）。 */
    fun mediaTask(
        drama: DramaItem, chapter: ChapterItem, index: Int, total: Int,
    ): JSONObject = JSONObject()
        .put("dramaId", drama.id)
        .put("dramaTitle", drama.title)
        .put("chapter", chapter.raw)
        .put("index", index)
        .put("total", total)
        .put("outPath", "")
        .put("releaseStatus", "")

    /** 关闭运行时池：空闲实例立即停，忙碌实例在调用结束回池时自毁。 */
    fun close() {
        val toStop: List<Instance>
        poolLock.withLock {
            poolClosed = true
            toStop = idleInstances.toList()
            idleInstances.clear()
            createdInstances -= toStop.size
            poolChanged.signalAll()
        }
        toStop.forEach {
            it.executor.shutdownNow()
            destroyWebView(it)
        }
    }

    /**
     * 安装后探活：借一个实例把模块代码真正加载一遍（Rhino 失败自动
     * 转 WebView），返回失败原因、成功返回 null。让「装上了但用不
     * 了」在安装当场就报出原因，而不是进首页才看到空分类。
     */
    fun probeLoad(): String? {
        val instance = try {
            // 300 预热给扩容资格:常态4外第5/6个排队600ms
            // 后真扩容冷建,不再空转排队复用暖实例
            acquireInstance(priority = PRIORITY_DETAIL)
        } catch (e: Exception) {
            return e.message ?: "模块引擎不可用"
        }
        val future = instance.executor.submit<String?> {
            try {
                ensureLoaded(instance)
                null
            } catch (e: Exception) {
                e.message ?: "模块代码加载失败"
            }
        }
        return try {
            val error = future.get(CALL_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            releaseInstance(instance)
            error
        } catch (e: TimeoutException) {
            retireInstance(instance)
            "模块加载超时"
        } catch (e: Exception) {
            releaseInstance(instance)
            e.cause?.message ?: "模块代码加载失败"
        }
    }

    // MARK: - 调用通道（参数/结果走 JSON，同 Go call / iOS invoker）

    private fun call(
        function: String,
        arguments: JSONArray,
        timeoutMs: Long = CALL_TIMEOUT_MS,
        priority: Int = PRIORITY_NORMAL,
    ): Any? {
        // 排队+执行共用一份总预算：旧版各给一份 timeoutMs，
        // resolve/detail 单调用最坏 15+15=30s，超 AppState
        // 20s 链封顶后过期链仍占实例跑满，堵当前条。排队
        // 耗掉的时间从执行预算里扣，慢链到点即报废腾名额
        val deadlineMs = System.currentTimeMillis() + timeoutMs
        val instance = acquireInstance(timeoutMs, priority)
        val remainingMs = deadlineMs - System.currentTimeMillis()
        if (remainingMs <= 0) {
            releaseInstance(instance)
            throw ModuleException("模块响应超时，请重试")
        }
        val future = instance.executor.submit<Any?> {
            invokeSync(instance, function, arguments, remainingMs)
        }
        return try {
            val result = future.get(remainingMs, TimeUnit.MILLISECONDS)
            releaseInstance(instance)
            result
        } catch (e: InterruptedException) {
            // 调用方被中断时实例任务还在跑：报废不回池，
            // 旧版走通用 Exception 分支把忙碌实例放回空闲
            // 池，下一借者提交后排在僵尸任务后面干等
            Thread.currentThread().interrupt()
            retireInstance(instance)
            throw ModuleException("模块调用已取消")
        } catch (e: TimeoutException) {
            // 超时实例报废不回池（同 iOS）：JS 层靠指令观察器中断，
            // 卡在桥的阻塞 IO 里的线程无法强杀，腾名额让新建实例顶上，
            // 迟到结果无人再用；报超时让 UI 恢复
            retireInstance(instance)
            throw ModuleException("模块响应超时，请重试")
        } catch (e: Exception) {
            releaseInstance(instance)
            throw (e.cause as? ModuleException)
                ?: ModuleException(e.cause?.message ?: "模块调用失败")
        }
    }

    /**
     * 借实例：先空闲、未达上限新建、达上限排队。排队与
     * 执行共用 call() 的总预算（timeoutMs）——账号慢动作
     * 180 秒总预算内排队+执行，resolve/detail 15 秒封顶，
     * 不再排队一份、执行再一份把过期链拖成双倍时长。
     */
    private fun acquireInstance(
        timeoutMs: Long = CALL_TIMEOUT_MS,
        priority: Int = PRIORITY_NORMAL,
    ): Instance {
        val deadline = System.currentTimeMillis() + timeoutMs
        poolLock.withLock {
            // 无更高优先等待者时才可直接拿，防低优先插队
            fun canTakeNow(): Boolean =
                poolWaiters.none { it.priority < priority }
            if (canTakeNow()) {
                idleInstances.removeLastOrNull()?.let { return it }
                if (createdInstances < instanceLimit) {
                    createdInstances++
                    return Instance()
                }
            }
            val waiter = PoolWaiter(
                priority, poolSeq++, System.currentTimeMillis(),
            )
            poolWaiters.add(waiter)
            try {
                while (true) {
                    if (poolClosed) throw ModuleException("模块已关闭")
                    val head = poolWaiters.minWithOrNull(
                        compareBy<PoolWaiter>({ it.priority }, { it.seq }),
                    )
                    // 峰时临时扩容：只有队首的 resolve/detail
                    // 排队满 BURST_WAIT_MS 还借不到，才新建
                    // 临时实例（上限 BURST_INSTANCE_LIMIT）。
                    // 瞬时占用（常态加载）等一等就有空闲实例，
                    // 不增线程；normal/low 永不触发扩容。队首
                    // 扩容离开后 finally 唤醒下一位，其排队时
                    // 长多半已满，可接力扩容，冷加载并行进行。
                    // 每实例独立执行器/JS 上下文（Rhino scope
                    // 或 WebView），共享桥均为并发结构，扩容
                    // 不引入跨线程共享 JS 状态。
                    // 285 验线B 暖池门槛：累计加载满常态上限
                    // 前不扩容——首开预热未完时竞速链排队扩容
                    // 等于再冷建 WebView 拖首帧；闸 4 主协调
                    // 下扩容只兜底闸外旁路占池（见字段注释）。
                    val burstAtMs = waiter.enqueuedAtMs + BURST_WAIT_MS
                    val poolWarmed =
                        loadedInstanceCount.get() >= instanceLimit
                    if (head === waiter) {
                        idleInstances.removeLastOrNull()?.let { return it }
                        if (createdInstances < instanceLimit ||
                            (poolWarmed &&
                                priority <= PRIORITY_DETAIL &&
                                createdInstances < burstInstanceLimit &&
                                System.currentTimeMillis() >= burstAtMs)
                        ) {
                            createdInstances++
                            return Instance()
                        }
                    }
                    val nowMs = System.currentTimeMillis()
                    val remaining = deadline - nowMs
                    if (remaining <= 0) {
                        throw ModuleException("模块响应超时，请重试")
                    }
                    // 扩容资格到点须醒来复查，不能一觉睡到
                    // 排队截止；其余情况等释放/关闭信号即可。
                    // 未暖满时扩容资格不存在，不按 burstAtMs
                    // 醒来，免到点后 1ms 忙等轮询（验线B）
                    val awaitMs = if (
                        poolWarmed &&
                        head === waiter &&
                        priority <= PRIORITY_DETAIL &&
                        createdInstances in
                            instanceLimit until burstInstanceLimit
                    ) {
                        minOf(remaining, maxOf(1L, burstAtMs - nowMs))
                    } else {
                        remaining
                    }
                    poolChanged.await(awaitMs, TimeUnit.MILLISECONDS)
                }
            } finally {
                poolWaiters.remove(waiter)
                poolChanged.signalAll()
            }
        }
    }

    private fun releaseInstance(instance: Instance) {
        var stop = false
        poolLock.withLock {
            // 峰后回收：临时扩容的实例不常驻。已有常态上限
            // 个空闲实例且无人排队时，本次释放的实例直接
            // 销毁，createdInstances 逐步回落到 INSTANCE_LIMIT；
            // 有人排队则先回池供其复用（暖实例），不销毁后
            // 再让排队者冷建。空闲数因此恒不超过常态上限。
            if (poolClosed ||
                (createdInstances > instanceLimit &&
                    idleInstances.size >= instanceLimit &&
                    poolWaiters.isEmpty())
            ) {
                createdInstances--
                stop = true
            } else {
                idleInstances.addLast(instance)
            }
            poolChanged.signalAll()
        }
        if (stop) {
            instance.executor.shutdownNow()
            destroyWebView(instance)
        }
    }

    private fun retireInstance(instance: Instance) {
        poolLock.withLock {
            createdInstances--
            poolChanged.signalAll()
        }
        instance.executor.shutdownNow()
        destroyWebView(instance)
    }

    /** WebView 只能在主线程销毁；报废/关闭时投递过去，不阻塞调用方。 */
    private fun destroyWebView(instance: Instance) {
        val webView = instance.webView ?: return
        instance.webView = null
        Handler(Looper.getMainLooper()).post {
            runCatching {
                webView.stopLoading()
                webView.removeJavascriptInterface("__bridge")
                webView.destroy()
            }
        }
    }

    private fun invokeSync(
        instance: Instance,
        function: String,
        arguments: JSONArray,
        timeoutMs: Long = CALL_TIMEOUT_MS,
    ): Any? {
        ensureLoaded(instance)
        val text = if (instance.webView != null) {
            invokeWeb(instance, function, arguments, timeoutMs)
        } else {
            invokeRhino(instance, function, arguments, timeoutMs)
        }
        if (text == "null" || text == "undefined") return null
        return when {
            text.startsWith("{") -> JSONObject(text)
            text.startsWith("[") -> JSONArray(text)
            else -> JSONObject("{\"v\":$text}").opt("v")
        }
    }

    private fun invokeRhino(
        instance: Instance,
        function: String,
        arguments: JSONArray,
        timeoutMs: Long = CALL_TIMEOUT_MS,
    ): String {
        val cx = DeadlineContextFactory.enterCx()
        try {
            cx.optimizationLevel = -1 // 解释模式：Android 不能生成 JVM 字节码
            cx.languageVersion = Context.VERSION_ES6
            val sc = instance.scope
                ?: throw ModuleException(instance.loadError ?: "模块代码加载失败")
            DeadlineContextFactory.deadlineMs.set(
                System.currentTimeMillis() + timeoutMs
            )
            val invoker = ScriptableObject.getProperty(sc, "__invoke")
            val result = try {
                (invoker as org.mozilla.javascript.Function).call(
                    cx, sc, sc, arrayOf(function, arguments.toString())
                )
            } catch (e: RhinoException) {
                throw jsModuleException(e)
            } catch (e: ModuleTimeoutError) {
                throw ModuleException("模块响应超时，请重试")
            } finally {
                DeadlineContextFactory.deadlineMs.set(Long.MAX_VALUE)
            }
            return Context.toString(result)
        } finally {
            Context.exit()
        }
    }

    /**
     * 实例首次调用时加载模块代码：先 Rhino，加载失败改走 WebView
     * （见类注释）。两边都失败时把两个原因一起报出，不静默空转。
     */
    private fun ensureLoaded(instance: Instance) {
        if (instance.scope != null || instance.webView != null) return
        // 加载失败不永久毒化实例：WebView 初始化超时这类瞬时
        // 失败若一直缓存，池里这个名额就永远废了。60 秒后
        // 允许重试一次（真坏的模块每分钟至多重解析一遍，
        // 不会每次调用都付全量加载代价）
        instance.loadError?.let {
            if (System.currentTimeMillis() - instance.loadErrorAt <
                LOAD_RETRY_MS
            ) {
                throw ModuleException(it)
            }
            instance.loadError = null
        }
        if (!rhinoLoadFailed) {
            try {
                loadRhino(instance)
                noteInstanceLoaded(instance)
                return
            } catch (e: Exception) {
                rhinoLoadFailed = true
                rhinoLoadError = e.message ?: "模块代码加载失败"
                bridge.log(
                    "Rhino 引擎加载模块失败（${rhinoLoadError}），改用 WebView 引擎"
                )
            }
        }
        try {
            try {
                loadWeb(instance)
            } catch (e: Exception) {
                // 365 日记#334：WebView 初始化超时是瞬时失败
                // （provider 冷启/主线程忙），立刻换一只新
                // WebView 重试一次，不等 60 秒缓存到期才自愈；
                // 期间账号/分类/首页全线失败就是这么来的
                if ((e.message ?: "").contains("初始化超时")) {
                    bridge.log("WebView 引擎初始化超时，立即重试一次")
                    loadWeb(instance)
                } else {
                    throw e
                }
            }
        } catch (e: Exception) {
            val message = "模块代码加载失败：${e.message ?: "未知错误"}" +
                if (rhinoLoadError.isNotEmpty()) {
                    "（Rhino 引擎同样失败：$rhinoLoadError）"
                } else {
                    ""
                }
            instance.loadError = message
            // 365 瞬时初始化超时只毒化 5 秒（回拨 loadErrorAt
            // 实现），真坏模块仍按 LOAD_RETRY_MS 60 秒节流，
            // 不每次调用都付全量加载代价
            instance.loadErrorAt = if (
                (e.message ?: "").contains("初始化超时")
            ) {
                System.currentTimeMillis() -
                    (LOAD_RETRY_MS - TRANSIENT_LOAD_RETRY_MS)
            } else {
                System.currentTimeMillis()
            }
            throw ModuleException(message)
        }
        noteInstanceLoaded(instance)
    }

    /** 285 验线B：实例首次成功加载计数（暖池门槛，见
     *  loadedInstanceCount）。同实例只计一次，失败重试
     *  成功后补计；只在实例 executor 线程调用。 */
    private fun noteInstanceLoaded(instance: Instance) {
        if (instance.loadedCounted) return
        instance.loadedCounted = true
        loadedInstanceCount.incrementAndGet()
    }

    /** Rhino 通道加载：建上下文、注入 host shim、按 Go 方式包装模块代码。 */
    private fun loadRhino(instance: Instance) {
        val cx = DeadlineContextFactory.enterCx()
        try {
            cx.optimizationLevel = -1
            cx.languageVersion = Context.VERSION_ES6
            // 顶层代码也要有 deadline：此前加载期 deadline 是
            // 无限，模块顶层死循环会把实例线程永久烧在 CPU 上，
            // 外层超时报废也停不掉它
            DeadlineContextFactory.deadlineMs.set(
                System.currentTimeMillis() + CALL_TIMEOUT_MS
            )
            try {
                loadRhinoInContext(instance, cx)
            } finally {
                DeadlineContextFactory.deadlineMs.set(Long.MAX_VALUE)
            }
        } finally {
            Context.exit()
        }
    }

    private fun loadRhinoInContext(instance: Instance, cx: Context): ScriptableObject {
        instance.scope?.let { return it }
        instance.loadError?.let { throw ModuleException(it) }
        try {
            val sc = cx.initStandardObjects()
            // 模块代码不可信：封掉 LiveConnect 的 Java 入口，只放行桥对象本身
            cx.setClassShutter { className ->
                className == HostBridge::class.java.name ||
                    className.startsWith("java.lang.String") ||
                    className.startsWith("java.lang.Number") ||
                    className.startsWith("java.lang.Boolean")
            }
            for (name in listOf("Packages", "java", "javax", "org", "com", "edu", "net")) {
                ScriptableObject.deleteProperty(sc, name)
            }
            ScriptableObject.putProperty(sc, "__bridge", Context.javaToJS(bridge, sc))
            cx.evaluateString(sc, HOST_SHIM, "host-shim", 1, null)
            cx.evaluateString(
                sc, "__hostObject.source = '${manifest.id}';", "host-source", 1, null
            )
            // 与 Go parseModule 相同的包装方式：(function(module, exports, host) { <main.js> })
            val wrapper = cx.evaluateString(
                sc, "(function(module, exports, host) {\n${downgradeConst(code)}\n})", "main.js", 1, null
            ) as org.mozilla.javascript.Function
            val moduleObject = cx.evaluateString(sc, "({ exports: {} })", "module", 1, null)
            val exports = ScriptableObject.getProperty(
                moduleObject as ScriptableObject, "exports"
            )
            val hostObject = ScriptableObject.getProperty(sc, "__hostObject")
            wrapper.call(cx, sc, sc, arrayOf(moduleObject, exports, hostObject))
            val liveExports = ScriptableObject.getProperty(moduleObject as ScriptableObject, "exports")
            // 与 Go moduleInvoker 相同的调用器（异步函数拒绝）
            val factory = cx.evaluateString(
                sc,
                """
                (function(exports) {
                    return function(name, encoded) {
                        var target = exports[name];
                        if (typeof target !== 'function') throw new Error('模块未导出函数 ' + name);
                        var result = target.apply(exports, JSON.parse(encoded));
                        if (result && typeof result.then === 'function') {
                            throw new Error('模块函数 ' + name + ' 不能是异步函数');
                        }
                        return __safeStringify(result);
                    };
                })
                """.trimIndent(),
                "invoker", 1, null
            ) as org.mozilla.javascript.Function
            val bound = factory.call(cx, sc, sc, arrayOf(liveExports))
            ScriptableObject.putProperty(sc, "__invoke", bound)
            instance.scope = sc
            return sc
        } catch (e: ModuleException) {
            throw e
        } catch (e: Exception) {
            val message = if (e is RhinoException) jsErrorMessage(e) else (e.message ?: "模块代码加载失败")
            throw ModuleException(message)
        }
    }

    // MARK: - WebView 通道（V8 后备引擎，见类注释）

    /**
     * 在主线程建 WebView、封死页面网络、注入同步桥，再一次性求值
     * 「shim + 模块代码 + 调用器」。模块顶层若抛错，脚本回
     * {ok:0,error}；语法错误则整段不执行、结果为 null，原因从
     * console 错误里取。阻塞等待，调用方在实例执行器线程。
     */
    private fun loadWeb(instance: Instance) {
        // 365 日记#334：池里 4-8 个实例冷启同时建 WebView
        // 互相挤主线程/provider 初始化，整批等不到
        // onPageFinished 一起超时。全引擎串行加载，一只
        // 热了后面的就快；只在实例 executor 线程阻塞，
        // 主线程不持锁，无死锁面
        webLoadLock.lock()
        try {
            loadWebLocked(instance)
        } finally {
            webLoadLock.unlock()
        }
    }

    private fun loadWebLocked(instance: Instance) {
        val mainHandler = Handler(Looper.getMainLooper())
        val ready = CountDownLatch(1)
        var createError: String? = null
        mainHandler.post {
            try {
                val webView = WebView(appContext)
                webView.settings.javaScriptEnabled = true
                webView.settings.domStorageEnabled = false
                webView.settings.allowFileAccess = false
                webView.settings.allowContentAccess = false
                webView.settings.blockNetworkLoads = true
                webView.addJavascriptInterface(WebBridge(bridge), "__bridge")
                webView.webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(
                        view: WebView?,
                        request: WebResourceRequest?,
                    ): WebResourceResponse = WebResourceResponse(
                        "text/plain", "utf-8",
                        java.io.ByteArrayInputStream(ByteArray(0)),
                    )

                    override fun onPageFinished(view: WebView?, url: String?) {
                        ready.countDown()
                    }

                    // 365 空白 data 页 onPageFinished 偶发不来
                    // （日记#334 等满 15 秒超时），内容可见
                    // 同样算就绪，哪个先到用哪个
                    override fun onPageCommitVisible(
                        view: WebView?,
                        url: String?,
                    ) {
                        ready.countDown()
                    }
                }
                webView.webChromeClient = object : WebChromeClient() {
                    override fun onConsoleMessage(
                        message: ConsoleMessage?,
                    ): Boolean {
                        if (message?.messageLevel() ==
                            ConsoleMessage.MessageLevel.ERROR
                        ) {
                            synchronized(instance.consoleErrors) {
                                instance.consoleErrors.addLast(
                                    message.message().take(500)
                                )
                                while (instance.consoleErrors.size > 8) {
                                    instance.consoleErrors.removeFirst()
                                }
                            }
                        }
                        return true
                    }
                }
                instance.webView = webView
                webView.loadDataWithBaseURL(
                    null, "<html><body></body></html>", "text/html", "utf-8", null,
                )
            } catch (e: Exception) {
                createError = e.message ?: e.javaClass.simpleName
                ready.countDown()
            }
        }
        if (!ready.await(15, TimeUnit.SECONDS)) {
            destroyWebView(instance)
            throw ModuleException("WebView 引擎初始化超时")
        }
        createError?.let {
            destroyWebView(instance)
            throw ModuleException("WebView 引擎初始化失败：$it")
        }
        val setup = """
            (function() {
              try {
                window.fetch = undefined;
                window.XMLHttpRequest = undefined;
                window.WebSocket = undefined;
                window.EventSource = undefined;
            $HOST_SHIM
                __hostObject.source = '${manifest.id}';
                var module = { exports: {} };
                (function(module, exports, host) {
            $code
                })(module, module.exports, __hostObject);
                var __exports = module.exports;
                window.__invokeJson = function(name, encoded) {
                  try {
                    var target = __exports[name];
                    if (typeof target !== 'function') {
                      throw new Error('模块未导出函数 ' + name);
                    }
                    var result = target.apply(__exports, JSON.parse(encoded));
                    if (result && typeof result.then === 'function') {
                      throw new Error('模块函数 ' + name + ' 不能是异步函数');
                    }
                    return JSON.stringify({
                      ok: 1,
                      text: __safeStringify(result)
                    });
                  } catch (e) {
                    return JSON.stringify({
                      ok: 0, error: String((e && e.message) || e),
                      code: String((e && (e.code || e.dyCode)) || ''),
                      retryAfterMs: Number(e && e.retryAfterMs) || 0
                    });
                  }
                };
                return JSON.stringify({ ok: 1 });
              } catch (e) {
                return JSON.stringify({
                  ok: 0, error: String((e && e.message) || e)
                });
              }
            })()
        """.trimIndent()
        val raw = evaluateWeb(instance, setup, CALL_TIMEOUT_MS)
        val envelope = raw?.let {
            runCatching { JSONObject(it) }.getOrNull()
        }
        if (envelope == null || envelope.optInt("ok") != 1) {
            val reason = envelope?.optString("error")?.ifEmpty { null }
                ?: synchronized(instance.consoleErrors) {
                    instance.consoleErrors.lastOrNull()
                }
                ?: "脚本未执行（可能是语法错误）"
            destroyWebView(instance)
            throw ModuleException("WebView 引擎加载失败：$reason")
        }
        bridge.log("模块已改用 WebView 引擎加载")
    }

    /** WebView 通道调用：求值 __invokeJson，解信封，错误原样抛出。 */
    private fun invokeWeb(
        instance: Instance,
        function: String,
        arguments: JSONArray,
        timeoutMs: Long = CALL_TIMEOUT_MS,
    ): String {
        // 先清旧 console 错误：不清的话本次调用无响应时会把
        // 上一次调用的错误张冠李戴报出来，误导排查
        synchronized(instance.consoleErrors) {
            instance.consoleErrors.clear()
        }
        val script = "window.__invokeJson(" +
            JSONObject.quote(function) + "," +
            JSONObject.quote(arguments.toString()) + ")"
        val raw = evaluateWeb(instance, script, timeoutMs)
            ?: throw ModuleException(
                synchronized(instance.consoleErrors) {
                    instance.consoleErrors.lastOrNull()
                } ?: "模块调用无响应"
            )
        val envelope = runCatching { JSONObject(raw) }.getOrNull()
            ?: throw ModuleException("模块调用结果无效")
        if (envelope.optInt("ok") != 1) {
            // 364 WebView 通道同样带出冷却结构化字段
            throw ModuleException(
                envelope.optString("error").ifEmpty { "模块调用失败" },
                envelope.optLong("retryAfterMs").coerceAtLeast(0L),
                envelope.optString("code"),
            )
        }
        return envelope.optString("text").ifEmpty { "null" }
    }

    /**
     * 主线程 evaluateJavascript 并阻塞等回调。返回值是脚本返回的
     * 字符串（evaluateJavascript 的 JSON 编码在此解开）；脚本抛错/
     * 语法错误时回调给 "null"，这里返回 null 由调用方结合 console
     * 错误报错。超时返回 null（外层 call 的超时负责报废实例）。
     */
    private fun evaluateWeb(
        instance: Instance,
        script: String,
        timeoutMs: Long,
    ): String? {
        val webView = instance.webView ?: return null
        val latch = CountDownLatch(1)
        var result: String? = null
        Handler(Looper.getMainLooper()).post {
            runCatching {
                webView.evaluateJavascript(script) { value ->
                    result = value
                    latch.countDown()
                }
            }.onFailure { latch.countDown() }
        }
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) return null
        val encoded = result ?: return null
        if (encoded == "null") return null
        return runCatching {
            JSONArray("[$encoded]").optString(0)
        }.getOrNull()
    }

    /** 364 源抛的 Error 上挂的 code/retryAfterMs 带出来：
     *  冷却期内宿主据此停自动重试+倒计时，不再反复打源。 */
    private fun jsModuleException(e: RhinoException): ModuleException {
        var code = ""
        var retryAfterMs = 0L
        val value = (e as? JavaScriptException)?.value
        if (value is ScriptableObject) {
            fun prop(name: String): Any? = runCatching {
                ScriptableObject.getProperty(value, name)
            }.getOrNull()?.takeIf {
                it != ScriptableObject.NOT_FOUND
            }
            code = (prop("code") ?: prop("dyCode"))
                ?.toString()?.takeIf { it != "undefined" } ?: ""
            retryAfterMs = (prop("retryAfterMs") as? Number)
                ?.toLong()?.coerceAtLeast(0L) ?: 0L
        }
        return ModuleException(
            jsErrorMessage(e), retryAfterMs, code,
        )
    }

    private fun jsErrorMessage(e: RhinoException): String {
        // RhinoException.message 形如 "Error: xxx (main.js#1)"，剥掉位置尾巴
        var message = e.message ?: "模块异常"
        message = message.removePrefix("Error: ")
        val paren = message.lastIndexOf(" (")
        if (paren > 0) message = message.substring(0, paren)
        return message.ifEmpty { "模块异常" }
    }

    companion object {
        private const val CALL_TIMEOUT_MS = 60_000L
        private const val PRIORITY_RESOLVE = 0
        private const val PRIORITY_DETAIL = 1
        private const val PRIORITY_NORMAL = 2
        private const val PRIORITY_LOW = 3

        /** 账号慢动作（取会话/登录页/历史同步）超时，见 accountTimeoutMs。 */
        private const val ACCOUNT_CALL_TIMEOUT_MS = 180_000L

        /** TV 源状态核验封顶，见 accountPriority。 */
        private const val TV_VERIFY_TIMEOUT_MS = 20_000L

        /** 后台状态核验动作：低优先不占池。 */
        private val VERIFY_ACCOUNT_ACTIONS = setOf(
            "status", "profile", "vipStatus",
            "keepAlive", "dailySync",
        )

        private val SLOW_ACCOUNT_ACTIONS = setOf(
            "pullSession", "loginPage", "history", "pushHistory",
            // 模块 4.0.0 accountApi 里同样要出网的动作：保活探测
            // + 会话桥恢复、每日同步、收藏/资料拉取、进度上报、
            // 发码/验码/导入 cookie，60 秒会在正常路径上误报超时
            "keepAlive", "dailySync", "favorites", "profile",
            // status 读类动作会触发模块惰性每日同步（出网拉
            // 历史），同样按慢动作给预算
            "status",
            "progress", "sendCode", "login", "importCookie",
        )

        /** 同模块常态并行实例上限（对齐 Go moduleInstanceLimit / iOS 池 limit）。 */
        private const val INSTANCE_LIMIT = 4

        /**
         * 峰时临时实例上限：切集/快速滑动时 resolve/detail
         * 排队满 BURST_WAIT_MS 才扩到这里，峰后回收至常态
         * 上限。每实例可能是一份 WebView，不宜再高。
         * 上限对齐 AppState 准入闸 6（旧版 8：闸外旁路
         * 一起涌入时 8 条模块网络链并行抢带宽，当前条
         * 反而被预载拖慢）；等待 750->1500ms，正常
         * resolve 1-3s 内多半已有实例回池，瞬时排队不
         * 冷建 WebView 与当前条首帧抢主线程/CPU，真峰值
         * 排队超 1.5s 仍扩容。
         */
        private const val BURST_INSTANCE_LIMIT = 8 // 299首开峰值扩8,峰后回收
        private const val BURST_WAIT_MS = 600L // 299激进:排队600ms即扩容,不等1.5s

        /** 加载失败实例的重试间隔，见 ensureLoaded。 */
        private const val LOAD_RETRY_MS = 60_000L

        /** 365 瞬时初始化超时的毒化时长，见 ensureLoaded。 */
        private const val TRANSIENT_LOAD_RETRY_MS = 5_000L

        /** 365 全引擎串行建 WebView 的锁，见 loadWeb。 */
        private val webLoadLock = ReentrantLock()
    }
}

/**
 * Rhino 的 const 是函数作用域（同函数不同块重复声明 const 直接
 * 报 redeclaration，iOS JSC 无此问题）。加载前把 const 声明降为
 * let（块作用域正确）；扫描跳过字符串/模板/注释，不误伤文本。
 */
private fun downgradeConst(code: String): String {
    val out = StringBuilder(code.length)
    var i = 0
    val n = code.length
    while (i < n) {
        val c = code[i]
        when {
            c == '"' || c == '\'' || c == '`' -> {
                var j = i + 1
                while (j < n) {
                    if (code[j] == '\\') { j += 2; continue }
                    if (code[j] == c) { j++; break }
                    if (c != '`' && code[j] == '\n') break
                    j++
                }
                out.append(code, i, minOf(j, n)); i = j
            }
            c == '/' && i + 1 < n && code[i + 1] == '/' -> {
                var j = code.indexOf('\n', i)
                if (j < 0) j = n
                out.append(code, i, j); i = j
            }
            c == '/' && i + 1 < n && code[i + 1] == '*' -> {
                var j = code.indexOf("*/", i + 2)
                j = if (j < 0) n else j + 2
                out.append(code, i, j); i = j
            }
            c.isLetter() || c == '_' || c == '$' -> {
                var j = i
                while (j < n && (code[j].isLetterOrDigit() || code[j] == '_' || code[j] == '$')) j++
                val word = code.substring(i, j)
                if (word == "const") {
                    var k = j
                    while (k < n && code[k].isWhitespace()) k++
                    val next = if (k < n) code[k] else ' '
                    val prevOk = out.isEmpty() || !(out.last().isLetterOrDigit() || out.last() == '.')
                    if (prevOk && (next.isLetter() || next == '_' || next == '$' || next == '{' || next == '[')) {
                        out.append("let")
                    } else out.append(word)
                } else out.append(word)
                i = j
            }
            else -> { out.append(c); i++ }
        }
    }
    return out.toString()
}

private class ModuleTimeoutError : Error("模块响应超时")

/**
 * 带指令计数观察器的 ContextFactory：JS 死循环到点中断（Go Interrupt
 * 的对应物）。deadline 必须按线程隔离——运行时池多实例并行时全局
 * 一份会互相覆盖、误杀/放过（8.5）。
 */
private object DeadlineContextFactory : ContextFactory() {
    val deadlineMs: ThreadLocal<Long> = ThreadLocal.withInitial { Long.MAX_VALUE }

    override fun makeContext(): Context = super.makeContext().apply {
        instructionObserverThreshold = 10_000
    }

    fun enterCx(): Context = enterContext()

    override fun observeInstructionCount(cx: Context, instructionCount: Int) {
        if (System.currentTimeMillis() > deadlineMs.get()) throw ModuleTimeoutError()
    }
}

/**
 * host.* 桥的原生实现：与 JS 上下文无关，只依赖清单与状态目录。
 * 约定与 iOS ModuleHostBridge 一一对应：fetch/fetchText 先校验清单 hosts
 * 声明（allowsHost），未声明直接抛错；出错抛出的 JS Error 带
 * status/body/blocked/oversized 属性。所有方法同步阻塞，在引擎线程上跑。
 * 方法须 public 且参数用 Any（Rhino 传入 ConsString，toString 归一）。
 */
class HostBridge(
    private val manifest: ModuleManifest,
    private val stateDirectory: File,
    private val appContext: AndroidContext? = null,
) {
    private val cache = ConcurrentHashMap<String, Pair<String, Long>>()
    private val ticketLock = Any()

    /**
     * host.exclusive 跨实例串行锁（8.5，对齐 iOS exclusiveLock）：
     * 可重入——同一实例嵌套 exclusive 不自锁（Go 侧嵌套报错，iOS
     * 递归锁放行，此处从 iOS）。桥被池内全部实例共享，锁因此跨实例。
     */
    private val exclusiveLock = ReentrantLock()

    fun exclusiveBegin() {
        // 带超时等锁：持锁实例若被超时报废且线程卡死在阻塞
        // IO 里，锁永远不释放，后续所有 exclusive 调用会全
        // 部挂死。180 秒（账号慢动作上限）还等不到就报错，
        // 让调用方看到失败而不是无限转圈
        val locked = try {
            exclusiveLock.tryLock(180, TimeUnit.SECONDS)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (!locked) {
            throw ModuleException("模块忙碌，请稍后重试")
        }
    }
    fun exclusiveEnd() = exclusiveLock.unlock()

    /** 状态文件读写锁：多实例并发 load/save 同一文件不许交错写坏。 */
    private val stateLock = Any()
    private var ticketCounter = 0
    private val issuedTickets = HashSet<Int>()


    fun log(message: Any?) {
        val text = message.toString().take(2000)
        Log.i("LvguoModule", "[模块 ${manifest.id}] $text")
    }

    fun sleep(ms: Any?) {
        val value = (ms as? Number)?.toLong() ?: ms.toString().toLongOrNull() ?: 0L
        if (value > 0) Thread.sleep(minOf(value, 30_000L))
    }

    // MARK: - host.fetch

    fun fetchEnvelope(json: Any?): String {
        val payload = parsePayload(json) ?: return envelope("error" to "请求参数无效")
        val urlString = ModuleJson.str(payload.opt("url"))
        val url = try { URL(urlString) } catch (e: Exception) { null }
        val host = url?.host.orEmpty()
        if (url == null || host.isEmpty()) return envelope("error" to "请求地址无效")
        // 366 网飞猫媒体 CDN 是动态 IP，清单无从声明；
        // IP 字面量主机放行（域名仍须声明），tls 容忍见 perform
        if (!manifest.allowsHost(host) &&
            !com.lvguo.video.data.TlsCompat.isIpLiteral(host)
        ) {
            return envelope("error" to "模块清单未声明访问 $host")
        }
        val ticket = ModuleJson.int(payload.opt("ticket"))
        if (ticket > 0) {
            val consumed = synchronized(ticketLock) { issuedTickets.remove(ticket) }
            if (!consumed) return envelope("error" to "站源请求名额已失效")
        }
        // 超时封顶 30 秒：模块传天文数字会让实例线程卡在
        // 网络里远超调用超时，报废后线程与连接还长期占着
        // 带宽与当前条抢（旧封顶 120 秒、默认 30 秒，单
        // 请求就能把过期链拖成分钟级僵尸）
        val timeoutMs = minOf(
            ModuleJson.int(payload.opt("timeoutMs")), 30_000,
        )
        val limitValue = ModuleJson.int(payload.opt("limit"))
        val limit = if (limitValue > 0) minOf(limitValue, 64 shl 20) else 4 shl 20
        val binary = ModuleJson.bool(payload.opt("binary"))
        val anyStatus = ModuleJson.bool(payload.opt("anyStatus"))
        val acceptStatus = HashSet<Int>()
        payload.optJSONArray("acceptStatus")?.let { arr ->
            for (i in 0 until arr.length()) acceptStatus.add(ModuleJson.int(arr.opt(i)))
        }
        val headers = LinkedHashMap<String, String>()
        payload.optJSONObject("headers")?.let { obj ->
            for (key in obj.keys()) headers[key] = ModuleJson.str(obj.opt(key))
        }
        // 模块没给 UA 时补浏览器 UA（与模块 webUserAgent /
        // fetchText 默认同串）：不补的话 HttpURLConnection 发
        // Dalvik UA，部分站源直接按非浏览器请求拦截
        if (headers.keys.none { it.equals("User-Agent", true) }) {
            headers["User-Agent"] = DEFAULT_USER_AGENT
        }
        val body: ByteArray? = when {
            payload.has("bodyText") -> ModuleJson.str(payload.opt("bodyText"))
                .toByteArray(Charsets.UTF_8)
            payload.has("bodyB64") -> try {
                Base64.decode(ModuleJson.str(payload.opt("bodyB64")), Base64.DEFAULT)
            } catch (e: Exception) {
                null
            }
            else -> null
        }
        val method = ModuleJson.str(payload.opt("method")).uppercase().ifEmpty { "GET" }
        return when (val outcome = perform(
            url, method, headers, body,
            timeoutMs = if (timeoutMs > 0) timeoutMs else 15_000,
            followRedirects = ModuleJson.bool(payload.opt("followRedirects")),
            limit = limit,
            insecureTls = ModuleJson.bool(payload.opt("tlsInsecure")) ||
                ModuleJson.bool(payload.opt("insecureTls")),
        )) {
            is Outcome.Oversized -> envelope(
                "error" to "${manifest.name}返回的数据过大或读取失败", "oversized" to true
            )
            is Outcome.Failure -> envelope(
                "error" to "${manifest.name}连接失败：${outcome.message}"
            )
            is Outcome.Success -> {
                val reason = blockReason(outcome.headers, outcome.data)
                val blocked = reason.isNotEmpty()
                val acceptedByList = !blocked && outcome.status in acceptStatus &&
                    isJson(outcome.data)
                val acceptable = anyStatus || acceptedByList ||
                    (outcome.status in 200..299 && !blocked)
                if (!acceptable) {
                    // 309 anyStatus 审计：错误信封也带响应头
                    // （小写键数组），anyStatus=false 时模块
                    // 仍能从异常读 set-cookie/location
                    val errorHeaderObj = JSONObject()
                    val errorMerged =
                        LinkedHashMap<String, JSONArray>()
                    for ((k, v) in outcome.headers) {
                        val arr = errorMerged.getOrPut(
                            k.lowercase(),
                        ) { JSONArray() }
                        for (value in v) arr.put(value)
                    }
                    for ((k, v) in errorMerged) {
                        errorHeaderObj.put(k, v)
                    }
                    JSONObject()
                        .put(
                            "error",
                            responseErrorText(
                                host, outcome.status, reason,
                            ),
                        )
                        .put("status", outcome.status)
                        .put(
                            "bodyText",
                            String(outcome.data, Charsets.UTF_8),
                        )
                        .put("blocked", blocked)
                        .put("headers", errorHeaderObj)
                        .toString()
                } else {
                    val result = JSONObject()
                        .put("status", outcome.status)
                        .put("blocked", blocked)
                    val headerObj = JSONObject()
                    // 响应头键名统一小写：模块按 headers["set-cookie"]
                    // 数组读登录 cookie，服务端原样大小写
                    // （Set-Cookie）时它退化成 String(数组) 只取到
                    // 第一个 cookie，sessionid 不在首位就丢会话
                    val mergedHeaders = LinkedHashMap<String, JSONArray>()
                    for ((k, v) in outcome.headers) {
                        val arr = mergedHeaders.getOrPut(k.lowercase()) {
                            JSONArray()
                        }
                        for (value in v) arr.put(value)
                    }
                    for ((k, v) in mergedHeaders) headerObj.put(k, v)
                    result.put("headers", headerObj)
                    if (binary) {
                        result.put("bodyB64", Base64.encodeToString(outcome.data, Base64.NO_WRAP))
                    } else {
                        result.put("bodyText", String(outcome.data, Charsets.UTF_8))
                    }
                    result.toString()
                }
            }
        }
    }

    /**
     * 309 搜索 WebView 桥 host.webViewFetch({url, script?,
     * timeoutMs?, userAgent?, cookie?})：隐藏 WebView 真
     * 渲染页面（官方搜索页 JS 渲染/风控页兜底），同步等
     * 加载完成回 {body, url}；script 给了就求值取字符串
     * 结果，没给取 outerHTML。UA 与模块 fetch 一致（缺省
     * DEFAULT_USER_AGENT），cookie 可注入登录态。域名
     * 仍走清单白名单，超时封顶 12s，模块线程阻塞等待、
     * WebView 在主线程建/毁。
     */
    fun webViewFetchEnvelope(json: Any?): String {
        val payload = parsePayload(json)
            ?: return envelope("error" to "请求参数无效")
        val urlString = ModuleJson.str(payload.opt("url"))
        val url = try { URL(urlString) } catch (e: Exception) { null }
        val host = url?.host.orEmpty()
        if (url == null || host.isEmpty()) {
            return envelope("error" to "请求地址无效")
        }
        if (!manifest.allowsHost(host)) {
            return envelope("error" to "模块清单未声明访问 $host")
        }
        val context = appContext
            ?: return envelope("error" to "WebView 桥不可用")
        val script = ModuleJson.str(payload.opt("script"))
            .ifEmpty { "document.documentElement.outerHTML" }
        val userAgent = ModuleJson.str(payload.opt("userAgent"))
            .ifEmpty { DEFAULT_USER_AGENT }
        val cookie = ModuleJson.str(payload.opt("cookie"))
        val timeoutMs = ModuleJson.int(payload.opt("timeoutMs"))
            .let { if (it > 0) minOf(it, 12_000) else 10_000 }
        val latch = CountDownLatch(1)
        var resultBody = ""
        var resultUrl = urlString
        var resultError = ""
        var webViewRef: WebView? = null
        Handler(Looper.getMainLooper()).post {
            try {
                val webView = WebView(context)
                webViewRef = webView
                webView.settings.javaScriptEnabled = true
                webView.settings.domStorageEnabled = true
                webView.settings.allowFileAccess = false
                webView.settings.allowContentAccess = false
                webView.settings.userAgentString = userAgent
                val cookieManager =
                    android.webkit.CookieManager.getInstance()
                cookieManager.setAcceptCookie(true)
                cookieManager.setAcceptThirdPartyCookies(
                    webView, true,
                )
                if (cookie.isNotEmpty()) {
                    for (part in cookie.split(";")) {
                        val kv = part.trim()
                        if (kv.contains("=")) {
                            cookieManager.setCookie(urlString, kv)
                        }
                    }
                    cookieManager.flush()
                }
                var evaluated = false
                webView.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(
                        view: WebView?, finishedUrl: String?,
                    ) {
                        if (evaluated) return
                        evaluated = true
                        resultUrl = finishedUrl ?: urlString
                        view?.evaluateJavascript(script) { value ->
                            resultBody = try {
                                org.json.JSONTokener(value ?: "")
                                    .nextValue()?.toString() ?: ""
                            } catch (e: Exception) {
                                value ?: ""
                            }
                            latch.countDown()
                        } ?: latch.countDown()
                    }

                    override fun onReceivedError(
                        view: WebView?,
                        request: WebResourceRequest?,
                        error: android.webkit.WebResourceError?,
                    ) {
                        if (request?.isForMainFrame == true &&
                            !evaluated
                        ) {
                            evaluated = true
                            resultError = "WebView 加载失败：" +
                                (error?.description?.toString()
                                    ?: "网络错误")
                            latch.countDown()
                        }
                    }
                }
                webView.loadUrl(urlString)
            } catch (e: Exception) {
                resultError = "WebView 桥失败：${e.message}"
                latch.countDown()
            }
        }
        val finished = try {
            latch.await(
                timeoutMs.toLong(),
                java.util.concurrent.TimeUnit.MILLISECONDS,
            )
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        Handler(Looper.getMainLooper()).post {
            webViewRef?.stopLoading()
            webViewRef?.destroy()
        }
        if (!finished) {
            return envelope("error" to "WebView 桥超时")
        }
        if (resultError.isNotEmpty()) {
            return envelope("error" to resultError)
        }
        return envelope(
            "body" to resultBody.take(4 shl 20),
            "url" to resultUrl,
        )
    }

    // MARK: - host.fetchText（对齐 Go fetchProviderRequest 的候选/重试口径，简化版）

    fun fetchTextEnvelope(json: Any?): String {
        val payload = parsePayload(json) ?: return envelope("error" to "请求参数无效")
        val urlString = ModuleJson.str(payload.opt("url"))
        val url = try { URL(urlString) } catch (e: Exception) { null }
        val host = url?.host.orEmpty()
        if (url == null || host.isEmpty()) return envelope("error" to "请求地址无效")
        if (!manifest.allowsHost(host) &&
            !com.lvguo.video.data.TlsCompat.isIpLiteral(host)
        ) {
            return envelope("error" to "模块清单未声明访问 $host")
        }
        var referer = ModuleJson.str(payload.opt("referer"))
        if (referer.isEmpty()) referer = urlString
        val userAgent = ModuleJson.str(payload.opt("userAgent"))
        val cookie = ModuleJson.str(payload.opt("cookie"))
        val noCache = ModuleJson.bool(payload.opt("noCache"))
        val body = ModuleJson.str(payload.opt("body"))
        val candidates = ArrayList<String>()
        candidates.add(urlString)
        payload.optJSONArray("mirrors")?.let { arr ->
            for (i in 0 until minOf(arr.length(), 8)) {
                val mirror = ModuleJson.str(arr.opt(i))
                val mirrorHost = try { URL(mirror).host } catch (e: Exception) { null }
                if (mirrorHost != null && manifest.allowsHost(mirrorHost) &&
                    mirror !in candidates
                ) {
                    candidates.add(mirror)
                }
            }
        }
        val multiple = candidates.size > 1
        val attemptsPerCandidate = if (multiple) 1 else 2
        // 单候选 8s×2 次、多候选 4s 逐个轮换：旧版
        // 12×2+sleep 最坏 26s、多候选 5s×9 最坏 45s，
        // 一条慢链占实例远超 resolve 总预算
        val timeoutMs = if (multiple) 4_000 else 8_000
        var lastError = "请求失败"
        var tried = 0
        for (candidate in candidates) {
            val candidateUrl = try { URL(candidate) } catch (e: Exception) { continue }
            for (attempt in 1..attemptsPerCandidate) {
                tried++
                if (attempt > 1) Thread.sleep(attempt * 1000L)
                val headers = LinkedHashMap<String, String>()
                headers["User-Agent"] = userAgent.ifEmpty { DEFAULT_USER_AGENT }
                headers["Referer"] = referer
                headers["Accept-Language"] = "zh-CN,zh;q=0.9"
                if (cookie.isNotEmpty()) headers["Cookie"] = cookie
                if (noCache) headers["Cache-Control"] = "no-cache"
                val bodyBytes = if (body.isEmpty()) null else body.toByteArray(Charsets.UTF_8)
                if (bodyBytes != null) {
                    headers["Content-Type"] = "application/json"
                    headers["Accept"] = "application/json"
                }
                var abandon = false
                when (val outcome = perform(
                    candidateUrl,
                    if (bodyBytes == null) "GET" else "POST",
                    headers, bodyBytes, timeoutMs,
                    followRedirects = true, limit = 16 shl 20,
                    insecureTls = ModuleJson.bool(
                        payload.opt("tlsInsecure"),
                    ) || ModuleJson.bool(payload.opt("insecureTls")),
                )) {
                    is Outcome.Oversized -> {
                        lastError = "站源返回的数据过大"
                        abandon = true
                    }
                    is Outcome.Failure -> lastError = outcome.message
                    is Outcome.Success -> {
                        val reason = blockReason(outcome.headers, outcome.data)
                        if (outcome.status in 200..299 && reason.isEmpty()) {
                            return envelope(
                                "body" to String(outcome.data, Charsets.UTF_8),
                                "url" to outcome.finalUrl,
                            )
                        }
                        lastError = responseErrorText(
                            candidateUrl.host ?: host, outcome.status, reason
                        )
                        if (reason.isNotEmpty() ||
                            (outcome.status in 400..499 && outcome.status != 408)
                        ) {
                            abandon = true
                        }
                    }
                }
                if (abandon) break
            }
        }
        return if (multiple) {
            envelope("error" to "站源请求失败：已尝试 $tried 个域名，最后错误：$lastError")
        } else {
            envelope("error" to lastError)
        }
    }

    // MARK: - host.reserve（限流票据：只做地址校验 + 发号，fetch 时一次性消费）

    fun reserveEnvelope(json: Any?): String {
        val payload = parsePayload(json) ?: return envelope("error" to "请求参数无效")
        val url = try { URL(ModuleJson.str(payload.opt("url"))) } catch (e: Exception) { null }
        val host = url?.host.orEmpty()
        if (url == null || (url.protocol != "http" && url.protocol != "https") ||
            host.isEmpty()
        ) {
            return envelope("error" to "请求地址无效")
        }
        if (!manifest.allowsHost(host)) {
            return envelope("error" to "模块清单未声明访问 $host")
        }
        val ticket = synchronized(ticketLock) {
            ticketCounter += 1
            issuedTickets.add(ticketCounter)
            if (issuedTickets.size > 1024) {
                issuedTickets.retainAll { it > ticketCounter - 1024 }
            }
            ticketCounter
        }
        return envelope("ticket" to ticket)
    }

    // MARK: - host.fetchPlaylist（8.4，移植 iOS fetchPlaylistEnvelope）

    /** 凭据头展开（cookie/userAgent/origin + referer 兜底，同 iOS）。 */
    private fun credentialHeaders(
        credentials: JSONObject?,
        referer: String,
    ): LinkedHashMap<String, String> {
        val headers = LinkedHashMap<String, String>()
        var effectiveReferer = referer
        if (credentials != null) {
            val cookie = ModuleJson.str(credentials.opt("cookie"))
            if (cookie.isNotEmpty()) headers["Cookie"] = cookie
            val userAgent = ModuleJson.str(credentials.opt("userAgent"))
            if (userAgent.isNotEmpty()) headers["User-Agent"] = userAgent
            val origin = ModuleJson.str(credentials.opt("origin"))
            if (origin.isNotEmpty()) headers["Origin"] = origin
            if (effectiveReferer.isEmpty()) {
                effectiveReferer = ModuleJson.str(credentials.opt("referer"))
            }
        }
        if (effectiveReferer.isNotEmpty()) headers["Referer"] = effectiveReferer
        return headers
    }

    /** #EXTINF 秒数累加（同 Go M3u8Duration / iOS）。 */
    private fun playlistDurationMs(playlist: String): Long {
        var seconds = 0.0
        for (line in playlist.split("\n")) {
            if (line.startsWith("#EXTINF:")) {
                val raw = line.removePrefix("#EXTINF:")
                    .substringBefore(",").trim()
                seconds += raw.toDoubleOrNull() ?: 0.0
            }
        }
        return (seconds * 1000).toLong()
    }

    private fun isValidPlaylist(text: String): Boolean =
        text.trimStart('\uFEFF').trim().startsWith("#EXTM3U")

    /**
     * 拉播放列表原文（带凭据头）：恰好 200、未被拦截、不超 4MB
     * （同 iOS fetchPlaylistRaw / Go fetchMediaPlaylist 单地址直拉，
     * 多候选轮换只在 fetchText）。返回 (原文, 最终地址, 错误)。
     */
    private fun fetchPlaylistRaw(
        urlString: String,
        referer: String,
        credentials: JSONObject?,
        insecureTls: Boolean = false,
    ): Triple<String, String, String?> {
        val url = try { URL(urlString) } catch (e: Exception) { null }
            ?: return Triple("", "", "播放列表地址无效")
        return when (val outcome = perform(
            url, "GET", credentialHeaders(credentials, referer), null,
            // 播放列表是小文本，12s 还没回来就是慢链，
            // 早失败让模块换候选/恢复链接手，不占实例 30s
            timeoutMs = 12_000, followRedirects = true, limit = 4 shl 20,
            insecureTls = insecureTls,
        )) {
            is Outcome.Oversized -> Triple("", "", "播放列表过大或读取失败")
            is Outcome.Failure -> Triple("", "", outcome.message)
            is Outcome.Success -> {
                val reason = blockReason(outcome.headers, outcome.data)
                if (outcome.status != 200 || reason.isNotEmpty()) {
                    Triple(
                        "", "",
                        responseErrorText(url.host.orEmpty(), outcome.status, reason),
                    )
                } else {
                    Triple(
                        String(outcome.data, Charsets.UTF_8),
                        outcome.finalUrl, null,
                    )
                }
            }
        }
    }

    fun fetchPlaylistEnvelope(json: Any?): String {
        val payload = parsePayload(json) ?: return envelope("error" to "请求参数无效")
        val urlString = ModuleJson.str(payload.opt("url"))
        val url = try { URL(urlString) } catch (e: Exception) { null }
            ?: return envelope("error" to "请求地址无效")
        if (url.host.isNullOrEmpty()) return envelope("error" to "请求地址无效")
        val (playlist, finalUrl, error) = fetchPlaylistRaw(
            urlString,
            ModuleJson.str(payload.opt("referer")),
            payload.optJSONObject("credentials"),
            insecureTls = ModuleJson.bool(payload.opt("tlsInsecure")) ||
                ModuleJson.bool(payload.opt("insecureTls")),
        )
        if (error != null) return envelope("error" to error)
        if (!isValidPlaylist(playlist)) {
            return envelope("error" to "站源未返回有效的播放列表，链接可能已失效")
        }
        return envelope(
            "playlist" to playlist,
            "url" to finalUrl,
            "durationMs" to playlistDurationMs(playlist),
        )
    }

    // MARK: - host.prepareWebMedia / finishMedia（8.4，移植 iOS webMediaEnvelope）

    /**
     * 对齐 Go prepareWebProviderMedia / finishProviderMedia：地址须
     * http(s) 且无 userinfo；.m3u8 时拉列表回填 playlist/url/
     * durationMs 并校验 #EXTM3U。两者的报错文案在 Go 里不同（连
     * 空格/标点都不一样），按 finish 标志分别用（同 iOS 原样）。
     * sourceName 为空时 finish 用模块 id（shim 侧已传 __hostObject.source）。
     */
    fun webMediaEnvelope(json: Any?, sourceName: Any?, finish: Any?): String {
        val isFinish = finish == true || finish.toString() == "finish"
        val name = sourceName.toString().ifEmpty { manifest.id }
        val media = parsePayload(json) ?: return envelope("error" to "播放信息无效")
        val urlString = ModuleJson.str(media.opt("url"))
        val url = try { URL(urlString) } catch (e: Exception) { null }
        val isMediaUrl = url != null &&
            (url.protocol == "http" || url.protocol == "https") &&
            !url.host.isNullOrEmpty() && url.userInfo == null
        if (!isMediaUrl || url == null) {
            return envelope(
                "error" to if (isFinish) {
                    "$name 未返回有效播放地址，请刷新章节或确认站点访问权限"
                } else {
                    "${name}未返回有效播放地址，请刷新详情后重试"
                }
            )
        }
        if (url.path.lowercase().endsWith(".m3u8")) {
            val (playlist, finalUrl, error) = fetchPlaylistRaw(
                urlString,
                ModuleJson.str(media.opt("referer")),
                media.optJSONObject("credentials"),
            )
            if (error != null) {
                return envelope(
                    "error" to if (isFinish) {
                        "获取播放列表失败: $error"
                    } else {
                        "获取${name}播放列表失败：$error"
                    }
                )
            }
            if (!isValidPlaylist(playlist)) {
                return envelope(
                    "error" to if (isFinish) {
                        "站点未返回有效 M3U8，可能需要登录或链接已失效"
                    } else {
                        "${name}播放列表无效，请重新解析播放"
                    }
                )
            }
            media.put("playlist", playlist)
            media.put("url", finalUrl)
            val durationMs = playlistDurationMs(playlist)
            if (durationMs > 0) media.put("durationMs", durationMs)
        }
        return JSONObject().put("media", media).toString()
    }

    // MARK: - host.parseUrl / resolveUrl

    fun parseUrlEnvelope(raw: Any?): String {
        val uri = try { URI(raw.toString()) } catch (e: Exception) { null }
            ?: return envelope("error" to "地址无效")
        if (uri.scheme == null) return envelope("error" to "地址无效")
        val hostname = uri.host.orEmpty()
        val host = if (uri.port >= 0) "$hostname:${uri.port}" else hostname
        return envelope(
            "scheme" to (uri.scheme ?: ""),
            "host" to host,
            "hostname" to hostname,
            "port" to if (uri.port >= 0) uri.port.toString() else "",
            "path" to (uri.rawPath ?: ""),
            "query" to (uri.rawQuery ?: ""),
            "fragment" to (uri.fragment ?: ""),
            "userInfo" to (uri.userInfo != null),
            "href" to uri.toString(),
        )
    }

    fun resolveUrl(base: Any?, ref: Any?): String = try {
        URL(URL(base.toString()), ref.toString()).toString()
    } catch (e: Exception) {
        ""
    }

    // MARK: - host.loadState / saveState（落盘键与 Go/iOS 一致：module-<id>-<name>）

    private fun stateFile(name: String): File {
        val safe = name.replace("/", "_").replace("..", "_")
        return File(stateDirectory, "module-${manifest.id}-$safe")
    }

    fun loadStateEnvelope(name: Any?): String = synchronized(stateLock) {
        // 状态文件不存在返回空串、不报错（模块首次运行先读后写是常态）
        val file = stateFile(name.toString())
        if (!file.isFile || file.length() > 16 shl 20) {
            return@synchronized envelope("value" to "")
        }
        val text = try {
            file.readText(Charsets.UTF_8)
        } catch (e: Exception) {
            ""
        }
        envelope("value" to text)
    }

    /** 返回空串表示成功，否则是错误信息（shim 负责抛错）。 */
    fun saveState(name: Any?, value: Any?): String = synchronized(stateLock) {
        val text = value.toString()
        val file = stateFile(name.toString())
        if (text.isEmpty()) { // 空值 = 删除状态文件
            file.delete()
            return@synchronized ""
        }
        if (text.toByteArray(Charsets.UTF_8).size > 16 shl 20) {
            return@synchronized "状态保存失败"
        }
        try {
            stateDirectory.mkdirs()
            // 原子写：账号会话等关键状态写一半崩溃不许留坏文件
            val tmp = File(stateDirectory, file.name + ".tmp")
            tmp.writeText(text, Charsets.UTF_8)
            if (!tmp.renameTo(file)) {
                file.writeText(text, Charsets.UTF_8)
                tmp.delete()
            }
            ""
        } catch (e: Exception) {
            "状态保存失败"
        }
    }

    // MARK: - host.cacheGet / cacheSet（内存缓存，语义同 Go moduleCache）

    /**
     * 持久缓存文件：模块把设备身份/账号会话/登录票据/同步
     * 缓存放在 host.cache 里（键无冒号），只放内存的话进程
     * 重启即丢——设备号一换，账号会话会被判异地、登录票据
     * 取不回。无冒号键落盘到状态目录（带冒号的是详情/搜索
     * 等内容缓存，只留内存）；值上限 512KB 防撑爆。
     */
    private fun cacheFile(key: String): File? {
        if (key.contains(':') || key.isEmpty() || key.length > 128) return null
        val safe = key.replace("/", "_").replace("..", "_")
        return File(stateDirectory, "module-${manifest.id}-cache-$safe")
    }

    fun cacheGetEnvelope(key: Any?): String {
        val k = key.toString()
        val entry = cache[k]
        if (entry != null) {
            if (entry.second in 1 until System.currentTimeMillis()) {
                cache.remove(k)
                // 过期条目对应的持久文件是更旧的值，不许复活
                cacheFile(k)?.let { file ->
                    synchronized(stateLock) { file.delete() }
                }
                return JSONObject().put("value", JSONObject.NULL).toString()
            } else {
                return envelope("value" to entry.first)
            }
        }
        val file = cacheFile(k)
        if (file != null && file.isFile && file.length() <= 512 shl 10) {
            val text = try {
                file.readText(Charsets.UTF_8)
            } catch (e: Exception) {
                ""
            }
            if (text.isNotEmpty()) {
                cache[k] = text to 0L
                return envelope("value" to text)
            }
        }
        return JSONObject().put("value", JSONObject.NULL).toString()
    }

    fun cacheSet(key: Any?, value: Any?, ttlMs: Any?) {
        val k = key.toString()
        val v = value.toString()
        if (v.isEmpty()) { // 空值即删键（含持久文件）
            cache.remove(k)
            cacheFile(k)?.delete()
            return
        }
        val ttl = (ttlMs as? Number)?.toLong() ?: ttlMs.toString().toLongOrNull() ?: 0L
        val expires = if (ttl > 0) System.currentTimeMillis() + ttl else 0L
        cache[k] = v to expires
        // 无过期时间的持久键同步落盘（见 cacheFile 说明）；
        // 带 TTL 的是临时缓存，不落盘。注意不落盘时必须删掉
        // 旧持久文件：否则内存条目过期/进程重启后 cacheGet
        // 会把旧值从文件里复活（会话已作废却又读回来）。
        // 文件操作与 saveState 共用 stateLock，多实例并发写
        // 同一 tmp 文件会交错写坏
        val persist = ttl <= 0 &&
            v.toByteArray(Charsets.UTF_8).size <= 512 shl 10
        cacheFile(k)?.let { file ->
            synchronized(stateLock) {
                try {
                    if (!persist) {
                        file.delete()
                    } else {
                        stateDirectory.mkdirs()
                        val tmp = File(stateDirectory, file.name + ".tmp")
                        tmp.writeText(v, Charsets.UTF_8)
                        if (!tmp.renameTo(file)) {
                            file.writeText(v, Charsets.UTF_8)
                            tmp.delete()
                        }
                    }
                } catch (e: Exception) {
                    // 落盘失败不打断模块，内存缓存仍在
                }
            }
        }
        // 条数与总字节双限，超限先清过期、再确定性淘汰（不淘汰刚写入的键）
        if (cache.size <= 512 && cache.values.sumOf { it.first.length } <= 16 shl 20) return
        val now = System.currentTimeMillis()
        for ((cacheKey, entry) in cache.entries.toList()) {
            if (cacheKey != k && entry.second in 1 until now) cache.remove(cacheKey)
        }
        for (cacheKey in cache.keys.sorted()) {
            if (cacheKey == k) continue
            // 持久键（无冒号：账号会话/设备身份）不参与淘汰：
            // 只删内存条目而文件还在，下次读又复活，淘汰等于
            // 没淘汰还多一次磁盘读；真删文件又会丢登录态
            if (cacheFile(cacheKey) != null) continue
            if (cache.size <= 512 &&
                cache.values.sumOf { it.first.length } <= 16 shl 20
            ) break
            cache.remove(cacheKey)
        }
    }

    // MARK: - host 加密/摘要（入参出参均为 base64；对齐 iOS cryptoEnvelope 五参
    // 与 CryptoUtils 语义：AES-CBC 无填充、GCM 返回 ciphertext||tag 且 nonce 12 字节、
    // ECDH 公钥 65 字节 0x04 前缀/私钥 32 字节、HKDF 长度 1..1024）

    private class CryptoFailure(message: String) : Exception(message)

    private fun decodeBase64(text: String): ByteArray {
        if (text.isEmpty()) return ByteArray(0)
        var padded = text
        while (padded.length % 4 != 0) padded += "="
        return try {
            Base64.decode(padded, Base64.DEFAULT)
        } catch (e: IllegalArgumentException) {
            throw CryptoFailure("Base64 内容无效")
        }
    }

    private fun encodeBase64(data: ByteArray): String =
        Base64.encodeToString(data, Base64.NO_WRAP)

    fun cryptoEnvelope(op: Any?, a: Any?, b: Any?, c: Any?, d: Any?): String {
        val operation = op.toString()
        return try {
            val result = when (operation) {
                "md5", "sha256", "sha512" -> {
                    val algorithm = when (operation) {
                        "md5" -> "MD5"
                        "sha256" -> "SHA-256"
                        else -> "SHA-512"
                    }
                    MessageDigest.getInstance(algorithm)
                        .digest(decodeBase64(a.toString()))
                }
                "aesCbcEncrypt", "aesCbcDecrypt" -> aesCbc(
                    decodeBase64(a.toString()), decodeBase64(b.toString()),
                    decodeBase64(c.toString()), operation == "aesCbcEncrypt",
                )
                "aesGcmSeal", "aesGcmOpen" -> aesGcm(
                    decodeBase64(a.toString()), decodeBase64(b.toString()),
                    decodeBase64(c.toString()), decodeBase64(d.toString()),
                    operation == "aesGcmSeal",
                )
                "ecdhP256" -> ecdhP256(
                    decodeBase64(a.toString()), decodeBase64(b.toString())
                )
                "hkdfSha256" -> {
                    // d 是十进制长度字符串（不是 base64），与 iOS/Go 的 length 对应
                    val length = d.toString().toIntOrNull()
                        ?: throw CryptoFailure("Base64 内容无效")
                    hkdfSha256(
                        decodeBase64(a.toString()), decodeBase64(b.toString()),
                        decodeBase64(c.toString()), length,
                    )
                }
                "gzip" -> gzip(decodeBase64(a.toString()))
                "gunzip" -> gunzip(decodeBase64(a.toString()))
                else -> throw CryptoFailure("未知的加密操作 $operation")
            }
            envelope("result" to encodeBase64(result))
        } catch (e: CryptoFailure) {
            envelope("error" to (e.message ?: "加密运算失败"))
        } catch (e: Exception) {
            envelope("error" to (e.message ?: "加密运算失败"))
        }
    }

    /** AES-CBC，无填充：数据长度须为 16 的倍数，填充由模块在 JS 侧自理（同 iOS/Go）。 */
    private fun aesCbc(
        key: ByteArray,
        iv: ByteArray,
        data: ByteArray,
        encrypt: Boolean,
    ): ByteArray {
        if (key.size != 16 && key.size != 24 && key.size != 32) {
            throw CryptoFailure("AES 密钥长度无效")
        }
        if (iv.size != 16 || data.size % 16 != 0) {
            throw CryptoFailure("AES 向量或数据长度无效")
        }
        return try {
            Cipher.getInstance("AES/CBC/NoPadding").apply {
                init(
                    if (encrypt) Cipher.ENCRYPT_MODE else Cipher.DECRYPT_MODE,
                    SecretKeySpec(key, "AES"), IvParameterSpec(iv),
                )
            }.doFinal(data)
        } catch (e: Exception) {
            throw CryptoFailure("AES 运算失败")
        }
    }

    /** AES-GCM：seal 返回 ciphertext||tag（不带 nonce），open 入参同形（同 iOS/Go）。 */
    private fun aesGcm(
        key: ByteArray,
        nonce: ByteArray,
        data: ByteArray,
        extra: ByteArray,
        seal: Boolean,
    ): ByteArray {
        if (key.size != 16 && key.size != 24 && key.size != 32) {
            throw CryptoFailure("AES 密钥长度无效")
        }
        if (nonce.size != 12) throw CryptoFailure("AES-GCM 随机数长度无效")
        if (!seal && data.size < 16) throw CryptoFailure("AES-GCM 校验失败")
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                if (seal) Cipher.ENCRYPT_MODE else Cipher.DECRYPT_MODE,
                SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce),
            )
            if (extra.isNotEmpty()) cipher.updateAAD(extra)
            cipher.doFinal(data)
        } catch (e: Exception) {
            throw CryptoFailure(if (seal) "AES-GCM 加密失败" else "AES-GCM 校验失败")
        }
    }

    private fun p256Parameters(): ECParameterSpec {
        val parameters = AlgorithmParameters.getInstance("EC")
        parameters.init(ECGenParameterSpec("secp256r1"))
        return parameters.getParameterSpec(ECParameterSpec::class.java)
    }

    /** BigInteger 转定长大端字节（去符号位、前补零）。 */
    private fun fixedLength(value: BigInteger, length: Int): ByteArray {
        val raw = value.toByteArray()
        val unsigned = if (raw.size > 1 && raw[0].toInt() == 0) {
            raw.copyOfRange(1, raw.size)
        } else {
            raw
        }
        if (unsigned.size == length) return unsigned
        val out = ByteArray(length)
        val copy = minOf(unsigned.size, length)
        unsigned.copyInto(out, length - copy, unsigned.size - copy)
        return out
    }

    fun ecdhKeyPairEnvelope(): String = try {
        val generator = KeyPairGenerator.getInstance("EC")
        generator.initialize(ECGenParameterSpec("secp256r1"), SecureRandom())
        val pair = generator.generateKeyPair()
        val privateKey = fixedLength((pair.private as ECPrivateKey).s, 32)
        val point = (pair.public as ECPublicKey).w
        val publicKey = ByteArray(65)
        publicKey[0] = 0x04
        fixedLength(point.affineX, 32).copyInto(publicKey, 1)
        fixedLength(point.affineY, 32).copyInto(publicKey, 33)
        envelope(
            "privateKey" to encodeBase64(privateKey),
            "publicKey" to encodeBase64(publicKey),
        )
    } catch (e: Exception) {
        envelope("error" to (e.message ?: "ECDH 密钥生成失败"))
    }

    private fun ecdhP256(privateKey: ByteArray, publicKey: ByteArray): ByteArray {
        val parameters = p256Parameters()
        if (privateKey.size != 32) throw CryptoFailure("ECDH 私钥无效")
        val scalar = BigInteger(1, privateKey)
        if (scalar.signum() <= 0 || scalar >= parameters.order) {
            throw CryptoFailure("ECDH 私钥无效")
        }
        // 公钥接受 65 字节 0x04 前缀未压缩点，也接受 iOS 同款的 64 字节 X||Y
        val publicRaw = if (publicKey.size == 65 && publicKey[0].toInt() == 0x04) {
            publicKey.copyOfRange(1, 65)
        } else {
            publicKey
        }
        if (publicRaw.size != 64) throw CryptoFailure("ECDH 公钥无效")
        val x = BigInteger(1, publicRaw.copyOfRange(0, 32))
        val y = BigInteger(1, publicRaw.copyOfRange(32, 64))
        val curve = parameters.curve
        val prime = (curve.field as ECFieldFp).p
        val onCurve = x < prime && y < prime &&
            y.multiply(y).mod(prime) ==
            x.pow(3).add(curve.a.multiply(x)).add(curve.b).mod(prime)
        if (!onCurve) throw CryptoFailure("ECDH 公钥无效")
        return try {
            val keyFactory = KeyFactory.getInstance("EC")
            val agreement = KeyAgreement.getInstance("ECDH")
            agreement.init(
                keyFactory.generatePrivate(ECPrivateKeySpec(scalar, parameters))
            )
            agreement.doPhase(
                keyFactory.generatePublic(
                    ECPublicKeySpec(ECPoint(x, y), parameters)
                ),
                true,
            )
            val secret = agreement.generateSecret()
            // 部分提供者会去掉共享点 X 坐标的前导零，补回 32 字节对齐 iOS/Go
            if (secret.size == 32) secret else fixedLength(BigInteger(1, secret), 32)
        } catch (e: Exception) {
            throw CryptoFailure("ECDH 协商失败")
        }
    }

    private fun hkdfSha256(
        secret: ByteArray,
        salt: ByteArray,
        info: ByteArray,
        length: Int,
    ): ByteArray {
        if (length !in 1..1024) throw CryptoFailure("HKDF 长度无效")
        fun hmac(key: ByteArray, update: (Mac) -> Unit): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(key, "HmacSHA256"))
            update(mac)
            return mac.doFinal()
        }
        // 空 salt 按 RFC 5869 用 HashLen 个零（同 Go/CryptoKit）
        val prk = hmac(if (salt.isEmpty()) ByteArray(32) else salt) {
            it.update(secret)
        }
        val out = ByteArrayOutputStream()
        var previous = ByteArray(0)
        var counter = 1
        while (out.size() < length) {
            previous = hmac(prk) { mac ->
                mac.update(previous)
                mac.update(info)
                mac.update(counter.toByte())
            }
            out.write(previous)
            counter++
        }
        return out.toByteArray().copyOf(length)
    }

    fun randomBytesEnvelope(count: Any?): String {
        val size = when (count) {
            is Number -> {
                val value = count.toDouble()
                if (value.isNaN() || value.isInfinite()) -1 else count.toInt()
            }
            else -> count.toString().toIntOrNull() ?: -1
        }
        if (size !in 0..1024) return envelope("error" to "随机字节数无效")
        val data = ByteArray(size)
        if (size > 0) SecureRandom().nextBytes(data)
        return envelope("result" to encodeBase64(data))
    }

    private fun gzip(data: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        GZIPOutputStream(out).use { it.write(data) }
        return out.toByteArray()
    }

    /** 多成员 gunzip，语义对齐 iOS __gunzipBytes（不校验尾部 CRC/ISIZE）。 */
    private fun gunzip(data: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        var offset = 0
        var members = 0
        while (offset < data.size) {
            offset = gunzipMember(data, offset, out)
            members++
        }
        if (members == 0) throw CryptoFailure("gzip 内容无效")
        return out.toByteArray()
    }

    /** 解一个 gzip 成员，返回下一成员的起始偏移。 */
    private fun gunzipMember(
        data: ByteArray,
        start: Int,
        out: ByteArrayOutputStream,
    ): Int {
        fun invalid(): Nothing = throw CryptoFailure("gzip 内容无效")
        if (start + 18 > data.size ||
            data[start].toInt() and 0xFF != 0x1F ||
            data[start + 1].toInt() and 0xFF != 0x8B ||
            data[start + 2].toInt() != 8
        ) {
            invalid()
        }
        val flags = data[start + 3].toInt() and 0xFF
        var pos = start + 10
        if (flags and 0x04 != 0) { // FEXTRA
            if (pos + 2 > data.size) invalid()
            val xlen = (data[pos].toInt() and 0xFF) or
                ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2 + xlen
        }
        if (flags and 0x08 != 0) { // FNAME，零结尾
            while (pos < data.size && data[pos].toInt() != 0) pos++
            pos++
        }
        if (flags and 0x10 != 0) { // FCOMMENT，零结尾
            while (pos < data.size && data[pos].toInt() != 0) pos++
            pos++
        }
        if (flags and 0x02 != 0) pos += 2 // FHCRC
        if (pos > data.size) invalid()
        val inflater = Inflater(true)
        try {
            inflater.setInput(data, pos, data.size - pos)
            val buffer = ByteArray(64 * 1024)
            while (!inflater.finished()) {
                val read = try {
                    inflater.inflate(buffer)
                } catch (e: Exception) {
                    invalid()
                }
                if (read > 0) {
                    out.write(buffer, 0, read)
                } else if (inflater.needsInput() || inflater.needsDictionary()) {
                    invalid()
                }
            }
            val trailer = pos + (data.size - pos - inflater.remaining)
            if (trailer + 8 > data.size) invalid()
            return trailer + 8
        } finally {
            inflater.end()
        }
    }

    // MARK: - 同步 HTTP

    private sealed interface Outcome {
        data class Success(
            val status: Int,
            val headers: Map<String, List<String>>,
            val data: ByteArray,
            val finalUrl: String,
        ) : Outcome

        object Oversized : Outcome
        data class Failure(val message: String) : Outcome
    }

    private fun perform(
        url: URL,
        method: String,
        headers: Map<String, String>,
        body: ByteArray?,
        timeoutMs: Int,
        followRedirects: Boolean,
        limit: Int,
        insecureTls: Boolean = false,
    ): Outcome {
        var connection: HttpURLConnection? = null
        return try {
            connection = com.lvguo.video.data.ProxySettings.openHttp(
                url.toString(), manifest.id,
            ).also { conn ->
                // 366 IP 证书线（网飞猫超清2列表/分片）单连接
                // 放行：显式标记或地址本身 IP-HTTPS；域名严格
                com.lvguo.video.data.TlsCompat.applyIfNeeded(
                    conn,
                    insecureTls || com.lvguo.video.data.TlsCompat
                        .isIpLiteralHttps(url.toString()),
                )
            }.apply {
                requestMethod = method
                // 连接 10s 还建不起来基本是死/慢主机，
                // 不等满 timeoutMs 才失败换候选
                connectTimeout = minOf(timeoutMs, 10_000)
                readTimeout = timeoutMs
                instanceFollowRedirects = followRedirects
                for ((name, value) in headers) setRequestProperty(name, value)
                // 350 空body的GET/HEAD绝不开输出流:
                // HttpURLConnection doOutput=true会把GET
                // 静默改成POST,红果账号读接口只认GET,
                // 四路全404(同步/头像一直坏,iOS无此问题)。
                // POST空body保持原语义照常开流。
                if (body != null && (body.isNotEmpty() ||
                        (method != "GET" && method != "HEAD"))
                ) {
                    doOutput = true
                    outputStream.use { it.write(body) }
                }
            }
            val status = connection.responseCode
            val stream = if (status >= 400) connection.errorStream else connection.inputStream
            // 总时长封顶：readTimeout 是「两次读之间」的间隔，
            // 服务端细水长流滴数据能把单请求拖到远超 timeoutMs。
            // 封顶 timeoutMs+5s（旧版 2 倍+5s，30s 请求能
            // 滴满 65s 占实例抢带宽）
            val readDeadline = System.currentTimeMillis() +
                timeoutMs + 5_000L
            val data = stream?.use { input ->
                val buffer = ByteArray(64 * 1024)
                val out = java.io.ByteArrayOutputStream()
                while (true) {
                    if (System.currentTimeMillis() > readDeadline) {
                        throw java.io.IOException("请求超时")
                    }
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > limit) return Outcome.Oversized
                }
                out.toByteArray()
            } ?: ByteArray(0)
            val responseHeaders = LinkedHashMap<String, List<String>>()
            for ((key, value) in connection.headerFields) {
                if (key != null) responseHeaders[key] = value
            }
            Outcome.Success(status, responseHeaders, data, connection.url.toString())
        } catch (e: Exception) {
            Outcome.Failure(e.message ?: e.javaClass.simpleName)
        } finally {
            connection?.disconnect()
        }
    }

    /** 响应拦截判定，对齐 Go catalogResponseBlockReason / iOS blockReason。 */
    private fun blockReason(headers: Map<String, List<String>>, body: ByteArray): String {
        val page = String(body.copyOf(minOf(body.size, 64 * 1024)), Charsets.UTF_8)
            .lowercase()
        var cfMitigated = ""
        for ((key, value) in headers) {
            if (key.lowercase() == "cf-mitigated") cfMitigated = value.joinToString(",")
        }
        if (page.contains("cloudflare") &&
            (page.contains("sorry, you have been blocked") ||
                page.contains("you are unable to access"))
        ) {
            return "Cloudflare 拒绝了当前请求"
        }
        if (cfMitigated.lowercase() == "challenge" ||
            page.contains("_cf_chl_opt") ||
            (page.contains("<title>just a moment") && page.contains("cloudflare"))
        ) {
            return "站点要求浏览器验证，当前请求无法通过"
        }
        return ""
    }

    private fun responseErrorText(host: String, status: Int, reason: String): String =
        if (reason.isEmpty()) "$host HTTP $status" else "$host HTTP $status：$reason"

    private fun isJson(data: ByteArray): Boolean = try {
        val text = String(data, Charsets.UTF_8).trim()
        if (text.startsWith("{")) JSONObject(text) else JSONArray(text)
        true
    } catch (e: Exception) {
        false
    }

    private fun parsePayload(json: Any?): JSONObject? = try {
        JSONObject(json.toString())
    } catch (e: Exception) {
        null
    }

    private fun envelope(vararg pairs: Pair<String, Any>): String {
        val obj = JSONObject()
        for ((key, value) in pairs) obj.put(key, value)
        return obj.toString()
    }

    companion object {
        /** Go 核心的默认 UA（config_defaults.go UserAgent，与 iOS 同串）。 */
        const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) " +
                "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.6 " +
                "Mobile/15E148 Safari/604.1"
    }
}

/**
 * WebView 通道的同步桥：@JavascriptInterface 方法在 JavaBridge 线程
 * 被 JS 同步调用（阻塞等返回），与 Rhino 通道直调 HostBridge 语义
 * 一致。参数/返回值只用 String（JavascriptInterface 支持的类型），
 * shim 侧已把数字参数转成字符串，HostBridge 本就按字符串解析。
 * 只暴露 shim 用到的方法，不把 HostBridge 整体挂出去。
 */
class WebBridge(private val bridge: HostBridge) {
    @JavascriptInterface fun fetchEnvelope(json: String): String =
        bridge.fetchEnvelope(json)
    @JavascriptInterface fun fetchTextEnvelope(json: String): String =
        bridge.fetchTextEnvelope(json)
    @JavascriptInterface fun webViewFetchEnvelope(json: String): String =
        bridge.webViewFetchEnvelope(json)
    @JavascriptInterface fun fetchPlaylistEnvelope(json: String): String =
        bridge.fetchPlaylistEnvelope(json)
    @JavascriptInterface fun webMediaEnvelope(
        json: String, sourceName: String, finish: String,
    ): String = bridge.webMediaEnvelope(json, sourceName, finish)
    @JavascriptInterface fun parseUrlEnvelope(raw: String): String =
        bridge.parseUrlEnvelope(raw)
    @JavascriptInterface fun resolveUrl(base: String, ref: String): String =
        bridge.resolveUrl(base, ref)
    @JavascriptInterface fun loadStateEnvelope(name: String): String =
        bridge.loadStateEnvelope(name)
    @JavascriptInterface fun saveState(name: String, value: String): String =
        bridge.saveState(name, value)
    @JavascriptInterface fun cacheGetEnvelope(key: String): String =
        bridge.cacheGetEnvelope(key)
    @JavascriptInterface fun cacheSet(key: String, value: String, ttlMs: String) =
        bridge.cacheSet(key, value, ttlMs)
    @JavascriptInterface fun cryptoEnvelope(
        op: String, a: String, b: String, c: String, d: String,
    ): String = bridge.cryptoEnvelope(op, a, b, c, d)
    @JavascriptInterface fun ecdhKeyPairEnvelope(): String =
        bridge.ecdhKeyPairEnvelope()
    @JavascriptInterface fun randomBytesEnvelope(count: String): String =
        bridge.randomBytesEnvelope(count)
    @JavascriptInterface fun reserveEnvelope(json: String): String =
        bridge.reserveEnvelope(json)
    @JavascriptInterface fun exclusiveBegin() = bridge.exclusiveBegin()
    @JavascriptInterface fun exclusiveEnd() = bridge.exclusiveEnd()
    @JavascriptInterface fun log(message: String) = bridge.log(message)
    @JavascriptInterface fun sleep(ms: String) = bridge.sleep(ms)
}

/**
 * host 对象 shim：形状与 iOS moduleHostShim 对齐。parseHtml 为 iOS JS 实现
 * 移植（__HTML_ENTITIES/__decodeEntities/__parseHtml，仅 startsWith 与正则 $
 * 两处为 Rhino/Kotlin raw string 等价改写）；gzip/gunzip 走原生桥。
 * fetchPlaylist/prepareWebMedia/finishMedia/exclusive 走原生桥真实现
 * （8.4/8.5，移植 iOS ModuleRunner 同名函数）。
 */
private val HOST_SHIM = """
var __global = (function () { return this; })();
// 430 源返回可能带循环引用（日记#473：triple vipStatus
// 的 out.results 含 out 自身），JSON.stringify 直接抛
// Cyclic NativeObject，先认VIP三平台全灭。宿主容错：
// 只取纯 JSON 字段，循环引用断掉、共享引用照常复制、
// 函数/undefined 丢弃、BigInt 转字符串、抛错 getter
// 只丢该字段，深度封顶防爆栈。会员等纯字段不丢。
function __pureJson(value, stack) {
  if (value === null) return null;
  var t = typeof value;
  if (t === 'string' || t === 'boolean') return value;
  if (t === 'number') return isFinite(value) ? value : null;
  if (t === 'bigint') return String(value);
  if (t !== 'object') return undefined;
  if (stack.indexOf(value) >= 0) return undefined;
  if (stack.length >= 64) return undefined;
  stack.push(value);
  try {
    if (typeof value.toJSON === 'function') {
      var j;
      try { j = value.toJSON(); } catch (e) { return undefined; }
      if (j !== value) return __pureJson(j, stack);
    }
    var i, k, item, out;
    if (Array.isArray(value)) {
      out = [];
      for (i = 0; i < value.length; i++) {
        try { item = __pureJson(value[i], stack); }
        catch (e) { item = undefined; }
        out.push(item === undefined ? null : item);
      }
      return out;
    }
    out = {};
    for (k in value) {
      if (!Object.prototype.hasOwnProperty.call(value, k)) continue;
      try { item = __pureJson(value[k], stack); }
      catch (e) { item = undefined; }
      if (item !== undefined) out[k] = item;
    }
    return out;
  } finally {
    stack.pop();
  }
}
function __safeStringify(value) {
  var pure = __pureJson(value === undefined ? null : value, []);
  return JSON.stringify(pure === undefined ? null : pure);
}
__global.__safeStringify = __safeStringify;
// Rhino 缺 atob/btoa/TextEncoder/TextDecoder，模块常用；缺了才补，
// WebView/JSC 原生有就不覆盖。实现走下方 utf8/base64 助手（函数声明提升）。
if (typeof __global.atob !== 'function') {
  __global.atob = function (text) {
    var bytes = __b64decode(String(text));
    var out = '';
    for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
    return out;
  };
}
if (typeof __global.btoa !== 'function') {
  __global.btoa = function (text) {
    var s = String(text);
    var bytes = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) bytes[i] = s.charCodeAt(i) & 255;
    return __b64encode(bytes);
  };
}
if (typeof __global.TextEncoder !== 'function') {
  __global.TextEncoder = function () {};
  __global.TextEncoder.prototype.encode = function (text) {
    return __utf8Encode(String(text === undefined ? '' : text));
  };
}
if (typeof __global.TextDecoder !== 'function') {
  __global.TextDecoder = function () {};
  __global.TextDecoder.prototype.decode = function (data) {
    return data === undefined ? '' : __utf8Decode(__toBytes(data));
  };
}
var __b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function __b64encode(u8) {
  var out = '';
  for (var i = 0; i < u8.length; i += 3) {
    var n = (u8[i] << 16) | ((u8[i + 1] || 0) << 8) | (u8[i + 2] || 0);
    out += __b64chars[(n >> 18) & 63] + __b64chars[(n >> 12) & 63]
      + (i + 1 < u8.length ? __b64chars[(n >> 6) & 63] : '=')
      + (i + 2 < u8.length ? __b64chars[n & 63] : '=');
  }
  return out;
}
function __b64decode(text) {
  var clean = String(text).replace(/[^A-Za-z0-9+/]/g, '');
  var bytes = [];
  for (var i = 0; i < clean.length; i += 4) {
    var n = (__b64chars.indexOf(clean[i]) << 18)
      | ((__b64chars.indexOf(clean[i + 1] || 'A')) << 12)
      | ((__b64chars.indexOf(clean[i + 2] || 'A')) << 6)
      | (__b64chars.indexOf(clean[i + 3] || 'A'));
    bytes.push((n >> 16) & 255);
    if (i + 2 < clean.length) bytes.push((n >> 8) & 255);
    if (i + 3 < clean.length) bytes.push(n & 255);
  }
  return new Uint8Array(bytes);
}
function __toBytes(data) {
  if (data instanceof Uint8Array) return data;
  if (typeof ArrayBuffer !== 'undefined' && data instanceof ArrayBuffer) {
    return new Uint8Array(data);
  }
  if (typeof data === 'string') return __utf8Encode(data);
  if (data && typeof data.length === 'number') return new Uint8Array(data);
  return new Uint8Array(0);
}
function __utf8Encode(text) {
  var bytes = [];
  var encoded = unescape(encodeURIComponent(String(text)));
  for (var i = 0; i < encoded.length; i++) bytes.push(encoded.charCodeAt(i) & 255);
  return new Uint8Array(bytes);
}
function __utf8Decode(u8) {
  var s = '';
  for (var i = 0; i < u8.length; i++) s += String.fromCharCode(u8[i]);
  return decodeURIComponent(escape(s));
}
function __hexEncode(u8) {
  var out = '';
  for (var i = 0; i < u8.length; i++) {
    out += ('0' + u8[i].toString(16)).slice(-2);
  }
  return out;
}
function __hexDecode(text) {
  var clean = String(text).replace(/[^0-9a-fA-F]/g, '');
  var bytes = [];
  for (var i = 0; i + 1 < clean.length; i += 2) {
    bytes.push(parseInt(clean.substr(i, 2), 16));
  }
  return new Uint8Array(bytes);
}
function __throwFetchError(env) {
  var e = new Error(env.error || '请求失败');
  e.status = env.status || 0;
  e.body = env.bodyText !== undefined ? env.bodyText : (env.body || '');
  e.blocked = !!env.blocked;
  e.headers = env.headers || {};
  e.oversized = !!env.oversized;
  e.backoff = false;
  throw e;
}
function __crypto(op, a, b, c, d) {
  var env = JSON.parse(__bridge.cryptoEnvelope(op, a || '', b || '', c || '', d || ''));
  if (env.error) throw new Error(env.error);
  return __b64decode(env.result || '');
}
// 对齐 iOS __preserveIntegers / Go preserveIntegers：JSON 文本里超出
// JS 安全整数范围的整数包成字符串再给模块 JSON.parse，19 位剧集 ID
// 不被舍入。安卓此前缺这个 host 函数（模块有自带兜底才没爆）。
function __preserveIntegers(text) {
  text = String(text);
  var out = '';
  var inString = false;
  var escaped = false;
  var i = 0;
  while (i < text.length) {
    var ch = text.charAt(i);
    if (inString) {
      out += ch;
      if (escaped) { escaped = false; }
      else if (ch === '\\') { escaped = true; }
      else if (ch === '"') { inString = false; }
      i += 1;
      continue;
    }
    if (ch === '"') { inString = true; out += ch; i += 1; continue; }
    if (ch === '-' || (ch >= '0' && ch <= '9')) {
      var end = i + 1;
      while (end < text.length && '0123456789+-.eE'.indexOf(text.charAt(end)) >= 0) { end += 1; }
      var token = text.substring(i, end);
      var plain = token.indexOf('.') < 0 && token.indexOf('e') < 0
        && token.indexOf('E') < 0 && token.indexOf('+') < 0;
      if (plain) {
        // 切勿用 BigInt 字面量（…n）：Rhino 解析不了，shim 整份
        // 语法错误会让所有模块在 Rhino 全线加载失败。用位数判断：
        // 超过 15 位整数必然可能超出安全范围，包成字符串保精度。
        var digits = token.charAt(0) === '-' ? token.substring(1) : token;
        if (digits.length > 15) {
          out += '"' + token + '"';
          i = end;
          continue;
        }
      }
      out += token;
      i = end;
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}
var __HTML_ENTITIES = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ',
  copy: '©', reg: '®', trade: '™', hellip: '…', mdash: '—', ndash: '–',
  lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', laquo: '«', raquo: '»',
  times: '×', divide: '÷', plusmn: '±', deg: '°', micro: 'µ', para: '¶',
  middot: '·', bull: '•', dagger: '†', permil: '‰', prime: '′', Prime: '″',
  euro: '€', pound: '£', yen: '¥', cent: '¢', curren: '¤', sect: '§',
  uml: '¨', ordf: 'ª', ordm: 'º', iexcl: '¡', iquest: '¿', szlig: 'ß',
  agrave: 'à', aacute: 'á', acirc: 'â', atilde: 'ã', auml: 'ä', aring: 'å',
  aelig: 'æ', ccedil: 'ç', egrave: 'è', eacute: 'é', ecirc: 'ê', euml: 'ë',
  igrave: 'ì', iacute: 'í', icirc: 'î', iuml: 'ï', ntilde: 'ñ', ograve: 'ò',
  oacute: 'ó', ocirc: 'ô', otilde: 'õ', ouml: 'ö', oslash: 'ø', ugrave: 'ù',
  uacute: 'ú', ucirc: 'û', uuml: 'ü', yacute: 'ý', yuml: 'ÿ'
};
function __decodeEntities(text) {
  return text.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);/g, function (match, body) {
    if (body.charAt(0) === '#') {
      var code;
      if (body.charAt(1) === 'x' || body.charAt(1) === 'X') {
        code = parseInt(body.substring(2), 16);
      } else {
        code = parseInt(body.substring(1), 10);
      }
      if (isNaN(code) || code <= 0 || code > 0x10FFFF) return match;
      if (code > 0xFFFF) {
        code -= 0x10000;
        return String.fromCharCode(0xD800 + (code >> 10), 0xDC00 + (code & 0x3FF));
      }
      return String.fromCharCode(code);
    }
    var named = __HTML_ENTITIES[body] || __HTML_ENTITIES[body.toLowerCase()];
    return named === undefined ? match : named;
  });
}
function __parseHtml(text) {
  // 对齐 Go host.parseHtml：返回 golang.org/x/net/html 的树形状
  // {tag?, attrs?, text?, children?}，根是文档节点（只有 children）。
  // 树构建是 HTML5 算法的子集：处理常见标签、自动闭合与
  // html/head/body 合成，极端畸形页面与 Go 结果可能有出入。
  if (text.length > 8 * 1024 * 1024) throw new Error('网页内容过大');
  var voidTags = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1,
    input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
  var rawTags = { script: 1, style: 1 };
  var rcdataTags = { title: 1, textarea: 1 };
  var headTags = { base: 1, link: 1, meta: 1, noscript: 1, script: 1,
    style: 1, template: 1, title: 1 };
  var pClosers = { address: 1, article: 1, aside: 1, blockquote: 1, div: 1,
    dl: 1, fieldset: 1, footer: 1, form: 1, h1: 1, h2: 1, h3: 1, h4: 1,
    h5: 1, h6: 1, header: 1, hr: 1, main: 1, nav: 1, ol: 1, p: 1, pre: 1,
    section: 1, table: 1, ul: 1 };
  function makeElement(tag, attrs) {
    return { tag: tag, attrs: attrs || {}, children: [], text: null };
  }
  function makeText(value) {
    return { tag: null, attrs: null, children: null, text: value };
  }
  var forest = [];
  var stack = [];
  function currentChildren() {
    return stack.length ? stack[stack.length - 1].children : forest;
  }
  function appendText(value) {
    if (!value) return;
    var children = currentChildren();
    var last = children[children.length - 1];
    if (last && last.text !== null) {
      last.text += value;
    } else {
      children.push(makeText(value));
    }
  }
  function closeOpenTag(tag) {
    for (var i = stack.length - 1; i >= 0; i--) {
      if (stack[i].tag === tag) {
        stack.length = i;
        return true;
      }
    }
    return false;
  }
  var i = 0;
  var length = text.length;
  while (i < length) {
    var lt = text.indexOf('<', i);
    if (lt === -1) {
      appendText(__decodeEntities(text.substring(i)));
      break;
    }
    if (lt > i) appendText(__decodeEntities(text.substring(i, lt)));
    if (text.substring(lt, lt + 4) === '<!--') {
      var commentEnd = text.indexOf('-->', lt + 4);
      i = commentEnd === -1 ? length : commentEnd + 3;
      continue;
    }
    var marker = text.charAt(lt + 1);
    if (marker === '!' || marker === '?') {
      var declEnd = text.indexOf('>', lt + 2);
      i = declEnd === -1 ? length : declEnd + 1;
      continue;
    }
    if (marker === '/') {
      var closeEnd = text.indexOf('>', lt + 2);
      if (closeEnd === -1) break;
      var closeName = text.substring(lt + 2, closeEnd)
        .trim().split(/\s+/)[0].toLowerCase();
      if (closeName && !voidTags[closeName]) closeOpenTag(closeName);
      i = closeEnd + 1;
      continue;
    }
    if (!/[a-zA-Z]/.test(marker)) {
      appendText('<');
      i = lt + 1;
      continue;
    }
    var j = lt + 1;
    var tagName = '';
    while (j < length && !/[\s/>]/.test(text.charAt(j))) {
      tagName += text.charAt(j).toLowerCase();
      j++;
    }
    var attrs = {};
    var selfClosing = false;
    while (j < length) {
      while (j < length && /\s/.test(text.charAt(j))) j++;
      if (j >= length) break;
      var ch = text.charAt(j);
      if (ch === '>') { j++; break; }
      if (ch === '/') {
        if (text.charAt(j + 1) === '>') {
          selfClosing = true;
          j += 2;
          break;
        }
        j++;
        continue;
      }
      var attrName = '';
      while (j < length && !/[\s=/>]/.test(text.charAt(j))) {
        attrName += text.charAt(j).toLowerCase();
        j++;
      }
      while (j < length && /\s/.test(text.charAt(j))) j++;
      var attrValue = '';
      if (text.charAt(j) === '=') {
        j++;
        while (j < length && /\s/.test(text.charAt(j))) j++;
        var quote = text.charAt(j);
        if (quote === '"' || quote === "'") {
          var quoteEnd = text.indexOf(quote, j + 1);
          if (quoteEnd === -1) {
            attrValue = text.substring(j + 1);
            j = length;
          } else {
            attrValue = text.substring(j + 1, quoteEnd);
            j = quoteEnd + 1;
          }
        } else {
          var valueStart = j;
          while (j < length && !/[\s>]/.test(text.charAt(j))) j++;
          attrValue = text.substring(valueStart, j);
        }
      }
      if (attrName) {
        // 重复属性后胜：对齐 Go moduleHTMLTree 把 Attr 列表
        // 顺序写进 map 的覆盖结果
        attrs[attrName] = __decodeEntities(attrValue);
      }
    }
    i = j;
    // 自动闭合：按 HTML5 的作用域规则向上查找要关的元素
    //（不只看栈顶；stoppers 是作用域边界），对齐 x/net/html
    // 对常见页面的树形状。foster parenting 等极端情形仍有
    // 出入，见 README 对齐表。
    function closeUpTo(tags, stoppers) {
      for (var s = stack.length - 1; s >= 0; s--) {
        if (tags[stack[s].tag]) { stack.length = s; return true; }
        if (stoppers[stack[s].tag]) return false;
      }
      return false;
    }
    var scopeStop = { html: 1, body: 1, table: 1, td: 1, th: 1, caption: 1 };
    if (pClosers[tagName]) {
      closeUpTo({ p: 1 }, { html: 1, body: 1, table: 1, td: 1, th: 1,
        caption: 1, button: 1 });
    }
    if (tagName === 'li') {
      closeUpTo({ li: 1 }, { ul: 1, ol: 1, html: 1, body: 1, table: 1,
        td: 1, th: 1, caption: 1 });
    } else if (tagName === 'dt' || tagName === 'dd') {
      closeUpTo({ dt: 1, dd: 1 }, { dl: 1, html: 1, body: 1 });
    } else if (tagName === 'td' || tagName === 'th') {
      closeUpTo({ td: 1, th: 1 }, { tr: 1, table: 1, html: 1, body: 1 });
    } else if (tagName === 'tr') {
      closeUpTo({ tr: 1 }, { table: 1, html: 1, body: 1 });
    } else if (tagName === 'tbody' || tagName === 'thead' || tagName === 'tfoot') {
      closeUpTo({ tbody: 1, thead: 1, tfoot: 1 }, { table: 1, html: 1, body: 1 });
    } else if (tagName === 'option') {
      closeUpTo({ option: 1 }, { select: 1, html: 1, body: 1 });
    } else if (tagName === 'optgroup') {
      closeUpTo({ option: 1 }, { select: 1, html: 1, body: 1 });
      closeUpTo({ optgroup: 1 }, { select: 1, html: 1, body: 1 });
    } else if (tagName === 'a') {
      closeUpTo({ a: 1 }, scopeStop);
    } else if (tagName === 'button') {
      closeUpTo({ button: 1 }, scopeStop);
    } else if (/^h[1-6]${'$'}/.test(tagName)) {
      var topNow = stack[stack.length - 1];
      if (topNow && /^h[1-6]${'$'}/.test(topNow.tag)) stack.pop();
    }
    // 表格隐含包装：tr 直接在 table 下要包 tbody，
    // td/th 缺行时补 tbody+tr 或 tr（x/net/html 同）
    var parentNow = stack[stack.length - 1];
    if (tagName === 'tr' && parentNow && parentNow.tag === 'table') {
      var tbodyEl = makeElement('tbody', {});
      parentNow.children.push(tbodyEl);
      stack.push(tbodyEl);
    } else if ((tagName === 'td' || tagName === 'th') && parentNow) {
      if (parentNow.tag === 'table') {
        var tbodyEl2 = makeElement('tbody', {});
        parentNow.children.push(tbodyEl2);
        stack.push(tbodyEl2);
        var trEl2 = makeElement('tr', {});
        tbodyEl2.children.push(trEl2);
        stack.push(trEl2);
      } else if (parentNow.tag === 'tbody' || parentNow.tag === 'thead'
          || parentNow.tag === 'tfoot') {
        var trEl3 = makeElement('tr', {});
        parentNow.children.push(trEl3);
        stack.push(trEl3);
      }
    }
    var element = makeElement(tagName, attrs);
    currentChildren().push(element);
    if (voidTags[tagName] || selfClosing) continue;
    if (rawTags[tagName] || rcdataTags[tagName]) {
      var closePattern = '</' + tagName;
      var closeAt = text.toLowerCase().indexOf(closePattern, i);
      var rawText = closeAt === -1 ? text.substring(i) : text.substring(i, closeAt);
      if (rawText) {
        element.children.push(makeText(
          rcdataTags[tagName] ? __decodeEntities(rawText) : rawText));
      }
      if (closeAt === -1) {
        i = length;
      } else {
        var rawCloseEnd = text.indexOf('>', closeAt + closePattern.length);
        i = rawCloseEnd === -1 ? length : rawCloseEnd + 1;
      }
      continue;
    }
    stack.push(element);
  }
  // 合成 html/head/body（Go 的解析器总是产出这三层）
  var htmlElement = null;
  for (var f = 0; f < forest.length; f++) {
    if (forest[f].tag === 'html') { htmlElement = forest[f]; break; }
  }
  if (!htmlElement) {
    htmlElement = makeElement('html', {});
    var headElement = makeElement('head', {});
    var bodyElement = makeElement('body', {});
    var inHead = true;
    for (var m = 0; m < forest.length; m++) {
      var node = forest[m];
      if (inHead && node.tag && headTags[node.tag]) {
        headElement.children.push(node);
      } else if (node.tag === 'head') {
        for (var h = 0; h < node.children.length; h++) {
          headElement.children.push(node.children[h]);
        }
      } else if (node.tag === 'body') {
        inHead = false;
        for (var b = 0; b < node.children.length; b++) {
          bodyElement.children.push(node.children[b]);
        }
      } else {
        if (node.text !== null && node.text.trim() === '') continue;
        inHead = false;
        bodyElement.children.push(node);
      }
    }
    htmlElement.children = [headElement, bodyElement];
  } else {
    var hasHead = false;
    var hasBody = false;
    for (var k = 0; k < htmlElement.children.length; k++) {
      if (htmlElement.children[k].tag === 'head') hasHead = true;
      if (htmlElement.children[k].tag === 'body') hasBody = true;
    }
    if (!hasHead) htmlElement.children.unshift(makeElement('head', {}));
    if (!hasBody) htmlElement.children.push(makeElement('body', {}));
  }
  function convert(node) {
    if (node.text !== null) return { text: node.text };
    var out = {};
    if (node.tag) out.tag = node.tag;
    if (node.attrs) {
      var keys = Object.keys(node.attrs);
      if (keys.length) out.attrs = node.attrs;
    }
    if (node.children && node.children.length) {
      out.children = node.children.map(convert);
    }
    return out;
  }
  return { children: [convert(htmlElement)] };
}
var __hostObject = {
  source: '',
  apiVersion: 2,
  supportedApiVersions: [1, 2],
  dramaId: function (sourceId) {
    return __hostObject.source + ':' + String(sourceId).trim();
  },
  chapterId: function (sourceId, key) {
    return __hostObject.source + ':' + String(sourceId).trim() + ':' + String(key).trim();
  },
  fetch: function (request) {
    request = request || {};
    var payload = {
      method: request.method || 'GET',
      url: String(request.url || ''),
      headers: request.headers || {},
      timeoutMs: request.timeoutMs || 0,
      limit: request.limit || 0,
      binary: !!request.binary,
      anyStatus: !!request.anyStatus,
      acceptStatus: request.acceptStatus || [],
      followRedirects: !!request.followRedirects,
      tlsInsecure: !!request.tlsInsecure || !!request.insecureTls,
      ticket: request.ticket || 0,
      background: !!request.background,
      direct: !!request.direct
    };
    if (request.body !== undefined && request.body !== null) {
      if (typeof request.body === 'string') { payload.bodyText = request.body; }
      else { payload.bodyB64 = __b64encode(__toBytes(request.body)); }
    }
    var env = JSON.parse(__bridge.fetchEnvelope(JSON.stringify(payload)));
    if (env.error) { __throwFetchError(env); }
    return {
      status: env.status,
      headers: env.headers || {},
      body: payload.binary ? __b64decode(env.bodyB64 || '') : (env.bodyText || ''),
      blocked: !!env.blocked,
      oversized: !!env.oversized
    };
  },
  fetchText: function (request) {
    request = request || {};
    var env = JSON.parse(__bridge.fetchTextEnvelope(JSON.stringify({
      url: String(request.url || ''),
      referer: request.referer || '',
      userAgent: request.userAgent || '',
      cookie: request.cookie || '',
      noCache: !!request.noCache,
      tlsInsecure: !!request.tlsInsecure || !!request.insecureTls,
      body: request.body || '',
      mirrors: request.mirrors || []
    })));
    if (env.error) { throw new Error(env.error); }
    return { body: env.body || '', url: env.url || '' };
  },
  webViewFetch: function (request) {
    request = request || {};
    var env = JSON.parse(__bridge.webViewFetchEnvelope(JSON.stringify({
      url: String(request.url || ''),
      script: request.script || '',
      timeoutMs: request.timeoutMs || 0,
      userAgent: request.userAgent || '',
      cookie: request.cookie || ''
    })));
    if (env.error) { throw new Error(env.error); }
    return { body: env.body || '', url: env.url || '' };
  },
  parseUrl: function (raw) {
    var env = JSON.parse(__bridge.parseUrlEnvelope(String(raw)));
    if (env.error) { throw new Error(env.error); }
    return env;
  },
  resolveUrl: function (base, ref) {
    var resolved = __bridge.resolveUrl(String(base), String(ref));
    if (!resolved) { throw new Error('地址无效'); }
    return resolved;
  },
  fetchPlaylist: function (request) {
    request = request || {};
    var env = JSON.parse(__bridge.fetchPlaylistEnvelope(JSON.stringify({
      url: String(request.url || ''),
      referer: request.referer || '',
      tlsInsecure: !!request.tlsInsecure || !!request.insecureTls,
      credentials: request.credentials || null
    })));
    if (env.error) { throw new Error(env.error); }
    return {
      playlist: env.playlist || '',
      url: env.url || '',
      durationMs: env.durationMs || 0
    };
  },
  preferredSite: function () { return ''; },
  exclusive: function (fn) {
    // 跨实例串行（桥侧共享可重入锁，同 iOS exclusiveLock）
    __bridge.exclusiveBegin();
    try { return fn(); } finally { __bridge.exclusiveEnd(); }
  },
  prepareWebMedia: function (media, sourceName) {
    var env = JSON.parse(__bridge.webMediaEnvelope(
      JSON.stringify(media || {}), String(sourceName || ''), 'prepare'));
    if (env.error) { throw new Error(env.error); }
    return env.media;
  },
  finishMedia: function (media) {
    var env = JSON.parse(__bridge.webMediaEnvelope(
      JSON.stringify(media || {}), __hostObject.source, 'finish'));
    if (env.error) { throw new Error(env.error); }
    return env.media;
  },
  reserve: function (request) {
    request = request || {};
    var env = JSON.parse(__bridge.reserveEnvelope(JSON.stringify({
      url: String(request.url || ''),
      lane: request.lane || '',
      background: !!request.background
    })));
    if (env.error) { throw new Error(env.error); }
    return env.ticket;
  },
  loadState: function (name) {
    var env = JSON.parse(__bridge.loadStateEnvelope(String(name)));
    if (env.error) { throw new Error(env.error); }
    return env.value;
  },
  saveState: function (name, value) {
    // 模块可能传对象（如 thl-device 设备身份）：JSON 编码落盘，
    // 不能 String(value) 存成 [object Object] 把状态写坏
    var text = value === null || value === undefined ? ''
      : (typeof value === 'string' ? value : __safeStringify(value));
    var err = __bridge.saveState(String(name), text);
    if (err) { throw new Error(err); }
  },
  log: function (message) { __bridge.log(String(message)); },
  retries: function () { return 2; },
  maxPages: function () { return 50; },
  catalogContext: function () { return { more: false, background: false }; },
  isKnown: function () { return false; },
  reportProgress: function () {},
  cacheGet: function (key) {
    var env = JSON.parse(__bridge.cacheGetEnvelope(String(key)));
    return env.value === undefined ? null : env.value;
  },
  cacheSet: function (key, value, ttl) {
    __bridge.cacheSet(
      String(key),
      value === null || value === undefined ? ''
        : (typeof value === 'string' ? value : __safeStringify(value)),
      String(ttl || 0)
    );
  },
  utf8Encode: function (text) { return __utf8Encode(String(text)); },
  utf8Decode: function (data) { return __utf8Decode(__toBytes(data)); },
  hexEncode: function (data) { return __hexEncode(__toBytes(data)); },
  hexDecode: function (text) { return __hexDecode(text); },
  base64Encode: function (data) { return __b64encode(__toBytes(data)); },
  base64Decode: function (text) { return __b64decode(String(text)); },
  md5: function (data) { return __crypto('md5', __b64encode(__toBytes(data))); },
  sha256: function (data) { return __crypto('sha256', __b64encode(__toBytes(data))); },
  sha512: function (data) { return __crypto('sha512', __b64encode(__toBytes(data))); },
  randomBytes: function (size) {
    var env = JSON.parse(__bridge.randomBytesEnvelope(String(size)));
    if (env.error) { throw new Error(env.error); }
    return __b64decode(env.result || '');
  },
  aesCbcEncrypt: function (key, iv, data) {
    return __crypto('aesCbcEncrypt',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(iv)), __b64encode(__toBytes(data)));
  },
  aesCbcDecrypt: function (key, iv, data) {
    return __crypto('aesCbcDecrypt',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(iv)), __b64encode(__toBytes(data)));
  },
  aesGcmSeal: function (key, nonce, plain, extra) {
    return __crypto('aesGcmSeal',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(nonce)),
      __b64encode(__toBytes(plain)),
      __b64encode(extra === null || extra === undefined ? new Uint8Array(0) : __toBytes(extra)));
  },
  aesGcmOpen: function (key, nonce, sealed, extra) {
    return __crypto('aesGcmOpen',
      __b64encode(__toBytes(key)), __b64encode(__toBytes(nonce)),
      __b64encode(__toBytes(sealed)),
      __b64encode(extra === null || extra === undefined ? new Uint8Array(0) : __toBytes(extra)));
  },
  ecdhP256KeyPair: function () {
    var env = JSON.parse(__bridge.ecdhKeyPairEnvelope());
    if (env.error) { throw new Error(env.error); }
    return {
      privateKey: __b64decode(env.privateKey || ''),
      publicKey: __b64decode(env.publicKey || '')
    };
  },
  ecdhP256: function (privateKey, publicKey) {
    return __crypto('ecdhP256',
      __b64encode(__toBytes(privateKey)), __b64encode(__toBytes(publicKey)));
  },
  hkdfSha256: function (secret, salt, info, length) {
    return __crypto('hkdfSha256',
      __b64encode(__toBytes(secret)), __b64encode(__toBytes(salt)),
      __b64encode(__toBytes(info)), String(length));
  },
  gzip: function (data) {
    return __crypto('gzip', __b64encode(__toBytes(data)));
  },
  gunzip: function (data) {
    return __crypto('gunzip', __b64encode(__toBytes(data)));
  },
  preserveIntegers: __preserveIntegers,
  parseHtml: function (text) { return __parseHtml(String(text)); },
  sleep: function (milliseconds) { __bridge.sleep(String(milliseconds || 0)); }
};
""".trimIndent()
