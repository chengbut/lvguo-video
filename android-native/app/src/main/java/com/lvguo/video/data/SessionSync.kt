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
 * 时用旧单槽。旧单槽存量密钥在账号槽为空时读作
 * 迁移兜底，下次写入落账号槽。
 */
class SessionSyncKeyStore(
    context: Context,
    private val account: String = "",
) {
    private val prefs = context.applicationContext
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

    /** 取密钥；无则 SecureRandom 生成 32B 并加密落盘。 */
    @Synchronized
    fun keyOrCreate(): ByteArray {
        read()?.let { return it }
        val key = ByteArray(32).also { SecureRandom().nextBytes(it) }
        storeKey(key)
        return key
    }

    fun read(): ByteArray? =
        readSlot(ivKey, cipherKey)
            // 迁移兜底：账号槽空时读旧单槽存量密钥
            ?: if (account.isNotEmpty()) {
                readSlot("kiv", "kcipher")
            } else {
                null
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

    /** 配对/同步分发采纳的密钥（Base64 32B）加密存入。 */
    fun adoptBase64(encoded: String): Boolean {
        val key = runCatching {
            Base64.decode(encoded, Base64.NO_WRAP)
        }.getOrNull() ?: return false
        if (key.size != 32) return false
        storeKey(key)
        // 配对分发采纳即视为信封对齐，否则 envelopeReady
        // 恒假、无存量记录时推送被永久挡
        markEnvelopeSynced(key)
        markReexportPending()
        return true
    }

    /** 信封解包采纳/首台上传的密钥加密存入账号槽。 */
    fun storeKey(key: ByteArray) {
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
                .apply()
        }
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

    fun markEnvelopeSynced(key: ByteArray) {
        if (account.isEmpty()) return
        prefs.edit().putString(
            "keyEnvelopeFingerprint:$account",
            SessionSyncCrypto.fingerprint(key),
        ).apply()
    }

    /** 信封采纳换了密钥：本地记录需用新密钥重推一遍。 */
    fun markReexportPending() {
        if (account.isEmpty()) return
        prefs.edit()
            .putBoolean("keyEnvelopeReexport:$account", true)
            .apply()
    }

    fun consumeReexportPending(): Boolean {
        if (account.isEmpty()) return false
        val pending = prefs.getBoolean(
            "keyEnvelopeReexport:$account", false,
        )
        if (pending) {
            prefs.edit()
                .remove("keyEnvelopeReexport:$account")
                .apply()
        }
        return pending
    }

    companion object {
        private const val WRAP_ALIAS = "lvguo-session-sync-wrap"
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
    ): JSONObject? =
        decryptWithAad(
            key, aad(moduleId, platform),
            ciphertextB64, nonceB64,
        ) ?: decryptWithAad(
            // 旧安卓信封 AAD 兜底
            key,
            "lvguo-session|$platform"
                .toByteArray(Charsets.UTF_8),
            ciphertextB64, nonceB64,
        )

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
) {
    /** 最近一次拉取是否撞上异钥密文（本机密钥解不开
     *  服务端记录）：调用方据此提示在已登录端重新
     *  登录绿果账号对齐密钥，不再静默失败。 */
    var lastKeyMismatch = false
        private set

    /**
     * shouldExport 后：export→逐平台加密→PUT（含墓碑）。
     * @param freshTimestamp 换钥重推时信封 updatedAt
     *  刷新为当前时刻：记录本身没变、只是换了共用
     *  密钥重新加密，旧 updatedAt 会被服务端已有
     *  记录 409 挡下，其他端永远拉不到本机好会话。
     */
    fun pushExported(freshTimestamp: Boolean = false): Boolean {
        if (!isLvguoLoggedIn()) return false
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
        val key = keyStore.keyOrCreate()
        var conflict = false
        var pushed = 0
        for (i in 0 until records.length()) {
            val record = records.optJSONObject(i) ?: continue
            val platform = record.optString("platform")
                .ifEmpty { record.optString("accountId") }
            if (platform.isEmpty()) continue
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
                409 -> conflict = true
                else -> Unit
            }
        }
        DiaryStore.add(
            "会话同步上传：${records.length()}条 成功$pushed" +
                if (conflict) " 有冲突改拉取" else "",
        )
        // 409 = 服务端已有更新，改走拉取 import 不强推
        if (conflict) pullAndImport()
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
                keyStore.markEnvelopeSynced(key)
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

    /** 启动/前台/绿果登录后：元数据比本地新才拉密文。 */
    fun pullAndImport(): Boolean {
        if (!isLvguoLoggedIn()) return false
        lastKeyMismatch = false
        val metadata = getMetadata() ?: return false
        val key = keyStore.read()
        if (key == null) {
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
            return false
        }
        val local = localVersions()
        val toImport = JSONArray()
        var undecryptable = 0
        for (i in 0 until metadata.length()) {
            val meta = metadata.optJSONObject(i) ?: continue
            val platform = meta.optString("platform")
            if (platform.isEmpty()) continue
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
            if (!newer && localVersion > 0L) continue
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
                DiaryStore.add(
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
        }
        if (undecryptable > 0 && toImport.length() == 0) {
            return false
        }
        if (toImport.length() == 0) return false
        val result = importRecords(toImport)
        DiaryStore.add("会话同步拉取导入：${toImport.length()}条")
        onImported(result)
        return result != null
    }
}

/**
 * 服务端密钥信封同步（iOS 168 syncKeyEnvelope 同口径）：
 * 绿果密码登录/注册成功后调用，密码只在本机派生包裹
 * 密钥。拉信封解包采纳三端共用密钥，或首台设备把本
 * 机密钥包裹上传；PUT 撞 409（另一端刚上传）重新拉
 * 取采纳不强覆盖，最多两轮。服务端无 /session-key
 * 端点时静默保留本机密钥、推送暂停，不影响登录。
 * 须在后台线程调用（PBKDF2 60 万轮）。
 */
class SessionKeyEnvelopeSync(
    private val keyStore: SessionSyncKeyStore,
    private val username: String,
    private val getEnvelope: () -> Pair<Int, JSONObject?>,
    private val putEnvelope: (JSONObject) -> Int,
) {
    /**
     * @return 采纳后密钥是否变化（变化时调用方需用新
     * 密钥把本地记录重推一遍，旧 updatedAt 会被服务端
     * 409 挡下不覆盖更新的会话）
     */
    fun sync(password: String): Boolean {
        if (username.isEmpty() || password.isEmpty()) {
            return false
        }
        repeat(2) {
            val (status, envelope) = getEnvelope()
            when (status) {
                200 -> {
                    if (envelope == null) return false
                    val base = envelope.optLong("updatedAt")
                    val adopted = SessionSyncCrypto
                        .unwrapKeyEnvelope(
                            envelope, password, username,
                        )
                    if (adopted != null) {
                        val changed = keyStore.read()
                            ?.contentEquals(adopted) != true
                        keyStore.storeKey(adopted)
                        keyStore.markEnvelopeSynced(adopted)
                        DiaryStore.add(
                            if (changed) {
                                "会话同步：已拉取密钥信封" +
                                    "并采纳三端共用密钥"
                            } else {
                                "会话同步：密钥信封已确认" +
                                    "，三端共用密钥一致"
                            },
                        )
                        if (changed) {
                            keyStore.markReexportPending()
                        }
                        return changed
                    }
                    // 解不开 = 管理员重置过密码/信封损坏。
                    // 密码刚在服务端验过是对的：本机还有
                    // 密钥就用新密码重新包裹同一把（会话
                    // 密文继续可用），没有才生成新密钥
                    val key = keyStore.keyOrCreate()
                    when (upload(key, password, base)) {
                        200 -> {
                            keyStore.markEnvelopeSynced(key)
                            DiaryStore.add(
                                "会话同步：旧密钥信封已用" +
                                    "当前密码重新包裹上传",
                            )
                            return false
                        }
                        409 -> Unit // 继续下一轮拉取采纳
                        else -> return false
                    }
                }
                404 -> {
                    // 无信封（或服务端还没上端点）：首台
                    // 设备上传本机密钥；端点不存在时 PUT
                    // 同样 404，保留本机密钥不报错
                    val key = keyStore.keyOrCreate()
                    when (upload(key, password, 0L)) {
                        200 -> {
                            keyStore.markEnvelopeSynced(key)
                            DiaryStore.add(
                                "会话同步：已上传密钥信封" +
                                    "，其他端登录绿果账号" +
                                    "即同密钥",
                            )
                            return false
                        }
                        404, 405 -> {
                            DiaryStore.add(
                                "会话同步：服务端尚无密钥" +
                                    "信封端点，推送暂停待" +
                                    "服务端升级",
                            )
                            return false
                        }
                        409 -> Unit
                        else -> return false
                    }
                }
                else -> {
                    DiaryStore.add(
                        "会话同步：密钥信封拉取失败" +
                            "（状态 $status），保留本机密钥",
                    )
                    return false
                }
            }
        }
        return false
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
