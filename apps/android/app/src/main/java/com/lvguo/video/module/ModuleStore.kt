package com.lvguo.video.module

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.util.zip.ZipInputStream

/** 已安装模块在资源页的一行（对齐 iOS InstalledModule）。 */
data class InstalledModule(
    val directoryName: String,
    val manifest: ModuleManifest? = null,
    val loadError: String = "",
    val enabled: Boolean = true,
) {
    val id: String get() = manifest?.id ?: directoryName
    val name: String get() = manifest?.name ?: directoryName
    val isUsable: Boolean get() = manifest != null
}

/**
 * 模块存储与管理：布局与 iOS/Go 核心一致——
 *   filesDir/modules/<id>/manifest.json, main.js  —— 已安装模块
 *   filesDir/module-state/module-<id>-<name>       —— host.loadState/saveState 落盘
 * 管理状态 {current, disabled} 存 SharedPreferences（iOS 为 library.json）。
 * 所有方法同步阻塞（文件 IO），调用方须在后台线程调用。
 */
class ModuleStore(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    val modulesDirectory: File = File(appContext.filesDir, "modules")
    val stateDirectory: File = File(appContext.filesDir, "module-state")

    @Volatile var modules: List<InstalledModule> = emptyList()
        private set
    @Volatile var currentSourceId: String = ""
        private set

    /**
     * 日记钩子（8.12）：AppState 注入 DiaryStore.add；模块层不直接
     * 依赖 data 层。安装时声明了未知能力经此留痕（对齐 iOS parse
     * 后记日记），不拦安装。
     */
    @Volatile var diaryNote: ((String) -> Unit)? = null

    private var disabledIds: Set<String> = emptySet()
    private val engines = HashMap<String, ModuleEngine>()

    init {
        modulesDirectory.mkdirs()
        stateDirectory.mkdirs()
        loadLibraryState()
        reload()
    }

    val currentModule: InstalledModule?
        get() = modules.firstOrNull {
            it.id == currentSourceId && it.enabled && it.isUsable
        }

    // MARK: - 列表与状态

    @Synchronized
    fun reload() {
        val loaded = ArrayList<InstalledModule>()
        val entries = modulesDirectory.listFiles()
            ?.filter { it.isDirectory }
            ?.sortedBy { it.name }
            .orEmpty()
        for (directory in entries) {
            val manifestFile = File(directory, "manifest.json")
            var manifest: ModuleManifest? = null
            var loadError = ""
            try {
                if (!manifestFile.isFile) throw ModuleException("模块缺少 manifest.json")
                if (manifestFile.length() > ModuleManifest.MANIFEST_LIMIT) {
                    throw ModuleException("manifest.json 过大")
                }
                manifest = ModuleManifest.parse(manifestFile.readBytes())
                if (!File(directory, "main.js").isFile) {
                    throw ModuleException("模块缺少 main.js")
                }
            } catch (e: Exception) {
                loadError = e.message ?: "模块清单无法解析"
                manifest = null
            }
            loaded.add(
                InstalledModule(
                    directoryName = directory.name,
                    manifest = manifest,
                    loadError = loadError,
                    enabled = directory.name !in disabledIds &&
                        (manifest?.id ?: directory.name) !in disabledIds,
                )
            )
        }
        // 511 旧 triple 强制隐藏：不进模块列表，
        // AppState 一次性变换后卸载目录
        modules = loaded.distinctBy { it.id }
            .filter { it.id != "triple" }
    }

    @Synchronized
    fun setCurrent(id: String) {
        if (id == "triple") return
        if (modules.none { it.id == id && it.isUsable }) return
        currentSourceId = id
        saveLibraryState()
    }

    @Synchronized
    fun setEnabled(id: String, enabled: Boolean) {
        disabledIds = if (enabled) disabledIds - id else disabledIds + id
        if (!enabled) closeEngine(id)
        saveLibraryState()
        reload()
    }

    @Synchronized
    fun uninstall(id: String) {
        closeEngine(id)
        File(modulesDirectory, id).deleteRecursively()
        // 模块状态一并清掉：host.saveState/cache 落盘文件里有
        // 账号会话与设备身份，只删模块目录的话重装同一模块会
        // 直接恢复旧登录态——卸载就该抹干净（覆盖安装升级走
        // installPackage，不动状态，会话保留）
        stateDirectory.listFiles()
            ?.filter {
                it.name.startsWith("module-$id-")
            }
            ?.forEach { it.delete() }
        disabledIds = disabledIds - id
        if (currentSourceId == id) currentSourceId = ""
        saveLibraryState()
        reload()
    }

    // MARK: - 安装

    /**
     * 安装一个 zip 包：包根目录或唯一一层文件夹里放 manifest.json + main.js
     * （与 Go modulePackageFiles / iOS preparePackage 一致）。返回装好的清单。
     */
    @Synchronized
    fun installPackage(data: ByteArray): ModuleManifest {
        if (data.size > PACKAGE_LIMIT) throw ModuleException("安装包超过 8 MB")
        // 先只读目录找 manifest 所在前缀（根或唯一一层文件夹）
        val entryNames = ArrayList<String>()
        ZipInputStream(ByteArrayInputStream(data)).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                if (!entry.isDirectory) entryNames.add(entry.name)
                entry = zip.nextEntry
            }
        }
        val prefixes = entryNames.mapNotNull { name ->
            when {
                name == "manifest.json" -> ""
                name.endsWith("/manifest.json") &&
                    name.removeSuffix("manifest.json").count { it == '/' } == 1 ->
                    name.removeSuffix("manifest.json")
                else -> null
            }
        }
        if (prefixes.size != 1) {
            throw ModuleException("安装包根目录或唯一的文件夹里应有 manifest.json 和 main.js")
        }
        val prefix = prefixes[0]
        val manifestData = extractEntry(data, prefix + "manifest.json", ModuleManifest.MANIFEST_LIMIT)
        val manifest = ModuleManifest.parse(manifestData)
        // 511 旧 triple 已下线，拒绝装回
        if (manifest.id in setOf(
                "triple", "tencent", "iqiyi", "youku",
            )
        ) {
            throw ModuleException("该模块已下线")
        }
        val codeData = extractEntry(data, prefix + "main.js", ENTRY_LIMIT)
        val directory = File(modulesDirectory, manifest.id)
        directory.mkdirs()
        // 341 先作废旧引擎，再以临时文件+改名落盘；
        // main.js 先换、manifest 最后换，避免崩溃/断电
        // 留下新版本号配旧代码或半截文件导致模块出错。
        closeEngine(manifest.id)
        // 341 覆盖前留旧版备份：新版探活失败可回滚，
        // 不把坏版钉死在盘上（旧版已丢、无从恢复）。
        val oldCode = File(directory, "main.js")
        val oldManifest = File(directory, "manifest.json")
        if (oldCode.isFile && oldManifest.isFile) {
            oldCode.copyTo(File(directory, "main.js.bak"), overwrite = true)
            oldManifest.copyTo(
                File(directory, "manifest.json.bak"), overwrite = true,
            )
        }
        val codeTmp = File(directory, "main.js.tmp")
        val manifestTmp = File(directory, "manifest.json.tmp")
        try {
            codeTmp.writeBytes(codeData)
            manifestTmp.writeBytes(manifestData)
            replaceFile(codeTmp, File(directory, "main.js"))
            replaceFile(manifestTmp, File(directory, "manifest.json"))
        } finally {
            codeTmp.delete()
            manifestTmp.delete()
        }
        reload()
        val unknown = manifest.unknownCapabilities
        if (unknown.isNotEmpty()) {
            diaryNote?.invoke(
                "模块 ${manifest.id} 声明了宿主未知的能力 " +
                    "[${unknown.joinToString(", ")}]，已忽略（不影响安装与使用）"
            )
        }
        return manifest
    }

    fun installPackage(input: InputStream): ModuleManifest {
        val data = input.use { stream ->
            val out = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = stream.read(buffer)
                if (read < 0) break
                out.write(buffer, 0, read)
                if (out.size() > PACKAGE_LIMIT) throw ModuleException("安装包超过 8 MB")
            }
            out.toByteArray()
        }
        return installPackage(data)
    }

    /** 解压单个条目，超限在解压过程中即中止（防 zip 炸弹）。 */
    private fun extractEntry(data: ByteArray, name: String, limit: Int): ByteArray {
        ZipInputStream(ByteArrayInputStream(data)).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                if (entry.name == name) {
                    val out = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = zip.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        if (out.size() > limit) {
                            throw ModuleException(
                                "${name.substringAfterLast('/')} 超过 ${limit shr 10} KB"
                            )
                        }
                    }
                    return out.toByteArray()
                }
                entry = zip.nextEntry
            }
        }
        throw ModuleException("安装包里缺少 ${name.substringAfterLast('/')}")
    }

    // MARK: - 运行时

    /** 当前站源的调用入口；没有可用模块时返回 null。 */
    fun currentEngine(): ModuleEngine? = currentModule?.let { engineFor(it.id) }

    /**
     * 任意已安装可用模块的调用入口（历史续播按条目自带模块 id 取，
     * 不要求它就是当前模块）。同模块共用一个 ModuleEngine 门面，
     * 门面内部是至多 4 个 Rhino 实例的运行时池（8.5，对齐 iOS
     * ModuleRuntimePool / Go moduleInstanceLimit），host.exclusive
     * 靠共享可重入锁跨实例串行。
     */
    @Synchronized
    fun engineFor(id: String): ModuleEngine? {
        val module = modules.firstOrNull { it.id == id && it.enabled && it.isUsable }
            ?: return null
        val manifest = module.manifest ?: return null
        engines[manifest.id]?.let { return it }
        val codeFile = File(File(modulesDirectory, manifest.id), "main.js")
        val code = try {
            codeFile.readText(Charsets.UTF_8)
        } catch (e: Exception) {
            return null
        }
        // 模块代码惰性加载：加载错误在首次调用时以原始错误透出
        val engine = ModuleEngine(manifest, code, stateDirectory, appContext)
        engines[manifest.id] = engine
        return engine
    }

    /** 新版探活成功后删旧版备份。 */
    @Synchronized
    fun discardBackup(id: String) {
        val directory = File(modulesDirectory, id)
        File(directory, "main.js.bak").delete()
        File(directory, "manifest.json.bak").delete()
    }

    /**
     * 新版探活失败回滚旧版；无备份（首次安装）返回 false。
     * main.js 先恢复、manifest 最后恢复，同安装口径。
     */
    @Synchronized
    fun rollbackPackage(id: String): Boolean {
        val directory = File(modulesDirectory, id)
        val codeBak = File(directory, "main.js.bak")
        val manifestBak = File(directory, "manifest.json.bak")
        if (!codeBak.isFile || !manifestBak.isFile) return false
        closeEngine(id)
        replaceFile(codeBak, File(directory, "main.js"))
        replaceFile(manifestBak, File(directory, "manifest.json"))
        reload()
        return true
    }

    /** 探活失败时作废引擎，下一次调用用全新实例重试。 */
    @Synchronized
    fun invalidateEngine(id: String) {
        closeEngine(id)
    }

    private fun replaceFile(source: File, target: File) {
        if (source.renameTo(target)) return
        // 个别文件系统跨目录/目标存在时 rename 失败：
        // 同目录临时文件正常不会走到这里，兜底复制后删源。
        source.copyTo(target, overwrite = true)
        source.delete()
    }

    @Synchronized
    private fun closeEngine(id: String) {
        engines.remove(id)?.close()
    }

    // MARK: - 管理状态落盘

    private fun loadLibraryState() {
        val text = prefs.getString(KEY_LIBRARY, null) ?: return
        val dict = try { JSONObject(text) } catch (e: Exception) { return }
        currentSourceId = ModuleJson.str(dict.opt("current"))
        disabledIds = ModuleJson.stringArray(dict.opt("disabled")).toSet()
    }

    private fun saveLibraryState() {
        val dict = JSONObject()
            .put("current", currentSourceId)
            .put("disabled", JSONArray(disabledIds.toList()))
        prefs.edit().putString(KEY_LIBRARY, dict.toString()).apply()
    }

    companion object {
        private const val PREFS_NAME = "lvguo_modules"
        private const val KEY_LIBRARY = "library"
        const val PACKAGE_LIMIT = 8 shl 20    // Go modulePackageBytes
        const val ENTRY_LIMIT = 4 shl 20      // Go moduleEntryBytes
    }
}
