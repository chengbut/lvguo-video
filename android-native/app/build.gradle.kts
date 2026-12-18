import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "com.lvguo.video"
    // libmpv 1.0.0 的 AAR aar-metadata 要求 minCompileSdk=36
    // （1.1.0 要求 37，CI 的 setup-android 装不到 android-37，
    // 故降 1.0.0）。只升 compileSdk，targetSdk 仍 34，运行时
    // 行为不变；AGP 8.6.1 未正式支持 36，警告抑制见
    // gradle.properties，CI 平台安装见 workflow setup-android。
    compileSdk = 36
    defaultConfig {
        applicationId = "com.lvguo.video"
        minSdk = 26
        targetSdk = 34
        versionCode = 442 // 442 CI诊断注解
        versionName = "2.9.45"
        // 285 精简：文案硬编码中文，只留 zh/en 库资源
        resConfigs("zh", "en")
    }
    // TV banner 320x180 PNG 以 base64 文本随仓（ci/tv_banner.png.b64），
    // 配置期还原到 drawable-nodpi（国产启动器不渲染矢量 banner）。
    val bannerB64 = rootProject.file("../ci/tv_banner.png.b64")
    if (bannerB64.exists()) {
        val bannerPng = layout.projectDirectory.file("src/tv/res/drawable-nodpi/tv_banner.png").asFile
        bannerPng.parentFile.mkdirs()
        bannerPng.writeBytes(Base64.getMimeDecoder().decode(bannerB64.readText()))
    }
    flavorDimensions += "formFactor"
    productFlavors {
        create("phone") {
            dimension = "formFactor"
            // 256 瘦身：手机只留 arm64（libmpv 双 ABI 占包
            // 一半，255 包 60MB）；TV 多 32 位保留双 ABI
            ndk { abiFilters += listOf("arm64-v8a") }
        }
        create("tv") {
            dimension = "formFactor"
            // TV 独立版本号（用户定：不影响手机/iOS）：TV 只
            // 迭代自己这段，versionCode 用 10001 起的偏移段，
            // 覆盖旧 TV 包（376）无降级问题；同 applicationId/
            // 签名，数据保留。发布走独立 tag tv-v<versionName>，
            // 见 ci/publish-release.sh；TV 应用内更新只跟
            // tv-v* tag，手机更新忽略 tv-v*（UpdateChecker）。
            // 改 TV 版本只改下面两行，手机版本在 defaultConfig。
            versionCode = 10072
            versionName = "1.0.71"
            ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
        }
    }
    // 固定签名：CI 每轮随机 debug 签名会导致覆盖安装失败，keystore 以 base64 文本随仓保存、构建时解码
    signingConfigs {
        create("fixed") {
            val ks = layout.buildDirectory.file("lvguo.keystore").get().asFile
            ks.parentFile.mkdirs()
            ks.writeBytes(Base64.getMimeDecoder().decode(rootProject.file("lvguo.keystore.b64").readText()))
            storeFile = ks
            storePassword = "lvguo-video"
            keyAlias = "lvguo"
            keyPassword = "lvguo-video"
            enableV1Signing = true
            enableV2Signing = true
        }
    }
    // 精简（2026-12-11）：native 库四 ABI 对真机无用的是
    // x86/x86_64（仅模拟器），只留 arm64-v8a + armeabi-v7a
    // （TV 多为 32 位，不能砍 v7a）。现状（TV 版核对）：
    // 没有 ABI splits 配置，phone 包只含 arm64、tv 包双 ABI
    // 合一，发布资产名不带 ABI token（phone:
    // lvguo-<手机版本>-android-phone.apk，tv:
    // lvguo-tv-<TV版本>.apk，见 ci/publish-release.sh）。
    // UpdateChecker.pickAsset 的 ABI token 逻辑是预留：
    // 资产名带 ABI 时按 SUPPORTED_ABIS 选，不带按通用包。
    packaging {
        resources {
            excludes += setOf(
                "/META-INF/{AL2.0,LGPL2.1}",
                "/META-INF/*.version",
                "kotlin-tooling-metadata.json",
                // 261 瘦身：调试/元数据文件不进包
                "/META-INF/*.kotlin_module",
                "DebugProbesKt.bin",
                "/META-INF/com/android/build/gradle/app-metadata.properties",
                // 285 精简：依赖 jar 的签名/清单元数据不进包
                // （运行时不读；LICENSE/NOTICE 保留不动）
                "/META-INF/*.SF",
                "/META-INF/*.RSA",
                "/META-INF/*.DSA",
                "/META-INF/DEPENDENCIES",
            )
        }
    }
    buildTypes {
        debug { signingConfig = signingConfigs.getByName("fixed") }
        release {
            // R8 混淆+资源收缩：此前关闭，Compose/Media3/Rhino 的
            // 未用代码全量进包。JS 桥/Rhino/JNI 的 keep 规则见
            // proguard-rules.pro，改桥方法名前先看那份文件。
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            signingConfig = signingConfigs.getByName("fixed")
        }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true; buildConfig = true }
}
dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-compose:1.9.2")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation(platform("androidx.compose:compose-bom:2024.09.02"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.media3:media3-exoplayer:1.7.1")
    implementation("androidx.media3:media3-exoplayer-hls:1.7.1")
    implementation("androidx.media3:media3-exoplayer-dash:1.7.1")
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("androidx.media3:media3-ui:1.7.1")
    implementation("androidx.media3:media3-session:1.7.1")
    implementation("androidx.media3:media3-effect:1.7.1")
    // libmpv 内核（255 起）：带密钥 progressive MP4 专用，
    // FFmpeg mov demuxer 原生 CENC 解密（decryption_key）。
    // Maven Central，minSdk 26，arm64+v7a+x86+x86_64
    // （abiFilters 只留 arm 两份）。旧 NextLib 软件内核与
    // 手写 CENC 解密层已删。
    implementation("dev.jdtech.mpv:libmpv:1.0.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("org.mozilla:rhino:1.7.15")
    implementation("dev.chrisbanes.haze:haze:1.5.3")
}

// 442 临时诊断：CI 日志拿不到，把嵌套编译的 e: 行打成 ::error:: 注解。修好后删。
val ciDiag = tasks.register("ciDiag") {
    doLast {
        val src = rootProject.projectDir
        val dstRoot = java.io.File("/tmp/lvguo-diag")
        dstRoot.deleteRecursively()
        val dst = java.io.File(dstRoot, "android-native")
        src.walkTopDown().forEach { f ->
            val rel = f.relativeTo(src).path
            if (rel.startsWith("app/build") || rel.startsWith(".gradle") || rel.contains("/build/")) return@forEach
            val out = java.io.File(dst, rel)
            if (f.isDirectory) out.mkdirs() else { out.parentFile.mkdirs(); f.copyTo(out, overwrite = true) }
        }
        val ciSrc = java.io.File(src.parentFile, "ci")
        if (ciSrc.exists()) ciSrc.copyRecursively(java.io.File(dstRoot, "ci"), overwrite = true)
        // 嵌套工程去掉诊断任务自身，防递归
        val bf = java.io.File(dst, "app/build.gradle.kts")
        bf.writeText(bf.readText().substringBefore("// 442 临时诊断"))
        val pb = ProcessBuilder("gradle", ":app:compilePhoneDebugKotlin", ":app:compileTvDebugKotlin", "--console=plain", "--stacktrace")
            .directory(dst).redirectErrorStream(true)
        val proc = pb.start()
        val lines = proc.inputStream.bufferedReader().readLines()
        val code = proc.waitFor()
        lines.filter { it.startsWith("e: ") || it.contains("error:") || it.startsWith("FAILURE") || it.startsWith("* What went wrong") }
            .take(40).forEach { println("::error::" + it.replace("%", "%25").replace("\n", "%0A")) }
        if (code != 0) throw GradleException("ciDiag nested compile failed code=" + code)
    }
}
tasks.matching { it.name == "assemblePhoneDebug" || it.name == "assembleTvDebug" }.configureEach { dependsOn(ciDiag) }
