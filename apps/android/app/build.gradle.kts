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
        versionCode = 516 // 516 历史隐私开关恢复+MCP界面调整手+安全中继远程接入(手机主动轮询自有服务器/账号令牌+管理员强令牌/不开公网口/设备信息只读),TV同代码下版生效 // 516 MCP界面调整手(515已用于修514编译发布,本地手顺延516),TV不动 // 514历史收藏分组首帧即记+MCP本地只读服务内置配置自动鉴权,TV不动 // 513 513全查修复:收藏时刻全链取消不复活/换账号不串账/18+门指纹密码计数/假开关重复入口删/灵动岛权限声明/首页倍速跳片头接设置,TV不动 // 512历史集数修复:切集即记新集/真观看explicitChapter照记不被只进守卫拦(看到18集历史不更新)/历史写入进日记,TV不动 // 511整批:历史进度九处/账号iOS白卡重构/爱优腾旧triple全删(一次性变换保历史+强制卸载)/首选源绿果+18+显示开关密码指纹改密码错三次回首选源,TV不动 // 510修509编译:HomeScreen补awaitFirstDown导入,509未发布递增保覆盖 // 509整批:首页3条/历史/账号/头像/资源删重复/首页播放学iOS后台灵动岛分层/设置真生效/关于照抄使用条款/逻辑界面细节全查修复,TV不动 // 508 508修506/507编译:规范化标题正则改raw string // 507共用源自适应一期:源健康记账(取流成功率+速度落盘)+历史续播起播选优(勾选源同剧健康高15分且本源<70才换源,进度共用),卡顿跨源切线二期 // 506共用历史与收藏:设置勾选源(默认ncat+dsxys)同剧规范化标题合并显示/进度只进/任一收藏/墓碑跨勾选源传播,未勾选严格隔离修手机首页收藏行不按源过滤串源bug,取消勾选不删条目,同步只增sharedKey旧端兼容,TV同代码下版递增生效 // 505宿主接口版本2适配:validate接受api1/2(api>2提示更新应用,缺失提示缺声明),host.apiVersion=2/supportedApiVersions=[1,2],未知字段/能力容忍忽略,加载分类详情取流对v2无额外门控,旧api1兼容;TV同契约递增 // 504清晰度线路名核实+播放反馈契约:变体siteId/lineName透传,恢复重取址回传failedSiteId/failedLineName给模块记健康账降权,本会话坏线降权避选(唯一线不判死),手机/TV同构造点同菜单显线路名·画质,TV焦点不动 // 503手机全按iOS:白卡灰底去紫/底栏静态材质透镜垫底不盖图标/去整页backdrop录制/封面去主线程读盘网格齐全跟手/账号头卡/关于顶部块/设置白卡分组,TV不动 // 502 502修501闪退:Android12无RuntimeShader,Kyant折射/整页录制/高光降级静态玻璃,反射与效果链兜底不闪退,TV不动 // 501 501修500编译(Paint反射nativePaint适配Compose1.7),TV不动 // 500修499编译(滑杆误植底栏手势/fastCoerceIn Int/Paint asAndroidPaint),TV不动 // 499修498编译(Kyant context接收者/blendMode/awaitFrame/toColorLong适配Compose1.7),TV不动 // 498手机Kyant0液态玻璃换旧玻璃(底栏胶囊+搜索正圆分离/页签序首页收藏历史我的/横滑跟手/下滑收起上滑展开)+首页网格名称先显骨架只占封面预取36磁盘同步秒显+我的白卡灰圆图标账号下载合并设备入账号说明恢复iOS+回顶部56,TV不动 // 497修496编译:isAdultModule前向引用改adult字段,TV不动 // 496手机跟进iOS改动(首页榜单站源纯图标/底栏历史去追剧/我的七卡重排/设置补全/站源两列18+密码/删备份日记令牌行)+播放器玻璃单层:顶/底胶囊只留一层深色实心玻璃底去黑底叠层+内钮透明无第二层底+锁/解锁钮与进度气泡去黑底+设置芯片去GlassButton只留一层填充,TV不动 // 495手机修PlayerScreen重复@Composable+PlayerSettingsChip漏标,TV不动 // 494 494手机修1.0.1.2构建:删LiquidGlassPreview与旧单测(引用已删LvGlass符号),TV不动 // 493 493手机复制旧液态玻璃 v3.0.1源码进工程(底栏GlassTabsWithIcons搜索独立槽+弹窗GlassSurface+播放器GlassButton/GlassSlider deferred气泡/设置GlassSwitch滑杆,自研LiquidGlass改空壳,TV不动) // 492手机液态玻璃(旧玻璃 v3.0.1三档反光+按压弹簧+玻璃滑杆开关+Governor降档,TV不动) // 491手机恢复重取址带forceRefresh清模块缓存换死主机+死主机不空等(日记694) // 490手机取流首路即播单链去叠加 // 485学官方降请求密度防红果限流 // 478 回退播放器到475/2.9.78(老板真机:2.9.80不能正常播放,2.9.78可以):撤476画质标签回填+477停滞处理,版本号递增可覆盖477
        versionName = "1.0.1.25"
        // 285 精简：文案硬编码中文，只留 zh/en 库资源
        resConfigs("zh", "en")
    }
    // TV banner 320x180 PNG 以 base64 文本随仓（ci/tv_banner.png.b64），
    // 配置期还原到 drawable-nodpi（国产启动器不渲染矢量 banner）。
    val bannerB64 = rootProject.file("../../ci/tv_banner.png.b64")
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
            versionCode = 10124 // 10124 修10123编译(login未解析/nativeKeyCode接收者)本地构建发布,手机不动 // 10123 TV减负(删导航栏直达首页/删收藏页与收藏行/历史继续观看进首页集号进度/右上角源图标换源+齿轮设置/焦点选中放大160ms邻块预留避让不遮挡不跳/原网格封死沉浸),手机不动 // 10122 10122 TV首页恢复原网格(存量沉浸迁回/沉浸背景不挂/设置删沉浸档),卡顿优化同批,手机不动 // 10121 10121 TV内置隐藏MCP只读+界面调整手(布局沉浸主题字号密度角标/设置/源管理受控,记录类不开放,回环强令牌限速留痕回滚,零配置界面不体现),手机不动 // 10120 10120共用历史与收藏TV生效(506-508同代码:默认网飞猫+大师兄勾选合并/规范化标题键/进度只进/墓碑传播/取消拆分不删/未勾选隔离/首页串源修复+507健康记账续播选优)+TV设置左栏加共用入口(聚焦滚动定位不弹窗拦截穿越,确认打开勾选页,整行开关遥控确认切换),历史首卡白框/焦点连移/导航连按逻辑不动,手机版本号不动 // 10119宿主接口版本2适配(与手机/iOS同契约):validate接受api1/2,host.apiVersion=2/supportedApiVersions=[1,2],旧api1兼容 // 10117 CI构建失败未发布,静态逐文件审查6文件无未解析引用/类型/参数/import错误(本地无JDK未编译,待CI复跑拿日志),递增保覆盖;CatTV第一段TV首页沉浸(全屏背景900ms防抖384直达+左下标题简介+分类胶囊+16:9横卡行6.5张+继续观看进度行,沉浸/网格/行式三档外观可调,沉浸背景开关落盘),手机不动 // TV清晰度线路名与手机同显+播放反馈契约(siteId/lineName透传,恢复回传failedSiteId/failedLineName,坏线降权),TV焦点逻辑不动 // TV焦点卡顿/源验证超时/历史没焦点/导航切换卡:历史移焦不写页面状态整页重组+导航停住700ms焦点自动进内容首项(历史首卡可见白框)+切页去整页转场层与沉浸背景全屏淡入+源状态验证TV低优先15s封顶不占池堵详情取流+账号状态刷新错峰;手机版本号不动
            versionName = "1.0.0.25"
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
    // （TV 多为  32位，不能砍 v7a）。现状（TV 版核对）：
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
    // 492 液态玻璃自测:Preview 只进 debug,单测跑 Governor/反光档
    debugImplementation("androidx.compose.ui:ui-tooling-preview")
    testImplementation("junit:junit:4.13.2")
}

// tv 10121 publish trigger (516 build cancelled by later pushes)
// tv 10121 publish retrigger2
