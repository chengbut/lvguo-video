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
        versionCode = 362 // 2.7.0 适配抖音源1.0.15：首页官方推荐不洗牌下拉refresh+seen换批(短剧catalogPage options/短视频recommendations)、评论分页+预取+发表上屏+total回填+needVerify/needLogin提示
        versionName = "2.7.0"
        // 285 精简：文案硬编码中文，只留 zh/en 库资源
        resConfigs("zh", "en")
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
    // （TV 多为 32 位，不能砍 v7a）。libmpv 单 ABI native
    // 约 26MB（未压缩），ABI splits 让 arm64 包不背 v7a 一份，
    // universal 包保留作兜底——发布时资产名带 ABI token
    // （lvguo-<版本>-android-phone-arm64-v8a.apk 等），
    // UpdateChecker.pickAsset 已按 SUPPORTED_ABIS 优先选匹配包、
    // 无匹配退 universal；旧名 universal 包照常命中，老版本不受影响。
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
