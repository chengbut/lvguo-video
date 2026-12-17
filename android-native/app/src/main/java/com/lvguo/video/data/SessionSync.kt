package com.lvguo.video.data

import org.json.JSONArray
import org.json.JSONObject
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 三端会话同步宿主准备层（通用接口，不含任何源专属
 * 逻辑）：源契约负责导出/导入会话（export/import 的
 * 字段与判定在源里），宿主只做加密信封、上传/拉取
 * 传输接口、退出/过期墓碑合并。契约与服务端端点未
 * 定版前传输层报不可用，零请求、不假同步。
 *
 * 防风控口径：
 * - cookie 只存在于内存载荷与 AES-GCM 密文里，绝不
 *   进日记/日志/toString，日志只记模块/槽位/状态/条数；
 * - 固定身份不轮换：UA 随载荷原样同步，导入端沿用
 *   同一 UA，不另造终端身份；
 * - 已登录不重复导入：合并按 updatedAt 新者胜，等旧
 *   记录直接跳过，不反复导入踢掉现会话；
 * - 退出/过期是墓碑记录同步到各端清会话，不靠探活；
 * - 真成功才算：导入回调回 true 才推进本地水位，
 *   失败不标记已同步。
 */

enum class SessionSyncState {
    ACTIVE,
    LOGGED_OUT,
    EXPIRED,
}

/**
 * 会话明文载荷（仅内存）：cookie/UA/域/过期时间。
 * toString 永远打码，防误入日志。
 */
class SessionSyncPayload(
    val cookie: String,
    val userAgent: String = "",
    val cookieDomains: List<String> = emptyList(),
    val exportedAt: Long = 0L,
    val expiresAt: Long = 0L,
) {
    fun isValid(nowMs: Long): Boolean =
        cookie.isNotEmpty() && cookie.length <= MAX_COOKIE &&
            (expiresAt <= 0L || expiresAt > nowMs)

    fun toJSON(): JSONObject = JSONObject()
        .put("cookie", cookie)
        .put("userAgent", userAgent)
        .put("cookieDomains", JSONArray(cookieDomains))
        .put("exportedAt", exportedAt)
        .put("expiresAt", expiresAt)

    override fun toString(): String =
        "SessionSyncPayload(cookie=<redacted:" +
            cookie.length + ">, domains=" +
            cookieDomains.size + ", expiresAt=" + expiresAt + ")"

    companion object {
        const val MAX_COOKIE = 64 * 1024

        fun fromJSON(dict: JSONObject): SessionSyncPayload? {
            val cookie = dict.optString("cookie")
            if (cookie.isEmpty() || cookie.length > MAX_COOKIE) {
                return null
            }
            val domains = ArrayList<String>()
            val arr = dict.optJSONArray("cookieDomains")
            if (arr != null) {
                for (i in 0 until minOf(arr.length(), 32)) {
                    val d = arr.optString(i).trim()
                    if (d.isNotEmpty() && d.length <= 128) {
                        domains.add(d)
                    }
                }
            }
            return SessionSyncPayload(
                cookie = cookie,
                userAgent = dict.optString("userAgent")
                    .take(512),
                cookieDomains = domains,
                exportedAt = dict.optLong("exportedAt"),
                expiresAt = dict.optLong("expiresAt"),
            )
        }
    }
}

/**
 * 同步信封（可上传/落盘）：只有密文与元数据。
 * LOGGED_OUT/EXPIRED 为墓碑，密文必须为空。
 */
data class SessionSyncEnvelope(
    val moduleId: String,
    val accountId: String = "",
    val state: SessionSyncState = SessionSyncState.ACTIVE,
    val updatedAt: Long = 0L,
    val expiresAt: Long = 0L,
    val ivB64: String = "",
    val ciphertextB64: String = "",
) {
    val key: String get() = "$moduleId:$accountId"
    val isTombstone: Boolean
        get() = state != SessionSyncState.ACTIVE

    fun isValid(): Boolean {
        if (moduleId.isEmpty() || moduleId.length > 64 ||
            accountId.length > 64 || updatedAt <= 0L
        ) {
            return false
        }
        return if (isTombstone) {
            ciphertextB64.isEmpty() && ivB64.isEmpty()
        } else {
            ivB64.isNotEmpty() && ciphertextB64.isNotEmpty() &&
                ciphertextB64.length <= MAX_CIPHERTEXT_B64
        }
    }

    fun toJSON(): JSONObject = JSONObject()
        .put("moduleId", moduleId)
        .put("accountId", accountId)
        .put("state", state.name)
        .put("updatedAt", updatedAt)
        .put("expiresAt", expiresAt)
        .put("iv", ivB64)
        .put("ciphertext", ciphertextB64)

    override fun toString(): String =
        "SessionSyncEnvelope($key, $state, " +
            "updatedAt=$updatedAt, cipher=<" +
            ciphertextB64.length + ">)"

    companion object {
        const val MAX_CIPHERTEXT_B64 = 128 * 1024

        fun fromJSON(dict: JSONObject): SessionSyncEnvelope? {
            val state = runCatching {
                SessionSyncState.valueOf(
                    dict.optString("state"),
                )
            }.getOrNull() ?: return null
            val env = SessionSyncEnvelope(
                moduleId = dict.optString("moduleId"),
                accountId = dict.optString("accountId"),
                state = state,
                updatedAt = dict.optLong("updatedAt"),
                expiresAt = dict.optLong("expiresAt"),
                ivB64 = dict.optString("iv"),
                ciphertextB64 = dict.optString("ciphertext"),
            )
            return env.takeIf { it.isValid() }
        }

        fun tombstone(
            moduleId: String,
            accountId: String,
            state: SessionSyncState,
            updatedAt: Long,
        ): SessionSyncEnvelope {
            require(state != SessionSyncState.ACTIVE)
            return SessionSyncEnvelope(
                moduleId = moduleId,
                accountId = accountId,
                state = state,
                updatedAt = updatedAt,
            )
        }
    }
}

/**
 * AES-256-GCM 信封加密。密钥为绿果账号级密钥（跨端
 * 同一把，由账号契约下发/派生后经 KeyProvider 提供），
 * 不用设备绑定密钥（换端解不开）。AAD 绑模块+槽位，
 * 密文挪到别的槽位解不开。
 */
object SessionSyncCrypto {
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128
    private val random = SecureRandom()

    private fun aad(moduleId: String, accountId: String) =
        "lvguo-session|$moduleId|$accountId"
            .toByteArray(Charsets.UTF_8)

    private fun keySpec(key: ByteArray): SecretKeySpec {
        require(key.size == 32) { "session key must be 32B" }
        return SecretKeySpec(key, "AES")
    }

    fun encrypt(
        key: ByteArray,
        moduleId: String,
        accountId: String,
        payload: SessionSyncPayload,
        updatedAt: Long,
    ): SessionSyncEnvelope {
        val iv = ByteArray(IV_BYTES).also { random.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.ENCRYPT_MODE, keySpec(key),
            GCMParameterSpec(TAG_BITS, iv),
        )
        cipher.updateAAD(aad(moduleId, accountId))
        val plain = payload.toJSON().toString()
            .toByteArray(Charsets.UTF_8)
        val sealed = cipher.doFinal(plain)
        return SessionSyncEnvelope(
            moduleId = moduleId,
            accountId = accountId,
            state = SessionSyncState.ACTIVE,
            updatedAt = updatedAt,
            expiresAt = payload.expiresAt,
            ivB64 = Base64.getEncoder().encodeToString(iv),
            ciphertextB64 = Base64.getEncoder()
                .encodeToString(sealed),
        )
    }

    /** 解密失败/载荷无效回 null，不抛、不记内容。 */
    fun decrypt(
        key: ByteArray,
        envelope: SessionSyncEnvelope,
    ): SessionSyncPayload? = runCatching {
        if (envelope.isTombstone) return null
        val iv = Base64.getDecoder().decode(envelope.ivB64)
        val sealed = Base64.getDecoder()
            .decode(envelope.ciphertextB64)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE, keySpec(key),
            GCMParameterSpec(TAG_BITS, iv),
        )
        cipher.updateAAD(
            aad(envelope.moduleId, envelope.accountId),
        )
        val plain = cipher.doFinal(sealed)
        SessionSyncPayload.fromJSON(
            JSONObject(String(plain, Charsets.UTF_8)),
        )
    }.getOrNull()
}

/** 账号级密钥来源（契约未定版前回 null=未就绪）。 */
fun interface SessionSyncKeyProvider {
    fun accountKey(): ByteArray?
}

/**
 * 传输接口（服务端端点定版后实现）：只传信封密文。
 * 阻塞调用，调用方放 IO 线程。失败回 Result.failure，
 * 不许假成功。
 */
interface SessionSyncTransport {
    fun push(
        envelopes: List<SessionSyncEnvelope>,
    ): Result<Int>

    fun pull(sinceMs: Long): Result<List<SessionSyncEnvelope>>
}

/** 端点未定版占位：零请求、明说不可用，不假同步。 */
object PendingSessionSyncTransport : SessionSyncTransport {
    override fun push(
        envelopes: List<SessionSyncEnvelope>,
    ): Result<Int> = Result.failure(
        IllegalStateException("会话同步服务未就绪"),
    )

    override fun pull(
        sinceMs: Long,
    ): Result<List<SessionSyncEnvelope>> = Result.failure(
        IllegalStateException("会话同步服务未就绪"),
    )
}

/**
 * 通用协调器：源侧回调负责导出/导入/清会话（源契约
 * 判定真成功），宿主负责加密、墓碑、合并水位。
 * localUpdatedAt 由调用方持久化（key=module:account），
 * 导入/清会话成功后才推进。
 */
class SessionSyncCoordinator(
    private val keyProvider: SessionSyncKeyProvider,
    private val transport: SessionSyncTransport,
    private val exportSession: (
        moduleId: String, accountId: String,
    ) -> SessionSyncPayload?,
    private val importSession: (
        moduleId: String, accountId: String,
        payload: SessionSyncPayload,
    ) -> Boolean,
    private val clearSession: (
        moduleId: String, accountId: String,
        state: SessionSyncState,
    ) -> Boolean,
) {
    /** 登录真成功后调用：导出→加密→上传。 */
    fun uploadActive(
        moduleId: String,
        accountId: String,
        nowMs: Long = System.currentTimeMillis(),
    ): Result<Int> {
        val key = keyProvider.accountKey()
            ?: return unavailable("无账号密钥")
        val payload = exportSession(moduleId, accountId)
            ?: return unavailable("源未导出会话")
        if (!payload.isValid(nowMs)) {
            // 已过期会话不上传冒充有效，改推过期墓碑
            return pushTombstone(
                moduleId, accountId,
                SessionSyncState.EXPIRED, nowMs,
            )
        }
        val envelope = SessionSyncCrypto.encrypt(
            key, moduleId, accountId, payload, nowMs,
        )
        val result = transport.push(listOf(envelope))
        DiaryStore.add(
            "会话同步上传：$moduleId/$accountId " +
                if (result.isSuccess) "成功" else "失败",
        )
        return result
    }

    /** 退出/过期同步：墓碑无密文，各端收到清会话。 */
    fun pushTombstone(
        moduleId: String,
        accountId: String,
        state: SessionSyncState,
        nowMs: Long = System.currentTimeMillis(),
    ): Result<Int> {
        val envelope = SessionSyncEnvelope.tombstone(
            moduleId, accountId, state, nowMs,
        )
        val result = transport.push(listOf(envelope))
        DiaryStore.add(
            "会话同步墓碑：$moduleId/$accountId $state " +
                if (result.isSuccess) "成功" else "失败",
        )
        return result
    }

    /**
     * 拉取导入：每槽位只认比本地水位新的记录；墓碑清
     * 会话，活跃记录解密后交源导入，源回 true 才推进
     * 水位。返回推进后的水位表（调用方持久化）。
     */
    fun pullAndImport(
        sinceMs: Long,
        localUpdatedAt: Map<String, Long>,
        nowMs: Long = System.currentTimeMillis(),
    ): Result<Map<String, Long>> {
        val key = keyProvider.accountKey()
            ?: return Result.failure(
                IllegalStateException("无账号密钥"),
            )
        val remote = transport.pull(sinceMs)
            .getOrElse { return Result.failure(it) }
        val merged = HashMap(localUpdatedAt)
        // 同槽位多条只留最新，防旧记录盖新墓碑
        val latest = HashMap<String, SessionSyncEnvelope>()
        for (env in remote) {
            if (!env.isValid()) continue
            val old = latest[env.key]
            if (old == null || env.updatedAt > old.updatedAt) {
                latest[env.key] = env
            }
        }
        var applied = 0
        for (env in latest.values) {
            if (env.updatedAt <= (merged[env.key] ?: 0L)) {
                continue
            }
            val ok = if (env.isTombstone) {
                clearSession(
                    env.moduleId, env.accountId, env.state,
                )
            } else {
                val payload = SessionSyncCrypto
                    .decrypt(key, env)
                when {
                    payload == null -> false
                    !payload.isValid(nowMs) -> clearSession(
                        env.moduleId, env.accountId,
                        SessionSyncState.EXPIRED,
                    )
                    else -> importSession(
                        env.moduleId, env.accountId, payload,
                    )
                }
            }
            if (ok) {
                merged[env.key] = env.updatedAt
                applied++
            }
        }
        DiaryStore.add(
            "会话同步拉取：远端${remote.size}条 " +
                "应用${applied}条",
        )
        return Result.success(merged)
    }

    private fun unavailable(reason: String): Result<Int> {
        DiaryStore.add("会话同步未上传：$reason")
        return Result.failure(IllegalStateException(reason))
    }
}
