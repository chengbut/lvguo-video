package com.lvguo.video.data

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * 511 18+ 站源门（对齐 iOS 资源页 18+ 站源卡）：
 * 默认隐藏；没设密码不许开启，首次开启必须先设密码，
 * 取消设置开关保持关闭。密码只以加盐哈希存本机，
 * 不存明文。解锁一次管 7 天：成功落盘到期时间，
 * 7 天内重启应用仍显示，过期自动隐藏；关闭显示开关
 * 立即隐藏并清到期时间。当前源为 18+ 时开应用输错
 * 三次密码，自动切换到首选源（默认绿果视频）；忘记
 * 密码时可在开应用密码页切换到首选源。
 *
 * 旧版（496）密码以 hashCode 无盐存 "hash" 键：校验
 * 时兼容旧值，输对即升级为加盐哈希并删旧键，不让
 * 存量用户被锁在门外。
 */
class AdultGate(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(
            PREFS, Context.MODE_PRIVATE,
        )

    val hasPassword: Boolean
        get() = prefs.getString(KEY_HASH, "").isNullOrEmpty()
            .not() ||
            prefs.getString(KEY_LEGACY_HASH, "")
                .isNullOrEmpty().not()

    init {
        // 冷启动恢复 7 天解锁态（过期顺手清掉），
        // 让只读 sessionUnlocked 的旧口径也不误判
        isUnlocked()
    }

    /** 解锁到期时刻（毫秒，0=未解锁/已清）。 */
    val unlockExpiresAt: Long
        get() = prefs.getLong(KEY_UNLOCK_EXPIRES, 0L)

    /**
     * 当前是否已解锁：到期时间未过且已设密码才算，
     * 7 天内重启仍显示；过期自动隐藏并清到期时间
     * （含应用常驻跨过到期点，下一次判定即隐藏）。
     * 无到期时间的旧会话标记不认（解锁成功必落盘）。
     */
    fun isUnlocked(): Boolean {
        val expires = unlockExpiresAt
        if (expires > System.currentTimeMillis() &&
            hasPassword
        ) {
            sessionUnlocked = true
            return true
        }
        if (expires != 0L) {
            prefs.edit().remove(KEY_UNLOCK_EXPIRES).apply()
        }
        sessionUnlocked = false
        return false
    }

    /** 解锁成功：到期时间落盘为 7 天后。没设密码
     *  不许解锁（防绕过首次先设密码）。 */
    fun grantUnlock() {
        if (!hasPassword) {
            sessionUnlocked = false
            return
        }
        prefs.edit().putLong(
            KEY_UNLOCK_EXPIRES,
            System.currentTimeMillis() + UNLOCK_WINDOW_MS,
        ).apply()
        sessionUnlocked = true
    }

    /** 关闭显示开关：立即隐藏并清到期时间。 */
    fun lock() {
        sessionUnlocked = false
        prefs.edit().remove(KEY_UNLOCK_EXPIRES).apply()
    }

    /** 面容/指纹解锁开关（默认开，同 iOS 截图）。 */
    var biometricEnabled: Boolean
        get() = prefs.getBoolean(KEY_BIOMETRIC, true)
        set(value) {
            prefs.edit().putBoolean(KEY_BIOMETRIC, value)
                .apply()
        }

    /** 首选源 id（默认绿果视频 lvguo）。 */
    var preferredSourceId: String
        get() = prefs.getString(KEY_PREFERRED, "")
            ?.ifEmpty { DEFAULT_PREFERRED }
            ?: DEFAULT_PREFERRED
        set(value) {
            prefs.edit().putString(KEY_PREFERRED, value)
                .apply()
        }

    /** 输错次数（落盘：关弹窗/杀进程重开不清零，
     *  防 4 位密码靠反复重开弹窗无限试；输对清零）。 */
    val failedAttempts: Int
        get() = prefs.getInt(KEY_FAILS, 0)

    fun recordFailure(): Int {
        val next = failedAttempts + 1
        prefs.edit().putInt(KEY_FAILS, next).apply()
        return next
    }

    private fun resetFailures() {
        if (failedAttempts != 0) {
            prefs.edit().remove(KEY_FAILS).apply()
        }
    }

    /** 面容/指纹解锁成功：解锁 7 天+输错清零。
     *  调用方须先确认已设密码，没设密码不许走指纹
     *  绕过「首次开启必须先设密码」。 */
    fun unlockByBiometric() {
        resetFailures()
        grantUnlock()
    }

    /** 设/改密码：新盐+迭代哈希落盘，旧无盐键清掉。
     *  unlockSession=false 时只落盘不解锁（改密码
     *  中途取消/原本未解锁时不许变已解锁）；true
     *  时解锁 7 天（首次设置/已解锁改密码续期）。 */
    fun setPassword(
        password: String,
        unlockSession: Boolean = true,
    ): Boolean {
        // 长度下限由设置界面把关；此处只拒空白，
        // 免得存量旧短密码输对升级时被自己锁在门外
        if (password.isBlank()) {
            return false
        }
        val salt = ByteArray(16).also {
            SecureRandom().nextBytes(it)
        }
        val ok = prefs.edit()
            .putString(
                KEY_SALT,
                Base64.encodeToString(salt, Base64.NO_WRAP),
            )
            .putString(
                KEY_HASH,
                Base64.encodeToString(
                    hash(password, salt), Base64.NO_WRAP,
                ),
            )
            .remove(KEY_LEGACY_HASH)
            .remove(KEY_FAILS)
            .commit()
        if (ok && unlockSession) grantUnlock()
        return ok
    }

    /** 校验密码；旧无盐值输对即升级加盐哈希。
     *  unlockSession=false 只验不解锁（改密码验旧
     *  密码时用：新密码没设成/取消不许变已解锁，
     *  否则关弹窗重进资源页 18+ 已显示）。 */
    fun verify(
        password: String,
        unlockSession: Boolean = true,
    ): Boolean {
        val saltText = prefs.getString(KEY_SALT, "") ?: ""
        val hashText = prefs.getString(KEY_HASH, "") ?: ""
        if (saltText.isNotEmpty() && hashText.isNotEmpty()) {
            val salt = runCatching {
                Base64.decode(saltText, Base64.NO_WRAP)
            }.getOrNull() ?: return false
            val expected = runCatching {
                Base64.decode(hashText, Base64.NO_WRAP)
            }.getOrNull() ?: return false
            val ok = MessageDigest.isEqual(
                hash(password, salt), expected,
            )
            if (ok) {
                resetFailures()
                if (unlockSession) grantUnlock()
            }
            return ok
        }
        val legacy = prefs.getString(KEY_LEGACY_HASH, "")
            ?: ""
        if (legacy.isNotEmpty() &&
            password.hashCode().toString() == legacy
        ) {
            // 存量旧密码输对：当场升级加盐哈希
            return setPassword(password, unlockSession)
        }
        return false
    }

    private fun hash(
        password: String,
        salt: ByteArray,
    ): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256")
        var out = digest.digest(
            salt + password.toByteArray(Charsets.UTF_8),
        )
        // 迭代拉伸：离线爆破成本抬高，校验仍毫秒级
        repeat(10_000) {
            out = digest.digest(out + salt)
        }
        return out
    }

    companion object {
        private const val PREFS = "adult_gate"
        private const val KEY_SALT = "salt"
        private const val KEY_HASH = "hashV2"
        private const val KEY_LEGACY_HASH = "hash"
        private const val KEY_BIOMETRIC = "biometric"
        private const val KEY_PREFERRED = "preferredSource"
        private const val KEY_FAILS = "failedAttempts"
        private const val KEY_UNLOCK_EXPIRES = "unlockExpiresAt"

        /** 解锁一次管 7 天。 */
        private const val UNLOCK_WINDOW_MS =
            7L * 24 * 60 * 60 * 1000
        const val DEFAULT_PREFERRED = "lvguo"

        /**
         * 已解锁的进程内镜像（真相是落盘到期时间，
         * 见 isUnlocked/grantUnlock/lock；构造时按
         * 到期时间恢复，过期/关开关清掉）。
         */
        @Volatile
        var sessionUnlocked: Boolean = false
    }
}
