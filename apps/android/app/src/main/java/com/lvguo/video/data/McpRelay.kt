package com.lvguo.video.data

import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * 516 MCP 安全中继（手机主动连，不开公网口）：
 * - 手机每 15 秒主动 POST 自有 lvguo-sync
 *   /mcp-relay/poll 取命令，绿果账号令牌鉴权；
 * - 命令由黄豆经服务端管理员强令牌下发，带
 *   commandId + 过期时刻，手机去重防重放；
 * - 执行走 McpServer.handleRpc 同一分发（记录
 *   类只读、界面调整白名单、18+ 隔离不变）；
 * - 结果 POST /mcp-relay/result 回写；未登录或
 *   服务端未部署时静默退避，不弹窗不阻塞播放；
 * - 界面无入口、无配置，老板零填写。
 */
object McpRelay {
    private val pool = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "lvguo-mcp-relay").apply { isDaemon = true }
    }
    @Volatile private var started = false
    private val doneIds = LinkedHashSet<String>()

    @Synchronized
    fun start(sync: LvguoSyncClient) {
        if (started) return
        started = true
        pool.execute {
            var failStreak = 0
            while (true) {
                val ok = runCatching { pollOnce(sync) }
                    .getOrDefault(false)
                failStreak = if (ok) 0 else minOf(failStreak + 1, 4)
                val waitMs = if (ok) 15_000L
                    else minOf(15_000L shl failStreak, 300_000L)
                runCatching { Thread.sleep(waitMs) }
            }
        }
    }

    private fun pollOnce(sync: LvguoSyncClient): Boolean {
        val resp = sync.mcpRelayPoll() ?: return false
        val commands = resp.optJSONArray("commands") ?: return true
        for (i in 0 until commands.length()) {
            val cmd = commands.optJSONObject(i) ?: continue
            val commandId = cmd.optString("commandId")
            if (commandId.isEmpty()) continue
            val duplicate = synchronized(doneIds) {
                if (commandId in doneIds) {
                    true
                } else {
                    doneIds.add(commandId)
                    while (doneIds.size > 200) {
                        doneIds.remove(doneIds.first())
                    }
                    false
                }
            }
            if (duplicate) continue
            val expiresAt = cmd.optLong("expiresAt", 0L)
            val result: JSONObject = if (
                expiresAt > 0 && System.currentTimeMillis() > expiresAt
            ) {
                JSONObject().put("error", "command expired")
            } else {
                val rpc = cmd.optJSONObject("rpc") ?: JSONObject()
                runCatching {
                    JSONObject(McpServer.handleRpc(rpc))
                }.getOrElse {
                    JSONObject().put("error", "execute failed")
                }
            }
            sync.mcpRelayResult(commandId, result)
        }
        return true
    }
}
