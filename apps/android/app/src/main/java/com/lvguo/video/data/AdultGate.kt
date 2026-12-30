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
 * 不存明文。521 解锁有效期 7 天（对齐 iOS）：指纹/
 * 输对密码/首次设密码写 unlockUntil=now+7天落盘，
 * 7 天内重启应用也显示，过期重新隐藏；关闭开关
 * lock() 立即隐藏并清零期限；改密码不续期。当前源为 18+
 * 时开应用输错三次密码，自动切换到首选源（默认
 * 绿果视频）；忘记密码时可在开应用密码页切换到首选源。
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

    init {
        // 521 重启后 AppState 仍读 companion 静态量
        // sessionUnlocked：构造时先从落盘期限同步，
        // 7 天内未过期即 true，不再误弹开应用密码页。
        // AppState 构造 AdultGate 在其判定点之前，
        // 资源页每次构造也顺带纠正过期/已锁状态。
        sessionUnlocked = isUnlocked
    }

    /** 解锁到期时刻（毫秒，0=未解锁/已关闭）。 */
    val unlockUntil: Long
        get() = prefs.getLong(KEY_UNLOCK_UNTIL, 0L)

    /** 521 是否在 7 天解锁期内（过期即重新隐藏）。 */
    val isUnlocked: Boolean
        get() = unlockUntil > System.currentTimeMillis()

    /** 解锁 7 天：期限落盘 + 兼容镜像置 true。 */
    fun unlock() {
        prefs.edit().putLong(
            KEY_UNLOCK_UNTIL,
            System.currentTimeMillis() + UNLOCK_DURATION_MS,
        ).commit()
        sessionUnlocked = true
    }

    /** 关闭开关：清零期限立即隐藏 + 镜像置 false。 */
    fun lock() {
        prefs.edit().remove(KEY_UNLOCK_UNTIL).commit()
        sessionUnlocked = false
    }

    /** 从落盘期限同步兼容镜像，返回当前解锁态。 */
    fun refreshSession(): Boolean {
        sessionUnlocked = isUnlocked
        return sessionUnlocked
    }

    val hasPassword: Boolean
        get() = prefs.getString(KEY_HASH, "").isNullOrEmpty()
            .not() ||
            prefs.getString(KEY_LEGACY_HASH, "")
                .isNullOrEmpty().not()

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
        unlock()
    }

    /** 设/改密码：新盐+迭代哈希落盘，旧无盐键清掉。
     *  unlockSession=true（首次设密码）同时解锁 7 天；
     *  unlockSession=false（改密码）只落盘，绝不触碰
     *  unlockUntil——改密码不续期、原来没解锁也不
     *  因改密码变解锁（中途取消同理）。 */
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
        val editor = prefs.edit()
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
        // 首次设密码与解锁期限同一次 commit 落盘，
        // 不留「密码已设、期限没写」的中间态
        if (unlockSession) {
            editor.putLong(
                KEY_UNLOCK_UNTIL,
                System.currentTimeMillis() +
                    UNLOCK_DURATION_MS,
            )
        }
        val ok = editor.commit()
        if (ok && unlockSession) sessionUnlocked = true
        return ok
    }

    /** 校验密码；旧无盐值输对即升级加盐哈希。
     *  unlockSession=true 输对解锁 7 天；
     *  unlockSession=false 只验不解锁不续期（改密码
     *  验旧密码时用：新密码没设成/取消不许已解锁，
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
                if (unlockSession) unlock()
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
        private const val KEY_UNLOCK_UNTIL = "unlockUntil"
        const val DEFAULT_PREFERRED = "lvguo"

        /** 521 解锁有效期 7 天（毫秒）。 */
        const val UNLOCK_DURATION_MS: Long =
            7L * 24 * 60 * 60 * 1000

        /**
         * 兼容镜像：AppState 判定点仍读此静态量，
         * 真值是落盘 unlockUntil。unlock() 置 true、
         * lock() 置 false、构造与 refreshSession()
         * 从 prefs 同步，重启后不再恒 false。
         */
        @Volatile
        var sessionUnlocked: Boolean = false
    }
}
