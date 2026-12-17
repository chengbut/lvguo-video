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
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 三端会话同步宿主通用层（源契约 1.1.0，
 * HOST-SESSION-SYNC.md）：业务规则全在源里——登录证据、
 * 冲突裁决、墓碑、身份采纳宿主一概不判。宿主只提供：
 * 1) 加密存取：独立随机同步密钥 AES-256-GCM，密钥
 *    不进源、不进服务端明文、不用绿果密码派生；
 * 2) 同步通道：跟着绿果账号推/拉不透明密文信封；
 * 3) 注入 cookie：import 采纳后由调用方注入 WebView。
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
        store(key)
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
        store(key)
        return true
    }

    private fun store(key: ByteArray) {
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

    /** alg 字段值，与 iOS keyFingerprint 同口径。 */
    fun alg(key: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(key)
        val fingerprint = digest.take(8)
            .joinToString("") { "%02x".format(it) }
        return "AES-256-GCM;key=$fingerprint"
    }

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
    /** shouldExport 后：export→逐平台加密→PUT（含墓碑）。 */
    fun pushExported(): Boolean {
        if (!isLvguoLoggedIn()) return false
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
                .put("updatedAt", record.optLong("updatedAt"))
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

    /** 启动/前台/绿果登录后：元数据比本地新才拉密文。 */
    fun pullAndImport(): Boolean {
        if (!isLvguoLoggedIn()) return false
        val metadata = getMetadata() ?: return false
        val key = keyStore.read() ?: return false
        val local = localVersions()
        val toImport = JSONArray()
        for (i in 0 until metadata.length()) {
            val meta = metadata.optJSONObject(i) ?: continue
            val platform = meta.optString("platform")
            if (platform.isEmpty()) continue
            val remoteUpdated = meta.optLong("updatedAt")
            val remoteVersion = meta.optLong("version")
            val (localVersion, localUpdated) =
                local[platform] ?: (0L to 0L)
            val newer = remoteVersion > localVersion ||
                (remoteVersion == localVersion &&
                    remoteUpdated > localUpdated)
            if (!newer && localVersion > 0L) continue
            val envelope = getEnvelope(platform) ?: continue
            val record = SessionSyncCrypto.decrypt(
                key, moduleId, platform,
                envelope.optString("ciphertext"),
                envelope.optString("nonce"),
            ) ?: continue
            toImport.put(record)
        }
        if (toImport.length() == 0) return false
        val result = importRecords(toImport)
        DiaryStore.add("会话同步拉取导入：${toImport.length()}条")
        onImported(result)
        return result != null
    }
}
