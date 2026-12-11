import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "com.lvguo.video"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.lvguo.video"
        minSdk = 26
        targetSdk = 34
        versionCode = 253
        versionName = "2.5.2"
    }
    flavorDimensions += "formFactor"
    productFlavors {
        create("phone") { dimension = "formFactor" }
        create("tv") {
            dimension = "formFactor"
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
    // 精简（2026-12-11）：FFmpeg（NextLib）四 ABI 压缩后约 9.9MB，
    // x86/x86_64 两份约 5.1MB 对真机无用（仅模拟器），只留
    // arm64-v8a + armeabi-v7a（TV 多为 32 位，不能砍 v7a）。
    // 同时开 ABI splits：arm64 包再少一份 v7a FFmpeg（约 2.4MB），
    // universal 包保留作兜底——发布时资产名带 ABI token
    // （lvguo-<版本>-android-phone-arm64-v8a.apk 等），
    // UpdateChecker.pickAsset 已按 SUPPORTED_ABIS 优先选匹配包、
    // 无匹配退 universal；旧名 universal 包照常命中，老版本不受影响。
    defaultConfig {
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
    }
    splits {
        abi {
            isEnable = true
            reset()
            include("arm64-v8a", "armeabi-v7a")
            isUniversalApk = true
        }
    }
    packaging {
        resources {
            excludes += setOf(
                "/META-INF/{AL2.0,LGPL2.1}",
                "/META-INF/*.version",
                "kotlin-tooling-metadata.json",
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
    // 软件内核（双内核，对齐 iOS FFmpeg 内核）：NextLib 的 FFmpeg
    // 视频+音频解码渲染器，版本与 media3 1.7.1 对齐（Maven Central）
    implementation("io.github.anilbeesetti:nextlib-media3ext:1.7.1-0.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("org.mozilla:rhino:1.7.15")
    implementation("dev.chrisbanes.haze:haze:1.5.3")
}
