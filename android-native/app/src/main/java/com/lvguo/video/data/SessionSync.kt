package com.lvguo.video.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 三端会话同步宿主通用层（源契约 1.1.0，
 * HOST-SESSION-SYNC.md）：业务规则全在源里——登录证据、
 * 冲突裁决、墓碑、身份采纳宿主一概不判。宿主只提供：
 * 1) 加密存取：独立随机同步密钥 AES-256-GCM，密钥
 *    不进源、不进服务端明文；
 * 2) 同步通道：跟着绿果账号推/拉不透明密文信封；
 * 3) 注入 cookie：import 采纳后由调用方注入 WebView。
 * 跨端同密钥走服务端密钥信封 /session-key（iOS
 * 168 同格式，用户拍板）：绿果密码登录/注册时密码
 * 只在本机 PBKDF2-HMAC-SHA256（60 万轮、随机盐）
 * 派生包裹密钥，把同步密钥 AES-256-GCM 加密存服
 * 务端，密码与同步密钥明文都不上送；其他端登录
 * 同一绿果账号拉信封本地解包即同密钥。信封未对
 * 齐（旧版升级后还没密码重新登录/配对登录无密码）
 * 时不推送，防本机异钥密文覆盖三端好会话，拉取
 * 不受影响。管理员重置密码后旧信封解不开：本机
 * 还有密钥就用新密码重新包裹同一把（会话密文继
 * 续可用），没有才生成新密钥覆盖、旧会话密文作
 * 废需重新登录爱优腾。
 * cookie 只在内存与密文里，绝不进日志/日记/toString。
 */

/**
 * 独立随机同步密钥：生成后 KeyStore 加密存 prefs。
 * 按绿果账号分槽（对齐 iOS Keychain
 * sync-key-v1:<username>，换账号不串钥）；无账号
 * 时不读不写任何槽（旧单槽不再当无主兜底）。旧
 * 单槽存量密钥只许被一个账号认领迁移：认领成功
 * 即删旧单槽并记 owner，别的账号再读不到；信封
 * 指纹已证明属于其他账号的旧单槽拒绝认领。
 */
class SessionSyncKeyStore(
    context: Context,
    private val account: String = "",
) {
    private val appContext = context.applicationContext
    private val prefs = appContext
        .getSharedPreferences("lvguo-session-sync", Context.MODE_PRIVATE)

    private val ivKey: String
        get() = if (account.isEmpty()) "kiv" else "kiv:$account"
    private val cipherKey: String
        get() = if (account.isEmpty()) {
            "kcipher"
        } else {
            "kcipher:$account"
        }

    private fun wrapKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore")
            .apply { load(null) }
        (ks.getEntry(WRAP_ALIAS, null) as? KeyStore.SecretKeyEntry)
            ?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore",
        )
        gen.init(
            KeyGenParameterSpec.Builder(
                WRAP_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or
                    KeyProperties.PURPOSE_DECRYPT,
            ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(
                    KeyProperties.ENCRYPTION_PADDING_NONE,
                ).build(),
        )
        return gen.generateKey()
    }

    /**
     * 取密钥；无则 SecureRandom 生成 32B 并加密落盘。
     * 无账号不生成（旧单槽无主密钥正是串钥源头）；
     * 落盘失败抛错，不拿一把没存住的密钥去推/包信封
     * 假报对齐（调用方均在 runCatching/门控之后）。
     */
    fun keyOrCreate(): ByteArray = synchronized(LOCK) {
        check(account.isNotEmpty()) { "未登录绿果账号不生成同步密钥" }
        read()?.let { return it }
        val key = ByteArray(32).also { SecureRandom().nextBytes(it) }
        check(storeKey(key)) { "同步密钥落盘失败" }
        key
    }

    fun read(): ByteArray? = synchronized(LOCK) {
        if (account.isEmpty()) return null
        readSlot(ivKey, cipherKey) ?: claimLegacyKey()
    }

    /**
     * 旧单槽认领迁移：只许一个账号拿走，认领即落
     * 账号槽+删旧单槽+记 owner，换账号读不到同一
     * 把。信封指纹已记在别的账号名下且与旧单槽一
     * 致的，证明是别家密钥，拒绝认领；本账号指纹
     * 一致或全无指纹记录（纯存量升级）才认领。落
     * 盘/删除任一失败不返回密钥，不留跨账号复用口。
     */
    private fun claimLegacyKey(): ByteArray? {
        val legacy = readSlot("kiv", "kcipher") ?: return null
        val owner = prefs.getString("legacyKeyOwner", null)
        if (owner != null && owner != account) return null
        val legacyPrint = SessionSyncCrypto.fingerprint(legacy)
        val claimedByOther = prefs.all.any { (name, value) ->
            name.startsWith("keyEnvelopeFingerprint:") &&
                name != "keyEnvelopeFingerprint:$account" &&
                value == legacyPrint
        }
        if (claimedByOther) return null
        if (!storeKey(legacy)) return null
        val removed = prefs.edit()
            .remove("kiv").remove("kcipher")
            .putString("legacyKeyOwner", account)
            .commit()
        if (!removed) {
            // 旧单槽没删掉就回滚账号槽，防两账号同钥
            prefs.edit().remove(ivKey).remove(cipherKey).commit()
            return null
        }
        DiaryStore.add("会话同步：旧单槽密钥已认领迁移到当前账号槽")
        return legacy
    }

    private fun readSlot(
        ivName: String,
        cipherName: String,
    ): ByteArray? {
        val iv = prefs.getString(ivName, null) ?: return null
        val cipherText = prefs.getString(cipherName, null)
            ?: return null
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE, wrapKey(),
                GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)),
            )
            cipher.doFinal(Base64.decode(cipherText, Base64.NO_WRAP))
                .takeIf { it.size == 32 }
        }.getOrNull()
    }

    /**
     * 配对/同步分发采纳的密钥（Base64 32B）。
     * @param expectedKeyId 服务端密钥信封 keyId（调用
     * 方拉 /session-key 核对）：指纹对上才算信封对
     * 齐并放行推送；对不上整把拒绝、不覆盖本机。
     * 无 keyId 可核时只存密钥不标对齐（采纳≠对齐，
     * 待密码登录信封同步/存量指纹自愈再放行），且
     * 本机已有已对齐密钥时拒绝被未核异钥覆盖。
     * @return 是否已采纳落盘（落盘失败回 false）。
     */
    fun adoptBase64(
        encoded: String,
        expectedKeyId: String = "",
    ): Boolean = synchronized(LOCK) {
        if (account.isEmpty()) return false
        val key = runCatching {
            Base64.decode(encoded, Base64.NO_WRAP)
        }.getOrNull() ?: return false
        if (key.size != 32) return false
        val verified = expectedKeyId.isNotEmpty() &&
            SessionSyncCrypto.fingerprint(key) == expectedKeyId
        if (expectedKeyId.isNotEmpty() && !verified) {
            DiaryStore.add(
                "会话同步：分发密钥与服务端信封 keyId " +
                    "不一致，拒绝采纳不覆盖本机密钥",
            )
            return false
        }
        val existing = read()
        val changed = existing?.contentEquals(key) != true
        if (changed && existing != null && !verified &&
            envelopeReady()
        ) {
            DiaryStore.add(
                "会话同步：本机密钥已与信封对齐，未核 " +
                    "keyId 的异钥分发拒绝覆盖",
            )
            return false
        }
        if (!storeKey(key)) return false
        if (verified) {
            if (!markEnvelopeSynced(key)) return false
        } else if (changed) {
            // 换了未核密钥：旧对齐标记作废，推送暂停
            clearEnvelopeSynced()
        }
        if (changed && !markReexportPending()) {
            DiaryStore.add(
                "会话同步：采纳新密钥但重推标记落盘失败",
            )
        }
        true
    }

    /**
     * 信封解包采纳/首台上传的密钥加密存入账号槽。
     * @return 是否真落盘（commit 结果），失败不假报。
     */
    fun storeKey(key: ByteArray): Boolean = synchronized(LOCK) {
        if (account.isEmpty() || key.size != 32) {
            return false
        }
        runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, wrapKey())
            val sealed = cipher.doFinal(key)
            prefs.edit()
                .putString(
                    ivKey,
                    Base64.encodeToString(cipher.iv, Base64.NO_WRAP),
                )
                .putString(
                    cipherKey,
                    Base64.encodeToString(sealed, Base64.NO_WRAP),
                )
                .commit()
        }.getOrDefault(false)
    }

    /**
     * 密钥信封是否已与服务端对齐（本机密钥指纹与上
     * 次信封同步记录一致，对齐 iOS envelopeReady）。
     * 换账号/密钥被换掉即失效，推送暂停待密码重新
     * 登录对齐，防异钥密文覆盖三端好会话。
     */
    fun envelopeReady(): Boolean {
        if (account.isEmpty()) return false
        val key = read() ?: return false
        val synced = prefs.getString(
            "keyEnvelopeFingerprint:$account", null,
        ) ?: return false
        return synced == SessionSyncCrypto.fingerprint(key)
    }

    /** 标信封对齐；@return 是否真落盘。 */
    fun markEnvelopeSynced(key: ByteArray): Boolean =
        synchronized(LOCK) {
            if (account.isEmpty()) return false
            prefs.edit().putString(
                "keyEnvelopeFingerprint:$account",
                SessionSyncCrypto.fingerprint(key),
            ).commit()
        }

    fun clearEnvelopeSynced(): Boolean = synchronized(LOCK) {
        if (account.isEmpty()) return false
        prefs.edit()
            .remove("keyEnvelopeFingerprint:$account")
            .commit()
    }

    /** 信封采纳换了密钥：本地记录需用新密钥重推一遍。 */
    fun markReexportPending(): Boolean = synchronized(LOCK) {
        if (account.isEmpty()) return false
        prefs.edit()
            .putBoolean("keyEnvelopeReexport:$account", true)
            .commit()
    }

    fun consumeReexportPending(): Boolean = synchronized(LOCK) {
        if (account.isEmpty()) return false
        val pending = prefs.getBoolean(
            "keyEnvelopeReexport:$account", false,
        )
        if (pending) {
            prefs.edit()
                .remove("keyEnvelopeReexport:$account")
                .commit()
        }
        pending
    }

    /**
     * 退出/换账号隔离：清本账号密钥槽+信封标记+重
     * 推标记；旧单槽 owner 是本账号的一并清。别的
     * 账号槽不动（隔离不是全清）。
     */
    fun clearAccount(): Boolean = synchronized(LOCK) {
        if (account.isEmpty()) return false
        val editor = prefs.edit()
            .remove(ivKey).remove(cipherKey)
            .remove("keyEnvelopeFingerprint:$account")
            .remove("keyEnvelopeReexport:$account")
        if (prefs.getString("legacyKeyOwner", null) == account) {
            editor.remove("kiv").remove("kcipher")
                .remove("legacyKeyOwner")
        }
        editor.commit()
    }

    // ---- 已核验槽位标记（与 AppState 同一 prefs 口径
    // verified_account_slots/keys，key=moduleId:slotId）----
    private fun verifiedPrefs() = appContext
        .getSharedPreferences("verified_account_slots", 0)

    fun verifiedSlotKeysSnapshot(): Set<String> =
        synchronized(LOCK) {
            (verifiedPrefs().getStringSet("keys", emptySet())
                ?: emptySet()).toSet()
        }

    fun restoreVerifiedSlotKeys(keys: Set<String>): Boolean =
        synchronized(LOCK) {
            verifiedPrefs().edit()
                .putStringSet("keys", keys.toSet()).commit()
        }

    fun markSlotVerified(
        moduleId: String,
        slotId: String,
    ): Boolean = synchronized(LOCK) {
        // 440 默认本家：三新源空 slotId 默认 moduleId，
        // 核验键 platform:platform 与单账号口径一致
        val slot = slotId.ifEmpty {
            if (moduleId in TRIPLE_PLATFORMS) moduleId
            else ""
        }
        if (moduleId.isEmpty() || slot.isEmpty()) {
            return false
        }
        val keys = verifiedSlotKeysSnapshot().toMutableSet()
        keys.add("$moduleId:$slot")
        restoreVerifiedSlotKeys(keys)
    }

    fun clearSlotVerified(
        moduleId: String,
        slotId: String,
    ): Boolean = synchronized(LOCK) {
        val slot = slotId.ifEmpty {
            if (moduleId in TRIPLE_PLATFORMS) moduleId
            else ""
        }
        if (moduleId.isEmpty() || slot.isEmpty()) {
            return false
        }
        val keys = verifiedSlotKeysSnapshot().toMutableSet()
        keys.remove("$moduleId:$slot")
        restoreVerifiedSlotKeys(keys)
    }

    /** 退出/换账号清全部核验标记，不串到下一个账号。 */
    fun clearAllVerifiedSlots(): Boolean = synchronized(LOCK) {
        verifiedPrefs().edit().remove("keys").commit()
    }

    companion object {
        /** 440 爱优腾三平台（拆分后一家一源）。 */
        val TRIPLE_PLATFORMS =
            setOf("tencent", "iqiyi", "youku")
        private const val WRAP_ALIAS = "lvguo-session-sync-wrap"

        /** 跨实例互斥：认领/采纳/清账号不并发串槽。 */
        private val LOCK = Any()
    }
}

/**
 * 记录整体 JSON 的 AES-GCM 加密。信封格式三端一致
 * （对齐 iOS SessionSync.swift）：AAD =
 * lvguo-session-sync|v1|<moduleId>|<platform>，
 * ciphertext = 密文+16B tag 的 Base64，nonce 12B
 * Base64，alg = AES-256-GCM;key=<密钥 SHA-256
 * 前 8 字节 hex 指纹>。解密兼容旧安卓 AAD
 * lvguo-session|<platform>（存量信封不失效）。
 */
object SessionSyncCrypto {
    private val random = SecureRandom()

    private fun aad(moduleId: String, platform: String): ByteArray =
        "lvguo-session-sync|v1|$moduleId|$platform"
            .toByteArray(Charsets.UTF_8)

    /** 密钥指纹：SHA-256 前 8 字节 hex，与 iOS 同口径。 */
    fun fingerprint(key: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(key)
            .take(8).joinToString("") { "%02x".format(it) }

    /** alg 字段值，与 iOS keyFingerprint 同口径。 */
    fun alg(key: ByteArray): String =
        "AES-256-GCM;key=${fingerprint(key)}"

    // ---- 服务端密钥信封 /session-key（iOS 168 同格式）----
    // PBKDF2-HMAC-SHA256(password, salt16, 600000) 派生
    // 包裹密钥，AES-256-GCM 加密原始 32 字节同步密钥，
    // AAD=lvguo-session-key-envelope|v1|{username}，
    // ciphertext=密文+tag（48B）、nonce/salt 标准 base64，
    // keyId=密钥指纹。密码只参与本地派生，绝不上送/
    // 落盘/进日记。

    private fun envelopeAad(username: String): ByteArray =
        "lvguo-session-key-envelope|v1|$username"
            .toByteArray(Charsets.UTF_8)

    /**
     * PBKDF2-HMAC-SHA256 手工实现：密码按 UTF-8 字节
     * 参与（与 iOS CCKeyDerivationPBKDF 同口径，非
     * ASCII 密码也一致；平台 PBEKeySpec 的字符转字节
     * 口径不一不用）。派生 32B 只需一个块。60 万轮
     * 须在后台线程跑，不卡登录界面。
     */
    private fun deriveWrapKey(
        password: String,
        salt: ByteArray,
        iterations: Int,
    ): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(
            SecretKeySpec(
                password.toByteArray(Charsets.UTF_8),
                "HmacSHA256",
            ),
        )
        // U1 = HMAC(password, salt || INT32_BE(1))
        mac.update(salt)
        var u = mac.doFinal(byteArrayOf(0, 0, 0, 1))
        val derived = u.copyOf()
        repeat(iterations - 1) {
            u = mac.doFinal(u)
            for (i in derived.indices) {
                derived[i] = (derived[i].toInt() xor
                    u[i].toInt()).toByte()
            }
        }
        return derived
    }

    /** 包裹本机密钥成 /session-key PUT 体；失败回 null。 */
    fun wrapKeyEnvelope(
        key: ByteArray,
        password: String,
        username: String,
        baseUpdatedAt: Long,
    ): JSONObject? = runCatching {
        if (key.size != 32 || password.isEmpty() ||
            username.isEmpty()
        ) {
            return null
        }
        val salt = ByteArray(16).also { random.nextBytes(it) }
        val iterations = 600_000
        val wrapKey = deriveWrapKey(password, salt, iterations)
        val iv = ByteArray(12).also { random.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.ENCRYPT_MODE, SecretKeySpec(wrapKey, "AES"),
            GCMParameterSpec(128, iv),
        )
        cipher.updateAAD(envelopeAad(username))
        val sealed = cipher.doFinal(key)
        JSONObject()
            .put(
                "ciphertext",
                Base64.encodeToString(sealed, Base64.NO_WRAP),
            )
            .put(
                "nonce",
                Base64.encodeToString(iv, Base64.NO_WRAP),
            )
            .put(
                "salt",
                Base64.encodeToString(salt, Base64.NO_WRAP),
            )
            .put("alg", "PBKDF2-HMAC-SHA256+AES-256-GCM")
            .put("iterations", iterations)
            .put("version", 1)
            .put("keyId", fingerprint(key))
            .put("updatedAt", System.currentTimeMillis())
            .put("baseUpdatedAt", baseUpdatedAt)
    }.getOrNull()

    /** 解包服务端信封；格式/密码/keyId 不对回 null。 */
    fun unwrapKeyEnvelope(
        envelope: JSONObject,
        password: String,
        username: String,
    ): ByteArray? = runCatching {
        val iterations = envelope.optInt("iterations")
        if (envelope.optInt("version") != 1 ||
            envelope.optString("alg") !=
            "PBKDF2-HMAC-SHA256+AES-256-GCM" ||
            iterations !in 100_000..2_000_000 ||
            password.isEmpty() || username.isEmpty()
        ) {
            return null
        }
        val salt = Base64.decode(
            envelope.optString("salt"), Base64.NO_WRAP,
        )
        val nonce = Base64.decode(
            envelope.optString("nonce"), Base64.NO_WRAP,
        )
        val sealed = Base64.decode(
            envelope.optString("ciphertext"), Base64.NO_WRAP,
        )
        if (salt.size !in 16..32 || nonce.size != 12 ||
            sealed.size != 48
        ) {
            return null
        }
        val wrapKey = deriveWrapKey(password, salt, iterations)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE, SecretKeySpec(wrapKey, "AES"),
            GCMParameterSpec(128, nonce),
        )
        cipher.updateAAD(envelopeAad(username))
        val key = cipher.doFinal(sealed)
        key.takeIf {
            it.size == 32 &&
                fingerprint(it) == envelope.optString("keyId")
        }
    }.getOrNull()

    fun encrypt(
        key: ByteArray,
        moduleId: String,
        platform: String,
        record: JSONObject,
    ): Pair<String, String> {
        val iv = ByteArray(12).also { random.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"),
            GCMParameterSpec(128, iv),
        )
        cipher.updateAAD(aad(moduleId, platform))
        val sealed = cipher.doFinal(
            record.toString().toByteArray(Charsets.UTF_8),
        )
        return Base64.encodeToString(sealed, Base64.NO_WRAP) to
            Base64.encodeToString(iv, Base64.NO_WRAP)
    }

    fun decrypt(
        key: ByteArray,
        moduleId: String,
        platform: String,
        ciphertextB64: String,
        nonceB64: String,
    ): JSONObject? {
        // 440 解密候选集：本 moduleId 优先；三平台
        // 共存期旧信封是 triple|platform、新源是
        // platform|platform，任一端写的另一端都要解
        // 得开（旧版只认本 moduleId，新源解不开旧
        // 信封静默吞、迁移永远完不成）。加密仍只用
        // 本 moduleId（见 encrypt），候选只放宽解密。
        val candidates = LinkedHashSet<String>()
        candidates.add(moduleId)
        if (platform in
            SessionSyncKeyStore.TRIPLE_PLATFORMS
        ) {
            candidates.add("triple")
            candidates.add(platform)
        }
        for (candidate in candidates) {
            decryptWithAad(
                key, aad(candidate, platform),
                ciphertextB64, nonceB64,
            )?.let { return it }
        }
        // 旧安卓信封 AAD 兜底
        return decryptWithAad(
            key,
            "lvguo-session|$platform"
                .toByteArray(Charsets.UTF_8),
            ciphertextB64, nonceB64,
        )
    }

    private fun decryptWithAad(
        key: ByteArray,
        aad: ByteArray,
        ciphertextB64: String,
        nonceB64: String,
    ): JSONObject? = runCatching {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"),
            GCMParameterSpec(
                128, Base64.decode(nonceB64, Base64.NO_WRAP),
            ),
        )
        cipher.updateAAD(aad)
        val plain = cipher.doFinal(
            Base64.decode(ciphertextB64, Base64.NO_WRAP),
        )
        JSONObject(String(plain, Charsets.UTF_8))
    }.getOrNull()
}

/**
 * 通用编排：export/import 回调由调用方接源 accountEntry，
 * 通道回调接绿果账号 /sessions 信封。宿主不解析记录
 * 业务字段，只取 platform/sessionVersion/updatedAt
 * 填信封外元数据（契约允许露的两个字段）。
 */
class SessionSyncCoordinator(
    private val moduleId: String,
    private val keyStore: SessionSyncKeyStore,
    private val isLvguoLoggedIn: () -> Boolean,
    private val exportRecords: () -> JSONArray?,
    private val importRecords: (JSONArray) -> JSONObject?,
    private val putEnvelope: (
        platform: String, body: JSONObject,
    ) -> Int,
    private val getMetadata: () -> JSONArray?,
    private val getEnvelope: (platform: String) -> JSONObject?,
    private val localVersions: () -> Map<String, Pair<Long, Long>>,
    private val onImported: (JSONObject?) -> Unit,
    /** 440 平台迁移是否完成（tripleSplitMigrated:
     *  <platform>）：完成关 triple 该平台 pull/push
     *  防 AAD 翻覆；三新源未迁移禁 push（尤其
     *  freshTimestamp/空记录不推，防新身份占设备位
     *  覆盖旧好会话）。缺省未迁移=旧行为。 */
    private val isPlatformMigrated: (String) -> Boolean =
        { false },
    /** 440 三新源是否已装（迁移目标存在才关
     *  triple 该平台；没装新源 triple 照常同步）。 */
    private val isSplitInstalled: (String) -> Boolean =
        { false },
) {
    /** 440 该平台本协调器是否允许 pull/push。 */
    private fun platformAllowed(platform: String): Boolean {
        if (platform !in
            SessionSyncKeyStore.TRIPLE_PLATFORMS
        ) {
            return true
        }
        return when {
            // 新源：迁移完成前不 pull/push（迁移链
            // 自己拉信封 import，不走协调器）
            moduleId == platform ->
                isPlatformMigrated(platform)
            // triple：该平台已迁移且新源已装，关停
            // 防两端 AAD 翻覆互盖
            moduleId == "triple" ->
                !(isPlatformMigrated(platform) &&
                    isSplitInstalled(platform))
            else -> true
        }
    }
    /** 最近一次拉取是否撞上异钥密文（本机密钥解不开
     *  服务端记录）：调用方据此提示在已登录端重新
     *  登录绿果账号对齐密钥，不再静默失败。 */
    var lastKeyMismatch = false
        private set

    // 428 冲突冷却共享状态见 companion：协调器每
    // 次新建，实例字段永远 0 冷却形同虚设

    /**
     * shouldExport 后：export→逐平台加密→PUT（含墓碑）。
     * @param freshTimestamp 换钥重推时信封 updatedAt
     *  刷新为当前时刻：记录本身没变、只是换了共用
     *  密钥重新加密，旧 updatedAt 会被服务端已有
     *  记录 409 挡下，其他端永远拉不到本机好会话。
     */
    fun pushExported(freshTimestamp: Boolean = false): Boolean {
        if (!isLvguoLoggedIn()) return false
        if (!freshTimestamp &&
            System.currentTimeMillis() -
            (lastConflictAtByModule[moduleId] ?: 0L) <
            300_000L
        ) {
            return false
        }
        // 密钥信封没对齐（旧版升级后还没密码重新登录
        // 绿果账号/配对登录无密码）时先自愈核验：服务
        // 端已有记录的 alg 密钥指纹与本机一致，证明本
        // 机密钥就是加密存量记录的共用密钥（只是信封
        // 同步标记没落），标记对齐后正常推送，不让已
        // 登录端的好会话被门控永久挡住。无存量记录或
        // 指纹不一致才暂停推送，防异钥密文覆盖好会话，
        // 密码重新登录后自动补（对齐 iOS 门控口径）
        if (!keyStore.envelopeReady() &&
            !selfHealEnvelopeReady()
        ) {
            DiaryStore.add(
                "会话同步推送：密钥信封未同步" +
                    "（需在本机重新登录绿果账号对齐" +
                    "密钥），本次不推送",
            )
            return false
        }
        val records = exportRecords() ?: return false
        val key = runCatching { keyStore.keyOrCreate() }
            .getOrNull() ?: run {
            DiaryStore.add("会话同步推送：同步密钥不可用，本次不推送")
            return false
        }
        // 密钥必须真落盘且读回一致才推，防没存住的
        // 一次性密钥加密出三端都解不开的密文
        if (keyStore.read()?.contentEquals(key) != true) {
            DiaryStore.add("会话同步推送：同步密钥未落盘，本次不推送")
            return false
        }
        var conflict = false
        var pushed = 0
        for (i in 0 until records.length()) {
            val record = records.optJSONObject(i) ?: continue
            val platform = record.optString("platform")
                .ifEmpty { record.optString("accountId") }
            if (platform.isEmpty()) continue
            // 440 未迁移新源/triple已迁移平台禁 push；
            // 空记录（无 cookie 非墓碑）不推，防空会话
            // 覆盖服务端好会话（freshTimestamp 同口径）
            if (!platformAllowed(platform)) continue
            if (!record.optBoolean("deleted") &&
                record.optString("state") != "deleted" &&
                record.optString("state") != "expired" &&
                record.optString("cookie").isEmpty() &&
                record.optLong("sessionVersion") <= 0L
            ) {
                continue
            }
            if (!freshTimestamp &&
                record.optLong("updatedAt") <=
                (conflictRecordAt["$moduleId:$platform"]
                    ?: 0L)
            ) {
                continue
            }
            val (ciphertext, nonce) = SessionSyncCrypto
                .encrypt(key, moduleId, platform, record)
            if (ciphertext.length > 256 * 1024) continue
            val body = JSONObject()
                .put("ciphertext", ciphertext)
                .put("nonce", nonce)
                .put("alg", SessionSyncCrypto.alg(key))
                .put("version", record.optLong("sessionVersion"))
                .put(
                    "updatedAt",
                    if (freshTimestamp) {
                        System.currentTimeMillis()
                    } else {
                        record.optLong("updatedAt")
                    },
                )
            when (putEnvelope(platform, body)) {
                in 200..299 -> pushed++
                409 -> {
                    conflict = true
                    conflictRecordAt["$moduleId:$platform"] =
                        record.optLong("updatedAt")
                }
                else -> Unit
            }
        }
        DiaryStore.add(
            "会话同步上传：${records.length()}条 成功$pushed" +
                if (conflict) " 有冲突改拉取" else "",
        )
        // 409 = 服务端已有更新，改走拉取 import 不强推
        if (conflict) {
            lastConflictAtByModule[moduleId] =
                System.currentTimeMillis()
            pullAndImport()
        }
        return pushed > 0
    }

    /**
     * 信封标记自愈：服务端存量记录 alg 里的密钥指纹
     * 与本机密钥一致，即本机密钥是共用密钥，补标记
     * 放行推送。指纹只是 SHA-256 前 8 字节，不泄钥。
     */
    private fun selfHealEnvelopeReady(): Boolean {
        val key = keyStore.read() ?: return false
        val metadata = getMetadata() ?: return false
        val mine = SessionSyncCrypto.alg(key)
        for (i in 0 until metadata.length()) {
            val platform = metadata.optJSONObject(i)
                ?.optString("platform").orEmpty()
            if (platform.isEmpty()) continue
            val envelope = getEnvelope(platform) ?: continue
            if (envelope.optString("alg") == mine) {
                if (!keyStore.markEnvelopeSynced(key)) {
                    DiaryStore.add(
                        "会话同步：信封自愈标记落盘失败，" +
                            "不报已对齐、本次不推送",
                    )
                    return false
                }
                DiaryStore.add(
                    "会话同步：本机密钥与服务端存量" +
                        "记录指纹一致，信封标记自愈" +
                        "后推送",
                )
                return true
            }
        }
        return false
    }

    /**
     * 启动/前台/绿果登录后拉取。单飞改排队：已有
     * 拉取在跑时本次入队等它跑完再跑，不丢弃（登
     * 录/对齐发生在拉取途中时，排队这轮用新状态
     * 重拉）。同线程重入（回调里再拉）直接跑防自锁。
     */
    fun pullAndImport(): Boolean {
        if (pullDrainerThread.get() == Thread.currentThread()) {
            return pullOnce()
        }
        val request = PullRequest(this)
        pullQueue.add(request)
        drainPullQueue()
        try {
            request.latch.await()
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            return false
        }
        return request.result
    }

    private fun pullOnce(): Boolean {
        if (!isLvguoLoggedIn()) return false
        lastKeyMismatch = false
        val metadata = getMetadata() ?: return false
        val local = localVersions()
        // 平台归属过滤：服务端元数据全量无 module 维度，
        // 非本模块平台拿本模块 AAD 试解必失败（TV 日记
        // #456 每轮三条同指纹解不开刷屏）。本模块账号
        // 槽位已知时只拉自己的平台；槽位未知不滤兜底
        val ownedPlatforms = local.keys
        // 版本相等/本地更新而跳过的平台：存量已导入
        // 会话升级后没核验标记会被证据门降级 0/3，
        // 跳过也要按平台补核验（见 reconcileVerified）
        val skipped = ArrayList<String>()
        val key = keyStore.read()
        if (key == null) {
            for (i in 0 until metadata.length()) {
                val meta = metadata.optJSONObject(i) ?: continue
                val platform = meta.optString("platform")
                if (platform.isEmpty()) continue
                if (ownedPlatforms.isNotEmpty() &&
                    platform !in ownedPlatforms
                ) {
                    continue
                }
                if (!platformAllowed(platform)) continue
                val localVersion = local[platform]?.first ?: 0L
                if (localVersion > 0L &&
                    localVersion >= meta.optLong("version")
                ) {
                    skipped.add(platform)
                }
            }
            val marked = reconcileVerified(
                skipped.associateWith { null }, null,
            )
            // 配对登录无密码不触信封、本机从未有密钥：
            // 服务端有会话却静默返回，用户只见 0/3。
            // 标记未对齐，界面提示在本机密码登录对齐
            if (metadata.length() > 0) {
                lastKeyMismatch = true
                DiaryStore.add(
                    "会话同步拉取：$moduleId 本机无同步" +
                        "密钥（配对登录未分发），需在本机" +
                        "用账号密码登录绿果账号对齐密钥",
                )
            }
            return marked > 0
        }
        val toImport = JSONArray()
        val imported = LinkedHashMap<String, JSONObject>()
        var undecryptable = 0
        for (i in 0 until metadata.length()) {
            val meta = metadata.optJSONObject(i) ?: continue
            val platform = meta.optString("platform")
            if (platform.isEmpty()) continue
            if (ownedPlatforms.isNotEmpty() &&
                platform !in ownedPlatforms
            ) {
                continue
            }
            if (!platformAllowed(platform)) continue
            val remoteUpdated = meta.optLong("updatedAt")
            val remoteVersion = meta.optLong("version")
            val (localVersion, localUpdated) =
                local[platform] ?: (0L to 0L)
            // 服务端元数据只回 platform/updatedAt、不回
            // version 时 remoteVersion=0 是「未知」不是
            // 「比本地旧」：此前本地 version>0 就整条跳
            // 过，TV 本地有过登录尝试 version 已涨时永
            // 远拉不到安卓同步过来的会话。未知就拉密文
            // 解密交源 import 裁决，裁决幂等不回滚
            val newer = remoteVersion == 0L ||
                remoteVersion > localVersion ||
                (remoteVersion == localVersion &&
                    remoteUpdated > localUpdated)
            if (!newer && localVersion > 0L) {
                skipped.add(platform)
                continue
            }
            val envelope = getEnvelope(platform) ?: continue
            val record = SessionSyncCrypto.decrypt(
                key, moduleId, platform,
                envelope.optString("ciphertext"),
                envelope.optString("nonce"),
            )
            if (record == null) {
                undecryptable++
                // 指纹相同却解不开 = 跨模块 AAD 试解
                // （红果/抖音协调器解爱优腾密文）或记录
                // 损坏，不是异钥，不弹对齐提示误报；
                // 指纹不同才是真异钥需密码对齐
                val remoteAlg = envelope.optString("alg")
                val mineAlg = SessionSyncCrypto.alg(key)
                if (remoteAlg != mineAlg) {
                    lastKeyMismatch = true
                }
                // 同指纹解不开属跨模块试解/损坏，每轮落
                // 日记刷屏截断播放日志（#456 截断 555
                // 行）：只真异钥才记
                if (remoteAlg != mineAlg) DiaryStore.add(
                    "会话同步拉取：$moduleId/$platform " +
                        "记录解不开（服务端 " + remoteAlg +
                        "，本机 " + mineAlg + "）" +
                        if (remoteAlg != mineAlg) {
                            "，需在本机用账号密码登录" +
                                "绿果账号对齐密钥"
                        } else {
                            "，指纹一致属跨模块试解/损坏" +
                                "，不报密钥未对齐"
                        },
                )
                continue
            }
            toImport.put(record)
            imported[platform] = record
        }
        if (toImport.length() == 0) {
            // 全跳过（版本相等）也要补核验标记并通知
            // 刷新，否则存量已导入会话永远 0/3
            val decisions = skipped.associateWith { null }
            val marked = reconcileVerified(
                decisions, null,
                remoteAlivePlatforms(skipped, key),
            )
            if (marked > 0) {
                DiaryStore.add(
                    "会话同步拉取：$moduleId 版本相等跳过" +
                        "导入，按平台补核验 $marked 家",
                )
            }
            return marked > 0 && undecryptable == 0
        }
        val result = importRecords(toImport)
        DiaryStore.add("会话同步拉取导入：${toImport.length()}条")
        // 核验只认 applied 按平台定：采纳且 active 才
        // 标，采纳墓碑/失效清，未采纳看本地存量是否
        // 存活（同版已导入补标）。跳过平台一并补标。
        val decisions = LinkedHashMap<String, JSONObject?>()
        skipped.forEach { decisions[it] = null }
        imported.forEach { (platform, record) ->
            decisions[platform] = record
        }
        val marked = reconcileVerified(
            decisions, result,
            remoteAlivePlatforms(skipped, key),
        )
        return result != null && (marked > 0 ||
            appliedPlatforms(result, imported.keys).isNotEmpty())
    }

    /**
     * 按平台定核验标记并通知调用方刷新/注入。
     * @param decisions 平台 -> 本轮 import 的远端记录；
     * 值 null = 版本相等跳过导入的平台。
     * @param result import 回包（results[].applied）；
     * null = 无 import（全跳过/无密钥补标）。
     * 调用方 onImported 若无条件全槽位标核验，快照
     * 恢复先撤销其标记、保留此前合法标记，再按本
     * 函数逐平台结论落标，最终状态只认 applied/存活。
     * @return 本轮标为已核验的平台数。
     */
    private fun reconcileVerified(
        decisions: Map<String, JSONObject?>,
        result: JSONObject?,
        preVerified: Set<String> = emptySet(),
    ): Int {
        if (decisions.isEmpty()) return 0
        val applied = if (result != null) {
            appliedPlatforms(
                result,
                decisions.filterValues { it != null }.keys,
            )
        } else {
            emptySet()
        }
        val hasAppliedInfo = result != null &&
            (result.optJSONArray("results") != null ||
                result.optJSONArray("appliedPlatforms") != null ||
                result.opt("applied") is Boolean)
        val localRecords = exportRecordsByPlatform()
        val verdict = LinkedHashMap<String, Boolean>()
        for ((platform, remote) in decisions) {
            val local = localRecords[platform]
            verdict[platform] = when {
                // 版本相等跳过且远端密文解密核存活：补标
                platform in preVerified -> true
                // 采纳墓碑/失效：清核验，不许假登录
                remote != null && platform in applied &&
                    !isAliveRecord(remote) -> false
                // 采纳且 active：标核验
                remote != null && platform in applied -> true
                // 回包无 applied 信息：只认本地存活证据
                remote != null && !hasAppliedInfo ->
                    local != null && isAliveRecord(local)
                // 未采纳/版本相等跳过：本地存量存活才补
                // 标（已导入同版会话），本地已死/无记录
                // 不标；本地无记录时不清旧标记（export
                // 可能省略），有死记录才清
                local != null -> isAliveRecord(local)
                else -> continue
            }
        }
        if (verdict.isEmpty()) return 0
        val snapshot = keyStore.verifiedSlotKeysSnapshot()
        onImported(result)
        keyStore.restoreVerifiedSlotKeys(snapshot)
        var marked = 0
        for ((platform, verified) in verdict) {
            if (verified) {
                if (keyStore.markSlotVerified(moduleId, platform)) {
                    marked++
                }
            } else {
                keyStore.clearSlotVerified(moduleId, platform)
            }
        }
        return marked
    }

    /**
     * 版本相等跳过的平台里，本地 export 无记录（源
     * 省略存量记录）且还没核验标记的，拉远端密文
     * 解密核存活作补标证据；已标的不重复拉，本地
     * 有死记录的不用远端存活冒充本地登录。
     */
    private fun remoteAlivePlatforms(
        skipped: List<String>,
        key: ByteArray,
    ): Set<String> {
        if (skipped.isEmpty()) return emptySet()
        val localRecords = exportRecordsByPlatform()
        val verified = keyStore.verifiedSlotKeysSnapshot()
        val out = HashSet<String>()
        for (platform in skipped) {
            if (localRecords.containsKey(platform)) continue
            if ("$moduleId:$platform" in verified) continue
            val envelope = getEnvelope(platform) ?: continue
            val record = SessionSyncCrypto.decrypt(
                key, moduleId, platform,
                envelope.optString("ciphertext"),
                envelope.optString("nonce"),
            ) ?: continue
            if (isAliveRecord(record)) out.add(platform)
        }
        return out
    }

    /** import 回包里 applied=true 的平台集合。 */
    private fun appliedPlatforms(
        result: JSONObject,
        importedPlatforms: Set<String>,
    ): Set<String> {
        val out = HashSet<String>()
        val results = result.optJSONArray("results")
        if (results != null) {
            for (i in 0 until results.length()) {
                val item = results.optJSONObject(i) ?: continue
                val platform = item.optString("platform")
                    .ifEmpty { item.optString("accountId") }
                if (platform.isNotEmpty() &&
                    item.optBoolean("applied")
                ) {
                    out.add(platform)
                }
            }
            return out
        }
        val listed = result.optJSONArray("appliedPlatforms")
        if (listed != null) {
            for (i in 0 until listed.length()) {
                listed.optString(i).takeIf { it.isNotEmpty() }
                    ?.let { out.add(it) }
            }
            return out
        }
        if (result.opt("applied") is Boolean &&
            result.optBoolean("applied")
        ) {
            out.addAll(importedPlatforms)
        }
        return out
    }

    private fun exportRecordsByPlatform():
        Map<String, JSONObject> {
        val records = runCatching { exportRecords() }
            .getOrNull() ?: return emptyMap()
        val out = LinkedHashMap<String, JSONObject>()
        for (i in 0 until records.length()) {
            val record = records.optJSONObject(i) ?: continue
            val platform = record.optString("platform")
                .ifEmpty { record.optString("accountId") }
            if (platform.isNotEmpty()) out[platform] = record
        }
        return out
    }

    /** 源记录是否存活会话（active，或无 state 但有 cookie）。 */
    private fun isAliveRecord(record: JSONObject): Boolean {
        if (record.optBoolean("deleted")) return false
        return when (record.optString("state")) {
            "active" -> true
            "deleted", "expired" -> false
            "" -> record.optString("cookie").isNotEmpty()
            else -> false
        }
    }

    private class PullRequest(
        val coordinator: SessionSyncCoordinator,
    ) {
        val latch = CountDownLatch(1)

        @Volatile
        var result: Boolean = false
    }

    companion object {
        // 428 409 冲突冷却按模块共享，防空转
        private val lastConflictAtByModule =
            java.util.concurrent.ConcurrentHashMap<String, Long>()
        // 429 冲突收敛：记下被409挡的记录updatedAt，
        // 同一未变记录不再重推（冷却只是延时必复发）
        private val conflictRecordAt =
            java.util.concurrent.ConcurrentHashMap<String, Long>()
        private val pullQueue =
            ConcurrentLinkedQueue<PullRequest>()
        private val pullRunning = AtomicBoolean(false)
        private val pullDrainerThread =
            ThreadLocal<Thread?>()

        /**
         * 排队单飞排水：抢到 runner 的线程逐个跑队列
         * 里每个请求（各自协调器/模块），跑完回查队
         * 列防竞态丢请求；没抢到的调用方等自己 latch。
         */
        private fun drainPullQueue() {
            while (pullRunning.compareAndSet(false, true)) {
                pullDrainerThread.set(Thread.currentThread())
                try {
                    while (true) {
                        val next = pullQueue.poll() ?: break
                        next.result = runCatching {
                            next.coordinator.pullOnce()
                        }.getOrDefault(false)
                        next.latch.countDown()
                    }
                } finally {
                    pullDrainerThread.remove()
                    pullRunning.set(false)
                }
                if (pullQueue.isEmpty()) break
            }
        }
    }
}

/**
 * 服务端密钥信封同步（iOS 168 syncKeyEnvelope 同口径）：
 * 绿果密码登录/注册成功后调用，密码只在本机派生包裹
 * 密钥。拉信封解包采纳三端共用密钥，或首台设备把本
 * 机密钥包裹上传；PUT 撞 409（另一端刚上传）重新拉
 * 取采纳不强覆盖，最多两轮。服务端无 /session-key
 * 端点时保留本机密钥、推送暂停并如实回未对齐，
 * 不影响登录本身。
 * 须在后台线程调用（PBKDF2 60 万轮）。
 */
/**
 * 信封同步真值结果：失败与「已对齐且密钥没变」
 * 严格区分，不再都回 false 假报/吞失败。
 */
enum class SessionKeyEnvelopeResult {
    /** 已对齐，密钥未变。 */
    ALIGNED_UNCHANGED,

    /** 已对齐且采纳了新密钥，本地记录需重推。 */
    ALIGNED_CHANGED,

    /** 未对齐（拉取/解包/上传/落盘任一失败）。 */
    FAILED,
}

class SessionKeyEnvelopeSync(
    private val keyStore: SessionSyncKeyStore,
    private val username: String,
    private val getEnvelope: () -> Pair<Int, JSONObject?>,
    private val putEnvelope: (JSONObject) -> Int,
) {
    /**
     * @return 对齐真值（见 SessionKeyEnvelopeResult）；
     * 只有密钥真落盘+对齐标记真落盘才报已对齐。
     */
    fun sync(password: String): SessionKeyEnvelopeResult {
        if (username.isEmpty() || password.isEmpty()) {
            return SessionKeyEnvelopeResult.FAILED
        }
        repeat(2) {
            val (status, envelope) = runCatching {
                getEnvelope()
            }.getOrDefault(0 to null)
            when (status) {
                200 -> {
                    if (envelope == null) {
                        DiaryStore.add(
                            "会话同步：密钥信封拉取回包为空" +
                                "，未对齐",
                        )
                        return SessionKeyEnvelopeResult.FAILED
                    }
                    val base = envelope.optLong("updatedAt")
                    val adopted = SessionSyncCrypto
                        .unwrapKeyEnvelope(
                            envelope, password, username,
                        )
                    if (adopted != null) {
                        val changed = keyStore.read()
                            ?.contentEquals(adopted) != true
                        if (!keyStore.storeKey(adopted) ||
                            !keyStore.markEnvelopeSynced(adopted)
                        ) {
                            DiaryStore.add(
                                "会话同步：信封密钥落盘/" +
                                    "对齐标记失败，不报已对齐",
                            )
                            return SessionKeyEnvelopeResult.FAILED
                        }
                        DiaryStore.add(
                            if (changed) {
                                "会话同步：已拉取密钥信封" +
                                    "并采纳三端共用密钥"
                            } else {
                                "会话同步：密钥信封已确认" +
                                    "，三端共用密钥一致"
                            },
                        )
                        if (changed &&
                            !keyStore.markReexportPending()
                        ) {
                            DiaryStore.add(
                                "会话同步：换钥重推标记" +
                                    "落盘失败",
                            )
                        }
                        return if (changed) {
                            SessionKeyEnvelopeResult.ALIGNED_CHANGED
                        } else {
                            SessionKeyEnvelopeResult.ALIGNED_UNCHANGED
                        }
                    }
                    // 解不开 = 管理员重置过密码/信封损坏。
                    // 密码刚在服务端验过是对的：本机还有
                    // 密钥就用新密码重新包裹同一把（会话
                    // 密文继续可用），没有才生成新密钥
                    val key = localKeyOrNull()
                        ?: return SessionKeyEnvelopeResult.FAILED
                    when (val code = upload(key, password, base)) {
                        in 200..299 -> {
                            if (!keyStore.markEnvelopeSynced(key)) {
                                DiaryStore.add(
                                    "会话同步：信封已重新包裹" +
                                        "上传但对齐标记落盘" +
                                        "失败，不报已对齐",
                                )
                                return SessionKeyEnvelopeResult.FAILED
                            }
                            DiaryStore.add(
                                "会话同步：旧密钥信封已用" +
                                    "当前密码重新包裹上传",
                            )
                            return SessionKeyEnvelopeResult
                                .ALIGNED_UNCHANGED
                        }
                        409 -> Unit // 继续下一轮拉取采纳
                        else -> {
                            DiaryStore.add(
                                "会话同步：密钥信封重新包裹" +
                                    "上传失败（状态 $code）" +
                                    "，未对齐",
                            )
                            return SessionKeyEnvelopeResult.FAILED
                        }
                    }
                }
                404 -> {
                    // 无信封（或服务端还没上端点）：首台
                    // 设备上传本机密钥；端点不存在时 PUT
                    // 同样 404，保留本机密钥但如实报未对齐
                    val key = localKeyOrNull()
                        ?: return SessionKeyEnvelopeResult.FAILED
                    when (val code = upload(key, password, 0L)) {
                        in 200..299 -> {
                            if (!keyStore.markEnvelopeSynced(key)) {
                                DiaryStore.add(
                                    "会话同步：信封已上传但" +
                                        "对齐标记落盘失败，" +
                                        "不报已对齐",
                                )
                                return SessionKeyEnvelopeResult.FAILED
                            }
                            DiaryStore.add(
                                "会话同步：已上传密钥信封" +
                                    "，其他端登录绿果账号" +
                                    "即同密钥",
                            )
                            return SessionKeyEnvelopeResult
                                .ALIGNED_UNCHANGED
                        }
                        404, 405 -> {
                            DiaryStore.add(
                                "会话同步：服务端尚无密钥" +
                                    "信封端点，推送暂停待" +
                                    "服务端升级",
                            )
                            return SessionKeyEnvelopeResult.FAILED
                        }
                        409 -> Unit
                        else -> {
                            DiaryStore.add(
                                "会话同步：密钥信封上传失败" +
                                    "（状态 $code），未对齐",
                            )
                            return SessionKeyEnvelopeResult.FAILED
                        }
                    }
                }
                else -> {
                    DiaryStore.add(
                        "会话同步：密钥信封拉取失败" +
                            "（状态 $status），保留本机密钥" +
                            "，未对齐",
                    )
                    return SessionKeyEnvelopeResult.FAILED
                }
            }
        }
        DiaryStore.add(
            "会话同步：密钥信封同步冲突重试后仍未对齐",
        )
        return SessionKeyEnvelopeResult.FAILED
    }

    /** 本机密钥（无则生成）；生成/落盘失败回 null。 */
    private fun localKeyOrNull(): ByteArray? {
        val key = runCatching { keyStore.keyOrCreate() }
            .getOrNull()
        if (key == null ||
            keyStore.read()?.contentEquals(key) != true
        ) {
            DiaryStore.add(
                "会话同步：本机同步密钥不可用/未落盘，未对齐",
            )
            return null
        }
        return key
    }

    private fun upload(
        key: ByteArray,
        password: String,
        baseUpdatedAt: Long,
    ): Int {
        val body = SessionSyncCrypto.wrapKeyEnvelope(
            key, password, username, baseUpdatedAt,
        ) ?: return 0
        return putEnvelope(body)
    }
}
