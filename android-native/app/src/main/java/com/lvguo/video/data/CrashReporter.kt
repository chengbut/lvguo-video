package com.lvguo.video.data

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 崩溃取证（10.6，Android 等价物对齐 iOS
 * CrashDiagnosticsReporter + MetricKit 下次启动送达）：
 * UncaughtExceptionHandler 把崩溃栈同步落盘
 * filesDir/crash-last.txt（崩溃当下只做最小同步 IO，
 * 然后交回系统默认处理，进程照常死）；下次启动由
 * CrashInitProvider（清单 initOrder 抢在 Application/
 * Activity 前）读出、汇入日记（随日记上报链路走，
 * 同 iOS），并保留文件供诊断页查看，直到用户清除或
 * 下一次崩溃覆盖。
 *
 * 日记汇入用「应用崩溃：」前缀——不带「播放失败：」
 * 标记，不会误触发失败页上报钩子；上报仍由既有
 * 日记上报开关与触发规则决定，不新增外发通道。
 */
object CrashReporter {
    private const val FILE_NAME = "crash-last.txt"
    private const val DELIVERED_MARK = ".crash-delivered"
    private const val MAX_STACK_CHARS = 32_000

    @Volatile private var installed = false

    /** 幂等安装；provider 与任何早期入口都可调。 */
    @Synchronized
    fun install(context: Context) {
        val app = context.applicationContext
        if (installed) return
        installed = true
        // 上次崩溃送达要读文件+初始化日记，放后台线程，
        // 不堵 provider onCreate（主线程、Application 之前）；
        // 处理器本身先同步装好，送达慢一点不影响取证。
        Thread {
            runCatching { deliverPending(app) }
        }.apply {
            name = "crash-deliver"
            isDaemon = true
            start()
        }
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            runCatching { persist(app, thread, error) }
            // 交回系统默认处理（弹崩溃框/杀进程），不吞崩溃
            if (previous != null) {
                previous.uncaughtException(thread, error)
            } else {
                android.os.Process.killProcess(
                    android.os.Process.myPid(),
                )
            }
        }
    }

    private fun crashFile(context: Context): File =
        File(context.applicationContext.filesDir, FILE_NAME)

    private fun persist(
        context: Context,
        thread: Thread,
        error: Throwable,
    ) {
        val writer = StringWriter()
        error.printStackTrace(PrintWriter(writer))
        var stack = writer.toString()
        if (stack.length > MAX_STACK_CHARS) {
            stack = stack.take(MAX_STACK_CHARS) + "\n…（截断）"
        }
        val stamp = SimpleDateFormat(
            "yyyy-MM-dd HH:mm:ss", Locale.US,
        ).format(Date())
        val version = runCatching {
            val info = context.packageManager.getPackageInfo(
                context.packageName, 0,
            )
            val code = if (Build.VERSION.SDK_INT >= 28) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION") info.versionCode.toLong()
            }
            "${info.versionName} ($code)"
        }.getOrDefault("未知")
        val text = buildString {
            append("崩溃时间：$stamp\n")
            append("版本：$version\n")
            append(
                "设备：${Build.MANUFACTURER} ${Build.MODEL} " +
                    "Android ${Build.VERSION.RELEASE} " +
                    "(API ${Build.VERSION.SDK_INT})\n",
            )
            append("线程：${thread.name}\n")
            append(
                "异常：${error.javaClass.name}：" +
                    "${error.message ?: ""}\n\n",
            )
            append(stack)
        }
        // 同步直写（崩溃路径不能走异步/原子写队列），
        // 并清掉已送达标记，下次启动重新汇入日记
        crashFile(context).writeText(text)
        File(
            context.applicationContext.filesDir, DELIVERED_MARK,
        ).delete()
    }

    /**
     * 下次启动送达：把上次崩溃摘要汇入日记（全文留在
     * 文件里供诊断页看）。已送达过的不重复汇入。
     */
    fun deliverPending(context: Context) {
        val app = context.applicationContext
        val file = crashFile(app)
        if (!file.isFile) return
        val mark = File(app.filesDir, DELIVERED_MARK)
        if (mark.exists()) return
        val text = runCatching { file.readText() }.getOrNull()
            ?: return
        DiaryStore.init(app)
        val head = text.lines().take(5).joinToString("；")
        DiaryStore.add("应用崩溃（上次运行）：$head")
        // 栈顶若干帧一并进日记，够定位又不刷屏
        val frames = text.lines()
            .filter { it.trimStart().startsWith("at ") }
            .take(12)
        if (frames.isNotEmpty()) {
            DiaryStore.add(
                "崩溃栈顶：${frames.joinToString(" ⏎ ") { it.trim() }}",
            )
        }
        runCatching { mark.writeText("1") }
    }

    /** 诊断页展示用：上次崩溃全文，无则空串。 */
    fun pendingText(context: Context): String {
        val file = crashFile(context)
        if (!file.isFile) return ""
        return runCatching { file.readText() }.getOrDefault("")
    }

    fun clear(context: Context) {
        val app = context.applicationContext
        runCatching { crashFile(app).delete() }
        runCatching { File(app.filesDir, DELIVERED_MARK).delete() }
    }
}

/**
 * 抢在 Application.onCreate 前安装崩溃处理器并送达
 * 上次崩溃（清单声明 exported=false、initOrder 高）。
 * 不提供任何数据接口。
 */
class CrashInitProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        context?.let { CrashReporter.install(it) }
        return true
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(
        uri: Uri,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}
