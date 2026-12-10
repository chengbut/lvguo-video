package com.lvguo.video.data

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import java.io.File

/**
 * 下载目录选择（5.12，对齐 iOS Downloads.swift 的目录三档 +
 * 书签失效回落）：内部存储（filesDir，卸载即删）/ 应用可见
 * 外部目录（getExternalFilesDir，文件管理器可见、卸载即删，
 * 历史默认）/ 自定义文件夹（SAF 选目录，卸载保留）。
 *
 * 自定义目录的真实性边界：下载引擎全程按 java.io.File 读写
 * （Range 续传、MediaMuxer 合并、本地播放路径都依赖真实
 * 文件），所以 SAF 树 URI 必须能映射回真实路径才接受——
 * 主存储（primary:）可映射为 /storage/emulated/0/...，
 * 且要通过试写验证；SD 卡/云盘等无法映射或不可写的目录
 * 明确拒绝并保持原目录，不假装已切换。选目录时同时拿
 * 持久化 URI 授权，之后每次解析都校验授权仍在、目录仍
 * 可写，任一失效自动回落外部目录并记日记（同 iOS 书签
 * 失效回落语义），已有记录的 localPath 不动、文件不丢。
 */
enum class DownloadDirMode(val raw: String, val label: String) {
    INTERNAL("internal", "内部存储"),
    EXTERNAL("external", "应用可见目录"),
    CUSTOM("custom", "自定义文件夹");

    companion object {
        fun fromRaw(raw: String?): DownloadDirMode =
            entries.firstOrNull { it.raw == raw } ?: EXTERNAL
    }
}

object DownloadDirSettings {
    private const val PREFS = "download_dir"
    private const val KEY_MODE = "mode"
    private const val KEY_TREE_URI = "treeUri"

    /**
     * 运行中的下载引擎（DownloadStore 构造时自注册），
     * 设置页经此触发迁移，无需 AppState 中转。进程内单例
     * 引擎是既有事实（AppState 只建一份）。
     */
    @Volatile var store: DownloadStore? = null

    fun mode(context: Context): DownloadDirMode =
        DownloadDirMode.fromRaw(
            prefs(context).getString(KEY_MODE, null),
        )

    fun customTreeUri(context: Context): String =
        prefs(context).getString(KEY_TREE_URI, "") ?: ""

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(
            PREFS, Context.MODE_PRIVATE,
        )

    fun internalDir(context: Context): File =
        File(context.applicationContext.filesDir, "downloads")

    fun externalDir(context: Context): File {
        val app = context.applicationContext
        return File(
            app.getExternalFilesDir(null) ?: app.filesDir, "downloads",
        )
    }

    /**
     * 当前生效目录。自定义档每次都校验：持久授权还在 +
     * 可映射真实路径 + 目录可写；失效则回落外部目录、
     * 改回 external 档并记日记，绝不指向一个写不进去的
     * 目录让下载静默失败。
     */
    fun resolveDir(context: Context): File {
        val app = context.applicationContext
        return when (mode(app)) {
            DownloadDirMode.INTERNAL ->
                internalDir(app).apply { mkdirs() }
            DownloadDirMode.EXTERNAL ->
                externalDir(app).apply { mkdirs() }
            DownloadDirMode.CUSTOM -> {
                val dir = customDirOrNull(app)
                if (dir != null) {
                    dir.apply { mkdirs() }
                } else {
                    DiaryStore.add(
                        "下载目录：自定义文件夹授权失效或不可写，" +
                            "已回落应用可见目录",
                    )
                    saveMode(app, DownloadDirMode.EXTERNAL, "")
                    externalDir(app).apply { mkdirs() }
                }
            }
        }
    }

    /** 自定义目录当前是否可用（不触发回落，供设置页展示）。 */
    fun customDirOrNull(context: Context): File? {
        val app = context.applicationContext
        val uriText = customTreeUri(app)
        if (uriText.isEmpty()) return null
        val uri = runCatching { Uri.parse(uriText) }.getOrNull()
            ?: return null
        val granted = app.contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isWritePermission
        }
        if (!granted) return null
        val dir = treeUriToFile(uri) ?: return null
        return if (isWritableDir(dir)) dir else null
    }

    /**
     * SAF 树 URI → 真实路径。仅主存储可映射：
     * documentId 形如 "primary:Download/绿果"。其余
     * （SD 卡卷、云盘 provider）返回 null 由调用方拒绝。
     */
    fun treeUriToFile(uri: Uri): File? {
        val docId = runCatching {
            DocumentsContract.getTreeDocumentId(uri)
        }.getOrNull() ?: return null
        val parts = docId.split(":", limit = 2)
        if (parts.size != 2 || parts[0] != "primary") return null
        val rel = parts[1].trim('/')
        val root = Environment.getExternalStorageDirectory()
        return if (rel.isEmpty()) root else File(root, rel)
    }

    /** 目录可写试写（建目录 + 写删探针文件）。 */
    fun isWritableDir(dir: File): Boolean = runCatching {
        if (!dir.exists()) dir.mkdirs()
        if (!dir.isDirectory) return false
        val probe = File(dir, ".lvguo-write-probe")
        probe.writeText("ok")
        val ok = probe.isFile
        probe.delete()
        ok
    }.getOrDefault(false)

    private fun saveMode(
        context: Context,
        mode: DownloadDirMode,
        treeUri: String,
    ) {
        prefs(context).edit()
            .putString(KEY_MODE, mode.raw)
            .putString(KEY_TREE_URI, treeUri)
            .apply()
    }

    /**
     * 切换目录并迁移已有下载文件。返回给用户看的结果文案；
     * 失败时保持原目录与原文件不动。迁移本体在
     * DownloadStore.migrateDownloadsTo（持记录锁、逐文件
     * 复制校验后删源、更新 localPath）。
     */
    fun switchTo(
        context: Context,
        mode: DownloadDirMode,
        treeUri: Uri? = null,
    ): String {
        val app = context.applicationContext
        val engine = store
            ?: return "下载引擎尚未就绪，请稍后再试"
        val target: File
        var uriText = ""
        when (mode) {
            DownloadDirMode.INTERNAL -> target = internalDir(app)
            DownloadDirMode.EXTERNAL -> target = externalDir(app)
            DownloadDirMode.CUSTOM -> {
                val uri = treeUri ?: return "未选择文件夹"
                // 先拿持久授权（重启后仍有效），拿不到就拒绝
                val taken = runCatching {
                    app.contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                    )
                    true
                }.getOrDefault(false)
                if (!taken) return "无法取得该文件夹的长期授权，未切换"
                val dir = treeUriToFile(uri)
                    ?: return "这个位置无法作为下载目录" +
                        "（仅支持手机内部存储里的文件夹），未切换"
                if (!isWritableDir(dir)) {
                    return "该文件夹不可写，未切换"
                }
                target = dir
                uriText = uri.toString()
            }
        }
        if (target.canonicalPath ==
            engine.downloadDir.canonicalPath
        ) {
            saveMode(app, mode, uriText)
            return "已是当前下载目录：${mode.label}"
        }
        val result = engine.migrateDownloadsTo(target)
        if (!result.ok) return result.message
        saveMode(app, mode, uriText)
        DiaryStore.add(
            "下载目录已切换到${mode.label}：${target.absolutePath}" +
                "（迁移 ${result.movedFiles} 个文件）",
        )
        return result.message
    }
}
