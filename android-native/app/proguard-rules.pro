# 绿果 Android R8 keep 规则（与 build.gradle.kts release minify 配套）

# 崩溃日记要能定位：保留源文件名与行号（类名/方法名仍混淆，
# 映射文件在 CI 构建产物里，查栈时用 mapping.txt 还原）
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# JS 模块桥：Rhino javaToJS 与 WebView @JavascriptInterface 都按
# 方法名反射调用，改名即 host.* 全断。HostBridge/WebBridge 的
# 类名与全部成员必须原样保留（ClassShutter 也按 HostBridge 类名放行）。
-keep class com.lvguo.video.module.HostBridge { *; }
-keep class com.lvguo.video.module.WebBridge { *; }
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# Rhino：解释模式靠反射做 Java 互操作与类加载，整包保留
# （约 1.3MB jar，R8 本也砍不掉多少，保命优先于体积）。
-keep class org.mozilla.javascript.** { *; }
-dontwarn org.mozilla.javascript.**

# libmpv JNI：native 方法名与 libplayer.so 符号绑定，
# EventObserver/LogObserver 回调由 native 按名调用
# （其 AAR 自带 consumer 规则，这里再兜一层）。
-keepclasseswithmembernames class * {
    native <methods>;
}
-keep class dev.jdtech.mpv.** { *; }
