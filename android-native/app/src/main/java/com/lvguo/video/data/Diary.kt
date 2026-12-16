package com.lvguo.video.data

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.lvguo.video.BuildConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.URLEncoder
import java.net.UnknownHostException
import java.security.KeyStore
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 播放调试日记（对齐 iOS Diary.swift）：环形日志上限 500 条，
 * 条目格式 [HH:mm:ss.S] 消息；即时追写 filesDir/diary-log.txt，
 * 启动载回，强退也留得下现场。
 *
 * 每条另带单调递增序号 seq（只进文件行首「seq\t」前缀，不进
 * 展示文本）：上报水位按 seq 记，重复行、环形截断、进程重启
 * 都不会把已发/未发认错。旧版无前缀行载入时按序补号。
 */
object DiaryStore {
    const val LIMIT = 500
    private const val MAX_ENTRY_LENGTH = 2_000
    private const val MAX_LOAD_BYTES = 512 * 1024

    /** 带序号的日记行；text 为展示/上报原文（不含 seq 前缀）。 */
    data class Entry(val seq: Long, val text: String)

    private val lock = Any()
    private val ring = ArrayList<Entry>()
    private var nextSeq = 1L
    private var logFile: File? = null
    private var appendsSinceRewrite = 0
    // 单线程串行写：Dispatchers.IO 并行 append 会乱序，
    // rewrite 快照还可能盖掉快照后 append 的行。
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val ioScope = CoroutineScope(
        SupervisorJob() + Dispatchers.IO.limitedParallelism(1),
    )

    /**
     * 落失败页钩子（对齐 iOS failurePageHook）：add 检出
     * 「播放失败：」标记即回调；上报器自记行带「日记自动上报」
     * 字样，显式排除，防自触发递归。
     */
    @Volatile var failurePageHook: (() -> Unit)? = null

    fun init(context: Context) {
        synchronized(lock) {
            if (logFile != null) return
            val file = File(context.applicationContext.filesDir, "diary-log.txt")
            logFile = file
            runCatching {
                if (!file.exists()) file.createNewFile()
                val size = file.length()
                val start = if (size > MAX_LOAD_BYTES) size - MAX_LOAD_BYTES else 0L
                val bytes = file.inputStream().use { input ->
                    if (start > 0) input.skip(start)
                    input.readBytes()
                }
                var lines = String(bytes, Charsets.UTF_8).split("\n")
                if (start > 0 && lines.isNotEmpty()) lines = lines.drop(1)
                ring.clear()
                // 解析 seq 前缀；旧版无前缀（或序号损坏/不递增）按
                // 前一条 +1 补号，保证全环严格递增、水位可比。
                var prevSeq = 0L
                for (raw in lines.filter { it.isNotEmpty() }.takeLast(LIMIT)) {
                    val tab = raw.indexOf('\t')
                    val prefix = if (tab > 0) raw.substring(0, tab) else ""
                    val parsed = if (prefix.isNotEmpty() &&
                        prefix.all { it.isDigit() }
                    ) {
                        prefix.toLongOrNull()
                    } else {
                        null
                    }
                    val text = if (parsed != null) {
                        raw.substring(tab + 1)
                    } else {
                        raw
                    }
                    val seq = if (parsed != null && parsed > prevSeq) {
                        parsed
                    } else {
                        prevSeq + 1
                    }
                    prevSeq = seq
                    ring.add(Entry(seq, text))
                }
                nextSeq = prevSeq + 1
            }
        }
    }

    val entries: List<String>
        get() = synchronized(lock) { ring.map { it.text } }

    /** 带序号快照（上报水位比对用），顺序与 entries 一致。 */
    val sequencedEntries: List<Entry>
        get() = synchronized(lock) { ring.toList() }

    val fullText: String
        get() = entries.joinToString("\n")

    fun add(message: String) {
        // 253 教训：首页 feed 失败只记「播放报错/CENC解密层失败/
        // 推荐流换源」，不落失败页标记，日记一直没上报、无从定位。
        val isFailure = !message.contains("日记自动上报") &&
            (message.contains("播放失败：") ||
                message.contains("播放报错：") ||
                message.contains("CENC解密层失败"))
        var line = message
            .replace("\r\n", " ⏎ ").replace("\n", " ⏎ ").replace("\r", " ⏎ ")
        if (line.length > MAX_ENTRY_LENGTH) {
            line = line.take(MAX_ENTRY_LENGTH) + "…（截断，原 ${line.length} 字）"
        }
        val entry = "[${clock()}] $line"
        var rewrite: List<Entry>? = null
        val seq: Long
        synchronized(lock) {
            // 339 同文案连续失败只记一条，防404刷屏冲掉现场
            val last = ring.lastOrNull()?.text
            if (last != null && last.substringAfter("] ", "") == line) return
            seq = nextSeq
            nextSeq += 1
            ring.add(Entry(seq, entry))
            if (ring.size > LIMIT) {
                ring.subList(0, ring.size - LIMIT).clear()
            }
            if (ring.size >= LIMIT) {
                appendsSinceRewrite += 1
                if (appendsSinceRewrite >= 100) {
                    appendsSinceRewrite = 0
                    rewrite = ring.toList()
                }
            }
        }
        val file = logFile
        if (file != null) {
            ioScope.launch {
                runCatching {
                    val snapshot = rewrite
                    if (snapshot != null) {
                        file.writeText(
                            snapshot.joinToString("\n") {
                                "${it.seq}\t${it.text}"
                            } + "\n",
                        )
                    } else {
                        file.appendText("$seq\t$entry\n")
                    }
                }
            }
        }
        if (isFailure) failurePageHook?.invoke()
    }

    fun clear() {
        synchronized(lock) {
            ring.clear()
            appendsSinceRewrite = 0
            // nextSeq 不回退：清空后新行序号仍大于已上报水位，
            // 不会被误判为已发而漏报。
        }
        val file = logFile ?: return
        ioScope.launch { runCatching { file.writeText("") } }
    }

    private fun clock(): String {
        val c = Calendar.getInstance()
        return "%02d:%02d:%02d.%d".format(
            c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE),
            c.get(Calendar.SECOND), c.get(Calendar.MILLISECOND) / 100,
        )
    }
}

/**
 * 日记上报令牌的加密存取（对齐 iOS Keychain）：AndroidKeyStore
 * AES-GCM 加密后存独立 SharedPreferences，绝不进设置 JSON /
 * 备份明文。写入后回读校验，结果带回调用方。
 */
object DiaryUploadTokenStore {
    private const val PREFS = "diary-upload-secure"
    private const val KEY_ALIAS = "com.lvguo.video.diary-upload"
    private const val KEY_IV = "tokenIv"
    private const val KEY_CIPHER = "tokenCipher"

    @Volatile private var cached: String? = null

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)
            ?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore",
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }

    fun readToken(context: Context): String {
        cached?.let { return it }
        val prefs = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ivText = prefs.getString(KEY_IV, null) ?: return ""
        val cipherText = prefs.getString(KEY_CIPHER, null) ?: return ""
        val text = runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE, secretKey(),
                GCMParameterSpec(128, Base64.decode(ivText, Base64.NO_WRAP)),
            )
            String(
                cipher.doFinal(Base64.decode(cipherText, Base64.NO_WRAP)),
                Charsets.UTF_8,
            )
        }.getOrDefault("")
        if (text.isNotEmpty()) cached = text
        return text
    }

    /** 返回是否写入并回读一致；空串 = 清空（删除即目标状态，算成功）。 */
    fun writeToken(context: Context, token: String): Boolean {
        val trimmed = token.trim()
        val prefs = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        cached = null
        if (trimmed.isEmpty()) {
            prefs.edit().remove(KEY_IV).remove(KEY_CIPHER).apply()
            return true
        }
        val ok = runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val encrypted = cipher.doFinal(trimmed.toByteArray(Charsets.UTF_8))
            prefs.edit()
                .putString(KEY_IV, Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
                .putString(
                    KEY_CIPHER,
                    Base64.encodeToString(encrypted, Base64.NO_WRAP),
                )
                .apply()
            true
        }.getOrDefault(false)
        if (!ok) return false
        cached = null
        return readToken(context) == trimmed
    }
}

/**
 * 内置受限上报令牌（只限日记仓 Issues 写，泄露可单独吊销）：
 * 密文分片存储，令牌 UTF-8 字节逐字节 XOR 密钥流
 * （keyParts[i % size] xor (i * 31) 的低 8 位），结果 Base64
 * 后切成数片，顺序即拼接顺序；仓库与日志里不落明文。
 * 取令牌一律走 effectiveToken：手动填的优先，无手动令牌时
 * 用内置——日记上报、设备上报、设备拉取、连接检测同口径，
 * 不许再有哪条线只认手填令牌（380 前设备线即因此不显示）。
 * 内置令牌在场即全自动：日记开关视为有效开启（入口隐藏），
 * 设备登记蹭同一开关随之开启。
 */
object BuiltinDiaryToken {
    // Base64 密文分片，勿填明文（见上方说明）
    private val cipherShards: List<String> = listOf(
        "PUrbEu2S7XrDX/hDobngUZ4A+SO4t5RMyHXzDrPb",
        "mnjAnL1yzVrFONWazF+Hf9hV4YL6OZEywwOlivVg",
        "80XuIfyPGQyVCBcJhYIqa4cLMgW9vDIYm1QOI4Oz",
        "Ilqm",
    )
    private val keyParts: IntArray = intArrayOf(
        0x5A, 0x3C, 0x91, 0x27, 0xE4, 0x6B, 0x08, 0xD3,
    )

    @Volatile private var cached: String? = null

    fun token(): String {
        cached?.let { return it }
        val joined = cipherShards.joinToString("")
        if (joined.isEmpty()) return ""
        val text = runCatching {
            val cipher = Base64.decode(joined, Base64.NO_WRAP)
            val plain = ByteArray(cipher.size)
            for (i in cipher.indices) {
                val key = keyParts[i % keyParts.size] xor (i * 31)
                plain[i] = (cipher[i].toInt() xor key).toByte()
            }
            String(plain, Charsets.UTF_8)
        }.getOrDefault("")
        if (text.isNotEmpty()) cached = text
        return text
    }

    /** 有效令牌：手动优先，其次内置。 */
    fun effectiveToken(context: Context): String =
        DiaryUploadTokenStore.readToken(context).ifEmpty { token() }

    /** 内置令牌是否在场（在场即日记/设备全自动，不看手填）。 */
    fun hasBuiltin(): Boolean = token().isNotEmpty()
}

enum class DiaryConnectionState(val label: String, val storedForm: String) {
    CONNECTED("已连通", "connected"),
    INVALID_TOKEN("令牌无效", "invalidToken"),
    REPO_INACCESSIBLE("仓库不存在或无权访问", "repoInaccessible"),
    REPO_FORMAT_INVALID("仓库格式不对", "repoFormatInvalid"),
    TOKEN_EMPTY("令牌为空", "tokenEmpty"),
    NETWORK_FAILED("", "networkFailed");

    companion object {
        fun fromStoredForm(raw: String): Pair<DiaryConnectionState, String>? = when {
            raw.startsWith("networkFailed|") ->
                NETWORK_FAILED to raw.removePrefix("networkFailed|")
            else -> entries.firstOrNull { it.storedForm == raw }?.let { it to "" }
        }
    }
}

sealed class DiaryUploadOutcome(val label: String) {
    class Sent(lineCount: Int) : DiaryUploadOutcome("已上报（$lineCount 行）")
    class Failed(reason: String) : DiaryUploadOutcome("上报失败：$reason")
    class Skipped(reason: String) : DiaryUploadOutcome("未上报：$reason")
    object AlreadyRunning : DiaryUploadOutcome("正在上报中，请稍候")
}

private class DiaryUploadException(
    val status: Int = 0,
    val retryAfterSec: Long? = null,
    val transportReason: String? = null,
) : Exception(transportReason ?: "HTTP $status")

/**
 * 日记自动上报器（对齐 iOS DiaryUploader.swift）：把播放日记发到
 * 用户私有仓库的 issue。自动上报只发上次成功后新增的行（按
 * DiaryStore 序号水位持久化，失败不推进）；手动上报仍发全量，
 * 成功后水位推进到全量尾。触发：失败防抖 30 秒、冷启动补发
 * 待发/未发故障行/新版本首启、回前台补发待发、设置页手动上报；
 * 无新增真实行（只剩上报器自记行）一律不发，防自触发刷屏。
 * 瞬时失败退避重试 30→60→120→240 秒至多 4 次；配置类错误
 * （401/403/404）不重试。令牌只进请求头，绝不进日记。
 */
/** 378 我的设备一行（三端同字段）。 */
data class DeviceInfo(
    val id: String,
    val alias: String = "",
    val form: String = "",
    val model: String = "",
    val os: String = "",
    val versionName: String = "",
    val versionCode: Int = 0,
    val modules: String = "",
    val firstSeen: Long = 0L,
    val lastSeen: Long = 0L,
    val isSelf: Boolean = false,
)

class DiaryUploader(
    context: Context,
    private val versionName: String,
    private val versionCode: Int,
    private val settingsProvider: () -> Pair<Boolean, String>,
) {
    private val appContext = context.applicationContext
    private val prefs = appContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private var debounceJob: Job? = null
    private var retryJob: Job? = null
    private var validationJob: Job? = null
    @Volatile private var isUploading = false
    private var triggerCount = 0
    private var retryAttempt = 0
    private var lastTriggerLogAt = 0L
    private var lastSkipSignature = ""
    private var lastSkipAt = 0L
    private var lastValidationState: String? = null

    private enum class Source(val titleLabel: String, val logLabel: String) {
        FAILURE("失败自动", "失败自动"),
        LAUNCH_PENDING("启动补发", "启动补发（待发标记）"),
        LAUNCH_CHANGED("启动补发", "启动补发（内容有变化）"),
        FOREGROUND("启动补发", "回前台补发"),
        MANUAL("手动上报", "手动上报"),
    }

    /** App 启动装配：装日记钩子 + 延迟 5 秒启动检查（避开启动高峰）。 */
    fun bootstrap() {
        DiaryStore.failurePageHook = { noteFailurePage() }
        // 令牌首次解密走 AndroidKeyStore（慢），后台预热，
        // 免得 sendBlockers 在主线程第一次读时卡帧。
        scope.launch(Dispatchers.IO) {
            runCatching {
                BuiltinDiaryToken.effectiveToken(appContext)
            }
        }
        scope.launch {
            delay(5_000)
            launchCheck()
        }
    }

    private suspend fun launchCheck() {
        // 水位计划（含旧版哈希迁移比对）放 Default，不在主线程算
        val snapshot = DiaryStore.sequencedEntries
        val plan = withContext(Dispatchers.Default) { planAutoUpload(snapshot) }
        // 262: 新版本首启要上报（253-261 无任何 Android 日记到仓、
        // 卡顿无数据可查），但只发水位后的新增行；无新增不发，
        // 也不再因任意新日志行每启全量重发 500 行淹没故障行。
        // 被拦也记日记+置待发，条件补好即补发。
        val newVersion = prefs.getInt(LAST_VERSION_KEY, 0) != versionCode
        val shouldSend = plan.hasRealNew &&
            (hasPending || newVersion || plan.hasUnsentFailure)
        if (!shouldSend) {
            // 无真实新增：清掉粘性待发标记、把水位越过自记行、
            // 确认新版本，之后启动/回前台不再反复补发同一批。
            // 有真实新增但只是日常行（无待发/非新版/无故障）：
            // 不发也不推进，留作下次故障上报的上下文。
            if (!plan.hasRealNew) {
                settleNoiseOnlyWatermark(plan)
                clearPending()
                if (newVersion) {
                    prefs.edit().putInt(LAST_VERSION_KEY, versionCode).apply()
                }
            }
            return
        }
        val blockers = sendBlockers()
        if (blockers.isNotEmpty()) {
            if (diaryAutoEnabled()) setPending()
            logSkip(blockers)
            return
        }
        DiaryStore.add(
            when {
                hasPending -> "日记自动上报：启动补发待发日记"
                newVersion -> "日记自动上报：新版本首启，自动上报新增行"
                else -> "日记自动上报：启动检测到未上报故障行，自动上报"
            },
        )
        performUpload(
            if (hasPending) Source.LAUNCH_PENDING else Source.LAUNCH_CHANGED,
        )
    }

    fun noteForegroundActive() {
        if (isUploading) return
        scope.launch {
            if (isUploading) return@launch
            val snapshot = DiaryStore.sequencedEntries
            val plan = withContext(Dispatchers.Default) {
                planAutoUpload(snapshot)
            }
            val newVersion =
                prefs.getInt(LAST_VERSION_KEY, 0) != versionCode
            if (!plan.hasRealNew) {
                // 无新增不重发；顺手清粘性待发、越过自记行。
                settleNoiseOnlyWatermark(plan)
                clearPending()
                if (newVersion) {
                    prefs.edit().putInt(LAST_VERSION_KEY, versionCode).apply()
                }
                return@launch
            }
            // 回前台只补发待发（或新版本首启未发完的）新增行，
            // 日常新行不单独触发，免得每次切回前台建一条 issue。
            if (!hasPending && !newVersion) return@launch
            val blockers = sendBlockers()
            if (blockers.isNotEmpty()) {
                if (diaryAutoEnabled()) setPending()
                logSkip(blockers)
                return@launch
            }
            DiaryStore.add("日记自动上报：回前台检测到待发日记，立即补发")
            performUpload(Source.FOREGROUND)
        }
    }

    fun noteFailurePage() {
        scope.launch {
            val blockers = sendBlockers()
            if (blockers.isNotEmpty()) {
                // 261: 被拦也置待发，令牌补好后能补发，
                // 不再静默丢失败页日记
                setPending()
                logSkip(blockers)
                return@launch
            }
            triggerCount += 1
            retryJob?.cancel(); retryJob = null; retryAttempt = 0
            setPending()
            val now = System.currentTimeMillis()
            if (now - lastTriggerLogAt > 30_000) {
                lastTriggerLogAt = now
                DiaryStore.add("日记自动上报：失败页触发，已排队（30 秒后增量上报）")
            }
            scheduleDebounce()
        }
    }

    private fun scheduleDebounce() {
        // 首个触发为准，不重置：feed 连环失败时旧实现每条都把
        // 30 秒防抖推倒重来，上报永远等不到，用户关 App 就丢了
        // （253 无日记记录即此因）。
        if (debounceJob?.isActive == true) return
        debounceJob = scope.launch {
            delay(30_000)
            performUpload(Source.FAILURE)
        }
    }

    suspend fun manualUpload(): DiaryUploadOutcome {
        retryJob?.cancel(); retryJob = null; retryAttempt = 0
        return performUpload(Source.MANUAL)
    }

    // MARK: - 发送条件

    /**
     * 有效开启：手动开关开，或内置令牌在场（内置后入口隐藏、
     * 全自动，存量开关为关也不卡日记与设备上报）。无内置时
     * 仍看手动开关，设备登记蹭同一开关。
     */
    private fun diaryAutoEnabled(): Boolean =
        settingsProvider().first || BuiltinDiaryToken.hasBuiltin()

    private fun sendBlockers(): List<String> {
        val blockers = ArrayList<String>()
        if (!diaryAutoEnabled()) blockers.add("开关未开")
        if (BuiltinDiaryToken.effectiveToken(appContext).isEmpty()) {
            blockers.add("令牌为空")
        }
        if (repoParts == null) blockers.add("仓库格式不对")
        return blockers
    }

    private fun logSkip(blockers: List<String>) {
        val signature = blockers.joinToString(",")
        val now = System.currentTimeMillis()
        if (signature == lastSkipSignature && now - lastSkipAt < 60_000) return
        lastSkipSignature = signature
        lastSkipAt = now
        DiaryStore.add("日记自动上报：跳过（${blockers.joinToString("、")}）")
    }

    private val repoParts: Pair<String, String>?
        get() {
            val raw = settingsProvider().second.trim()
            val parts = raw.split("/", limit = 2)
            if (parts.size != 2) return null
            val owner = parts[0].trim()
            val repo = parts[1].trim()
            val allowed = Regex("^[A-Za-z0-9._-]+$")
            if (!allowed.matches(owner) || !allowed.matches(repo)) return null
            return owner to repo
        }

    private val hasPending: Boolean
        get() = prefs.getBoolean(PENDING_KEY, false)

    private fun setPending() =
        prefs.edit().putBoolean(PENDING_KEY, true).apply()

    private fun clearPending() =
        prefs.edit().putBoolean(PENDING_KEY, false).apply()

    /**
     * 一次上报计划：lines 为实际发送行（自动=水位后新增，含
     * 夹在其中的自记行；无真实新增时为空），watermark 为计划
     * 采用的已发水位，snapshotMaxSeq 为快照尾序号（成功后
     * 水位推进到此）。
     */
    private class UploadPlan(
        val lines: List<String>,
        val hasRealNew: Boolean,
        val hasUnsentFailure: Boolean,
        val watermark: Long,
        val snapshotMaxSeq: Long,
        val note: String,
    )

    private fun isSelfLog(text: String): Boolean =
        text.contains("日记自动上报")

    private fun isFailureLine(text: String): Boolean =
        !isSelfLog(text) && (
            text.contains("播放失败：") ||
                text.contains("播放报错：") ||
                text.contains("CENC解密层失败") ||
                text.contains("应用崩溃")
            )

    /**
     * 自动上报计划：只取 seq > 水位 的行。
     * - 无水位（旧版升级/从未成功）：先用旧版全文哈希找已发
     *   前缀迁移出水位；找不到（从未发过/已截断）则水位按 0，
     *   真正发送时全量发一次建立水位，不丢行、不反复发。
     * - 水位 > 快照尾（清空后重启序号回退/文件丢失）：水位
     *   失效，当前全环按未发处理，成功后水位重置到快照尾。
     * - 水位后的行已被环形截断一部分：只发环内剩余，note
     *   注明截断未发数（那部分已不在环内，无从补发）。
     * 自记行（「日记自动上报…」）单独存在不算新增，防
     * 「已发送」行触发下一轮上报的自循环；有真实新增时
     * 自记行随增量一并发出，保留失败/重试诊断。
     */
    private fun planAutoUpload(
        snapshot: List<DiaryStore.Entry>,
    ): UploadPlan {
        val snapshotMaxSeq = snapshot.lastOrNull()?.seq ?: 0L
        var watermark = prefs.getLong(WATERMARK_KEY, NO_WATERMARK)
        var firstUpload = false
        if (watermark == NO_WATERMARK) {
            val migrated = migrateWatermarkFromHash(snapshot)
            if (migrated != null) {
                watermark = migrated
                prefs.edit().putLong(WATERMARK_KEY, watermark).apply()
            } else {
                watermark = 0L
                firstUpload = true
            }
        }
        val watermarkInvalid = watermark > snapshotMaxSeq &&
            snapshot.isNotEmpty()
        val pending = if (watermarkInvalid) {
            snapshot
        } else {
            snapshot.filter { it.seq > watermark }
        }
        val hasRealNew = pending.any { !isSelfLog(it.text) }
        val hasUnsentFailure = pending.any { isFailureLine(it.text) }
        val note = when {
            watermarkInvalid ->
                "水位失效，本次全量补发 ${pending.size} 行"
            firstUpload ->
                "首次上报（建立水位），共 ${pending.size} 行"
            else -> {
                val firstSeq = pending.firstOrNull()?.seq
                val truncated = if (firstSeq != null) {
                    firstSeq - watermark - 1
                } else {
                    0L
                }
                if (truncated > 0) {
                    "增量上报：上次成功后新增 ${pending.size} 行" +
                        "（另有 $truncated 行已被环形缓冲截断，未能上报）"
                } else {
                    "增量上报：上次成功后新增 ${pending.size} 行"
                }
            }
        }
        return UploadPlan(
            lines = if (hasRealNew) pending.map { it.text } else emptyList(),
            hasRealNew = hasRealNew,
            hasUnsentFailure = hasUnsentFailure,
            watermark = watermark,
            snapshotMaxSeq = snapshotMaxSeq,
            note = note,
        )
    }

    /** 手动上报计划：全量（含自记行），成功后水位推进到尾。 */
    private fun planManualUpload(
        snapshot: List<DiaryStore.Entry>,
    ): UploadPlan = UploadPlan(
        lines = snapshot.map { it.text },
        hasRealNew = snapshot.any { !isSelfLog(it.text) },
        hasUnsentFailure = snapshot.any { isFailureLine(it.text) },
        watermark = prefs.getLong(WATERMARK_KEY, NO_WATERMARK),
        snapshotMaxSeq = snapshot.lastOrNull()?.seq ?: 0L,
        note = "手动全量上报：共 ${snapshot.size} 行",
    )

    /**
     * 旧版迁移：旧版成功后存的是当时全文哈希；当前环若仍含
     * 那段全文为前缀，前缀尾即已发水位。增量 FNV 逐行算前缀
     * 哈希比对（口径同 fnvHash 的 join("\n")）。无哈希/无匹配
     * 返回 null，交由调用方全量发一次。
     */
    private fun migrateWatermarkFromHash(
        snapshot: List<DiaryStore.Entry>,
    ): Long? {
        val stored = prefs.getString(LAST_HASH_KEY, null) ?: return null
        var hash = 0xcbf29ce484222325uL
        var matched: Long? = null
        for ((index, entry) in snapshot.withIndex()) {
            if (index > 0) {
                hash = hash xor '\n'.code.toULong()
                hash *= 0x100000001b3uL
            }
            for (byte in entry.text.toByteArray(Charsets.UTF_8)) {
                hash = hash xor (byte.toInt() and 0xFF).toULong()
                hash *= 0x100000001b3uL
            }
            if (hash.toString(16) == stored) matched = entry.seq
        }
        return matched
    }

    /**
     * 无真实新增时把水位推进到快照尾（越过自记行）：自记行
     * 本就不单独上报，推进不丢真实行；之后同批内容不再被
     * 判为新增。快照为空时水位归 0（环已清空，后续行全发）。
     */
    private fun settleNoiseOnlyWatermark(plan: UploadPlan) {
        if (plan.hasRealNew) return
        if (plan.snapshotMaxSeq == plan.watermark) return
        // 快照非空但尾序号小于水位（水位失效）且全是自记行：
        // 同样重置到快照尾，后续新行按新序号正常增量。
        prefs.edit().putLong(WATERMARK_KEY, plan.snapshotMaxSeq).apply()
    }

    // MARK: - 上传

    private suspend fun performUpload(source: Source): DiaryUploadOutcome {
        if (isUploading) return DiaryUploadOutcome.AlreadyRunning
        val blockers = sendBlockers()
        val parts = repoParts
        if (blockers.isNotEmpty() || parts == null) {
            val legs = blockers.ifEmpty { listOf("仓库格式不对") }
            logSkip(legs)
            return DiaryUploadOutcome.Skipped(legs.joinToString("、"))
        }
        isUploading = true
        try {
            val triggerSnapshot = triggerCount
            val snapshot = DiaryStore.sequencedEntries
            val manual = source == Source.MANUAL
            val plan = withContext(Dispatchers.Default) {
                if (manual) planManualUpload(snapshot)
                else planAutoUpload(snapshot)
            }
            val lineCount = plan.lines.size
            if (lineCount == 0) {
                // 自动无新增（或手动时日记为空）：不建 issue；
                // 清待发并把水位越过自记行，防反复补发同一批。
                if (!manual) settleNoiseOnlyWatermark(plan)
                clearPending()
                return if (snapshot.isEmpty()) {
                    DiaryStore.add("日记自动上报：日记为空，无内容可上报")
                    DiaryUploadOutcome.Skipped("日记为空")
                } else {
                    DiaryUploadOutcome.Skipped("无新增日记")
                }
            }
            val chunks = withContext(Dispatchers.Default) {
                chunkText(plan.lines.joinToString("\n"))
            }
            val token = BuiltinDiaryToken.effectiveToken(appContext)
            var issueCreated = false
            try {
                var firstBody = platformHeader(source, plan.note) +
                    "\n\n" + chunks[0]
                if (chunks.size > 1) {
                    firstBody += "\n\n（本次共 $lineCount 行，超过单条上限，其余在后续评论）"
                }
                val number = createIssue(
                    parts, token, issueTitle(source), firstBody,
                )
                issueCreated = true
                for (index in 1 until chunks.size) {
                    addComment(
                        parts, token, number,
                        "（续 $index/${chunks.size - 1}）\n" + chunks[index],
                    )
                }
                retryAttempt = 0
                // 成功才推进水位到快照尾（发送期间新到的行序号
                // 更大，不在本次范围，下次增量带上）；commit 同步
                // 落盘，防强退丢水位导致整批重发。全文哈希一并
                // 更新，兼容旧版迁移/降级比对。
                val snapshotHash = withContext(Dispatchers.Default) {
                    fnvHash(snapshot.joinToString("\n") { it.text })
                }
                val triggerUnchanged = triggerCount == triggerSnapshot
                withContext(Dispatchers.IO) {
                    val editor = prefs.edit()
                        .putLong(WATERMARK_KEY, plan.snapshotMaxSeq)
                        .putInt(LAST_VERSION_KEY, versionCode)
                        .putString(LAST_HASH_KEY, snapshotHash)
                    if (triggerUnchanged) {
                        editor.putBoolean(PENDING_KEY, false)
                    }
                    editor.commit()
                }
                DiaryStore.add("日记自动上报：已发送（$lineCount 行）")
                if (!triggerUnchanged) {
                    // 发送期间又有失败触发：待发保留，防抖后
                    // 只发水位后的新行。
                    scheduleDebounce()
                }
                return DiaryUploadOutcome.Sent(lineCount)
            } catch (e: Exception) {
                // 失败不推进水位：同一批新增行下次原样补发。
                setPending()
                val reason = failureReason(e)
                val delaySec = if (issueCreated) null else retryDelaySec(e)
                if (delaySec != null) {
                    retryAttempt += 1
                    DiaryStore.add(
                        "日记自动上报：发送失败（$reason），${delaySec} 秒后自动重试" +
                            "（第 $retryAttempt/$MAX_RETRY 次）",
                    )
                    scheduleRetry(delaySec, source)
                } else {
                    DiaryStore.add("日记自动上报：发送失败（$reason），已置待发，下次补发")
                }
                return DiaryUploadOutcome.Failed(reason)
            }
        } finally {
            isUploading = false
        }
    }

    private fun failureReason(e: Exception): String {
        val upload = e as? DiaryUploadException
            ?: return "未知错误（${e.javaClass.simpleName}）"
        upload.transportReason?.let { return it }
        return when (upload.status) {
            401 -> "HTTP 401，令牌无效"
            403, 404 -> "HTTP ${upload.status}，仓库不存在或无权访问"
            else -> "HTTP ${upload.status}"
        }
    }

    private fun retryDelaySec(e: Exception): Long? {
        if (retryAttempt >= MAX_RETRY) return null
        val upload = e as? DiaryUploadException ?: return null
        val base = 30L shl retryAttempt
        return when {
            upload.transportReason != null -> base
            upload.status == 429 || upload.status in 500..599 ->
                minOf(maxOf(base, upload.retryAfterSec ?: 0), 900)
            else -> null
        }
    }

    private fun scheduleRetry(delaySec: Long, source: Source) {
        retryJob?.cancel()
        retryJob = scope.launch {
            delay(delaySec * 1000)
            performUpload(source)
        }
    }

    private fun issueTitle(source: Source): String {
        val stamp = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.US).format(Date())
        return "播放日记 $stamp · 绿果 $versionName($versionCode) · Android · ${source.titleLabel}"
    }

    /**
     * 正文头平台标记（与 iOS 日记区分）：平台 / 设备型号 /
     * Android 版本 / flavor 形态（phone/tv）+ 实际 TV 设备判定
     * （UiMode 电视模式 / leanback 特性，同 ui.isTvDevice 口径；
     * data 层不反向依赖 ui 层，故在此就地判定）。
     */
    private fun platformHeader(source: Source, rangeNote: String): String {
        val flavor = BuildConfig.FLAVOR.ifEmpty { "phone" }
        val uiMode = appContext.getSystemService(Context.UI_MODE_SERVICE)
            as? UiModeManager
        val isTvDevice = uiMode?.currentModeType ==
            Configuration.UI_MODE_TYPE_TELEVISION ||
            appContext.packageManager
                .hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        val formFactor = if (isTvDevice) "TV 设备" else "非 TV 设备"
        return "平台：Android\n" +
            "设备：${Build.MODEL}（Android ${Build.VERSION.RELEASE}，" +
            "API ${Build.VERSION.SDK_INT}）\n" +
            "形态：$flavor flavor（$formFactor）\n" +
            "触发来源：${source.logLabel}\n" +
            "上报范围：$rangeNote"
    }

    // MARK: - 连接检测

    /** 最近一次检测记录：状态 + 失败原因 + 时间 + 是否对应当前令牌/仓库。 */
    fun lastConnectionCheck(): Triple<DiaryConnectionState, String, Long>? {
        val raw = prefs.getString(CHECK_STATE_KEY, null) ?: return null
        val (state, reason) = DiaryConnectionState.fromStoredForm(raw) ?: return null
        return Triple(state, reason, prefs.getLong(CHECK_AT_KEY, 0L))
    }

    fun connectionCheckMatches(token: String, repo: String): Boolean {
        val stored = prefs.getString(CHECK_FINGERPRINT_KEY, null) ?: return false
        return stored == fingerprint(token, repo)
    }

    suspend fun validateConnection(): DiaryConnectionState {
        validationJob?.let { it.join() }
        var result = DiaryConnectionState.NETWORK_FAILED
        val job = scope.launch { result = runValidation() }
        validationJob = job
        job.join()
        validationJob = null
        return result
    }

    private suspend fun runValidation(): DiaryConnectionState {
        val state = performValidation()
        val stored = if (state == DiaryConnectionState.NETWORK_FAILED) {
            "networkFailed|" + lastNetworkReason
        } else {
            state.storedForm
        }
        prefs.edit()
            .putString(CHECK_STATE_KEY, stored)
            .putLong(CHECK_AT_KEY, System.currentTimeMillis())
            .putString(
                CHECK_FINGERPRINT_KEY,
                fingerprint(
                    BuiltinDiaryToken.effectiveToken(appContext),
                    settingsProvider().second,
                ),
            )
            .apply()
        if (stored != lastValidationState) {
            lastValidationState = stored
            DiaryStore.add("日记自动上报：连接检测——${connectionLabel(state)}")
        }
        return state
    }

    private var lastNetworkReason: String = "网络错误"

    fun connectionLabel(state: DiaryConnectionState): String =
        if (state == DiaryConnectionState.NETWORK_FAILED) {
            "网络失败（$lastNetworkReason）"
        } else {
            state.label
        }

    private suspend fun performValidation(): DiaryConnectionState {
        val token = BuiltinDiaryToken.effectiveToken(appContext)
        if (token.isEmpty()) return DiaryConnectionState.TOKEN_EMPTY
        val parts = repoParts ?: return DiaryConnectionState.REPO_FORMAT_INVALID
        return try {
            val repoStatus = getStatusCode(
                "https://api.github.com/repos/${parts.first}/${parts.second}",
                token,
            )
            stateForStatus(repoStatus)?.let { return it }
            val issuesStatus = getStatusCode(
                "https://api.github.com/repos/${parts.first}/${parts.second}" +
                    "/issues?per_page=1",
                token,
            )
            stateForStatus(issuesStatus)?.let { return it }
            DiaryConnectionState.CONNECTED
        } catch (e: DiaryUploadException) {
            lastNetworkReason = e.transportReason ?: "网络错误"
            DiaryConnectionState.NETWORK_FAILED
        }
    }

    private fun stateForStatus(status: Int): DiaryConnectionState? = when (status) {
        in 200..299 -> null
        401 -> DiaryConnectionState.INVALID_TOKEN
        403, 404 -> DiaryConnectionState.REPO_INACCESSIBLE
        else -> {
            lastNetworkReason = "HTTP $status"
            DiaryConnectionState.NETWORK_FAILED
        }
    }

    // MARK: - GitHub API

    private suspend fun createIssue(
        parts: Pair<String, String>, token: String,
        title: String, body: String,
    ): Int {
        val object_ = postJson(
            "https://api.github.com/repos/${parts.first}/${parts.second}/issues",
            token,
            JSONObject().put("title", title).put("body", body),
        )
        val number = object_.optInt("number", 0)
        if (number <= 0) throw DiaryUploadException(transportReason = "服务器响应异常")
        return number
    }

    private suspend fun addComment(
        parts: Pair<String, String>, token: String,
        number: Int, body: String,
    ) {
        postJson(
            "https://api.github.com/repos/${parts.first}/${parts.second}" +
                "/issues/$number/comments",
            token,
            JSONObject().put("body", body),
        )
    }

    private suspend fun postJson(
        url: String, token: String, payload: JSONObject,
    ): JSONObject = withContext(Dispatchers.IO) {
        val conn = openConnection(url, token)
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json")
        try {
            conn.outputStream.use {
                it.write(payload.toString().toByteArray(Charsets.UTF_8))
            }
            val status = conn.responseCode
            if (status !in 200..299) {
                throw DiaryUploadException(
                    status = status,
                    retryAfterSec = conn.getHeaderField("Retry-After")
                        ?.toLongOrNull(),
                )
            }
            // 响应只需 issue number，封顶读取防异常大响应
            val text = conn.inputStream.use { input ->
                val buffer = ByteArray(256 * 1024)
                var total = 0
                while (total < buffer.size) {
                    val read = input.read(
                        buffer, total, buffer.size - total,
                    )
                    if (read < 0) break
                    total += read
                }
                String(buffer, 0, total, Charsets.UTF_8)
            }
            runCatching { JSONObject(text) }.getOrElse {
                throw DiaryUploadException(transportReason = "服务器响应异常")
            }
        } catch (e: DiaryUploadException) {
            throw e
        } catch (e: Exception) {
            throw DiaryUploadException(transportReason = networkReason(e))
        } finally {
            conn.disconnect()
        }
    }

    private suspend fun getStatusCode(url: String, token: String): Int =
        withContext(Dispatchers.IO) {
            val conn = openConnection(url, token)
            try {
                conn.responseCode
            } catch (e: Exception) {
                throw DiaryUploadException(transportReason = networkReason(e))
            } finally {
                conn.disconnect()
            }
        }

    private fun openConnection(url: String, token: String): HttpURLConnection {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 30_000
        conn.readTimeout = 30_000
        conn.setRequestProperty("Authorization", "Bearer $token")
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "LvguoVideo/$versionName Android")
        return conn
    }

    private fun networkReason(e: Exception): String = when (e) {
        is UnknownHostException -> "网络错误（无法连接服务器）"
        is SocketTimeoutException -> "网络错误（请求超时）"
        else -> "网络错误"
    }


    // MARK: - 我的设备（378，三端同口径）
    // 复用日记令牌+私有仓：注册表 issue 一条，每台设备
    // 节流上报一条评论（机器标记+人读行），列表按设备
    // 编号去重取最近一次。不取串号/IMEI/位置/账号名，
    // 编号本机随机生成；不心跳，版本变或隔 6 小时才报。
    // 用户已定：设备登记蹭日记开关；内置令牌在场时开关
    // 有效开启、入口隐藏、全自动（diaryAutoEnabled），
    // 无手填令牌也上报/拉取。令牌一律 effectiveToken。
    // 上报字段如实披露见 DEVICE_REPORT_DISCLOSURE，
    // 设置页文案须与之对齐，不得再写「不带设备信息」。
    // 失败一律记日记写明原因，不静默；节流只在成功后
    // 推进，失败本会话退避重试、不被节流锁死。

    // 注册表查找/创建单飞：同进程内上报与拉列表并发时只
    // 一条线找/建注册表，防建出两条致列表分裂（跨设备
    // 同时首建仍可能重复，靠查找时取最小编号收敛）。
    private val deviceIssueMutex = Mutex()
    // 本机上报单飞：并发触发只发一条，防节流时间未落盘
    // 前两条线都通过节流检查重复评论。
    private val deviceReportMutex = Mutex()

    val selfDeviceId: String
        get() {
            var id = prefs.getString(DEVICE_ID_KEY, "") ?: ""
            if (id.isEmpty()) {
                id = UUID.randomUUID().toString()
                prefs.edit().putString(DEVICE_ID_KEY, id)
                    .putLong(
                        DEVICE_FIRST_KEY,
                        System.currentTimeMillis(),
                    ).apply()
            }
            return id
        }

    private fun deviceForm(): String {
        val uiMode = (appContext.getSystemService(
            Context.UI_MODE_SERVICE,
        ) as? UiModeManager)?.currentModeType
        if (uiMode == Configuration.UI_MODE_TYPE_TELEVISION) {
            return "tv"
        }
        val sw = appContext.resources.configuration
            .smallestScreenWidthDp
        return if (sw >= 600) "pad" else "phone"
    }

    private fun deviceModel(): String =
        listOf(Build.MANUFACTURER, Build.MODEL)
            .filter { it.isNotBlank() }
            .joinToString(" ").trim()
            .ifEmpty { "Android 设备" }

    // 设备跳过原因每进程只记一条，防每次启动刷屏；
    // 原因变了（签名不同）再记。
    private var lastDeviceSkipSignature = ""

    private fun logDeviceSkip(blockers: List<String>) {
        val signature = blockers.joinToString(",")
        if (signature == lastDeviceSkipSignature) return
        lastDeviceSkipSignature = signature
        DiaryStore.add(
            "我的设备：跳过上报（${blockers.joinToString("、")}）",
        )
    }

    /**
     * 启动节流上报本机（后台调用）。令牌走 effectiveToken：
     * 无手填、只有内置令牌也照常上报。被开关/令牌/仓库
     * 拦下记日记写明原因，不静默。节流（同版本 6 小时）
     * 只认成功记录且绑仓库：换仓库不被旧节流锁死；
     * 失败不推进节流，瞬时失败本会话退避重试至多 3 次，
     * 配置类错误（401/403/404）不重试、下次启动再报。
     * [force] 供 loadDevices 发现列表无本机时绕过节流补报。
     */
    suspend fun reportDevice(
        modulesText: String,
        force: Boolean = false,
        attempt: Int = 0,
    ) {
        val blockers = sendBlockers()
        if (blockers.isNotEmpty()) {
            logDeviceSkip(blockers)
            return
        }
        lastDeviceSkipSignature = ""
        if (modulesText.isNotEmpty()) {
            // 存最近一次模块行：列表无本机补报时复用，
            // 不报空模块行覆盖已有登记。
            prefs.edit()
                .putString(DEVICE_MODULES_KEY, modulesText)
                .apply()
        }
        if (!force) {
            val now = System.currentTimeMillis()
            val lastAt = prefs.getLong(DEVICE_REPORT_AT_KEY, 0L)
            val lastVer = prefs.getInt(DEVICE_REPORT_VER_KEY, 0)
            val lastRepo = prefs.getString(DEVICE_REPORT_REPO_KEY, "")
            val repo = settingsProvider().second.trim()
            if (lastVer == versionCode &&
                lastRepo == repo &&
                now - lastAt < 6 * 60 * 60 * 1000L
            ) {
                return
            }
            // 单飞：已有上报在跑直接跳过（失败不推进节流，
            // 那条线失败会自己重试/下次触发再报）。
            if (!deviceReportMutex.tryLock()) return
        } else {
            // 补报要等正在跑的上报完，不能 tryLock 跳过后
            // 列表重拉仍无本机。
            deviceReportMutex.lock()
        }
        try {
            val parts = repoParts
            val token = BuiltinDiaryToken.effectiveToken(appContext)
            if (parts == null || token.isEmpty()) {
                // sendBlockers 已查过，走到这里多半是设置
                // 刚被改；如实记，不静默。
                logDeviceSkip(
                    listOf(
                        if (parts == null) "仓库格式不对" else "令牌为空",
                    ),
                )
                return
            }
            val now = System.currentTimeMillis()
            val first = prefs.getLong(DEVICE_FIRST_KEY, now)
                .takeIf { it > 0 } ?: now
            val info = JSONObject()
                .put("id", selfDeviceId)
                .put("alias", deviceModel())
                .put("form", deviceForm())
                .put("model", deviceModel())
                .put("os", "Android ${Build.VERSION.RELEASE}")
                .put("versionName", versionName)
                .put("versionCode", versionCode)
                .put("modules", modulesText)
                .put("firstSeen", first)
                .put("lastSeen", now)
            withDeviceIssue(parts, token) { number ->
                addComment(
                    parts, token, number,
                    "<!--lvguo-device:$info-->\n" +
                        "${deviceModel()} · ${deviceForm()} · " +
                        "绿果 $versionName($versionCode)",
                )
            }
            // 空模块行（列表补报时模块还没就绪）不写节流：
            // 启动线模块就绪后的真上报不被锁 6 小时。
            if (modulesText.isNotEmpty()) {
                prefs.edit()
                    .putLong(DEVICE_REPORT_AT_KEY, now)
                    .putInt(DEVICE_REPORT_VER_KEY, versionCode)
                    .putString(
                        DEVICE_REPORT_REPO_KEY,
                        settingsProvider().second.trim(),
                    )
                    .apply()
            }
            DiaryStore.add("我的设备：本机已上报（$versionName/$versionCode）")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val reason = failureReason(e)
            val upload = e as? DiaryUploadException
            val transient = upload != null &&
                (upload.transportReason != null ||
                    upload.status == 429 ||
                    upload.status in 500..599)
            if (transient && attempt < DEVICE_MAX_RETRY) {
                val delaySec = 60L shl attempt
                DiaryStore.add(
                    "我的设备：上报失败（$reason），" +
                        "${delaySec} 秒后重试（第 ${attempt + 1}/" +
                        "$DEVICE_MAX_RETRY 次）",
                )
                scope.launch {
                    delay(delaySec * 1000)
                    reportDevice(modulesText, force, attempt + 1)
                }
            } else {
                DiaryStore.add(
                    "我的设备：上报失败（$reason），" +
                        "未记节流，下次启动/打开设备页再报",
                )
            }
        } finally {
            deviceReportMutex.unlock()
        }
    }

    /**
     * 拉全部设备（按编号去重、最近在线在前）。令牌走
     * effectiveToken，无手填、只有内置令牌也能拉；拉取
     * 不看日记开关（看列表不该被开关卡，内置时本就全
     * 自动）。失败记日记写明原因，并把原因带进异常给页面展示。
     * 列表里没有本机（首装还没上报/注册表被删/节流误锁）
     * 时当场绕过节流补报一次再重拉，本机当次就显示，
     * 不等下次启动；补报仍失败则返回已拉到的列表，
     * 原因已记日记。
     */
    suspend fun loadDevices(): List<DeviceInfo> {
        val parts = repoParts
        val token = BuiltinDiaryToken.effectiveToken(appContext)
        if (parts == null || token.isEmpty()) {
            val reason = if (parts == null) {
                "仓库格式不对"
            } else {
                "令牌为空（无手动令牌且无内置令牌）"
            }
            DiaryStore.add("我的设备：拉取失败（$reason）")
            throw DiaryUploadException(transportReason = reason)
        }
        try {
            var devices = pullDevices(parts, token)
            val blockers = sendBlockers()
            if (devices.none { it.isSelf } &&
                blockers.isNotEmpty()
            ) {
                // 能拉不能报（如手动令牌但开关关）：本机
                // 不在列表的原因如实记，不装作没这回事。
                logDeviceSkip(blockers)
            }
            if (devices.none { it.isSelf } &&
                blockers.isEmpty()
            ) {
                DiaryStore.add("我的设备：列表无本机，立即补报后重拉")
                reportDevice(
                    prefs.getString(DEVICE_MODULES_KEY, "") ?: "",
                    force = true,
                )
                devices = pullDevices(parts, token)
                if (devices.none { it.isSelf }) {
                    DiaryStore.add(
                        "我的设备：补报后列表仍无本机" +
                            "（上报失败原因见上，或注册表索引延迟，稍后刷新）",
                    )
                }
            }
            return devices
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val reason = failureReason(e)
            DiaryStore.add("我的设备：拉取失败（$reason）")
            // 页面只展示 message：把如实原因带进异常，
            // 不只剩一个 HTTP 码；status 保留供上层判断。
            throw DiaryUploadException(
                status = (e as? DiaryUploadException)?.status ?: 0,
                transportReason = reason,
            )
        }
    }

    private suspend fun pullDevices(
        parts: Pair<String, String>,
        token: String,
    ): List<DeviceInfo> =
        withDeviceIssue(parts, token) { number ->
            val byId = LinkedHashMap<String, DeviceInfo>()
            // 接口 per_page 上限 100，只能靠翻页：最新在前
            // 翻 20 页共 2000 条（旧版 5 页/500 条，评论涨
            // 满后久未上线的旧设备会被挤出列表消失）。每台
            // 至多 6 小时/版本变才报一条，2000 条足够覆盖
            // 常见装机数下数十天的登记；再往上每开一次列表
            // 就多打请求耗配额、拖慢加载，不无上限翻。残留：
            // 最近一次登记落在 2000 条之外的设备仍会缺席，
            // 它下次上报即回到列表。
            var page = 1
            while (page <= 20) {
                val arr = getJsonArray(
                    "https://api.github.com/repos/" +
                        "${parts.first}/${parts.second}" +
                        "/issues/$number/comments" +
                        "?per_page=100&page=$page" +
                        "&sort=created&direction=desc",
                    token,
                )
                for (i in 0 until arr.length()) {
                    val body = arr.optJSONObject(i)
                        ?.optString("body") ?: continue
                    val info = parseDeviceMarker(body) ?: continue
                    val old = byId[info.id]
                    // 最新在前：同 lastSeen 先到的是后登记的，
                    // 不被更旧的同刻记录覆盖。
                    if (old == null || info.lastSeen > old.lastSeen) {
                        byId[info.id] = info
                    }
                }
                if (arr.length() < 100) break
                page++
            }
            byId.values.sortedByDescending { it.lastSeen }
        }

    private fun parseDeviceMarker(body: String): DeviceInfo? {
        val start = body.indexOf("<!--lvguo-device:")
        if (start < 0) return null
        val jsonStart = start + "<!--lvguo-device:".length
        val end = body.indexOf("-->", jsonStart)
        if (end < 0) return null
        val obj = runCatching {
            JSONObject(body.substring(jsonStart, end))
        }.getOrNull() ?: return null
        val id = obj.optString("id")
        if (id.isEmpty()) return null
        return DeviceInfo(
            id = id,
            alias = obj.optString("alias"),
            form = obj.optString("form"),
            model = obj.optString("model"),
            os = obj.optString("os"),
            versionName = obj.optString("versionName"),
            versionCode = obj.optInt("versionCode"),
            modules = obj.optString("modules"),
            firstSeen = obj.optLong("firstSeen"),
            lastSeen = obj.optLong("lastSeen"),
            isSelf = id == selfDeviceId,
        )
    }

    /**
     * 在注册表 issue 上执行 [block]；缓存的 issue 号已失效
     * （被删/仓库换了导致 404）时清缓存、重新查找或重建后
     * 只重试一次，防旧缓存永久卡死登记与列表。重找仍是同
     * 一号（多半是无权访问而非失效）则不重试、原样抛错，
     * 免得重复发评论。
     */
    private suspend fun <T> withDeviceIssue(
        parts: Pair<String, String>, token: String,
        block: suspend (Int) -> T,
    ): T {
        val number = ensureDeviceIssue(parts, token)
        try {
            return block(number)
        } catch (e: DiaryUploadException) {
            if (e.status != 404) throw e
            clearDeviceIssueCache(parts)
            val retry = ensureDeviceIssue(parts, token)
            if (retry == number) throw e
            return block(retry)
        }
    }

    // 缓存绑仓库存「owner/repo#号」：换上报仓库后旧号绝不
    // 误用到新仓（旧版裸号缓存一律忽略，首次重新查找）。
    private fun cachedDeviceIssue(
        parts: Pair<String, String>,
    ): Int {
        val raw = prefs.getString(DEVICE_ISSUE_KEY, null)
            ?: return 0
        val prefix = "${parts.first}/${parts.second}#"
        if (!raw.startsWith(prefix)) return 0
        return raw.removePrefix(prefix).toIntOrNull()
            ?.takeIf { it > 0 } ?: 0
    }

    private fun cacheDeviceIssue(
        parts: Pair<String, String>, number: Int,
    ) {
        prefs.edit().putString(
            DEVICE_ISSUE_KEY,
            "${parts.first}/${parts.second}#$number",
        ).apply()
    }

    private fun clearDeviceIssueCache(
        parts: Pair<String, String>,
    ) {
        val raw = prefs.getString(DEVICE_ISSUE_KEY, null)
        if (raw != null &&
            raw.startsWith("${parts.first}/${parts.second}#")
        ) {
            prefs.edit().remove(DEVICE_ISSUE_KEY).apply()
        }
    }

    private suspend fun ensureDeviceIssue(
        parts: Pair<String, String>, token: String,
    ): Int = deviceIssueMutex.withLock {
        val cached = cachedDeviceIssue(parts)
        if (cached > 0) return@withLock cached
        findDeviceIssue(parts, token)?.let { found ->
            cacheDeviceIssue(parts, found)
            return@withLock found
        }
        val number = createIssue(
            parts, token, DEVICE_ISSUE_TITLE,
            "绿果各端设备注册表：每台装机节流上报一条，" +
                "app 内「我的设备」按编号去重展示。\n\n" +
                DEVICE_REPORT_DISCLOSURE,
        )
        cacheDeviceIssue(parts, number)
        number
    }

    /**
     * 找已有注册表：先标题搜索（日记 issue 再多也不怕被
     * 挤出第一页），搜索无果/失败再按创建时间正序翻列表
     * 兜底（搜索索引对新建 issue 有延迟，列表接口即时；
     * 注册表通常建得早，正序先撞见）。多条重复注册表时
     * 取最小编号，各设备收敛到同一条。都找不到返回 null，
     * 由调用方创建。
     */
    private suspend fun findDeviceIssue(
        parts: Pair<String, String>, token: String,
    ): Int? {
        val query = URLEncoder.encode(
            "repo:${parts.first}/${parts.second} " +
                "in:title \"$DEVICE_ISSUE_MARKER\"",
            "UTF-8",
        )
        val searched = runCatching {
            getJsonObject(
                "https://api.github.com/search/issues" +
                    "?q=$query&per_page=100",
                token,
            ).optJSONArray("items")
        }.getOrNull()
        if (searched != null) {
            var best = 0
            for (i in 0 until searched.length()) {
                val issue = searched.optJSONObject(i) ?: continue
                if (issue.has("pull_request")) continue
                if (!issue.optString("title")
                        .startsWith(DEVICE_ISSUE_TITLE)
                ) {
                    continue
                }
                val number = issue.optInt("number")
                if (number > 0 && (best == 0 || number < best)) {
                    best = number
                }
            }
            if (best > 0) return best
        }
        // 兜底翻页：per_page 上限 100，翻 10 页共 1000 条；
        // 搜索已覆盖更深的情况，这里只补索引延迟窗口。
        var page = 1
        while (page <= 10) {
            val issues = getJsonArray(
                "https://api.github.com/repos/" +
                    "${parts.first}/${parts.second}" +
                    "/issues?state=all&per_page=100&page=$page" +
                    "&sort=created&direction=asc",
                token,
            )
            for (i in 0 until issues.length()) {
                val issue = issues.optJSONObject(i) ?: continue
                if (issue.has("pull_request")) continue
                if (issue.optString("title")
                        .startsWith(DEVICE_ISSUE_TITLE)
                ) {
                    val number = issue.optInt("number")
                    if (number > 0) return number
                }
            }
            if (issues.length() < 100) break
            page++
        }
        return null
    }

    private suspend fun getJsonArray(
        url: String, token: String,
    ): JSONArray =
        runCatching { JSONArray(getJsonText(url, token)) }
            .getOrElse { e ->
                if (e is DiaryUploadException) throw e
                throw DiaryUploadException(
                    transportReason = "服务器响应异常",
                )
            }

    private suspend fun getJsonObject(
        url: String, token: String,
    ): JSONObject =
        runCatching { JSONObject(getJsonText(url, token)) }
            .getOrElse { e ->
                if (e is DiaryUploadException) throw e
                throw DiaryUploadException(
                    transportReason = "服务器响应异常",
                )
            }

    private suspend fun getJsonText(
        url: String, token: String,
    ): String = withContext(Dispatchers.IO) {
        val conn = openConnection(url, token)
        try {
            val status = conn.responseCode
            if (status !in 200..299) {
                throw DiaryUploadException(status = status)
            }
            conn.inputStream.bufferedReader().use { it.readText() }
        } catch (e: DiaryUploadException) {
            throw e
        } catch (e: Exception) {
            throw DiaryUploadException(
                transportReason = networkReason(e),
            )
        } finally {
            conn.disconnect()
        }
    }

    companion object {
        private const val PREFS = "diary-upload"
        private const val PENDING_KEY = "diaryUploadPendingV1"
        private const val LAST_HASH_KEY = "diaryUploadLastHashV1"
        private const val WATERMARK_KEY = "diaryUploadWatermarkSeqV1"
        private const val NO_WATERMARK = -1L
        private const val LAST_VERSION_KEY = "diaryUploadLastVersionV1"
        private const val CHECK_STATE_KEY = "diaryUploadCheckStateV1"
        private const val CHECK_AT_KEY = "diaryUploadCheckAtV1"
        private const val CHECK_FINGERPRINT_KEY = "diaryUploadCheckFingerprintV1"
        private const val DEVICE_ID_KEY = "deviceRegistryIdV1"
        private const val DEVICE_FIRST_KEY = "deviceRegistryFirstV1"
        private const val DEVICE_REPORT_AT_KEY = "deviceRegistryReportAtV1"
        private const val DEVICE_REPORT_VER_KEY = "deviceRegistryReportVerV1"
        // 节流绑仓库：换上报仓库后旧成功记录不锁新仓登记。
        private const val DEVICE_REPORT_REPO_KEY = "deviceRegistryReportRepoV1"
        // 最近一次非空模块行，列表无本机补报时复用。
        private const val DEVICE_MODULES_KEY = "deviceRegistryModulesV1"
        private const val DEVICE_MAX_RETRY = 3
        // V2 存「owner/repo#号」绑仓库；V1 裸号不读。
        private const val DEVICE_ISSUE_KEY = "deviceRegistryIssueV2"
        private const val DEVICE_ISSUE_TITLE = "[设备注册表] 绿果各端设备"
        private const val DEVICE_ISSUE_MARKER = "设备注册表"

        /**
         * 设备上报如实披露（设置页与注册表 issue 正文共用
         * 同一份文案，防两处口径漂移）：开启日记自动上报
         * 后设备登记随之开启这点必须明说，不得写「不带
         * 设备信息」。
         */
        const val DEVICE_REPORT_DISCLOSURE =
            "绿果内置受限上报令牌（仅限日记仓库，可单独吊销）" +
                "会自动上报播放日记，并把本机设备信息节流上报到" +
                "同一仓库的「设备注册表」（版本变化或间隔 6 小时" +
                "才报一条）：本机随机生成的设备编号、设备别名/机型、" +
                "端（手机/平板/电视）、系统版本、绿果版本、" +
                "已装模块与版本、首次/最近在线时间；" +
                "不取串号、IMEI、位置与账号名。" +
                "手动填写令牌时优先用手动令牌（加密存本机）；" +
                "无内置也无手动令牌时不发送。"
        private const val CHUNK_LIMIT = 60_000
        private const val MAX_RETRY = 4

        /** FNV-1a 64 位哈希（与 iOS 同口径，只比对变没变）。 */
        fun fnvHash(text: String): String {
            var hash = 0xcbf29ce484222325uL
            for (byte in text.toByteArray(Charsets.UTF_8)) {
                hash = hash xor (byte.toInt() and 0xFF).toULong()
                hash *= 0x100000001b3uL
            }
            return hash.toString(16)
        }

        fun fingerprint(token: String, repo: String): String =
            fnvHash(token + "\n" + repo.trim())

        /** 按行切分正文为 ≤60000 字的片（单行超限硬切），顺序与原文一致。 */
        fun chunkText(text: String): List<String> {
            if (text.isEmpty()) return emptyList()
            val chunks = ArrayList<String>()
            var currentLines = ArrayList<String>()
            var currentCount = 0
            fun flush() {
                if (currentLines.isEmpty()) return
                val joined = currentLines.joinToString("\n")
                if (joined.isNotEmpty()) chunks.add(joined)
                currentLines = ArrayList()
                currentCount = 0
            }
            for (piece in text.split("\n")) {
                if (piece.length > CHUNK_LIMIT) {
                    flush()
                    var start = 0
                    while (piece.length - start > CHUNK_LIMIT) {
                        chunks.add(piece.substring(start, start + CHUNK_LIMIT))
                        start += CHUNK_LIMIT
                    }
                    val rest = piece.substring(start)
                    currentLines = arrayListOf(rest)
                    currentCount = rest.length
                    continue
                }
                val added = if (currentLines.isEmpty()) piece.length
                else piece.length + 1
                if (currentCount + added > CHUNK_LIMIT) {
                    flush()
                    currentLines = arrayListOf(piece)
                    currentCount = piece.length
                } else {
                    currentLines.add(piece)
                    currentCount += added
                }
            }
            flush()
            return chunks
        }
    }
}
