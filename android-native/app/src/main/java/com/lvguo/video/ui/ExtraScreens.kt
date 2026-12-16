package com.lvguo.video.ui

import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Message
import android.webkit.CookieManager
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.EditText
import android.view.KeyEvent as AndroidKeyEvent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.graphics.Color
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalContext
import com.lvguo.video.data.CrashReporter
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.DownloadDirSettings
import com.lvguo.video.data.UpdateChecker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardType

/**
 * 模块登录页：WebView 打开模块自有登录页，手机号/验证码全在页内完成；
 * 宿主不读 Cookie、不读令牌，关闭后由数据层调模块查状态/同步历史。
 */
@Composable
fun LoginWebViewScreen(
    moduleName: String,
    url: String,
    // 309 登录桥：UA 与模块 fetch 一致（模块给的或宿主
    // 默认 UA）；cookieHosts 非空时关页导出该域 Cookie
    userAgent: String = "",
    cookieHosts: List<String> = emptyList(),
    onClose: (String, String) -> Unit = { _, _ -> },
) {
    // TV 登录口径与手机相反：大屏摆二维码、手机扫，零输入；
    // 不自动切验证码 tab（见桌面模态 JS 的 lvguoTv 分支），
    // 完成钮带初始焦点，方向键下移进 WebView
    val isTv = LocalIsTv.current
    val effectiveUa = userAgent.ifEmpty {
        com.lvguo.video.module.HostBridge.DEFAULT_USER_AGENT
    }
    // 325 抖音等模块给桌面 UA + 桌面登录页：手机 WebView
    // 若按 100% 排版且禁缩放，登录弹窗顶部（手机号行）
    // 会被裁掉且无法拖看。桌面页双指缩放 + 340 注入 JS
    // 把 fixed 登录模态改顶部对齐/限高可滚动（见下
    // injectDesktopModalFix）；移动页保持 312 口径不动。
    val desktopLoginPage = listOf(
        "Windows NT", "Macintosh", "X11",
    ).any { effectiveUa.contains(it, ignoreCase = true) } &&
        listOf("Mobile", "Android", "iPhone", "iPad").none {
            effectiveUa.contains(it, ignoreCase = true)
        }
    // 349 抖音桌面主页(/user/self)登录模态在安卓窄视口
    // 里居中于980宽画布,344-348改视口/钉卡片全没命中,
    // 348弹窗直接没了。改走 sso 专用 passport 页:自带
    // width=device-width viewport(2026-12-16实测200),
    // 按屏宽排版同iOS,扫码/验证码都在页内,不再注入
    // 模态修正JS。cookie域.douyin.com,关页整串导出。
    val loginUri = runCatching { Uri.parse(url) }.getOrNull()
    val effectiveUrl = if (
        desktopLoginPage &&
        (loginUri?.host ?: "").endsWith("douyin.com") &&
        loginUri?.host != "sso.douyin.com"
    ) {
        "https://sso.douyin.com/?service=" +
            "https%3A%2F%2Fwww.douyin.com"
    } else {
        url
    }
    val ssoLoginPage = runCatching {
        Uri.parse(effectiveUrl).host
    }.getOrNull() == "sso.douyin.com"
    // sso页有meta视口:wide viewport认meta按屏宽排,
    // 不走桌面页关wide+钉缩放+模态JS那套
    val desktopModalPage = desktopLoginPage && !ssoLoginPage
    fun closeWithCookies() {
        if (cookieHosts.isEmpty()) {
            onClose("", effectiveUa)
            return
        }
        // 全量导出声明域 Cookie（通配域展开 www/裸域），
        // 按名去重后拼 header 交数据层转模块 importCookie；
        // 值不进日记、不落盘
        val manager = CookieManager.getInstance()
        manager.flush()
        val merged = LinkedHashMap<String, String>()
        for (host in cookieHosts) {
            val bare = host.removePrefix("*.")
            for (candidate in listOf(bare, "www.$bare", "sso.$bare")) {
                val header = manager.getCookie(
                    "https://$candidate/",
                ) ?: continue
                for (part in header.split(";")) {
                    val kv = part.trim()
                    val eq = kv.indexOf('=')
                    if (eq > 0) {
                        merged[kv.substring(0, eq)] =
                            kv.substring(eq + 1)
                    }
                }
            }
        }
        val cookieHeader = merged.entries.joinToString("; ") {
            it.key + "=" + it.value
        }
        onClose(cookieHeader, effectiveUa)
    }
    // 313 系统返回键也走 cookie 导出关页：旧版 MainActivity
    // 返回直接 onLoginClosed() 空 cookie，登录完按返回
    // 会话全丢（只有点「完成」才导出）
    BackHandler { closeWithCookies() }
    var loadError by remember { mutableStateOf("") }
    // TV 重新加载点击后错误行整行移除、焦点元素消失：
    // tick 变化把焦点交回「完成」（tvInitialFocus 仅 TV 请求）
    var doneFocusTick by remember { mutableIntStateOf(0) }
    var loginWebViewRef by remember { mutableStateOf<WebView?>(null) }
    var autoRetryCount by remember { mutableStateOf(0) }
    // 主框架出错后紧跟的 onPageFinished 不许把错误文案清掉
    var httpErrorPending by remember { mutableStateOf(false) }
    // 332 桌面登录页同 iOS 默认缩放/滚动:键盘不收缩
    // WebView(imePadding 双重收缩会把 fixed 登录模态
    // 顶部手机号行裁出屏外),移动页保持 imePadding。
    Column(
        Modifier.fillMaxSize()
            // 343 MainActivity 登录页已排除 IME，这里单次
            // imePadding 收缩，键盘不盖验证码行/登录按钮
            .imePadding()
            .then(if (isTv) Modifier else Modifier.lvEntrance()),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(
                horizontal = if (isTv) 32.dp else 16.dp,
                vertical = if (isTv) 6.dp else 8.dp,
            ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier.tvInitialFocus(doneFocusTick)
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .glassSurface(RoundedCornerShape(50), elevation = if (isTv) 0.dp else 2.dp)
                    .clickable { closeWithCookies() }
                    .padding(horizontal = 14.dp, vertical = 11.dp)
            ) { Text("完成", fontSize = 15.sp, fontWeight = FontWeight.Medium) }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    "$moduleName 登录", fontWeight = FontWeight.SemiBold,
                    fontSize = 17.sp,
                    color = if (isTv) Color.White
                    else MaterialTheme.colorScheme.onSurface,
                )
                Text(
                    loadError.ifEmpty {
                        if (isTv) {
                            "用手机扫码登录（没有二维码时方向键下移进页面选扫码），" +
                                "登录成功后点「完成」"
                        } else if (desktopModalPage) {
                            "登录在模块自己的页面内完成，可双指缩放；" +
                                "登录成功后点「完成」"
                        } else {
                            "登录在模块自己的页面内完成，绿果不收集账号信息；" +
                                "登录成功后点「完成」"
                        }
                    },
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        if (loadError.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "页面没打开时先点重新加载；仍不行请退出后重新点登录",
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = {
                        loadError = ""
                        autoRetryCount = 0
                        loginWebViewRef?.loadUrl(effectiveUrl)
                        // 本行随 loadError 清空被移除，焦点交「完成」
                        if (isTv) doneFocusTick++
                    },
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text("重新加载") }
            }
        }
        AndroidView(
            factory = { ctx ->
                WebView(ctx).apply {
                    loginWebViewRef = this
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    // 261: 登录页关文件/内容访问硬化
                    settings.allowFileAccess = false
                    settings.allowContentAccess = false
                    // 登录地址带一次性票据，每次都是新地址；不走
                    // 缓存，免得上次 403/错误页被缓存顶回来
                    settings.cacheMode = WebSettings.LOAD_NO_CACHE
                    settings.mixedContentMode =
                        WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                    // 登录页多为移动端宽视口页面：不开 wide viewport
                    // 会被按桌面宽度排版、验证码控件错位点不到
                    // 312 显示不全/输入不了：登录页自带
                    // width=device-width viewport，wide viewport
                    // 认 meta；overview 缩放会把整页缩到一屏
                    // 宽之外、输入框错位点不到，关掉。文字
                    // 缩放锁 100，防系统大字体撑破布局。
                    // 344 桌面页关 wide viewport：开着时无
                    // viewport meta 的桌面页按 980 CSS px
                    // 排版，登录模态居中在 980 宽画布里，
                    // 手机上只剩顶部一条、手机号行被顶没
                    // （真机截图）。关掉后布局视口=WebView
                    // dp 宽，同 iOS WKWebView 窄视口排版，
                    // 模态按屏宽居中。移动页有 meta，保持开。
                    settings.useWideViewPort = !desktopModalPage
                    // 332 桌面页不用 overview 整页缩(与官方
                    // fixed 模态打架、顶部被裁):同 iOS
                    // WKWebView 默认排版+双指缩放+页面滚动；
                    // 340 模态比视口高时靠注入 JS 顶部对齐+
                    // 限高滚动救回被裁的手机号行。移动登录
                    // 页同样不 overview、不缩放，防输入框错位。
                    settings.loadWithOverviewMode = false
                    settings.setSupportZoom(desktopLoginPage)
                    settings.builtInZoomControls = desktopLoginPage
                    settings.displayZoomControls = false
                    settings.textZoom = 100
                    // 347 初始缩放钉100:双指缩放残留会让
                    // 视口翻倍(日记720x1376),模态定位全错
                    if (desktopModalPage) setInitialScale(100)
                    settings.layoutAlgorithm =
                        WebSettings.LayoutAlgorithm.NORMAL
                    isFocusable = true
                    isFocusableInTouchMode = true
                    setOnTouchListener { v, _ ->
                        if (!v.hasFocus()) v.requestFocus()
                        false
                    }
                    // window.open / target=_blank 走 onCreateWindow
                    // 接回本 WebView（见下），不开多窗口支持页面
                    // 点了新窗口链接会毫无反应、登录流程直接断掉
                    settings.setSupportMultipleWindows(true)
                    settings.javaScriptCanOpenWindowsAutomatically = true
                    // 309 UA 一致：登录 WebView 与模块 fetch/
                    // 播放同 UA，会话不因 UA 跳变被风控/失效；
                    // 也不带 "; wv" 内嵌标记
                    settings.userAgentString = effectiveUa
                    val loginWebView = this
                    CookieManager.getInstance().apply {
                        setAcceptCookie(true)
                        setAcceptThirdPartyCookies(loginWebView, true)
                    }
                    // 日记只记最终 URL 的 path（不记 query，里面
                    // 可能带票据）；path 没变不重复记，防 SPA 刷屏
                    var lastLoggedPath = ""
                    fun logFinalPath(finishedUrl: String?) {
                        val path = finishedUrl
                            ?.let { runCatching { Uri.parse(it).path }.getOrNull() }
                            ?.ifEmpty { "/" } ?: return
                        if (path == lastLoggedPath) return
                        lastLoggedPath = path
                        DiaryStore.add("登录页到达：path=$path")
                    }
                    // 340 抖音桌面登录页 fixed 居中模态比
                    // WebView 视口高（标题栏还占一截），顶部
                    // 手机号行被裁出屏外，只剩验证码行；
                    // overview 整页缩与模态打架（332 已弃），
                    // 改注入 JS 只动含输入框的大容器：
                    // fixed 模态顶部对齐+限高+内部滚动，
                    // 全屏 flex 遮罩/过高卡片同样限高滚动。
                    // 只对 desktopLoginPage 注入，红果等
                    // 移动登录页不碰。模态可能晚出现：JS 内
                    // MutationObserver+定时重试，Kotlin 侧
                    // onPageFinished 后再延迟重注入两次。
                    // 351 sso专用页:卡片含登录按钮+用户协议,
                    // 比视口高时fixed顶部对齐限高内部滚动;
                    // 祖先flex居中改顶部对齐,body可滚动。
                    fun injectSsoLoginFix(
                        target: WebView,
                        logResult: Boolean,
                    ) {
                        if (!ssoLoginPage) return
                        val script = """
                            (function(){try{
                            var fix=function(){
                            var vw=window.innerWidth||0;
                            var vh=window.innerHeight||0;
                            if(!vw||!vh)return '0x0';
                            var set=function(el,p,v){
                            el.style.setProperty(p,v,'important');};
                            var inputs=document.querySelectorAll('input');
                            var firstTop=-9999,firstBottom=-9999;
                            for(var i=0;i<inputs.length;i++){
                            var ir=inputs[i].getBoundingClientRect();
                            if(ir.width>0&&firstTop===-9999){
                            firstTop=Math.round(ir.top);
                            firstBottom=Math.round(ir.bottom);}}
                            var anchor=null;
                            var els=document.querySelectorAll(
                            'button,div,span,a');
                            for(var j=0;j<els.length;j++){
                            var t=(els[j].innerText||'').trim();
                            if(t==='登录'){anchor=els[j];break;}}
                            if(!anchor&&inputs.length)anchor=inputs[0];
                            if(!anchor)return vw+'x'+vh+'/in'+
                            inputs.length+':'+firstTop+'-'+
                            firstBottom+'/nocard';
                            var card=null,el=anchor.parentElement;
                            var depth=0;
                            while(el&&el!==document.body&&
                            el!==document.documentElement&&depth<16){
                            depth++;
                            var r=el.getBoundingClientRect();
                            var txt=el.innerText||'';
                            if(txt.indexOf('用户协议')>=0&&
                            r.width>=240&&r.height>=200&&
                            r.width<=vw+80)card=el;
                            el=el.parentElement;}
                            if(!card)return vw+'x'+vh+'/in'+
                            inputs.length+':'+firstTop+'-'+
                            firstBottom+'/nocard';
                            var cr=card.getBoundingClientRect();
                            var p=card.parentElement;
                            while(p&&p!==document.documentElement){
                            set(p,'align-items','flex-start');
                            set(p,'justify-content','flex-start');
                            set(p,'min-height','0');
                            p=p.parentElement;}
                            set(document.documentElement,'height','auto');
                            set(document.documentElement,'overflow-y','auto');
                            if(document.body){
                            set(document.body,'height','auto');
                            set(document.body,'min-height','0');
                            set(document.body,'overflow-y','auto');}
                            var fixed=0;
                            if(cr.top<0||cr.height>vh-16){
                            set(card,'position','fixed');
                            set(card,'top','8px');
                            set(card,'left','8px');
                            set(card,'right','8px');
                            set(card,'width','auto');
                            set(card,'max-width','none');
                            set(card,'max-height','calc(100vh - 16px)');
                            set(card,'overflow-y','auto');
                            set(card,'margin','0');
                            set(card,'transform','none');
                            set(card,'z-index','2147483647');
                            fixed=1;}
                            window.scrollTo(0,0);
                            if(card.scrollTop)card.scrollTop=0;
                            return vw+'x'+vh+'/in'+inputs.length+
                            ':'+firstTop+'-'+firstBottom+'/card'+
                            Math.round(cr.top)+'+'+
                            Math.round(cr.height)+'/fixed'+fixed;};
                            var out=fix();
                            if(!window.__lvguoSsoFix){
                            window.__lvguoSsoFix=1;
                            var n=0;
                            var timer=setInterval(function(){
                            fix();if(++n>=20)clearInterval(timer);
                            },500);
                            if(window.MutationObserver){
                            var mo=new MutationObserver(function(){
                            fix();});
                            mo.observe(document.documentElement,
                            {childList:true,subtree:true});}}
                            return out;
                            }catch(e){return 'err:'+e.message;}})()
                        """.trimIndent()
                        target.evaluateJavascript(script) { result ->
                            if (logResult) {
                                DiaryStore.add(
                                    "登录页sso卡片修正：" +
                                        (result ?: "null")
                                            .trim('"'),
                                )
                            }
                        }
                    }
                    // TV 通用扫码放大（sso/三平台等非桌面模态
                    // 登录页）：近方形 canvas/img 二维码放大到
                    // 280px 大屏可扫；找不到不硬改页面结构。
                    fun injectTvQrFix(target: WebView) {
                        if (!isTv) return
                        val script = """
                            (function(){try{
                            var n=0;
                            var els=document.querySelectorAll(
                            'canvas,img');
                            for(var i=0;i<els.length;i++){
                            var r=els[i].getBoundingClientRect();
                            if(r.width>=60&&r.width<=420&&
                            Math.abs(r.width-r.height)<
                            r.width*0.4){
                            els[i].style.setProperty(
                            'width','280px','important');
                            els[i].style.setProperty(
                            'height','280px','important');
                            els[i].style.setProperty(
                            'min-width','280px','important');
                            els[i].style.setProperty(
                            'min-height','280px','important');
                            n++;}}
                            return 'qr'+n;
                            }catch(e){return 'err';}})()
                        """.trimIndent()
                        runCatching {
                            target.evaluateJavascript(script) { result ->
                                DiaryStore.add(
                                    "登录页TV二维码放大：" +
                                        result.orEmpty().trim('"'),
                                )
                            }
                        }
                    }
                    fun injectDesktopModalFix(
                        target: WebView,
                        logResult: Boolean,
                    ) {
                        if (!desktopModalPage) return
                        val script = """
                            (function(){try{
                            var lvguoTv=${if (isTv) 1 else 0};
                            var fix=function(){
                            var vw=window.innerWidth||0;
                            var vh=window.innerHeight||0;
                            if(!vw||!vh)return '0/0x0';
                            var set=function(el,p,v){
                            el.style.setProperty(p,v,'important');};
                            // 347 只认登录输入框:346把搜索框
                            // 当登录框,整页容器被fixed钉走,
                            // 页面只剩导航下方全黑(真机截图)
                            var isLoginInput=function(input){
                            var hint=((input.placeholder||'')+' '+
                            (input.getAttribute('aria-label')||'')+' '+
                            (input.name||'')+' '+(input.id||'')+' '+
                            (input.type||'')).toLowerCase();
                            if(hint.indexOf('搜索')>=0||
                            hint.indexOf('search')>=0)return false;
                            return hint.indexOf('手机')>=0||
                            hint.indexOf('验证码')>=0||
                            hint.indexOf('密码')>=0||
                            hint.indexOf('账号')>=0||
                            hint.indexOf('tel')>=0||
                            hint.indexOf('password')>=0;};
                            var inputs=document.querySelectorAll('input');
                            var loginInputs=[];
                            for(var i=0;i<inputs.length;i++){
                            if(isLoginInput(inputs[i]))
                            loginInputs.push(inputs[i]);}
                            var fixed=0;var firstTop=-9999;
                            var firstBottom=-9999;
                            for(var j=0;j<loginInputs.length;j++){
                            var input=loginInputs[j];
                            var ir=input.getBoundingClientRect();
                            if(firstTop===-9999){
                            firstTop=Math.round(ir.top);
                            firstBottom=Math.round(ir.bottom);}
                            var el=input.parentElement;var depth=0;
                            var card=null;
                            while(el&&el!==document.body&&
                            el!==document.documentElement&&depth<16){
                            depth++;
                            var r=el.getBoundingClientRect();
                            var txt=el.innerText||'';
                            var hasLoginText=
                            txt.indexOf('验证码')>=0||
                            txt.indexOf('手机号')>=0;
                            if(hasLoginText&&r.width>=220&&
                            r.width<=640&&r.height>=160&&
                            r.height<=1000)card=el;
                            el=el.parentElement;}
                            if(!card)continue;
                            if(card.dataset&&
                            card.dataset.lvguoFixed==='1'){
                            fixed++;break;}
                            // 左右钉边不用94vw/translate:
                            // 缩放后visualViewport翻倍,
                            // vw定位会把卡片推出屏外
                            set(card,'position','fixed');
                            set(card,'top','12px');
                            set(card,'left','8px');
                            set(card,'right','8px');
                            set(card,'bottom','auto');
                            set(card,'transform','none');
                            set(card,'margin','0');
                            set(card,'width','auto');
                            set(card,'max-width','none');
                            set(card,'min-height','0');
                            set(card,'max-height',
                            'calc(100vh - 24px)');
                            set(card,'overflow-y','auto');
                            set(card,'box-sizing','border-box');
                            set(card,'z-index','2147483647');
                            if(card.dataset)
                            card.dataset.lvguoFixed='1';
                            card.scrollTop=0;
                            fixed++;
                            var nr=input.getBoundingClientRect();
                            firstTop=Math.round(nr.top);
                            firstBottom=Math.round(nr.bottom);
                            break;}
                            // 348 dialog锚点:模态默认扫码tab时
                            // 无登录input,347修不到卡片。认含
                            // 扫码登录+验证码登录文本的最小卡片
                            var dlg=0;
                            if(fixed===0){
                            var els=document.querySelectorAll(
                            'div,section');
                            var bestCard=null;var bestCardArea=1e18;
                            for(var d=0;d<els.length;d++){
                            var de=els[d];
                            var dt=de.innerText||'';
                            if(dt.indexOf('扫码登录')<0)continue;
                            if(dt.indexOf('验证码登录')<0&&
                            dt.indexOf('密码登录')<0)continue;
                            var dr=de.getBoundingClientRect();
                            if(dr.width<240||dr.height<160)continue;
                            var darea=dr.width*dr.height;
                            if(darea<bestCardArea){
                            bestCardArea=darea;bestCard=de;}}
                            if(bestCard){
                            if(!(bestCard.dataset&&
                            bestCard.dataset.lvguoFixed==='1')){
                            set(bestCard,'position','fixed');
                            set(bestCard,'top','12px');
                            set(bestCard,'left','8px');
                            set(bestCard,'right','8px');
                            set(bestCard,'bottom','auto');
                            set(bestCard,'transform','none');
                            set(bestCard,'margin','0');
                            set(bestCard,'width','auto');
                            set(bestCard,'max-width','none');
                            set(bestCard,'min-height','0');
                            set(bestCard,'max-height',
                            'calc(100vh - 24px)');
                            set(bestCard,'overflow-y','auto');
                            set(bestCard,'overflow-x','auto');
                            set(bestCard,'box-sizing','border-box');
                            set(bestCard,'z-index','2147483647');
                            if(bestCard.dataset)
                            bestCard.dataset.lvguoFixed='1';
                            bestCard.scrollTop=0;}
                            dlg=1;fixed++;
                            // TV 扫码优先:不切验证码tab,放大
                            // 二维码(canvas/img)到大屏可扫尺寸
                            if(lvguoTv){
                            var qrs=bestCard.querySelectorAll(
                            'canvas,img');
                            for(var q=0;q<qrs.length;q++){
                            var qr=qrs[q].getBoundingClientRect();
                            if(qr.width>=60&&qr.width<=420&&
                            Math.abs(qr.width-qr.height)<
                            qr.width*0.4){
                            set(qrs[q],'width','280px');
                            set(qrs[q],'height','280px');
                            set(qrs[q],'min-width','280px');
                            set(qrs[q],'min-height','280px');}}}
                            // 自动切验证码tab露出手机号框
                            // (TV 不切:扫码 tab 才是零输入)
                            if(loginInputs.length===0&&!lvguoTv){
                            var tabs=bestCard.querySelectorAll(
                            'div,span,a,button,li');
                            for(var t=0;t<tabs.length;t++){
                            if((tabs[t].innerText||'').trim()
                            ==='验证码登录'){tabs[t].click();
                            break;}}}}}
                            // 没模态就自动点右上登录钮开模态,
                            // 最多点3次,点完observer会再修
                            var clicked=0;
                            if(loginInputs.length===0&&dlg===0){
                            window.__lvguoLoginClicks=
                            window.__lvguoLoginClicks||0;
                            if(window.__lvguoLoginClicks<3){
                            var cands=document.querySelectorAll(
                            'button,a,div,span');
                            var best=null;var bestArea=1e18;
                            for(var k=0;k<cands.length;k++){
                            var c=cands[k];
                            if((c.innerText||'').trim()!=='登录')
                            continue;
                            var cr=c.getBoundingClientRect();
                            if(cr.width<20||cr.height<14||
                            cr.width>160||cr.height>80)continue;
                            var area=cr.width*cr.height;
                            if(area<bestArea){bestArea=area;
                            best=c;}}
                            if(best){window.__lvguoLoginClicks++;
                            best.click();clicked=1;}}}
                            return fixed+'/'+Math.round(vw)+'x'+
                            Math.round(vh)+'/in'+loginInputs.length+
                            ':'+firstTop+'-'+firstBottom+
                            '/clk'+clicked+'/dlg'+dlg;};
                            window.__lvguoFixLoginModal=fix;
                            var n=fix();
                            if(!window.__lvguoModalFixInstalled){
                            window.__lvguoModalFixInstalled=true;
                            var pending=false;
                            var schedule=function(){
                            if(pending)return;pending=true;
                            setTimeout(function(){pending=false;
                            try{fix();}catch(e){}},120);};
                            try{new MutationObserver(schedule)
                            .observe(document.documentElement,
                            {childList:true,subtree:true,attributes:true,attributeFilter:['class','style']});
                            }catch(e){}
                            window.addEventListener('resize',schedule);
                            document.addEventListener('focusin',schedule,true);
                            document.addEventListener('click',schedule,true);
                            [300,800,1500,3000,6000].forEach(
                            function(ms){setTimeout(schedule,ms);});
                            }
                            return n;
                            }catch(e){return -1;}})()
                        """.trimIndent()
                        runCatching {
                            target.evaluateJavascript(script) { result ->
                                if (logResult) {
                                    DiaryStore.add(
                                        "登录页桌面模态修正：" +
                                            "containers=" +
                                            result.orEmpty().take(40),
                                    )
                                }
                            }
                        }
                    }
                    // 非 http(s) scheme（sms/tel/intent 等）：尝试
                    // 唤起外部应用，唤不起就忽略；绝不让 WebView
                    // 自己加载报 ERR_UNKNOWN_URL_SCHEME 冲掉登录页。
                    // 日记只记 scheme（tel/sms 后面是手机号，不记值）
                    fun handleExternalScheme(uri: Uri): Boolean {
                        val scheme = uri.scheme?.lowercase() ?: return true
                        if (scheme in setOf(
                                "http", "https", "about", "data",
                                "blob", "javascript",
                            )
                        ) {
                            return false
                        }
                        val intent = try {
                            if (scheme == "intent") {
                                Intent.parseUri(
                                    uri.toString(),
                                    Intent.URI_INTENT_SCHEME,
                                )
                            } else {
                                Intent(Intent.ACTION_VIEW, uri)
                            }
                        } catch (e: Exception) {
                            null
                        }
                        val fallback = intent
                            ?.getStringExtra("browser_fallback_url")
                        val launched = intent != null && try {
                            ctx.startActivity(
                                intent.addFlags(
                                    Intent.FLAG_ACTIVITY_NEW_TASK,
                                ),
                            )
                            true
                        } catch (e: ActivityNotFoundException) {
                            false
                        } catch (e: Exception) {
                            false
                        }
                        when {
                            launched -> DiaryStore.add(
                                "登录页外链：scheme=$scheme 已唤起外部应用",
                            )
                            !fallback.isNullOrEmpty() -> {
                                DiaryStore.add(
                                    "登录页外链：scheme=$scheme 无应用处理，" +
                                        "改走 fallback 地址",
                                )
                                loginWebView.loadUrl(fallback)
                            }
                            else -> DiaryStore.add(
                                "登录页外链：scheme=$scheme 无应用处理，已忽略",
                            )
                        }
                        return true
                    }
                    webViewClient = object : WebViewClient() {
                        override fun shouldOverrideUrlLoading(
                            view: WebView?,
                            request: WebResourceRequest?,
                        ): Boolean {
                            val uri = request?.url ?: return false
                            return handleExternalScheme(uri)
                        }

                        override fun onReceivedError(
                            view: WebView?,
                            request: WebResourceRequest?,
                            error: WebResourceError?,
                        ) {
                            if (request?.isForMainFrame == true) {
                                httpErrorPending = true
                                DiaryStore.add(
                                    "登录页主框架加载失败：" +
                                        "code=${error?.errorCode} " +
                                        "desc=${error?.description} " +
                                        "path=${request.url?.path ?: "/"}",
                                )
                                loadError = "登录页加载失败：" +
                                    (error?.description?.toString()
                                        ?: "网络错误") +
                                    "，请检查网络后重新打开"
                            }
                        }

                        override fun onReceivedHttpError(
                            view: WebView?,
                            request: WebResourceRequest?,
                            errorResponse: WebResourceResponse?,
                        ) {
                            if (request?.isForMainFrame == true) {
                                httpErrorPending = true
                                val status = errorResponse?.statusCode ?: 0
                                DiaryStore.add(
                                    "登录页主框架 HTTP 错误：" +
                                        "status=$status " +
                                        "path=${request.url?.path ?: "/"}",
                                )
                                // 以前只记日记，界面停在浏览器
                                // 「网页无法打开」错误页，用户无从
                                // 下手。现在把状态摆出来并给重载；
                                // 403/5xx 多为网关瞬时拒绝，先自
                                // 动重载一次（票据 30 分钟有效，
                                // 重载不消费票据）
                                loadError = "登录页被服务端拒绝" +
                                    "（HTTP $status），正在自动重试…"
                                if ((status == 403 || status >= 500) &&
                                    autoRetryCount < 5
                                ) {
                                    // 263: 502 网关瞬时故障多重试
                                    // 两次，退避递增，重载原地址
                                    // （含 sharecode）不 reload 错误页
                                    autoRetryCount++
                                    val webView = view
                                    val delayMs = 1500L * autoRetryCount
                                    webView?.postDelayed(
                                        { webView.loadUrl(effectiveUrl) }, delayMs,
                                    )
                                } else {
                                    loadError = "登录页打开失败" +
                                        "（HTTP $status），请点重新加载，" +
                                        "或退出后重新点登录"
                                }
                            }
                        }

                        override fun onPageStarted(
                            view: WebView?,
                            startedUrl: String?,
                            favicon: android.graphics.Bitmap?,
                        ) {
                            // 261: 新一轮加载清旧错误横幅，自动
                            // 重试成功后不残留「正在自动重试」
                            if (!httpErrorPending) loadError = ""
                        }

                        override fun onReceivedSslError(
                            view: WebView?,
                            handler: android.webkit.SslErrorHandler?,
                            error: android.net.http.SslError?,
                        ) {
                            handler?.cancel()
                            DiaryStore.add("登录页 SSL 错误已取消加载")
                            loadError = "登录页证书校验失败，已停止加载"
                        }

                        override fun onPageFinished(
                            view: WebView?,
                            finishedUrl: String?,
                        ) {
                            if (httpErrorPending) {
                                httpErrorPending = false
                            } else {
                                loadError = ""
                                autoRetryCount = 0
                            }
                            CookieManager.getInstance().flush()
                            logFinalPath(finishedUrl)
                            // 340 桌面登录模态修正注入（旧
                            // if(false) viewport 归一化死代码
                            // 已删）：加载完成立即注入，模态
                            // 晚出现靠 JS 内 observer/定时，
                            // 这里再延迟重注入两次兜底（SPA
                            // 跳 passport 子域会再走一遍）。
                            // 351 sso页桌面UA排版卡片比视口高,
                            // 居中后顶部手机号/验证码行被裁,
                            // 只剩登录按钮(真机截图)。注入
                            // 顶部对齐+限高滚动,同桌面模态口径
                            if (ssoLoginPage && view != null) {
                                injectSsoLoginFix(view, true)
                                view.postDelayed(
                                    { injectSsoLoginFix(view, false) },
                                    1500L,
                                )
                                view.postDelayed(
                                    { injectSsoLoginFix(view, false) },
                                    4000L,
                                )
                            }
                            if (desktopModalPage && view != null) {
                                injectDesktopModalFix(view, true)
                                view.postDelayed(
                                    {
                                        injectDesktopModalFix(
                                            view, false,
                                        )
                                    },
                                    1500L,
                                )
                                view.postDelayed(
                                    {
                                        injectDesktopModalFix(
                                            view, false,
                                        )
                                    },
                                    4000L,
                                )
                            }
                            // TV 扫码放大（二维码常晚于
                            // onPageFinished 出现，延迟重试）
                            if (isTv && view != null) {
                                injectTvQrFix(view)
                                view.postDelayed(
                                    { injectTvQrFix(view) }, 2000L,
                                )
                                view.postDelayed(
                                    { injectTvQrFix(view) }, 5000L,
                                )
                            }
                        }
                    }
                    // JS alert/confirm/prompt 与 window.open：
                    // 没有 WebChromeClient 时 alert 被吞、confirm
                    // 直接返回 false，验码页的确认框点了没反应、
                    // 流程卡死且无任何报错
                    webChromeClient = object : WebChromeClient() {
                        override fun onJsAlert(
                            view: WebView?,
                            pageUrl: String?,
                            message: String?,
                            result: JsResult?,
                        ): Boolean {
                            val shown = runCatching {
                                AlertDialog.Builder(ctx)
                                    .setMessage(message ?: "")
                                    .setPositiveButton("确定") { _, _ ->
                                        result?.confirm()
                                    }
                                    .setOnCancelListener {
                                        result?.confirm()
                                    }
                                    .show()
                            }.isSuccess
                            if (!shown) result?.confirm()
                            return true
                        }

                        override fun onJsConfirm(
                            view: WebView?,
                            pageUrl: String?,
                            message: String?,
                            result: JsResult?,
                        ): Boolean {
                            val shown = runCatching {
                                AlertDialog.Builder(ctx)
                                    .setMessage(message ?: "")
                                    .setPositiveButton("确定") { _, _ ->
                                        result?.confirm()
                                    }
                                    .setNegativeButton("取消") { _, _ ->
                                        result?.cancel()
                                    }
                                    .setOnCancelListener {
                                        result?.cancel()
                                    }
                                    .show()
                            }.isSuccess
                            if (!shown) result?.cancel()
                            return true
                        }

                        override fun onJsPrompt(
                            view: WebView?,
                            pageUrl: String?,
                            message: String?,
                            defaultValue: String?,
                            result: JsPromptResult?,
                        ): Boolean {
                            val input = EditText(ctx).apply {
                                setText(defaultValue ?: "")
                                setSelection(text.length)
                            }
                            val shown = runCatching {
                                AlertDialog.Builder(ctx)
                                    .setMessage(message ?: "")
                                    .setView(input)
                                    .setPositiveButton("确定") { _, _ ->
                                        result?.confirm(
                                            input.text.toString(),
                                        )
                                    }
                                    .setNegativeButton("取消") { _, _ ->
                                        result?.cancel()
                                    }
                                    .setOnCancelListener {
                                        result?.cancel()
                                    }
                                    .show()
                            }.isSuccess
                            if (!shown) result?.cancel()
                            return true
                        }

                        override fun onCreateWindow(
                            view: WebView?,
                            isDialog: Boolean,
                            isUserGesture: Boolean,
                            resultMsg: Message?,
                        ): Boolean {
                            // 临时 WebView 只为接住新窗口的首个
                            // URL，再加载回登录 WebView 本身，
                            // 不真开第二个窗口
                            val transport = resultMsg?.obj
                                as? WebView.WebViewTransport
                                ?: return false
                            val popup = WebView(ctx)
                            popup.webViewClient =
                                object : WebViewClient() {
                                    override fun shouldOverrideUrlLoading(
                                        popupView: WebView?,
                                        request: WebResourceRequest?,
                                    ): Boolean {
                                        val uri = request?.url
                                            ?: return true
                                        // about:blank 等占位导航不
                                        // 许加载回主视图冲掉登录页
                                        val scheme =
                                            uri.scheme?.lowercase()
                                        if (scheme == "http" ||
                                            scheme == "https"
                                        ) {
                                            loginWebView.loadUrl(
                                                uri.toString(),
                                            )
                                        } else {
                                            handleExternalScheme(uri)
                                        }
                                        popup.post { popup.destroy() }
                                        return true
                                    }
                                }
                            transport.webView = popup
                            resultMsg.sendToTarget()
                            return true
                        }
                    }
                    if (desktopModalPage) {
                        DiaryStore.add(
                            "登录页桌面适配：默认排版 + 双指缩放 + " +
                                "模态顶部对齐限高滚动",
                        )
                    }
                    tag = effectiveUrl
                    if (ssoLoginPage) {
                        DiaryStore.add(
                            "登录页切sso专用页：host=sso.douyin.com",
                        )
                    }
                    loadUrl(effectiveUrl)
                }
            },
            update = { view ->
                if (view.tag != effectiveUrl) {
                    // 325 同位置换登录目标时设置跟新页走，
                    // 不沿用上一页的 UA/overview/缩放
                    view.settings.userAgentString = effectiveUa
                    view.settings.useWideViewPort =
                        !desktopModalPage
                    view.settings.loadWithOverviewMode = false
                    view.settings.setSupportZoom(desktopLoginPage)
                    view.settings.builtInZoomControls =
                        desktopLoginPage
                    view.tag = effectiveUrl
                    view.loadUrl(effectiveUrl)
                }
            },
            // 312 关键：Column 里 fillMaxSize = 占满整屏高，
            // 加上顶部标题行后底部被顶出屏外（显示不全、
            // 输入框在屏外点不到）；weight 只占剩余高度，
            // 键盘弹起 imePadding 收缩后页面随之适配。
            modifier = Modifier.weight(1f).fillMaxWidth(),
        )
    }
}

/**
 * 312 原生短信登录弹窗：当前源一个入口，手机号+验证码
 * 直连模块 sendCode/login，不经登录页网关（502/显示不全）。
 * 液态玻璃弹窗，网页登录保留兜底。
 */
@Composable
fun SmsLoginDialog(
    moduleName: String,
    busy: Boolean,
    error: String,
    notice: String,
    resendAtMs: Long,
    onSendCode: (String) -> Unit,
    onLogin: (String, String) -> Unit,
    onUseWebPage: () -> Unit,
    onDismiss: () -> Unit,
) {
    val isTv = LocalIsTv.current
    var phone by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    // TV 数字键盘当前输入目标：false=手机号 true=验证码
    var editingCode by remember { mutableStateOf(false) }
    var nowMs by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(resendAtMs) {
        while (System.currentTimeMillis() < resendAtMs) {
            nowMs = System.currentTimeMillis()
            kotlinx.coroutines.delay(500L)
        }
        nowMs = System.currentTimeMillis()
    }
    val waitSec = ((resendAtMs - nowMs) / 1000L).coerceAtLeast(0L)
    GlassAlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("$moduleName 登录") },
        text = {
            if (isTv) {
                // TV：内嵌遥控数字键盘，不依赖盒子系统 IME；
                // 扫码登录提为首选（大屏摆码手机扫零输入）
                TvSmsLoginBody(
                    phone = phone,
                    code = code,
                    editingCode = editingCode,
                    busy = busy,
                    waitSec = waitSec,
                    error = error,
                    notice = notice,
                    onSelectField = { editingCode = it },
                    onDigit = { digit ->
                        if (editingCode) {
                            code = (code + digit).take(8)
                        } else {
                            phone = (phone + digit).take(14)
                        }
                    },
                    onDelete = {
                        if (editingCode) {
                            code = code.dropLast(1)
                        } else {
                            phone = phone.dropLast(1)
                        }
                    },
                    onClear = {
                        if (editingCode) code = "" else phone = ""
                    },
                    onSendCode = {
                        onSendCode(phone)
                        editingCode = true
                    },
                    onUseWebPage = onUseWebPage,
                )
            } else Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = phone,
                    onValueChange = {
                        phone = it.filter { c -> c.isDigit() || c == '+' }
                            .take(14)
                    },
                    label = { Text("手机号") },
                    placeholder = { Text("请输入手机号") },
                    singleLine = true,
                    enabled = !busy,
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Phone,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedTextField(
                        value = code,
                        onValueChange = {
                            code = it.filter { c -> c.isDigit() }.take(8)
                        },
                        label = { Text("验证码") },
                        placeholder = { Text("短信验证码") },
                        singleLine = true,
                        enabled = !busy,
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Number,
                        ),
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(
                        onClick = { onSendCode(phone) },
                        enabled = !busy && waitSec == 0L,
                    ) {
                        Text(
                            if (waitSec > 0) "${waitSec}s" else "获取验证码",
                        )
                    }
                }
                if (error.isNotEmpty()) {
                    Text(
                        error,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.error,
                    )
                } else if (notice.isNotEmpty()) {
                    Text(
                        notice,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                TextButton(
                    onClick = onUseWebPage,
                    enabled = !busy,
                ) { Text("改用网页登录") }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { onLogin(phone, code) },
                enabled = !busy,
                modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
            ) { Text(if (busy) "处理中…" else "登录") }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss, enabled = !busy,
                modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
            ) {
                Text("取消")
            }
        },
    )
}

/**
 * TV 短信登录体：手机号/验证码字段胶囊（方向键选字段）+
 * 遥控数字键盘（初始焦点归弹窗「取消」，键盘不抢）+
 * 获取验证码/扫码登录。
 * 全程不弹系统 IME；扫码为首选（emphasized）。
 */
@Composable
private fun TvSmsLoginBody(
    phone: String,
    code: String,
    editingCode: Boolean,
    busy: Boolean,
    waitSec: Long,
    error: String,
    notice: String,
    onSelectField: (Boolean) -> Unit,
    onDigit: (Char) -> Unit,
    onDelete: () -> Unit,
    onClear: () -> Unit,
    onSendCode: () -> Unit,
    onUseWebPage: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf(false to "手机号", true to "验证码").forEach { (isCode, label) ->
                val value = if (isCode) code else phone
                val selected = editingCode == isCode
                Box(
                    Modifier.weight(1f).height(56.dp)
                        .tvFocusHighlight(RoundedCornerShape(12.dp))
                        .glassSurface(RoundedCornerShape(12.dp), elevation = 0.dp)
                        .clickable(enabled = !busy) { onSelectField(isCode) }
                        .padding(horizontal = 12.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text(
                        if (value.isEmpty()) {
                            "$label（点选后用下方键盘输入）"
                        } else {
                            "$label $value"
                        },
                        fontSize = 15.sp,
                        fontWeight = if (selected) {
                            FontWeight.Bold
                        } else {
                            FontWeight.Normal
                        },
                        color = if (value.isEmpty()) {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        },
                        maxLines = 1,
                    )
                }
            }
        }
        TvNumericKeyboard(
            onDigit = { if (!busy) onDigit(it) },
            onDelete = { if (!busy) onDelete() },
            onClear = { if (!busy) onClear() },
            // 初始焦点二选一：GlassAlertDialog 已给「取消」
            // 初始焦点，键盘首键不再挂，防双初始竞态；
            // 方向键上移进键盘输入
            initialFocus = false,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TvKey(
                label = if (waitSec > 0) "${waitSec}s 后重发" else "获取验证码",
                modifier = Modifier.weight(1f),
                keyHeight = 52.dp,
            ) { if (!busy && waitSec == 0L) onSendCode() }
            TvKey(
                label = "扫码登录",
                modifier = Modifier.weight(1f),
                emphasized = true,
                keyHeight = 52.dp,
            ) { if (!busy) onUseWebPage() }
        }
        if (error.isNotEmpty()) {
            Text(
                error, fontSize = 13.sp,
                color = MaterialTheme.colorScheme.error,
            )
        } else if (notice.isNotEmpty()) {
            Text(
                notice, fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * 诊断页（10.5，对齐 iOS DiagnosticsView）：上半是数据层
 * 统计文本（版本/模块状态/下载任务/存储/日记），下半
 * 结构化区：内核记忆查看与清除、下载任务摘要、上次
 * 崩溃取证（10.6）、检查更新（9.10）、备份入口。
 * onBackup 由宿主接 AppState.exportBackup，未接时
 * 不摆按钮（不摆假入口）。
 */
@Composable
fun DiagnosticsScreen(
    text: String,
    onBack: () -> Unit = {},
    onRefresh: () -> Unit = {},
    onClearCache: () -> Unit = {},
    onBackup: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val isTv = LocalIsTv.current
    var crashText by remember { mutableStateOf("") }
    // 自动更新共享流程（同启动/「我的」）：手动查、查到即下
    val updateFlow = rememberUpdateFlow()
    LaunchedEffect(Unit) {
        crashText = withContext(Dispatchers.IO) {
            CrashReporter.pendingText(context)
        }
    }
    Column(
        Modifier.fillMaxSize()
            .then(if (isTv) Modifier else Modifier.lvEntrance()),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(
                horizontal = if (isTv) 32.dp else 16.dp,
                vertical = 8.dp,
            ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // TV 焦点死角修补：返回钮初始焦点+焦点环，
            // 进诊断页遥控有落点（手机触摸不变）
            Box(
                Modifier.size(44.dp)
                    .tvInitialFocus()
                    .tvFocusHighlight(RoundedCornerShape(50))
                    .glassSurface(RoundedCornerShape(50), elevation = if (isTv) 0.dp else 2.dp)
                    .clickable { onBack() },
                contentAlignment = Alignment.Center,
            ) { LvIconView(LvIcon.CHEVRON_LEFT, size = 18.dp, tint = MaterialTheme.colorScheme.onSurface) }
            Spacer(Modifier.width(10.dp))
            Text(
                "诊断", fontSize = 19.sp, fontWeight = FontWeight.Bold,
                color = if (isTv) Color.White
                else MaterialTheme.colorScheme.onSurface,
            )
        }
        Column(
            Modifier.fillMaxSize()
                // TV 诊断卡限宽居中，不拉满全屏
                .padding(horizontal = if (isTv) 120.dp else 0.dp)
                .verticalScroll(rememberScrollState()),
        ) {
            GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Text(
                    text.ifEmpty { "正在统计…" },
                    fontSize = 13.sp,
                    lineHeight = 20.sp,
                    modifier = Modifier.padding(16.dp),
                )
            }
            Spacer(Modifier.height(16.dp))
            GlassCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                Column(Modifier.padding(16.dp)) {
                    Text(
                        "下载任务",
                        fontWeight = FontWeight.Bold, fontSize = 15.sp,
                    )
                    Text(
                        DownloadDirSettings.store?.taskSummary()
                            ?: "下载引擎尚未就绪",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "版本与更新",
                        fontWeight = FontWeight.Bold, fontSize = 15.sp,
                    )
                    Text(
                        "当前版本 " +
                            UpdateChecker.currentVersion(context)
                                .ifEmpty { "未知" } +
                            if (updateFlow.statusText.isNotEmpty()) {
                                " · ${updateFlow.statusText}"
                            } else {
                                ""
                            },
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(
                        onClick = {
                            updateFlow.startCheck(
                                manual = true,
                                autoDownload = true,
                            )
                        },
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) { Text("检查更新") }
                    UpdateFlowDialog(updateFlow)
                }
            }
            if (crashText.isNotEmpty()) {
                Spacer(Modifier.height(16.dp))
                GlassCard(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                ) {
                    Column(Modifier.padding(16.dp)) {
                        Text(
                            "上次崩溃",
                            fontWeight = FontWeight.Bold, fontSize = 15.sp,
                        )
                        Text(
                            crashText,
                            fontSize = 11.sp,
                            lineHeight = 15.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                        TextButton(
                            onClick = {
                                CrashReporter.clear(context)
                                crashText = ""
                            },
                            modifier = Modifier
                                .tvFocusHighlight(RoundedCornerShape(50)),
                        ) { Text("清除崩溃记录") }
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(
                Modifier.padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedButton(
                    onClick = onRefresh,
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text("重新统计") }
                Button(
                    onClick = onClearCache,
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text("清理缓存") }
                if (onBackup != null) {
                    OutlinedButton(
                        onClick = onBackup,
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) {
                        Text("导出备份")
                    }
                }
            }
            Spacer(Modifier.height(if (isTv) 32.dp else 96.dp))
        }
    }
}

/**
 * 376 网页播放屏（三平台）：绿果内全屏 WebView 打开官方
 * 播放页无感播放。共享登录 cookie（同 CookieManager，
 * 登录后不清副本）、桌面 UA 与登录一致防会话跳变、
 * 自动播放免手势、注入 JS 找 video 播放+全屏+最高画质、
 * 单圈加载、常亮、外部 scheme 拦截不跳出、官方 App
 * 兜底按钮。真机未验：各站页面结构不同，JS 为通用
 * best-effort，失败仍可手动点页面播放/全屏。
 */
@Composable
fun WebPlaybackScreen(
    title: String,
    platform: String,
    url: String,
    onClose: () -> Unit,
    onOpenOfficialApp: () -> Unit,
) {
    // TV 遥控口径：初始焦点给顶栏「关闭」；顶栏可见时方向键
    // 在顶栏按钮间移动、确认=点击；顶栏隐藏（4 秒无操作自动
    // 隐藏或 MENU 关）后焦点归根节点，确认=JS 播停、左右=
    // JS 快退/快进 10 秒、上下/MENU 唤出顶栏。WebView 本身
    // 不抢初始焦点（桌面页无 TV 焦点设计，方向键进网页选不了）。
    val isTv = LocalIsTv.current
    var topBarVisible by remember { mutableStateOf(true) }
    val rootFocus = remember { FocusRequester() }
    var loading by remember { mutableStateOf(true) }
    var loadError by remember { mutableStateOf("") }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var customView by remember {
        mutableStateOf<android.view.View?>(null)
    }
    var customCallback by remember {
        mutableStateOf<WebChromeClient.CustomViewCallback?>(null)
    }
    BackHandler {
        val cb = customCallback
        if (customView != null && cb != null) {
            cb.onCustomViewHidden()
        } else if (webViewRef?.canGoBack() == true) {
            webViewRef?.goBack()
        } else {
            onClose()
        }
    }
    // TV 顶栏自动隐藏：隐藏后焦点归根节点吃播放键，
    // 防焦点随顶栏移除而丢失、遥控失联
    LaunchedEffect(isTv, topBarVisible, customView) {
        if (isTv && topBarVisible && customView == null) {
            kotlinx.coroutines.delay(4000L)
            topBarVisible = false
        }
        if (isTv && !topBarVisible && customView == null) {
            runCatching { rootFocus.requestFocus() }
        }
    }
    fun webVideoJs(script: String) {
        webViewRef?.evaluateJavascript(script, null)
    }
    val showTopBar = !isTv || (topBarVisible && customView == null)
    Column(
        Modifier.fillMaxSize()
            .then(
                if (isTv) {
                    Modifier.focusRequester(rootFocus).focusable()
                        .onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) {
                                return@onPreviewKeyEvent false
                            }
                            when (event.nativeKeyEvent.keyCode) {
                                AndroidKeyEvent.KEYCODE_MENU -> {
                                    topBarVisible = !topBarVisible
                                    true
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_UP,
                                AndroidKeyEvent.KEYCODE_DPAD_DOWN -> {
                                    if (!topBarVisible) {
                                        topBarVisible = true
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_CENTER,
                                AndroidKeyEvent.KEYCODE_ENTER,
                                AndroidKeyEvent.KEYCODE_SPACE,
                                AndroidKeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> {
                                    if (!topBarVisible) {
                                        webVideoJs(WEB_TOGGLE_JS)
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_MEDIA_PLAY -> {
                                    webVideoJs(WEB_PLAY_ONLY_JS)
                                    true
                                }
                                AndroidKeyEvent.KEYCODE_MEDIA_PAUSE -> {
                                    webVideoJs(WEB_PAUSE_ONLY_JS)
                                    true
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_LEFT,
                                AndroidKeyEvent.KEYCODE_MEDIA_REWIND -> {
                                    if (!topBarVisible) {
                                        webVideoJs(WEB_SEEK_BACK_JS)
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_RIGHT,
                                AndroidKeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> {
                                    if (!topBarVisible) {
                                        webVideoJs(WEB_SEEK_FORWARD_JS)
                                        true
                                    } else {
                                        false
                                    }
                                }
                                else -> false
                            }
                        }
                } else {
                    Modifier
                }
            ),
    ) {
        if (showTopBar) Row(
            Modifier.fillMaxWidth()
                .padding(
                    horizontal = if (isTv) 24.dp else 8.dp,
                    vertical = 4.dp,
                ),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(
                onClick = onClose,
                modifier = Modifier.tvInitialFocus()
                    .tvFocusHighlight(RoundedCornerShape(50)),
            ) { Text("关闭") }
            Text(
                title.ifEmpty { platform },
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                modifier = Modifier.weight(1f),
            )
            TextButton(
                onClick = {
                    loadError = ""
                    loading = true
                    webViewRef?.loadUrl(url)
                },
                modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
            ) { Text("刷新") }
            TextButton(
                onClick = onOpenOfficialApp,
                modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
            ) {
                Text("官方App")
            }
        }
        if (loadError.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    loadError,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = {
                        loadError = ""
                        loading = true
                        webViewRef?.loadUrl(url)
                    },
                    modifier = Modifier.tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text("重新加载") }
            }
        }
        Box(Modifier.fillMaxSize()) {
            AndroidView(
                factory = { ctx ->
                    WebView(ctx).apply {
                        webViewRef = this
                        keepScreenOn = true
                        // 可聚焦（点按/方向键下移可进页），但
                        // 初始焦点在顶栏，不主动 requestFocus
                        isFocusable = true
                        isFocusableInTouchMode = true
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        settings.mixedContentMode =
                            WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                        settings.useWideViewPort = true
                        settings.loadWithOverviewMode = true
                        settings.setSupportZoom(true)
                        settings.builtInZoomControls = true
                        settings.displayZoomControls = false
                        settings.textZoom = 100
                        // 自动播放免手势（无感播放核心）
                        settings.mediaPlaybackRequiresUserGesture =
                            false
                        settings.setSupportMultipleWindows(true)
                        settings.javaScriptCanOpenWindowsAutomatically =
                            true
                        // 与三平台登录同桌面 UA：会话/设备
                        // 口径一致，不因 UA 跳变被风控
                        settings.userAgentString =
                            "Mozilla/5.0 (Windows NT 10.0; " +
                            "Win64; x64) AppleWebKit/537.36 " +
                            "(KHTML, like Gecko) " +
                            "Chrome/120.0.0.0 Safari/537.36"
                        val wv = this
                        CookieManager.getInstance().apply {
                            setAcceptCookie(true)
                            setAcceptThirdPartyCookies(wv, true)
                        }
                        webChromeClient = object : WebChromeClient() {
                            override fun onShowCustomView(
                                view: android.view.View?,
                                callback: CustomViewCallback?,
                            ) {
                                customView = view
                                customCallback = callback
                            }

                            override fun onHideCustomView() {
                                customView = null
                                customCallback = null
                            }

                            override fun onCreateWindow(
                                view: WebView?,
                                isDialog: Boolean,
                                isUserGesture: Boolean,
                                resultMsg: Message?,
                            ): Boolean {
                                val transport = resultMsg?.obj as?
                                    WebView.WebViewTransport
                                    ?: return false
                                val popup = WebView(ctx)
                                popup.webViewClient =
                                    object : WebViewClient() {
                                        override fun shouldOverrideUrlLoading(
                                            v: WebView?,
                                            req: WebResourceRequest?,
                                        ): Boolean {
                                            val target =
                                                req?.url?.toString()
                                                    ?: return true
                                            if (target.startsWith(
                                                    "http://",
                                                ) ||
                                                target.startsWith(
                                                    "https://",
                                                )
                                            ) {
                                                wv.loadUrl(target)
                                            }
                                            return true
                                        }
                                    }
                                transport.webView = popup
                                resultMsg.sendToTarget()
                                return true
                            }
                        }
                        webViewClient = object : WebViewClient() {
                            override fun shouldOverrideUrlLoading(
                                view: WebView?,
                                request: WebResourceRequest?,
                            ): Boolean {
                                val target =
                                    request?.url?.toString()
                                        ?: return true
                                // 外部 scheme（唤起官方App等）
                                // 拦截留在绿果内，不跳出
                                if (!target.startsWith("http://") &&
                                    !target.startsWith("https://")
                                ) {
                                    DiaryStore.add(
                                        "网页播放拦截外部scheme：" +
                                            target.substringBefore(":"),
                                    )
                                    return true
                                }
                                return false
                            }

                            override fun onPageFinished(
                                view: WebView?,
                                finishedUrl: String?,
                            ) {
                                loading = false
                                CookieManager.getInstance().flush()
                                // 无感播放注入：找 video 播放、
                                // 全屏、关下载横幅；轮询至
                                // 播放中或 30 次止
                                view?.evaluateJavascript(
                                    WEB_PLAY_JS, null,
                                )
                            }

                            override fun onReceivedError(
                                view: WebView?,
                                request: WebResourceRequest?,
                                error: WebResourceError?,
                            ) {
                                if (request?.isForMainFrame ==
                                    true
                                ) {
                                    loading = false
                                    loadError =
                                        "官方网页没打开，可点" +
                                        "重新加载或改用官方App"
                                }
                            }
                        }
                        loadUrl(url)
                    }
                },
                modifier = Modifier.fillMaxSize(),
            )
            val cv = customView
            if (cv != null) {
                AndroidView(
                    factory = { cv },
                    modifier = Modifier.fillMaxSize(),
                )
            }
            if (loading) {
                Box(
                    Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment =
                            Alignment.CenterHorizontally,
                    ) {
                        androidx.compose.material3
                            .CircularProgressIndicator()
                        Spacer(Modifier.height(10.dp))
                        Text(
                            "正在打开${platform}官方网页…",
                            fontSize = 13.sp,
                        )
                    }
                }
            }
        }
    }
    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose {
            webViewRef?.apply {
                stopLoading()
                loadUrl("about:blank")
                destroy()
            }
            webViewRef = null
        }
    }
}

/** TV 键桥 JS：找当前 video 播停/快进退（多 video 取未暂停或首个）。 */
private const val WEB_VIDEO_PICK_JS =
    "var vs=document.querySelectorAll('video');" +
        "var v=null;for(var i=0;i<vs.length;i++)" +
        "{if(!vs[i].paused){v=vs[i];break;}}" +
        "if(!v&&vs.length)v=vs[0];"
private const val WEB_TOGGLE_JS =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v){if(v.paused){var p=v.play();" +
        "if(p)p.catch(function(){});}else v.pause();}" +
        "}catch(e){}})()"
private const val WEB_PLAY_ONLY_JS =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v&&v.paused){var p=v.play();" +
        "if(p)p.catch(function(){});}" +
        "}catch(e){}})()"
private const val WEB_PAUSE_ONLY_JS =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v&&!v.paused)v.pause();" +
        "}catch(e){}})()"
private const val WEB_SEEK_BACK_JS =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v)v.currentTime=Math.max(0,v.currentTime-10);" +
        "}catch(e){}})()"
private const val WEB_SEEK_FORWARD_JS =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v){var t=v.currentTime+10;" +
        "if(isFinite(v.duration))t=Math.min(t,v.duration);" +
        "v.currentTime=t;}" +
        "}catch(e){}})()"

/** 通用无感播放注入：video.play + 全屏 + 关横幅。
 *  画质档位各站菜单结构不同，只点已展开菜单里的
 *  最高档文本，不主动开菜单防误点。 */
private const val WEB_PLAY_JS = """
(function(){
  if (window.__lvguoWebPlay) return;
  window.__lvguoWebPlay = true;
  var tries = 0;
  var timer = setInterval(function(){
    tries++;
    try {
      document.querySelectorAll('video').forEach(function(v){
        v.setAttribute('playsinline','');
        if (v.paused) { var p = v.play(); if (p) p.catch(function(){}); }
      });
      var v = document.querySelector('video');
      if (v && !v.paused && v.readyState >= 2) {
        var box = v.closest('div') || v;
        if (!document.fullscreenElement &&
            box.requestFullscreen) {
          var fp = box.requestFullscreen();
          if (fp) fp.catch(function(){});
        }
        clearInterval(timer);
        return;
      }
      var btns = document.querySelectorAll(
        '[class*="play"],[class*="Play"],button');
      for (var i = 0; i < btns.length; i++) {
        var t = (btns[i].className || '') + ' ' +
          (btns[i].textContent || '');
        if (/play|播放/i.test(t) && btns[i].offsetParent) {
          btns[i].click(); break;
        }
      }
    } catch (e) {}
    if (tries > 30) clearInterval(timer);
  }, 1000);
})();
"""
