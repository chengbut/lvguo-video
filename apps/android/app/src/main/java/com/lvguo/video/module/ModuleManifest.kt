package com.lvguo.video.module

import org.json.JSONObject

/** 模块校验/运行错误，message 直接可展示给用户（对齐 iOS ModuleValidationError 文案）。 */
class ModuleException(
    message: String,
    // 364 源冷却结构化字段：retryAfterMs>0 或 code 为
    // cooldown/verify/need_login 时宿主停自动重试并倒计时，
    // 不再只靠文案猜（旧源不带字段时宿主文案兜底）
    val retryAfterMs: Long = 0L,
    val code: String = "",
) : Exception(message)

/**
 * 模块清单：与 iOS ModuleManifest.swift / Go 核心 ModuleManifest 同构。
 * 模块包 = zip（manifest.json + main.js，位于包根目录或唯一一层文件夹内），
 * 安装后落盘为 filesDir/modules/<id>/manifest.json + main.js（见 ModuleStore）。
 */
data class ModuleManifest(
    val id: String = "",
    val name: String = "",
    val version: String = "",
    val description: String = "",
    val runtime: String = "",
    val api: Int = 0,
    val hosts: List<String> = emptyList(),
    val capabilities: List<String> = emptyList(),
    /** Go 侧为 *bool：缺失即校验失败，用可空保留这一语义。 */
    val adult: Boolean? = null,
    val group: String = "",
    val mediaAuthPaths: List<String> = emptyList(),
    /** 登录入口命令（可选）：非空表示模块声明登录入口，值是经 account 通道交给模块的命令名。
     *  登录页与流程归模块自身，宿主只预留入口，不收集任何第三方账号凭据。 */
    val loginEntry: String = "",
    /** 历史同步命令（可选）：非空表示模块能经 account 通道返回观看历史。 */
    val historySyncEntry: String = "",
    /** 榜单板声明（1.14，对齐 Go manifest.rankings；能力含 rankings 才消费）。 */
    val rankings: List<RankingBoard> = emptyList(),
    /**
     * 登录服务声明（模块 4.0.0 manifest.loginService）：模块自有
     * 域名登录页的 base 与访问令牌。域名带访问校验时每次请求
     * 必须带 sharecode 参数，缺了服务端直接 403「链接不完整」
     * （真机实测：其余参数/UA/请求头都不影响，唯独 sharecode
     * 缺失或错误必 403）。模块正常生成的登录地址自带该参数；
     * 宿主留这份声明是为了在地址缺参数时按清单补齐，而不是
     * 把令牌写死在宿主代码里。shareToken 只用于拼地址，绝不
     * 进日记/界面。
     */
    val loginServiceBase: String = "",
    val loginServiceShareToken: String = "",
    /** 369 爱优腾配套：externalPlayback 入口名（manifest
     *  externalPlayback:{entry}，可空只声明能力名）。 */
    val externalPlaybackEntry: String = "",
    /** 369 多账号槽位（manifest multiAccount:{accounts:[...]}
     *  或顶层 accounts，对齐 iOS ModuleAccountSlot）。 */
    val accountSlots: List<ModuleAccountSlot> = emptyList(),
    /** 440 单账号声明（manifest account{accountId/platform/
     *  cookieDomains/name}）：三新源一家一槽，accountId
     *  默认本家 moduleId。空=未声明。 */
    val singleAccountId: String = "",
    val singleAccountPlatform: String = "",
    val singleAccountName: String = "",
    val singleAccountCookieDomains: List<String> = emptyList(),
    /** 375 源声明 continuousFeed=false 即不提供推荐流
     *  （网飞猫）：宿主强制网格、收掉推荐流控件。缺失
     *  （null）保持旧口径可选，避免误伤未声明的旧源。 */
    val continuousFeed: Boolean? = null,
) {
    val forcedGrid: Boolean
        get() = continuousFeed == false ||
            hasWebPlayback || hasExternalPlayback
    /** 376 网页播放能力（绿果内官方网页）。 */
    val hasWebPlayback: Boolean
        get() = "webPlayback" in capabilities
    val hasExternalPlayback: Boolean
        get() = "externalPlayback" in capabilities ||
            externalPlaybackEntry.isNotEmpty()
    /** 440 单账号：能力声明或 account 单槽声明任一。 */
    val hasSingleAccount: Boolean
        get() = "singleAccount" in capabilities ||
            singleAccountId.isNotEmpty() ||
            singleAccountPlatform.isNotEmpty()
    /** 440 多账号只认能力且槽位>1：单账号源兼容
     *  accounts[1] 不再误判多账号（旧口径 size>1 单独
     *  成立会把兼容槽位当多账号）。 */
    val hasMultiAccount: Boolean
        get() = "multiAccount" in capabilities &&
            accountSlots.size > 1
    /** 440 单账号槽位（manifest 声明合成，未登录态；
     *  status 槽位合并时以 status 为准）。 */
    val singleAccountSlot: ModuleAccountSlot?
        get() = if (hasSingleAccount) {
            ModuleAccountSlot(
                id = singleAccountId.ifEmpty {
                    singleAccountPlatform.ifEmpty { id }
                },
                name = singleAccountName.ifEmpty { name },
                hosts = singleAccountCookieDomains,
            )
        } else {
            null
        }
    /** 440 cookie 域优先序：loginPage 给的域 >
     *  account.cookieDomains > manifest.hosts。退出清
     *  cookie 与登录导出同口径。 */
    fun cookieDomainsFor(
        accountId: String,
        loginPageDomains: List<String> = emptyList(),
    ): List<String> {
        if (loginPageDomains.isNotEmpty()) {
            return loginPageDomains
        }
        val slot = accountSlots.firstOrNull {
            it.id == accountId
        }
        if (slot != null && slot.hosts.isNotEmpty()) {
            return slot.hosts
        }
        if (hasSingleAccount &&
            singleAccountCookieDomains.isNotEmpty() &&
            (accountId.isEmpty() ||
                accountId == singleAccountId ||
                accountId == singleAccountPlatform ||
                accountId == id)
        ) {
            return singleAccountCookieDomains
        }
        // 平台槽位无域声明：按根域过滤 manifest.hosts，
        // 绝不把另两家域一起清/导出
        val root = when (accountId) {
            "tencent" -> "qq.com"
            "iqiyi" -> "iqiyi.com"
            "youku" -> "youku.com"
            else -> ""
        }
        if (root.isNotEmpty()) {
            val filtered = hosts.filter { raw ->
                val h = raw.trim().lowercase()
                    .removePrefix("*.")
                    .removePrefix(".")
                h == root || h.endsWith(".$root")
            }
            if (filtered.isNotEmpty()) return filtered
            return listOf(root)
        }
        return hosts
    }
    /** 429 爱优腾1.1.7先认VIP：vipStatus只读源缓存。 */
    val hasVipStatus: Boolean
        get() = "vipStatus" in capabilities ||
            "memberStatus" in capabilities
    // 440 精简：hasMemberPlayback/hasEmbedPlayback/
    // hasBorderlessPlayback/hasTrialMarking 零引用
    // getter 已删，能力字符串仍在 KNOWN_CAPABILITIES
    val hasLoginEntry: Boolean get() = loginEntry.isNotEmpty()
    val hasHistorySyncEntry: Boolean get() = historySyncEntry.isNotEmpty()

    /** 宿主不认识的能力（8.12：不拦安装，安装时记日记，见 ModuleStore）。 */
    val unknownCapabilities: List<String>
        get() = capabilities.filter { it !in KNOWN_CAPABILITIES }

    /** 与 Go allowsHost 对应：精确匹配或 `*.` 通配后缀。 */
    fun allowsHost(host: String): Boolean {
        val h = host.lowercase()
        for (raw in hosts) {
            val pattern = raw.trim().lowercase()
            if (pattern.startsWith("*.")) {
                if (h.endsWith(pattern.substring(1))) return true // 保留前导点
            } else if (pattern.isNotEmpty() && pattern == h) {
                return true
            }
        }
        return false
    }

    /** 与 Go parseModule 的校验一一对应（错误文案沿用 Go/iOS 侧中文）。 */
    fun validate() {
        if (!ID_PATTERN.matches(id)) {
            throw ModuleException("模块标识只能用小写字母、数字、下划线和连字符，最长 32 个字符")
        }
        if (name.isBlank()) throw ModuleException("模块缺少名称")
        if (runtime != "js") throw ModuleException("不支持的模块运行时 $runtime")
        if (api <= 0) {
            throw ModuleException("模块缺少接口版本声明（manifest.api），当前应用支持接口版本1和2")
        }
        if (api !in SUPPORTED_API_VERSIONS) {
            throw ModuleException("模块接口版本为 $api，当前应用支持1和2，请更新应用")
        }
        if (adult == null) throw ModuleException("模块缺少 adult 声明")
        // 未知能力不拦安装（iOS 修复轮 36）：宿主不认识的能力忽略即可
        val hasMediaAuth = capabilities.contains("mediaAuth")
        if (hasMediaAuth != mediaAuthPaths.isNotEmpty()) {
            throw ModuleException("媒体鉴权能力与 mediaAuthPaths 须同时声明")
        }
        for (path in mediaAuthPaths) {
            if (!path.startsWith("/")) {
                throw ModuleException("mediaAuthPaths 的每一项须以 / 开头")
            }
        }
    }

    companion object {
        // 宿主当前接口版本（接口2为接口1的超集，见
        // docs/CONTRACT.md）：同时支持1和2，旧模块
        // api:1 继续兼容，api:2 走同一加载/分类/详情/
        // 取流链，不设额外门控（手机/TV 共用本契约）
        const val API_VERSION = 2
        val SUPPORTED_API_VERSIONS = listOf(1, 2)
        const val MANIFEST_LIMIT = 64 shl 10

        val KNOWN_CAPABILITIES: Set<String> = setOf(
            "search", "account", "suggestions", "recommendations", "danmaku",
            "devices", "rankings", "seasons", "cover", "metadata", "catalogState",
            "mediaAuth", "login", "historySync", "history",
            // 模块 4.0.0 实际声明的能力名（accountApi 自描述清单
            // 对应动作 loginPage/dailySync 等），认下来免得安装
            // 日记误报「未知能力」
            "loginPage", "qualityCheck", "dailySync",
            "syncBidirectional", "officialQuality", "cookieExport", "sendCode",
            "pageFetch", "follow", "favorites", "shortVideo",
            // 362 抖音源 1.0.15 comments 能力（评论/预取/发表）
            "shortVideoMode", "comments",
            // 369 爱优腾源：官方App外部播放 + 多账号
            "externalPlayback", "multiAccount", "webPlayback",
            // 440 三新源单账号能力
            "singleAccount",
            // 429 爱优腾1.1.7全能力认下并消费，不再忽略
            "webNativeHints", "qrLoginHints", "sessionSync",
            "sharedDeviceSlot", "longLogin", "librarySync",
            "loginVerify", "vipStatus", "memberStatus",
            "fixedDeviceFingerprint", "officialPlaybackInfo",
            "antiRisk", "originalPagePlayback", "memberPlayback",
            // 433 爱优腾1.1.9：embed/无边框/试看标记，
            // 宿主已消费（embed路线/藏边框/trialInfo门控），
            // 不再报未知能力忽略
            "embedPlayback", "borderlessPlayback", "trialMarking",
        )

        private val ID_PATTERN = Regex("^[a-z0-9][a-z0-9_-]{0,31}$")

        fun parse(data: ByteArray): ModuleManifest {
            if (data.size > MANIFEST_LIMIT) throw ModuleException("manifest.json 过大")
            val dict = try {
                JSONObject(String(data, Charsets.UTF_8))
            } catch (e: Exception) {
                throw ModuleException("manifest.json 无法解析")
            }
            return parse(dict)
        }

        fun parse(dict: JSONObject): ModuleManifest {
            val manifest = ModuleManifest(
                id = ModuleJson.str(dict.opt("id")),
                name = ModuleJson.str(dict.opt("name")),
                version = ModuleJson.str(dict.opt("version")),
                description = ModuleJson.str(dict.opt("description")),
                runtime = ModuleJson.str(dict.opt("runtime")),
                api = ModuleJson.int(dict.opt("api")),
                // 数组条数上限，防单字段塞满条目拖慢 allowsHost 逐条匹配
                hosts = ModuleJson.stringArray(dict.opt("hosts")).take(256),
                capabilities = ModuleJson.stringArray(dict.opt("capabilities")).take(64),
                adult = if (dict.opt("adult") is Boolean) dict.optBoolean("adult") else null,
                group = ModuleJson.str(dict.opt("group")),
                mediaAuthPaths = ModuleJson.stringArray(dict.opt("mediaAuthPaths")).take(256),
                loginEntry = ModuleJson.str(dict.opt("loginEntry")),
                historySyncEntry = ModuleJson.str(dict.opt("historySyncEntry")),
                rankings = RankingBoard.parseManifest(
                    dict.opt("rankings"),
                    ModuleJson.str(dict.opt("id")),
                ),
                loginServiceBase = ModuleJson.str(
                    dict.optJSONObject("loginService")?.opt("base"),
                ),
                loginServiceShareToken = ModuleJson.str(
                    dict.optJSONObject("loginService")?.opt("shareToken"),
                ),
                externalPlaybackEntry = ModuleJson.str(
                    dict.optJSONObject("externalPlayback")?.opt("entry"),
                ),
                accountSlots = ModuleAccountSlot.parseList(
                    dict.optJSONObject("multiAccount")
                        ?.opt("accounts") ?: dict.opt("accounts"),
                ).ifEmpty {
                    // 440 单账号 account{...} 合成单槽位，
                    // 宿主各链（cookie域/槽位行/核验键）
                    // 不必再分叉读 manifest 原始字段
                    ModuleAccountSlot.parseSingleAccount(
                        dict.optJSONObject("account"),
                        ModuleJson.str(dict.opt("id")),
                        ModuleJson.str(dict.opt("name")),
                    )?.let { listOf(it) } ?: emptyList()
                },
                singleAccountId = ModuleJson.str(
                    dict.optJSONObject("account")
                        ?.opt("accountId"),
                ),
                singleAccountPlatform = ModuleJson.str(
                    dict.optJSONObject("account")
                        ?.opt("platform"),
                ),
                singleAccountName = ModuleJson.str(
                    dict.optJSONObject("account")?.opt("name"),
                ).ifEmpty {
                    ModuleJson.str(
                        dict.optJSONObject("account")
                            ?.opt("label"),
                    )
                },
                singleAccountCookieDomains =
                    ModuleJson.stringArray(
                        dict.optJSONObject("account")
                            ?.opt("cookieDomains"),
                    ).take(64),
                continuousFeed = if (dict.opt("continuousFeed")
                    is Boolean
                ) {
                    dict.optBoolean("continuousFeed")
                } else {
                    null
                },
            )
            manifest.validate()
            return manifest
        }
    }
}

/** 369 多账号槽位（对齐 iOS ModuleAccountSlot）：一个源内
 *  多个平台账号（腾讯/爱奇艺/优酷）各自登录态。manifest
 *  声明槽位、status.accounts 回登录态，宿主合并展示；
 *  登录/退出经 accountEntry 带 {accountId, platform}。 */
data class ModuleAccountSlot(
    val id: String = "",
    val name: String = "",
    val loggedIn: Boolean = false,
    val accountName: String = "",
    /** 411 该平台头像（源 status.accounts[].avatar）。 */
    val avatarUrl: String = "",
    /** 该平台 cookie 域（manifest accounts[].hosts/
     *  cookieDomains，退出/登录只清本平台域）。 */
    val hosts: List<String> = emptyList(),
    /** 429 会员认领：known=false源未确认不猜；isVip只认真信号。 */
    val vipKnown: Boolean = false,
    val isVip: Boolean = false,
    val vipLabel: String = "",
    val vipExpiresAt: Long = 0L,
    /** 440 登录证据（源 status hasLoginEvidence/
     *  loginEvidence/evidence 任一真）：证据门认它，
     *  单账号无昵称头像时不误降未登录。 */
    val hasLoginEvidence: Boolean = false,
) {
    companion object {
        /** 429 会员字段统一解析：vip/member/vipStatus/
         *  memberStatus 对象或平铺 isVip/isMember/vipLabel/
         *  vipTier。unknown/非会员/过期一律不认VIP不猜；
         *  known只在源明确表态时真。返回
         *  (known,isVip,label,expiresAtMs)。 */
        fun parseVip(entry: JSONObject):
            List<Any> {
            val objs = listOfNotNull(
                entry.optJSONObject("vip"),
                entry.optJSONObject("member"),
                entry.optJSONObject("vipStatus"),
                entry.optJSONObject("memberStatus"),
                entry,
            )
            var known = false
            var isVip = false
            var label = ""
            var expires = 0L
            // 439 unknown 不覆盖 VIP：源未认时常回
            // status=unknown+isVip=false 占位，旧版
            // Boolean false 直接判 known=true 非会员，
            // 合并时覆盖已认 VIP。显式 unknown 且无
            // 正向 VIP 信号时整份按未表态（known=false）
            var explicitUnknown = false
            var positiveVip = false
            for (o in objs) {
                if (label.isEmpty()) {
                    // 439 去掉 type/level：webPlayback 的
                    // type=web 等会被误当会员标签判 known
                    label = listOf(
                        "vipLabel", "label", "tier",
                        "vipTier", "memberTier",
                        "vipLevel",
                    ).firstNotNullOfOrNull { k ->
                        ModuleJson.str(o.opt(k)).trim()
                            .takeIf { it.isNotBlank() }
                    } ?: ""
                }
                if (expires == 0L) {
                    for (k in listOf(
                        "expiresAt", "vipExpiresAt",
                        "expireAt", "endTime", "vipEndTime",
                    )) {
                        val v = o.opt(k)
                        val n = when (v) {
                            is Number -> v.toLong()
                            is String -> v.toLongOrNull() ?: 0L
                            else -> 0L
                        }
                        if (n > 0) {
                            expires = if (n < 10_000_000_000L) {
                                n * 1000L
                            } else n
                            break
                        }
                    }
                }
                for (k in listOf(
                    "known", "vipKnown", "recognized",
                    "vipRecognized",
                )) {
                    if (o.has(k)) {
                        if (ModuleJson.bool(o.opt(k))) {
                            known = true
                        } else {
                            explicitUnknown = true
                        }
                    }
                }
                for (k in listOf(
                    "isVip", "isMember", "vip", "member",
                    "is_vip",
                )) {
                    val v = o.opt(k)
                    if (v is Boolean) {
                        known = true
                        if (v) {
                            isVip = true
                            positiveVip = true
                        }
                    }
                }
                val st = listOf(
                    "status", "state", "vipStatus",
                    "memberStatus",
                ).firstNotNullOfOrNull { k ->
                    (o.opt(k) as? String)?.trim()
                        ?.takeIf { it.isNotBlank() }
                }?.lowercase() ?: ""
                if (st == "unknown" || st == "未知") {
                    explicitUnknown = true
                }
                if (st.isNotEmpty() && st != "unknown") {
                    known = true
                    if (st in setOf(
                            "vip", "svip", "member", "active",
                            "gold", "platinum", "premium",
                        ) || "vip" in st && "non" !in st &&
                        "not" !in st
                    ) {
                        isVip = true
                        positiveVip = true
                    }
                }
            }
            val low = label.lowercase()
            if (low.isNotEmpty() && low != "unknown" &&
                "未知" !in label
            ) {
                known = true
                if (("vip" in low || "svip" in low ||
                        "会员" in label || "黄金" in label ||
                        "白金" in label) &&
                    "非会员" !in label && "未开通" !in label &&
                    "过期" !in label && "expired" !in low
                ) {
                    isVip = true
                    positiveVip = true
                }
            }
            if (label.isNotBlank() &&
                (label.lowercase() == "unknown" ||
                    "未知" in label)
            ) {
                explicitUnknown = true
            }
            // 439 显式 unknown 且无正向信号：未表态，
            // 不覆盖已认 VIP（合并层据 known=false 保旧）
            if (explicitUnknown && !positiveVip) {
                known = false
                isVip = false
                label = ""
            }
            if (expires > 0 &&
                expires < System.currentTimeMillis()
            ) {
                known = true
                isVip = false
            }
            if (!known) {
                isVip = false
                label = ""
            }
            return listOf(known, isVip, label, expires)
        }

        /** 440 manifest account{accountId/platform/
         *  cookieDomains/name} 解析为单槽位；id 缺省
         *  platform、再缺省 moduleId（默认本家）。 */
        fun parseSingleAccount(
            account: JSONObject?,
            moduleId: String,
            moduleName: String,
        ): ModuleAccountSlot? {
            if (account == null) return null
            val id = listOf(
                "accountId", "platform", "id", "key",
            ).firstNotNullOfOrNull { key ->
                ModuleJson.str(account.opt(key))
                    .takeIf { it.isNotBlank() }
            } ?: moduleId.takeIf { it.isNotBlank() }
                ?: return null
            // slotCount>1 是多账号声明，不合成单槽
            val slotCount = ModuleJson.int(
                account.opt("slotCount"),
            )
            if (slotCount > 1) return null
            return ModuleAccountSlot(
                id = id,
                name = listOf(
                    "name", "label", "platformName",
                ).firstNotNullOfOrNull { key ->
                    ModuleJson.str(account.opt(key))
                        .takeIf { it.isNotBlank() }
                } ?: moduleName.ifEmpty { id },
                hosts = ModuleJson.stringArray(
                    account.opt("cookieDomains")
                        ?: account.opt("hosts"),
                ).take(64),
            )
        }

        fun parseList(value: Any?): List<ModuleAccountSlot> {
            val arr = value as? org.json.JSONArray ?: return emptyList()
            val seen = HashSet<String>()
            val out = ArrayList<ModuleAccountSlot>()
            for (i in 0 until minOf(arr.length(), 16)) {
                val entry = arr.opt(i)
                val slot = when (entry) {
                    is String -> entry.trim().takeIf { it.isNotEmpty() }
                        ?.let { ModuleAccountSlot(id = it, name = it) }
                    is JSONObject -> {
                        val id = listOf(
                            "accountId", "platform", "id", "key",
                        ).firstNotNullOfOrNull { key ->
                            ModuleJson.str(entry.opt(key))
                                .takeIf { it.isNotBlank() }
                        } ?: ""
                        if (id.isEmpty()) {
                            null
                        } else {
                            val loggedIn = ModuleJson.bool(
                                entry.opt("loggedIn"),
                            ) || ModuleJson.bool(
                                entry.opt("isLoggedIn"),
                            )
                            // 昵称/头像也认 user/profile/account
                            // 嵌套（源同步回来的资料形状不一）
                            val nested = listOfNotNull(
                                entry,
                                entry.optJSONObject("user"),
                                entry.optJSONObject("profile"),
                                entry.optJSONObject("account"),
                            )
                            fun firstText(
                                keys: List<String>,
                            ): String {
                                for (obj in nested) {
                                    for (key in keys) {
                                        val v = ModuleJson.str(
                                            obj.opt(key),
                                        ).trim()
                                        if (v.isNotBlank()) {
                                            return v
                                        }
                                    }
                                }
                                return ""
                            }
                            val rawAvatar = firstText(
                                listOf(
                                    "avatar", "avatarUrl",
                                    "avatarURL", "avatar_url",
                                    "headImg", "headimgurl",
                                    "headUrl", "head_url",
                                    "userAvatar", "profileImage",
                                ),
                            )
                            // 头像规范化同单账号口径：协议
                            // 相对补 https、http 升 https，
                            // 非 http(s) 不进界面
                            val avatar = when {
                                rawAvatar.startsWith("//") ->
                                    "https:$rawAvatar"
                                rawAvatar.startsWith(
                                    "http://",
                                ) -> "https://" +
                                    rawAvatar.removePrefix(
                                        "http://",
                                    )
                                rawAvatar.startsWith(
                                    "https://",
                                ) -> rawAvatar
                                else -> ""
                            }
                            val vip = parseVip(entry)
                            ModuleAccountSlot(
                                id = id,
                                name = listOf(
                                    "name", "label", "platformName",
                                ).firstNotNullOfOrNull { key ->
                                    ModuleJson.str(entry.opt(key))
                                        .takeIf { it.isNotBlank() }
                                } ?: id,
                                loggedIn = loggedIn,
                                // 未登录强制清昵称/头像：源
                                // 退出/失效后 status 仍带旧
                                // 资料，界面不许未登录还摆
                                // 头像昵称误导（同单账号口径）
                                accountName = if (loggedIn) {
                                    firstText(
                                        listOf(
                                            "accountName",
                                            "nickname",
                                            "nickName",
                                            "userName",
                                            "displayName",
                                            "user_name",
                                            "screen_name",
                                        ),
                                    )
                                } else {
                                    ""
                                },
                                avatarUrl = if (loggedIn) {
                                    avatar
                                } else {
                                    ""
                                },
                                hosts = ModuleJson.stringArray(
                                    entry.opt("hosts")
                                        ?: entry.opt("cookieDomains"),
                                ).take(64),
                                vipKnown = loggedIn &&
                                    vip[0] as Boolean,
                                isVip = loggedIn &&
                                    vip[1] as Boolean,
                                vipLabel = if (loggedIn) {
                                    vip[2] as String
                                } else "",
                                vipExpiresAt = vip[3] as Long,
                                hasLoginEvidence = listOf(
                                    "hasLoginEvidence",
                                    "loginEvidence",
                                    "evidence",
                                ).any { k ->
                                    ModuleJson.bool(
                                        entry.opt(k),
                                    )
                                },
                            )
                        }
                    }
                    else -> null
                }
                if (slot != null && seen.add(slot.id)) out.add(slot)
            }
            return out
        }
    }
}
