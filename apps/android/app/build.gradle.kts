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
        versionCode = 527 // 527 合并源分组绿果视频(ncat+dsxys+omofun)/绿果短剧(lvguo+xifan)统一分类同首页一键切换,历史收藏搜索按分组只显分组名,源全自动自动选最佳线路,超分锐化+缓冲档位,封面预加载继续观看预热 // 526 界面模式电视换折叠手机,自动识别手机/平板/折叠屏,TV单独包恒TV;删腾讯优酷爱奇艺适配与历史包 // 525 清晰度面板秒开当前源+共用源后台异步补并行缓存预取,选项只显画质同档折叠;默认最优画质流畅优先(最高档同档稳定性排序),卡顿持续缓冲5秒自动降一档,TV同口径只显画质版本号不变 // 524 聚合首页预算对齐:源分类5s列表12s首线快返+宿主外层25s引擎20s,TV不变 // 523 聚合播放串行换线11线+首页取消不清空超时放宽,TV不变 // 522 聚合源风险修:VariantGate串行探测不并行打11线+cmsagg每线独立siteId坏线不连累,TV不变 // 521 安卓跟进iOS:分类大类子类字体可读+详情竖版海报资料选集下玻璃演员头像+共用画质选源+共用源资源站单独块+成人解锁7天,TV10131不变 // 520 520 手机分类大图删只留分类悬浮玻璃胶囊小条下滑碰顶吸顶不挡触摸,TV10131不变 // 519 首页新布局:大图(豆瓣热门匹配排序/徽章,拉不到源分降序)→历史观看行(百分比+进度+集号)→全部分类海报拼图卡→分类液态玻璃条吸顶(子分类最热/最新/高分/完结真筛选)+子网格豆瓣序,背景跟随hero主色低饱和渐变,顶部源胶囊(源名·分类)替大字,TV同序同批10129 // 518 517 CatTV对齐:评分/年份/标签/完结解析贯通(卡片详情简介评分+完结不挂新集/更新至口径)+横版backdrop优先高清(宽卡/轮播/详情背景)+图片缓存分尺寸档+详情选集定位续播段/续播状态不串集+18+密码隔离补回TV(数字键盘)+设置删TV假开关(首页布局行式/时钟/网速/常亮/界面模式/手动代理死路)+TV下载投屏音频短视频残留删净,TV同批10127 // 516 516 历史隐私开关恢复+MCP界面调整手+安全中继远程接入(手机主动轮询自有服务器/账号令牌+管理员强令牌/不开公网口/设备信息只读),TV同代码下版生效 // 516 MCP界面调整手(515已用于修514编译发布,本地手顺延516),TV不动 // 514历史收藏分组首帧即记+MCP本地只读服务内置配置自动鉴权,TV不动 // 513 513全查修复:收藏时刻全链取消不复活/换账号不串账/18+门指纹密码计数/假开关重复入口删/灵动岛权限声明/首页倍速跳片头接设置,TV不动 // 512历史集数修复:切集即记新集/真观看explicitChapter照记不被只进守卫拦(看到18集历史不更新)/历史写入进日记,TV不动 // 511整批:历史进度九处/账号iOS白卡重构/爱优腾旧triple全删(一次性变换保历史+强制卸载)/首选源绿果+18+显示开关密码指纹改密码错三次回首选源,TV不动 // 510修509编译:HomeScreen补awaitFirstDown导入,509未发布递增保覆盖 // 509整批:首页3条/历史/账号/头像/资源删重复/首页播放学iOS后台灵动岛分层/设置真生效/关于照抄使用条款/逻辑界面细节全查修复,TV不动 // 508 508修506/507编译:规范化标题正则改raw string // 507共用源自适应一期:源健康记账(取流成功率+速度落盘)+历史续播起播选优(勾选源同剧健康高15分且本源<70才换源,进度共用),卡顿跨源切线二期 // 506共用历史与收藏:设置勾选源(默认ncat+dsxys)同剧规范化标题合并显示/进度只进/任一收藏/墓碑跨勾选源传播,未勾选严格隔离修手机首页收藏行不按源过滤串源bug,取消勾选不删条目,同步只增sharedKey旧端兼容,TV同代码下版递增生效 // 505宿主接口版本2适配:validate接受api1/2(api>2提示更新应用,缺失提示缺声明),host.apiVersion=2/supportedApiVersions=[1,2],未知字段/能力容忍忽略,加载分类详情取流对v2无额外门控,旧api1兼容;TV同契约递增 // 504清晰度线路名核实+播放反馈契约:变体siteId/lineName透传,恢复重取址回传failedSiteId/failedLineName给模块记健康账降权,本会话坏线降权避选(唯一线不判死),手机/TV同构造点同菜单显线路名·画质,TV焦点不动 // 503手机全按iOS:白卡灰底去紫/底栏静态材质透镜垫底不盖图标/去整页backdrop录制/封面去主线程读盘网格齐全跟手/账号头卡/关于顶部块/设置白卡分组,TV不动 // 502 502修501闪退:Android12无RuntimeShader,Kyant折射/整页录制/高光降级静态玻璃,反射与效果链兜底不闪退,TV不动 // 501 501修500编译(Paint反射nativePaint适配Compose1.7),TV不动 // 500修499编译(滑杆误植底栏手势/fastCoerceIn Int/Paint asAndroidPaint),TV不动 // 499修498编译(Kyant context接收者/blendMode/awaitFrame/toColorLong适配Compose1.7),TV不动 // 498手机Kyant0液态玻璃换旧玻璃(底栏胶囊+搜索正圆分离/页签序首页收藏历史我的/横滑跟手/下滑收起上滑展开)+首页网格名称先显骨架只占封面预取36磁盘同步秒显+我的白卡灰圆图标账号下载合并设备入账号说明恢复iOS+回顶部56,TV不动 // 497修496编译:isAdultModule前向引用改adult字段,TV不动 // 496手机跟进iOS改动(首页榜单站源纯图标/底栏历史去追剧/我的七卡重排/设置补全/站源两列18+密码/删备份日记令牌行)+播放器玻璃单层:顶/底胶囊只留一层深色实心玻璃底去黑底叠层+内钮透明无第二层底+锁/解锁钮与进度气泡去黑底+设置芯片去GlassButton只留一层填充,TV不动 // 495手机修PlayerScreen重复@Composable+PlayerSettingsChip漏标,TV不动 // 494 494手机修1.0.1.2构建:删LiquidGlassPreview与旧单测(引用已删LvGlass符号),TV不动 // 493 493手机复制旧液态玻璃 v3.0.1源码进工程(底栏GlassTabsWithIcons搜索独立槽+弹窗GlassSurface+播放器GlassButton/GlassSlider deferred气泡/设置GlassSwitch滑杆,自研LiquidGlass改空壳,TV不动) // 492手机液态玻璃(旧玻璃 v3.0.1三档反光+按压弹簧+玻璃滑杆开关+Governor降档,TV不动) // 491手机恢复重取址带forceRefresh清模块缓存换死主机+死主机不空等(日记694) // 490手机取流首路即播单链去叠加 // 485学官方降请求密度防红果限流 // 478 回退播放器到475/2.9.78(老板真机:2.9.80不能正常播放,2.9.78可以):撤476画质标签回填+477停滞处理,版本号递增可覆盖477
        versionName = "1.0.1.36"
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
    // 10125 分架构瘦身：TV arm64/32位分包各约40MB，
    // 手机只有 arm64 一包；不产 universal 合包
    splits {
        abi {
            isEnable = true
            reset()
            include("arm64-v8a", "armeabi-v7a")
            isUniversalApk = false
        }
    }
    productFlavors {
        create("phone") {
            dimension = "formFactor"
            // 10126：ABI 只由 splits 控制（手机发布只取 arm64 包），
            // flavor 里再写 ndk abiFilters 会与 splits 冲突构建失败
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
            versionCode = 10133 // 10133 TV同步527合并源分组统一分类一键切换+超分锐化缓冲档位,32位armeabi-v7a单独产品UI // 10132 TV单独包恒TV界面;删腾讯优酷爱奇艺适配 // 10131 TV大图分块轮换(中大两边露边带评分简介)+分类固定历史网格中间焦点可上选/焦点下分类网格上移只显分类网格+四周边框去掉铺满 // 10130 修10129真机卡成PPT/大图占满糊/分类重复/子网格横卡裁切:TV大图4张轮换占屏高一半1280高清,历史露出,删全部分类拼图行只留分类胶囊焦点下移才吸顶,子网格竖版海报标题卡下6列,overscan收窄铺满,焦点框4dp放大1.10,解码降档+吸顶条实体底降合成 // 10129 首页新布局:TV大图hero焦点可达(左右键换图)→历史观看→全部分类拼图→分类玻璃条吸顶(子分类跟随)+子网格,豆瓣热门匹配排序/徽章,背景hero主色渐变,源胶囊替大字,焦点白框放大邻居避让保留,手机同批519 // 10128 10127 CatTV对齐:首页整体滚动只分类吸顶液态玻璃透明底+继续观看挪分类下+网格列数随密度不挤/详情一屏压缩+选集定位续播段+续播不串集+完结口径/横版backdrop高清+缓存分档/18+默认隐藏密码隔离补回/假开关与下载投屏音频短视频残留删净,手机同批517 // 10126 10126 修10125 splits与ndk abiFilters冲突/10125 TV预览v4自适应/播放单会话串行内部取消不落失败页/分类空重试/分架构瘦身/海报横版高清/详情预取/MCP布局快照,手机不动
            versionName = "1.0.0.34"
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
