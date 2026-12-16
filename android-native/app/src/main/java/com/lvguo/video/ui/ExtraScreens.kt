package com.lvguo.video.ui

import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Message
import android.util.Base64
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
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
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
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.draw.clip
import androidx.compose.ui.zIndex
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalContext
import androidx.compose.runtime.DisposableEffect
import com.lvguo.video.data.CrashReporter
import com.lvguo.video.data.DiaryStore
import com.lvguo.video.data.DownloadDirSettings
import com.lvguo.video.data.UpdateChecker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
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
 * TV 扫码轮询 JS：后台登录页里提取二维码（canvas/img/svg/
 * 背景图，同源 iframe 一并扫）转 dataURL 交宿主原生大图
 * 显示，并检测已扫码/已过期/已登录文本标记。三平台登录
 * 页是桌面站首页：找不到二维码时先自动点右上「登录」开
 * 弹窗，再点「扫码登录」tab/扫码图标（均节流）；过期时
 * 自动点页面「点击刷新」。跨域 iframe 里的二维码提取不
 * 到，hint=iframe，宿主超时自动显示网页兜底。返回 JSON。
 */
private const val TV_QR_POLL_JS = """
(function(){try{
var out={state:'waiting',qr:'',hint:''};
var H=__QR_HINTS__;
var EXTRACT=__QR_EXTRACT__;
var text=document.body?(document.body.innerText||''):'';
function vis(win,r){return r.width>=40&&r.height>=40&&
r.bottom>0&&r.right>0&&r.top<win.innerHeight&&
r.left<win.innerWidth;}
function square(r){return Math.abs(r.width-r.height)<=
Math.max(r.width,r.height)*0.35;}
function shown(win,el){try{
var cs=win.getComputedStyle(el);
return cs.display!=='none'&&cs.visibility!=='hidden'&&
parseFloat(cs.opacity||'1')>0.05;}catch(e){return true;}}
function norm(src){
if(!src)return '';
if(src.indexOf('//')===0)return 'https:'+src;
return src;}
function scanDoc(doc){
var win=doc.defaultView||window;
var cands=[];
var els=doc.querySelectorAll('canvas,img,svg');
for(var i=0;i<els.length;i++){
var el=els[i];var r=el.getBoundingClientRect();
if(!vis(win,r)||!square(r)||!shown(win,el))continue;
var tag=el.tagName.toLowerCase();
var cls=(el.className&&el.className.baseVal!==undefined)?
el.className.baseVal:(el.className||'');
var hint=cls+' '+(el.id||'')+' '+
(el.getAttribute('alt')||'')+' '+(el.getAttribute('src')||'')+
' '+((el.parentElement&&el.parentElement.className)||'');
var score=r.width*r.height;
var isQr=/qr|qrcode|二维码|scan/i.test(hint);
if(isQr)score*=6;
if(tag==='canvas')score*=1.5;
if(!isQr&&/avatar|logo|icon|banner|cover|poster|thumb/i
.test(hint))score/=10;
cands.push({el:el,tag:tag,score:score});}
cands.sort(function(a,b){return b.score-a.score;});
for(var c=0;c<cands.length&&c<6;c++){
var cand=cands[c];var e=cand.el;
try{
if(cand.tag==='canvas'){
if(e.width>=40&&e.height>=40){
var d=e.toDataURL('image/png');
if(d&&d.length>2000)return d;}}
else if(cand.tag==='img'){
var src=norm(e.currentSrc||e.src||'');
if(src.indexOf('data:image')===0)return src;
if(src&&e.naturalWidth>=40){
try{
var cv=doc.createElement('canvas');
cv.width=e.naturalWidth;cv.height=e.naturalHeight;
var cx=cv.getContext('2d');
cx.fillStyle='#ffffff';
cx.fillRect(0,0,cv.width,cv.height);
cx.drawImage(e,0,0);
var dd=cv.toDataURL('image/png');
if(dd&&dd.length>2000)return dd;
}catch(taint){return src;}}}
else if(cand.tag==='svg'){
var xml=new XMLSerializer().serializeToString(e);
var svgKey=xml.length+':'+xml.substring(0,120);
if(win.__lvguoQrData&&win.__lvguoQrSvgKey===svgKey){
return win.__lvguoQrData;}
win.__lvguoQrSvgKey=svgKey;
var im=new Image();
im.onload=function(){try{
var c2=doc.createElement('canvas');
c2.width=400;c2.height=400;
var x2=c2.getContext('2d');
x2.fillStyle='#ffffff';x2.fillRect(0,0,400,400);
x2.drawImage(im,0,0,400,400);
win.__lvguoQrData=c2.toDataURL('image/png');
}catch(err){}};
im.src='data:image/svg+xml;charset=utf-8,'+
encodeURIComponent(xml);}
}catch(err2){}}
var bgs=doc.querySelectorAll(
'[class*=qr],[class*=Qr],[class*=QR],[id*=qr],[id*=QR]');
for(var b=0;b<bgs.length;b++){
var br=bgs[b].getBoundingClientRect();
if(!vis(win,br)||!square(br)||!shown(win,bgs[b]))continue;
var bg=win.getComputedStyle(bgs[b]).backgroundImage||'';
var m=bg.match(/url\(["']?(.*?)["']?\)/);
if(m&&m[1])return norm(m[1]);}
return '';}
function extractEl(el){
try{
var tag=el.tagName.toLowerCase();
if(tag==='iframe'){
try{var fd2=el.contentDocument;
if(fd2&&fd2.body)return scanDoc(fd2);}catch(cx){}
out.hint='iframe';return '';}
if(tag==='canvas'&&el.width>=40&&el.height>=40){
var d3=el.toDataURL('image/png');
if(d3&&d3.length>2000)return d3;}
if(tag==='img'){
var src3=norm(el.currentSrc||el.src||'');
if(src3.indexOf('data:image')===0)return src3;
if(src3&&el.naturalWidth>=40){
try{var cv3=document.createElement('canvas');
cv3.width=el.naturalWidth;cv3.height=el.naturalHeight;
var cx3=cv3.getContext('2d');
cx3.fillStyle='#ffffff';
cx3.fillRect(0,0,cv3.width,cv3.height);
cx3.drawImage(el,0,0);
var dd3=cv3.toDataURL('image/png');
if(dd3&&dd3.length>2000)return dd3;
}catch(t3){return src3;}}}
var inner=el.querySelectorAll('canvas,img,svg,iframe');
for(var q=0;q<inner.length;q++){
var qr2=extractEl(inner[q]);
if(qr2)return qr2;}
var bg3=window.getComputedStyle(el).backgroundImage||'';
var m3=bg3.match(/url\(["']?(.*?)["']?\)/);
if(m3&&m3[1])return norm(m3[1]);
}catch(e3){}
return '';}
function hintQr(){
if(!H||!H.qrSelectors)return '';
for(var i=0;i<H.qrSelectors.length;i++){
var els;
try{els=document.querySelectorAll(H.qrSelectors[i]);}
catch(selErr){continue;}
for(var j=0;j<els.length;j++){
var r=els[j].getBoundingClientRect();
if(r.width<40||r.height<40)continue;
if(!shown(window,els[j]))continue;
var got=extractEl(els[j]);
if(got){out.hint='hint-qr';return got;}}}
return '';}
function clickSelectors(sels,key,maxClicks){
if(!sels||!sels.length)return false;
var nowC=Date.now();
if((window[key+'Clicks']||0)>=maxClicks)return false;
if(nowC-(window[key+'At']||0)<=4000)return false;
for(var i=0;i<sels.length;i++){
var els;
try{els=document.querySelectorAll(sels[i]);}
catch(selErr2){continue;}
for(var j=0;j<els.length;j++){
var r=els[j].getBoundingClientRect();
if(r.width<10||r.height<10)continue;
if(!shown(window,els[j]))continue;
window[key+'At']=nowC;
window[key+'Clicks']=(window[key+'Clicks']||0)+1;
els[j].click();return true;}}
return false;}
function clickTexts(texts,key,maxClicks){
if(!texts||!texts.length)return false;
var nowT=Date.now();
if((window[key+'Clicks']||0)>=maxClicks)return false;
if(nowT-(window[key+'At']||0)<=4000)return false;
var els=document.querySelectorAll('div,span,a,button,li');
for(var i=0;i<els.length;i++){
var t=(els[i].innerText||'').trim();
if(texts.indexOf(t)<0)continue;
var r=els[i].getBoundingClientRect();
if(r.width<20||r.height<14||r.width>300||r.height>100)
continue;
if(!shown(window,els[i]))continue;
window[key+'At']=nowT;
window[key+'Clicks']=(window[key+'Clicks']||0)+1;
els[i].click();return true;}
return false;}
function hintQrVisible(){
if(!H||!H.qrSelectors)return false;
for(var i=0;i<H.qrSelectors.length;i++){
var els;
try{els=document.querySelectorAll(H.qrSelectors[i]);}
catch(selErr3){continue;}
for(var j=0;j<els.length;j++){
var r=els[j].getBoundingClientRect();
if(r.width>=40&&r.height>=40&&shown(window,els[j]))
return true;}}
return false;}
if(EXTRACT){out.qr=hintQr()||scanDoc(document);}
else if(hintQrVisible()){out.qr='visible';out.hint='hint-qr';}
if(EXTRACT&&!out.qr){
var frames=document.querySelectorAll('iframe');
for(var f=0;f<frames.length&&!out.qr;f++){
try{
var fd=frames[f].contentDocument;
if(fd&&fd.body)out.qr=scanDoc(fd);
}catch(cross){
var fs=frames[f].src||'';
if(/qr|login|passport/i.test(fs))out.hint='iframe';}}}
var strong=text.indexOf('退出登录')>=0||
text.indexOf('退出账号')>=0||text.indexOf('注销账号')>=0;
if(strong){out.state='loggedin';return JSON.stringify(out);}
if(H&&H.successTexts&&!out.qr){
for(var si=0;si<H.successTexts.length;si++){
if(H.successTexts[si]&&
text.indexOf(H.successTexts[si])>=0){
out.state='loggedin';out.hint='hint-success';
return JSON.stringify(out);}}}
if(!out.qr&&/登录成功(?!后|将|可|即)/.test(text)){
out.state='loggedin';return JSON.stringify(out);}
if(text.indexOf('已扫码')>=0||text.indexOf('扫码成功')>=0||
text.indexOf('手机上确认')>=0||text.indexOf('请在手机确认')>=0){
window.__lvguoQrSeen=1;
out.state='scanned';return JSON.stringify(out);}
var hintExpired=false;
if(H&&H.expiredTexts){
for(var ei=0;ei<H.expiredTexts.length;ei++){
if(H.expiredTexts[ei]&&
text.indexOf(H.expiredTexts[ei])>=0){
hintExpired=true;break;}}}
var expired=hintExpired||
text.indexOf('二维码已过期')>=0||
text.indexOf('二维码过期')>=0||text.indexOf('二维码已失效')>=0||
text.indexOf('二维码失效')>=0||
(text.indexOf('二维码')>=0&&text.indexOf('点击刷新')>=0);
if(expired){
out.state='expired';
if(H&&clickSelectors(H.refreshSelectors,
'__lvguoHintRefresh',10)){
out.hint='clicked-hint-refresh';
return JSON.stringify(out);}
var now=Date.now();
if(now-(window.__lvguoQrRefreshAt||0)>5000){
var btns=document.querySelectorAll('div,span,a,button');
for(var k=0;k<btns.length;k++){
if((btns[k].innerText||'').trim()==='点击刷新'){
window.__lvguoQrRefreshAt=now;
btns[k].click();out.hint='clicked-refresh';break;}}}
return JSON.stringify(out);}
if(out.qr){window.__lvguoQrSeen=1;
out.state='qr';return JSON.stringify(out);}
// hints 点选顺序：先登录入口开弹窗，再切扫码（二维码
// 已可见时上面已返回，不会 toggle 切回去）；全 miss
// 落回下面通用文案点选。二维码出现过就停自动点选：
// 用户手动切验证码/密码 tab 时不许跟用户抢（toggle
// 型扫码钮连点还会把二维码切回去）
if(window.__lvguoQrSeen)return JSON.stringify(out);
if(H&&clickSelectors(H.loginTriggerSelectors,
'__lvguoHintTrigger',5)){
out.hint='clicked-hint-trigger';
return JSON.stringify(out);}
if(H&&clickSelectors(H.loginMethodSelectors,
'__lvguoHintMethod',6)){
out.hint='clicked-hint-method';
return JSON.stringify(out);}
if(H&&clickTexts(H.loginMethodTexts,
'__lvguoHintMethodText',6)){
out.hint='clicked-hint-method-text';
return JSON.stringify(out);}
var now2=Date.now();
var modalOpen=/扫码登录|验证码登录|手机号登录|密码登录|微信登录|QQ登录|请使用.*扫码|打开.*扫一扫/.test(text);
if(!modalOpen&&(window.__lvguoLoginBtnClicks||0)<5&&
now2-(window.__lvguoLoginBtnAt||0)>5000){
var cands2=document.querySelectorAll('button,a,div,span');
var best=null;var bestScore=-1;
for(var k2=0;k2<cands2.length;k2++){
var t2=(cands2[k2].innerText||'').trim();
if(t2!=='登录'&&t2!=='登录/注册'&&t2!=='立即登录'&&
t2!=='注册/登录')continue;
var r2=cands2[k2].getBoundingClientRect();
if(r2.width<20||r2.height<14||r2.width>200||r2.height>90)
continue;
if(!shown(window,cands2[k2]))continue;
var sc2=(r2.top<240?100000:0)+r2.left-
(r2.width*r2.height)/100;
if(sc2>bestScore){bestScore=sc2;best=cands2[k2];}}
if(best){
window.__lvguoLoginBtnAt=now2;
window.__lvguoLoginBtnClicks=
(window.__lvguoLoginBtnClicks||0)+1;
best.click();out.hint='clicked-login-btn';
return JSON.stringify(out);}}
if((window.__lvguoScanTabClicks||0)<8&&
now2-(window.__lvguoScanTabAt||0)>4000){
var tabs=document.querySelectorAll('div,span,a,button,li');
for(var t=0;t<tabs.length;t++){
var tt=(tabs[t].innerText||'').trim();
if(tt!=='扫码登录'&&tt!=='二维码登录'&&tt!=='扫码'&&
tt!=='微信扫码'&&tt!=='APP扫码'&&tt!=='App扫码')continue;
var tr=tabs[t].getBoundingClientRect();
if(tr.width<20||tr.height<14||tr.width>260||tr.height>90)
continue;
if(!shown(window,tabs[t]))continue;
window.__lvguoScanTabAt=now2;
window.__lvguoScanTabClicks=
(window.__lvguoScanTabClicks||0)+1;
tabs[t].click();out.hint='clicked-scan-tab';
return JSON.stringify(out);}}
if(modalOpen&&(window.__lvguoScanIconClicks||0)<6&&
now2-(window.__lvguoScanIconAt||0)>4000){
var icons=document.querySelectorAll(
'[title*=扫码],[aria-label*=扫码],[class*=scan],'+
'[class*=Scan],[class*=qrcode-icon],[class*=qr-icon]');
for(var s=0;s<icons.length;s++){
var sr=icons[s].getBoundingClientRect();
if(sr.width<14||sr.height<14||sr.width>80||sr.height>80)
continue;
if(!shown(window,icons[s]))continue;
window.__lvguoScanIconAt=now2;
window.__lvguoScanIconClicks=
(window.__lvguoScanIconClicks||0)+1;
icons[s].click();out.hint='clicked-scan-icon';break;}}
return JSON.stringify(out);
}catch(e){return JSON.stringify(
{state:'waiting',qr:'',hint:'err'});}})()
"""

/** TV 网页兜底：放大二维码并滚到屏中央。 */
private const val TV_QR_ENLARGE_JS = """
(function(){try{
var n=0;var first=null;
var els=document.querySelectorAll('canvas,img,svg');
for(var i=0;i<els.length;i++){
var r=els[i].getBoundingClientRect();
if(r.width>=50&&r.width<=420&&
Math.abs(r.width-r.height)<r.width*0.4){
var hint=((els[i].className&&
els[i].className.baseVal!==undefined)?
els[i].className.baseVal:(els[i].className||''))+' '+
(els[i].id||'')+' '+((els[i].parentElement&&
els[i].parentElement.className)||'');
els[i].style.setProperty('width',__QR_SIZE__+'px','important');
els[i].style.setProperty('height',__QR_SIZE__+'px','important');
els[i].style.setProperty('min-width',__QR_SIZE__+'px','important');
els[i].style.setProperty('min-height',__QR_SIZE__+'px','important');
if(/qr|qrcode|scan/i.test(hint))first=els[i];
else if(!first)first=els[i];
n++;}}
if(first&&first.scrollIntoView)
first.scrollIntoView({block:'center',inline:'center'});
return 'qr'+n;
}catch(e){return 'err';}})()
"""

/**
 * 二维码位图采样解码（调用方须在 IO 线程）：先 bounds
 * 探尺寸，再按 2 的幂采样到长边 ≤512 才真解码。覆盖层
 * 显示 264dp，512 足够扫码清晰；原图可能是大图 img/
 * canvas 全尺寸解码，低端 TV 上白吃内存与主线程时间。
 * bounds 探不到尺寸（数据坏）直接返回 null 不硬解。
 */
private fun decodeQrBitmapSampled(bytes: ByteArray): Bitmap? {
    val bounds = BitmapFactory.Options().apply {
        inJustDecodeBounds = true
    }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
        return null
    }
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 512) {
        sample *= 2
    }
    val options = BitmapFactory.Options().apply {
        inSampleSize = sample
    }
    return BitmapFactory.decodeByteArray(
        bytes, 0, bytes.size, options,
    )
}

/** TV 会话 cookie 名单：已扫码后新出现才算登录信号。 */
private val TV_SESSION_COOKIE_NAMES = setOf(
    "sessionid", "sessionid_ss", "sid_tt", "uid_tt",
    "uid_tt_ss", "passport_auth_status", "auth_token",
    "access_token", "refresh_token", "login_token",
    "user_token", "sso_token",
)

/**
 * TV 扫码覆盖层：不透明盖住后台 WebView，只露宿主原生
 * 二维码大图（白底卡）+ 源名 + 状态 + 刷新/显示网页钮。
 * WebView 在下层保持布局存活，JS 轮询提取二维码与
 * 登录状态；提取不到时用户可刷新或显示网页手动登录。
 */
@Composable
private fun TvQrLoginOverlay(
    moduleName: String,
    scanApp: String = "",
    qrBitmap: ImageBitmap?,
    status: String,
    waitSec: Int,
    loadError: String,
    onRefresh: () -> Unit,
    onReveal: () -> Unit,
) {
    Box(
        Modifier.fillMaxSize().background(Color(0xFF10131A)),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                Modifier.size(300.dp)
                    .clip(RoundedCornerShape(20.dp))
                    .background(Color.White),
                contentAlignment = Alignment.Center,
            ) {
                if (qrBitmap != null) {
                    Image(
                        bitmap = qrBitmap,
                        contentDescription = "$moduleName 登录二维码",
                        modifier = Modifier.size(264.dp),
                        contentScale = ContentScale.Fit,
                    )
                    if (status == "expired") {
                        Box(
                            Modifier.fillMaxSize()
                                .background(Color.Black.copy(alpha = 0.55f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                "二维码已过期",
                                color = Color.White,
                                fontSize = 20.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }
                } else {
                    Column(
                        horizontalAlignment =
                            Alignment.CenterHorizontally,
                        verticalArrangement =
                            Arrangement.spacedBy(14.dp),
                    ) {
                        CircularProgressIndicator(
                            color = Color(0xFF333333),
                        )
                        Text(
                            "二维码准备中…",
                            color = Color(0xFF333333),
                            fontSize = 16.sp,
                        )
                    }
                }
            }
            Text(
                "$moduleName 扫码登录",
                color = Color.White,
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                when {
                    loadError.isNotEmpty() -> loadError
                    status == "verifying" -> "登录成功，正在核验…"
                    status == "scanned" -> "已扫码，请在手机上确认"
                    status == "expired" ->
                        "二维码已过期，点「刷新二维码」重新获取"
                    qrBitmap != null && scanApp.isNotEmpty() ->
                        "请用${scanApp}扫一扫登录"
                    qrBitmap != null -> "请用手机扫码登录"
                    waitSec >= 15 ->
                        "还没提取到二维码，可刷新，或显示网页手动登录"
                    else -> "正在准备二维码…"
                },
                color = Color.White.copy(alpha = 0.75f),
                fontSize = 16.sp,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                TvKey(
                    label = "刷新二维码",
                    modifier = Modifier.width(190.dp),
                    emphasized = status == "expired" ||
                        (qrBitmap == null && waitSec >= 15),
                    keyHeight = 52.dp,
                ) { onRefresh() }
                TvKey(
                    label = "显示网页",
                    modifier = Modifier.width(160.dp),
                    keyHeight = 52.dp,
                ) { onReveal() }
            }
        }
    }
}

/**
 * 模块登录页：手机 WebView 打开模块自有登录页完成登录；
 * TV 不露网页——WebView 后台加载，宿主原生大图显示提取
 * 的二维码供手机扫，轮询检测已登录后自动关页核验；
 * 顶部钮 TV 为「取消」（不标记登录、不走核验），手机
 * 为「完成」。手机带 qrHints 同走扫码优先：自动调出
 * 二维码放大露在页面上，成功信号自动关页核验。关页
 * 后由数据层 importCookie/pullSession/
 * verifyStatus 核验，核验通过才报登录成功。
 */
@Composable
fun LoginWebViewScreen(
    moduleName: String,
    url: String,
    // 309 登录桥：UA 与模块 fetch 一致（模块给的或宿主
    // 默认 UA）；cookieHosts 非空时关页导出该域 Cookie
    userAgent: String = "",
    cookieHosts: List<String> = emptyList(),
    // 三平台扫码提示（loginPage.qrHints）：TV 轮询 JS
    // 按选择器点登录/切扫码/提取二维码，无 hints 走通用
    qrHints: com.lvguo.video.module.QrLoginHints? = null,
    onClose: (String, String) -> Unit = { _, _ -> },
    // TV 取消：直接关页不核验、不标记登录（宿主接
    // dismissLoginRequest）；手机不走此路
    onCancel: () -> Unit = {},
) {
    // TV 登录口径与手机相反：大屏摆二维码、手机扫，零输入；
    // 不自动切验证码 tab（见桌面模态 JS 的 lvguoTv 分支），
    // 完成钮带初始焦点，方向键下移进 WebView
    val isTv = LocalIsTv.current
    // 三平台（腾讯/爱奇艺/优酷）登录页是桌面站首页，
    // 二维码只在桌面/PAD 登录弹窗里出；模块没给 UA 时
    // 宿主默认手机 UA 打开只会拿到移动页、无二维码
    // （真机三家都不显示）。TV 扫码登录对这三家改用
    // 与模块 fetch 同串桌面 UA，桌面模态修正（自动点
    // 登录开弹窗/钉卡片）随之生效。手机同理：带
    // qrHints 的三平台登录靠桌面弹窗出二维码，模块
    // 没给 UA 时手机默认 iPhone UA 只拿到移动页、无
    // 二维码可扫（qrHints 在手机端此前无人消费）。
    // 桌面 UA 与模块 fetch/网页播放同串，身份固定
    // 不轮换，只占原网页终端名额。模块给了 UA 不动。
    val loginHost = runCatching { Uri.parse(url).host }
        .getOrNull()?.lowercase() ?: ""
    val tvDesktopLoginHost = (isTv || qrHints != null) &&
        userAgent.isEmpty() &&
        listOf("qq.com", "iqiyi.com", "youku.com").any {
            loginHost == it || loginHost.endsWith(".$it")
        }
    val effectiveUa = userAgent.ifEmpty {
        if (tvDesktopLoginHost) {
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/120.0.0.0 Safari/537.36"
        } else {
            com.lvguo.video.module.HostBridge.DEFAULT_USER_AGENT
        }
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
    // TV 扫码模式状态：二维码位图/状态/等待秒数/是否
    // 显示网页兜底/是否已关页（防轮询与点击双关）
    var tvQrBitmap by remember { mutableStateOf<ImageBitmap?>(null) }
    var tvQrStatus by remember { mutableStateOf("waiting") }
    var tvQrWaitSec by remember { mutableIntStateOf(0) }
    var tvQrRevealed by remember { mutableStateOf(false) }
    // 提取不到二维码时自动显示网页兜底只做一次，
    // 用户点「回到扫码」后不反复弹回网页
    var tvQrAutoRevealed by remember { mutableStateOf(false) }
    var tvClosed by remember { mutableStateOf(false) }
    var tvLastQrKey by remember { mutableStateOf("") }
    var tvScannedSeen by remember { mutableStateOf(false) }
    var tvCookieBaseline by remember {
        mutableStateOf<Set<String>?>(null)
    }
    var tvQrHintLogged by remember { mutableStateOf("") }
    var tvQrStartMs by remember {
        mutableStateOf(System.currentTimeMillis())
    }
    val tvScope = rememberCoroutineScope()
    // 轮询 JS 注入 hints JSON（org.json 编码+U+2028/29
    // 转义防注入，同网页原生化口径）；无 hints 注 null
    // 走通用提取
    val tvQrPollJs = remember(qrHints, isTv) {
        val hintsJson = qrHints?.let { h ->
            fun arr(list: List<String>) =
                org.json.JSONArray(list)
            org.json.JSONObject()
                .put(
                    "loginTriggerSelectors",
                    arr(h.loginTriggerSelectors),
                )
                .put(
                    "loginMethodSelectors",
                    arr(h.loginMethodSelectors),
                )
                .put(
                    "loginMethodTexts",
                    arr(h.loginMethodTexts),
                )
                .put("qrSelectors", arr(h.qrSelectors))
                .put(
                    "refreshSelectors",
                    arr(h.refreshSelectors),
                )
                .put("expiredTexts", arr(h.expiredTexts))
                .put("successTexts", arr(h.successTexts))
                .toString()
                .replace("\u2028", "\\u2028")
                .replace("\u2029", "\\u2029")
        } ?: "null"
        // TV 提取二维码转原生大图；手机页面本身露二维码，
        // 只观察状态（成功/已扫码/过期）不提取，省 dataURL
        // 往返。两端共用点选/成功判定，成功都只关页核验
        TV_QR_POLL_JS.replace("__QR_HINTS__", hintsJson)
            .replace(
                "__QR_EXTRACT__",
                if (isTv) "true" else "false",
            )
    }
    fun closeWithCookies() {
        if (tvClosed) return
        tvClosed = true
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
    // TV 取消：不导出 cookie、不走核验、不标记登录，
    // 直接关页（点了就算登录是 bug，成功只认核验）
    fun cancelLogin() {
        if (tvClosed) return
        tvClosed = true
        DiaryStore.add("登录页TV取消：未标记登录")
        onCancel()
    }
    // 313 系统返回键也走 cookie 导出关页：旧版 MainActivity
    // 返回直接 onLoginClosed() 空 cookie，登录完按返回
    // 会话全丢（只有点「完成」才导出）。TV 相反：返回=
    // 取消，未扫码成功不许把半截会话送去核验冒充登录；
    // 扫码成功由轮询自动关页核验，手动兜底走显示网页
    // 后的「已登录，点此核验」钮
    BackHandler { if (isTv) cancelLogin() else closeWithCookies() }
    var loadError by remember { mutableStateOf("") }
    // TV 重新加载点击后错误行整行移除、焦点元素消失：
    // tick 变化把焦点交回「完成」（tvInitialFocus 仅 TV 请求）
    var doneFocusTick by remember { mutableIntStateOf(0) }
    var loginWebViewRef by remember { mutableStateOf<WebView?>(null) }
    var autoRetryCount by remember { mutableStateOf(0) }
    // 主框架出错后紧跟的 onPageFinished 不许把错误文案清掉
    var httpErrorPending by remember { mutableStateOf(false) }
    // TV 扫码轮询：JS 提取二维码+检测已扫码/过期/已登录；
    // 已扫码后会话 cookie 新出现也算登录信号（基线在
    // 二维码首次出现时拍，防游客 cookie 误报）。命中
    // 已登录自动 closeWithCookies 走既有核验，核验通过
    // 才报成功；未命中什么都不标记
    LaunchedEffect(isTv, effectiveUrl) {
        if (!isTv) return@LaunchedEffect
        fun cookieMap(): Map<String, String> {
            if (cookieHosts.isEmpty()) return emptyMap()
            val manager = CookieManager.getInstance()
            val merged = LinkedHashMap<String, String>()
            for (host in cookieHosts) {
                val bare = host.removePrefix("*.")
                for (candidate in
                    listOf(bare, "www.$bare", "sso.$bare")) {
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
            return merged
        }
        fun onLoggedInSignal(source: String) {
            if (tvClosed) return
            tvQrStatus = "verifying"
            DiaryStore.add(
                "登录页TV检测到已登录（$source），关页核验",
            )
            closeWithCookies()
        }
        while (!tvClosed) {
            // 轮询降频：还没找到二维码时 1.2s 快轮（JS 要
            // 点登录/扫码 tab、等二维码出现）；二维码已摆
            // 上屏（status=qr）后降到 3s，只等扫码/过期
            // 状态变化，少跑全页 DOM 扫描省 TV CPU。已扫码
            // （等手机确认→已登录）与已过期（等刷新出新码）
            // 回到 1.2s，确认与换码不迟滞；cookie 信号只
            // 在已扫码后认，同样不受降频拖慢
            kotlinx.coroutines.delay(
                if (tvQrStatus == "qr") {
                    // hints 给观察间隔（默认 1500ms，只
                    // 观察 DOM/cookie 不探活）；无 hints
                    // 维持 3s 降频省 CPU
                    qrHints?.pollIntervalMs ?: 3000L
                } else {
                    1200L
                },
            )
            if (tvClosed) break
            tvQrWaitSec = ((System.currentTimeMillis() -
                tvQrStartMs) / 1000L).toInt()
            // 25 秒还没提取到二维码：自动显示网页兜底
            // （二维码区域放大滚中），不让用户对着转圈
            // 干等；只自动一次，回到扫码后不再弹
            if (tvQrBitmap == null && !tvQrRevealed &&
                !tvQrAutoRevealed && tvQrWaitSec >= 25 &&
                tvQrStatus != "scanned" &&
                tvQrStatus != "verifying"
            ) {
                tvQrAutoRevealed = true
                tvQrRevealed = true
                DiaryStore.add(
                    "登录页TV二维码未提取到，自动显示网页兜底",
                )
            }
            // 网页兜底期间周期放大二维码（弹窗二维码常
            // 晚出现，onPageFinished 那几发赶不上）
            if (tvQrRevealed && tvQrWaitSec % 6 == 0) {
                loginWebViewRef?.evaluateJavascript(
                    TV_QR_ENLARGE_JS.replace(
                        "__QR_SIZE__", "300",
                    ), null,
                )
            }
            // 会话 cookie 信号：只在已扫码后认，防误报
            if (tvScannedSeen && tvCookieBaseline != null) {
                val fresh = cookieMap().entries.firstOrNull {
                    (it.key in TV_SESSION_COOKIE_NAMES ||
                        it.key in (qrHints?.successCookieNames
                            ?: emptyList())) &&
                        it.key !in tvCookieBaseline!! &&
                        it.value.length >= 8
                }
                if (fresh != null) {
                    onLoggedInSignal("会话cookie:${fresh.key}")
                    break
                }
            }
            val webView = loginWebViewRef ?: continue
            webView.evaluateJavascript(tvQrPollJs) { result ->
                if (tvClosed) return@evaluateJavascript
                val raw = runCatching {
                    org.json.JSONTokener(result ?: "null")
                        .nextValue() as? String
                }.getOrNull() ?: return@evaluateJavascript
                val obj = runCatching {
                    org.json.JSONObject(raw)
                }.getOrNull() ?: return@evaluateJavascript
                val state = obj.optString("state")
                val qr = obj.optString("qr")
                val hint = obj.optString("hint")
                if (hint.isNotEmpty() &&
                    hint != tvQrHintLogged
                ) {
                    tvQrHintLogged = hint
                    DiaryStore.add("登录页TV扫码轮询：$hint")
                }
                when (state) {
                    "loggedin" -> onLoggedInSignal("页面标记")
                    "scanned" -> {
                        tvScannedSeen = true
                        tvQrStatus = "scanned"
                    }
                    "expired" -> tvQrStatus = "expired"
                    "qr" -> {
                        if (tvQrStatus != "scanned") {
                            tvQrStatus = "qr"
                        }
                    }
                }
                if (qr.isEmpty() || qr == tvLastQrKey) {
                    return@evaluateJavascript
                }
                tvLastQrKey = qr
                if (qr.startsWith("data:image")) {
                    // Base64+解码移 IO 且 bounds 采样 ≤512：
                    // evaluateJavascript 回调在主线程，原全
                    // 尺寸解码会卡覆盖层动画/焦点响应
                    val base64 = qr.substringAfter(",", "")
                    tvScope.launch(Dispatchers.IO) {
                        val bitmap = runCatching {
                            decodeQrBitmapSampled(
                                Base64.decode(
                                    base64, Base64.DEFAULT,
                                ),
                            )
                        }.getOrNull()
                        if (bitmap != null && !tvClosed) {
                            withContext(Dispatchers.Main) {
                                // 解码期间已刷新/换了新码：旧图
                                // 不许盖回（key 已变）
                                if (!tvClosed &&
                                    tvLastQrKey == qr
                                ) {
                                    tvQrBitmap =
                                        bitmap.asImageBitmap()
                                    if (tvCookieBaseline == null) {
                                        tvCookieBaseline =
                                            cookieMap().keys.toSet()
                                    }
                                    DiaryStore.add(
                                        "登录页TV二维码已提取" +
                                            "（${bitmap.width}x" +
                                            "${bitmap.height}）",
                                    )
                                }
                            }
                        }
                    }
                } else if (qr.startsWith("http")) {
                    // img 跨域污染 canvas 时 JS 回图片地址，
                    // 带登录 cookie/UA/Referer 拉取解码
                    tvScope.launch(Dispatchers.IO) {
                        val bitmap = runCatching {
                            val conn = java.net.URL(qr)
                                .openConnection()
                                as java.net.HttpURLConnection
                            conn.connectTimeout = 8000
                            conn.readTimeout = 8000
                            conn.setRequestProperty(
                                "User-Agent", effectiveUa,
                            )
                            conn.setRequestProperty(
                                "Referer", effectiveUrl,
                            )
                            CookieManager.getInstance()
                                .getCookie(qr)?.let { cookie ->
                                    conn.setRequestProperty(
                                        "Cookie", cookie,
                                    )
                                }
                            // 先读字节再 bounds 采样解码 ≤512，
                            // 不用 decodeStream 全尺寸进内存
                            val bytes = conn.inputStream.use {
                                input -> input.readBytes()
                            }
                            decodeQrBitmapSampled(bytes)
                        }.getOrNull()
                        if (bitmap != null && !tvClosed) {
                            withContext(Dispatchers.Main) {
                                if (!tvClosed &&
                                    tvLastQrKey == qr
                                ) {
                                    tvQrBitmap =
                                        bitmap.asImageBitmap()
                                    if (tvCookieBaseline == null) {
                                        tvCookieBaseline =
                                            cookieMap().keys.toSet()
                                    }
                                    DiaryStore.add(
                                        "登录页TV二维码已提取" +
                                            "（地址拉取 " +
                                            "${bitmap.width}x" +
                                            "${bitmap.height}）",
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // 手机三平台扫码轮询（qrHints 消费补齐，此前只 TV
    // 跑）：JS 按 hints 自动点登录入口→切扫码→二维码
    // 露在页面上（截图后在官方 App 扫相册，或另一台
    // 手机扫）；宿主只观察 DOM 成功文案与成功 cookie
    // 新出现（基线在二维码首次出现时拍，已扫码后才认
    // cookie 信号防游客 cookie 误报），命中即关页走
    // 既有 importCookie/pullSession/verifyStatus 核验，
    // 核验通过才报成功。不探活、不打平台接口、不轮换
    // 身份；二维码出现过 JS 停自动点选，用户手动切
    // 验证码/密码登录不被抢，登录后点「完成」照常核验。
    var phoneQrStatus by remember { mutableStateOf("") }
    var phoneQrScanned by remember { mutableStateOf(false) }
    var phoneCookieBaseline by remember {
        mutableStateOf<Set<String>?>(null)
    }
    var phoneQrHintLogged by remember { mutableStateOf("") }
    LaunchedEffect(isTv, effectiveUrl, qrHints) {
        if (isTv || qrHints == null || !qrHints.autoOpenQr) {
            return@LaunchedEffect
        }
        fun cookieMap(): Map<String, String> {
            if (cookieHosts.isEmpty()) return emptyMap()
            val manager = CookieManager.getInstance()
            val merged = LinkedHashMap<String, String>()
            for (host in cookieHosts) {
                val bare = host.removePrefix("*.")
                for (candidate in
                    listOf(bare, "www.$bare", "sso.$bare")) {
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
            return merged
        }
        while (!tvClosed) {
            kotlinx.coroutines.delay(
                if (phoneQrStatus == "qr") {
                    qrHints.pollIntervalMs
                } else {
                    1200L
                },
            )
            if (tvClosed) break
            // 会话 cookie 信号：只在已扫码后认，防误报
            if (phoneQrScanned &&
                phoneCookieBaseline != null
            ) {
                val fresh = cookieMap().entries.firstOrNull {
                    it.key in qrHints.successCookieNames &&
                        it.key !in phoneCookieBaseline!! &&
                        it.value.length >= 8
                }
                if (fresh != null) {
                    DiaryStore.add(
                        "登录页手机检测到已登录" +
                            "（会话cookie:${fresh.key}），关页核验",
                    )
                    closeWithCookies()
                    break
                }
            }
            val webView = loginWebViewRef ?: continue
            webView.evaluateJavascript(tvQrPollJs) { result ->
                if (tvClosed) return@evaluateJavascript
                val raw = runCatching {
                    org.json.JSONTokener(result ?: "null")
                        .nextValue() as? String
                }.getOrNull() ?: return@evaluateJavascript
                val obj = runCatching {
                    org.json.JSONObject(raw)
                }.getOrNull() ?: return@evaluateJavascript
                val state = obj.optString("state")
                val hint = obj.optString("hint")
                if (hint.isNotEmpty() &&
                    hint != phoneQrHintLogged
                ) {
                    phoneQrHintLogged = hint
                    DiaryStore.add("登录页手机扫码轮询：$hint")
                }
                when (state) {
                    "loggedin" -> {
                        DiaryStore.add(
                            "登录页手机检测到已登录" +
                                "（页面标记），关页核验",
                        )
                        closeWithCookies()
                    }
                    "scanned" -> {
                        phoneQrScanned = true
                        phoneQrStatus = "scanned"
                    }
                    "expired" -> phoneQrStatus = "expired"
                    "qr" -> {
                        if (phoneQrStatus != "scanned") {
                            phoneQrStatus = "qr"
                        }
                        if (phoneCookieBaseline == null) {
                            phoneCookieBaseline =
                                cookieMap().keys.toSet()
                        }
                    }
                }
            }
        }
    }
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
                    .clickable {
                        // TV 顶部钮是取消：不核验不标记登录；
                        // 手机完成=关页核验（既有口径）
                        if (isTv) cancelLogin()
                        else closeWithCookies()
                    }
                    .padding(horizontal = 14.dp, vertical = 11.dp)
            ) {
                Text(
                    if (isTv) "取消" else "完成",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.Medium,
                )
            }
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
                        if (isTv && tvQrRevealed) {
                            "网页手动登录：登录成功会自动核验，" +
                                "没自动跳转时点右上「已登录，点此核验」"
                        } else if (isTv) {
                            "用手机扫下方二维码登录，成功后自动核验；" +
                                "点「取消」不算登录"
                        } else if (qrHints != null &&
                            qrHints.autoOpenQr
                        ) {
                            "二维码调出后用" +
                                qrHints.scanApp.ifEmpty { "官方 App" } +
                                "扫码（可截图后扫相册），成功后" +
                                "自动核验；也可切验证码/密码登录，" +
                                "登录后点「完成」"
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
            // TV 显示网页兜底后：手动核验钮（点它只是送去
            // 核验，核验通过才算成功）+ 回到扫码覆盖层
            if (isTv && tvQrRevealed) {
                Spacer(Modifier.width(12.dp))
                Box(
                    Modifier.tvInitialFocus(tvQrRevealed)
                        .tvFocusHighlight(RoundedCornerShape(50))
                        .glassSurface(
                            RoundedCornerShape(50), elevation = 0.dp,
                        )
                        .clickable { closeWithCookies() }
                        .padding(horizontal = 14.dp, vertical = 11.dp)
                ) {
                    Text(
                        "已登录，点此核验",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Medium,
                    )
                }
                Spacer(Modifier.width(12.dp))
                Box(
                    Modifier.tvFocusHighlight(RoundedCornerShape(50))
                        .glassSurface(
                            RoundedCornerShape(50), elevation = 0.dp,
                        )
                        .clickable {
                            tvQrRevealed = false
                            doneFocusTick++
                        }
                        .padding(horizontal = 14.dp, vertical = 11.dp)
                ) {
                    Text(
                        "回到扫码",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Medium,
                    )
                }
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
        // TV 扫码模式：WebView 后台保持布局存活（二维码
        // 生成/轮询/会话都在它里面），不透明覆盖层盖住
        // 网页只露原生二维码；显示网页兜底才揭开
        Box(Modifier.weight(1f).fillMaxWidth()) {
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
                        // 延迟注入可能在退页销毁后触发：ref 已
                        // 置空/换新视图时不许碰已 destroy 的视图
                        if (loginWebViewRef !== target) return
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
                        // TV 放大到大屏可扫；手机带 qrHints
                        // 放大到 260px 截图/另一台手机可扫，
                        // 窄屏不溢出钉边卡片
                        if (!isTv && qrHints == null) return
                        if (qrHints?.enlargeQr == false) return
                        if (loginWebViewRef !== target) return
                        val script = TV_QR_ENLARGE_JS.replace(
                            "__QR_SIZE__",
                            if (isTv) "300" else "260",
                        )
                        runCatching {
                            target.evaluateJavascript(script) { result ->
                                DiaryStore.add(
                                    "登录页二维码放大：" +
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
                        if (loginWebViewRef !== target) return
                        val script = """
                            (function(){try{
                            var lvguoTv=${if (isTv) 1 else 0};
                            var lvguoQrFirst=${if (qrHints?.autoOpenQr == true) 1 else 0};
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
                            // 扫码优先(TV/手机qrHints):不切
                            // 验证码tab,放大二维码(canvas/img)
                            // 到可扫尺寸(TV280/手机260)
                            if(lvguoTv||lvguoQrFirst){
                            var qrs=bestCard.querySelectorAll(
                            'canvas,img');
                            for(var q=0;q<qrs.length;q++){
                            var qr=qrs[q].getBoundingClientRect();
                            if(qr.width>=60&&qr.width<=420&&
                            Math.abs(qr.width-qr.height)<
                            qr.width*0.4){
                            var qrPx=lvguoTv?'280px':'260px';
                            set(qrs[q],'width',qrPx);
                            set(qrs[q],'height',qrPx);
                            set(qrs[q],'min-width',qrPx);
                            set(qrs[q],'min-height',qrPx);}}}
                            // 自动切验证码tab露出手机号框
                            // (TV/手机qrFirst不切:扫码优先,
                            // 且observer重跑会把用户手动切
                            // 到的扫码tab再切回去)
                            if(loginInputs.length===0&&!lvguoTv&&
                            !lvguoQrFirst){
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
                                        {
                                            // 退页已销毁则不重载
                                            if (loginWebViewRef ===
                                                webView
                                            ) {
                                                webView.loadUrl(
                                                    effectiveUrl,
                                                )
                                            }
                                        },
                                        delayMs,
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
                            // 扫码放大（二维码常晚于
                            // onPageFinished 出现，延迟重试；
                            // 手机带 qrHints 同走）
                            if ((isTv || qrHints != null) &&
                                view != null
                            ) {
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
                // TV 扫码覆盖层盖着时 WebView 不抢遥控焦点，
                // 焦点只在取消/刷新/显示网页之间走；显示
                // 网页后恢复可聚焦供方向键操作页面
                val webFocusable = !isTv || tvQrRevealed
                view.isFocusable = webFocusable
                view.isFocusableInTouchMode = webFocusable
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
            onRelease = { view ->
                // 退页销毁登录 WebView：停加载、摘回调、destroy，
                // 防页面 JS 定时器/媒体/渲染进程在退页后继续
                // 吃 TV 资源、旧页轮询回调打到新页。时机安全：
                // cookie 导出在 closeWithCookies 里同步读
                // CookieManager 完成、之后 onClose 才让父级
                // 移除本页触发 onRelease，销毁不影响已导出
                // 的 cookie 串；取消路径不导出。销毁前 flush
                // 落盘会话 cookie（核验/下次登录读的是
                // CookieManager 不是 WebView），不清 cookie。
                if (loginWebViewRef === view) {
                    loginWebViewRef = null
                }
                runCatching {
                    CookieManager.getInstance().flush()
                }
                runCatching { view.stopLoading() }
                view.webChromeClient = null
                view.webViewClient = WebViewClient()
                runCatching { view.removeAllViews() }
                runCatching { view.destroy() }
            },
            // 312 关键：Column 里 fillMaxSize = 占满整屏高，
            // 加上顶部标题行后底部被顶出屏外（显示不全、
            // 输入框在屏外点不到）；weight 只占剩余高度，
            // 键盘弹起 imePadding 收缩后页面随之适配。
            // 现外层 Box 占 weight，WebView 填满 Box
            modifier = Modifier.fillMaxSize(),
        )
        if (isTv && !tvQrRevealed) {
            TvQrLoginOverlay(
                moduleName = moduleName,
                scanApp = qrHints?.scanApp ?: "",
                qrBitmap = tvQrBitmap,
                status = tvQrStatus,
                waitSec = tvQrWaitSec,
                loadError = loadError,
                onRefresh = {
                    // 刷新二维码=重载登录页重新提取；
                    // 已扫码态一并清，防旧会话信号误报
                    tvQrBitmap = null
                    tvQrStatus = "waiting"
                    tvQrAutoRevealed = false
                    tvLastQrKey = ""
                    tvScannedSeen = false
                    tvCookieBaseline = null
                    tvQrStartMs = System.currentTimeMillis()
                    tvQrWaitSec = 0
                    loadError = ""
                    autoRetryCount = 0
                    loginWebViewRef?.loadUrl(effectiveUrl)
                    DiaryStore.add("登录页TV刷新二维码：重载登录页")
                },
                onReveal = {
                    tvQrRevealed = true
                    DiaryStore.add("登录页TV显示网页手动登录")
                },
            )
        }
        }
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
    // TV 先选登录方式（扫码首选/短信验证码），选短信
    // 才进数字键盘；手机无此页，短信表单直达
    var tvChooseMethod by remember { mutableStateOf(isTv) }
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
            if (isTv && tvChooseMethod) {
                // TV 方式选择：扫码首选大钮（进扫码覆盖层，
                // 不露网页），短信验证码次选进数字键盘。
                // 初始焦点仍归弹窗「取消」（防双初始竞态），
                // 方向键上移选方式
                Column(
                    verticalArrangement =
                        Arrangement.spacedBy(12.dp),
                ) {
                    Text(
                        "选择登录方式",
                        fontSize = 15.sp,
                        color = MaterialTheme.colorScheme
                            .onSurfaceVariant,
                    )
                    TvKey(
                        label = "扫码登录（推荐）",
                        modifier = Modifier.fillMaxWidth(),
                        emphasized = true,
                        keyHeight = 64.dp,
                    ) { if (!busy) onUseWebPage() }
                    TvKey(
                        label = "短信验证码登录",
                        modifier = Modifier.fillMaxWidth(),
                        keyHeight = 64.dp,
                    ) { if (!busy) tvChooseMethod = false }
                    if (error.isNotEmpty()) {
                        Text(
                            error, fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.error,
                        )
                    } else if (notice.isNotEmpty()) {
                        Text(
                            notice, fontSize = 13.sp,
                            color = MaterialTheme.colorScheme
                                .onSurfaceVariant,
                        )
                    }
                }
            } else if (isTv) {
                // TV 短信：内嵌遥控数字键盘，不依赖盒子
                // 系统 IME；可返回方式选择改扫码
                Column(
                    verticalArrangement =
                        Arrangement.spacedBy(4.dp),
                ) {
                    TextButton(
                        onClick = { tvChooseMethod = true },
                        enabled = !busy,
                        modifier = Modifier
                            .tvFocusHighlight(RoundedCornerShape(50)),
                    ) { Text("‹ 换登录方式") }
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
                }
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
            // TV 方式选择页不摆「登录」钮：没选方式点了
            // 不能算登录；选短信进键盘后才出现
            if (isTv && tvChooseMethod) {
                Box(Modifier.size(1.dp))
            } else {
                TextButton(
                    onClick = { onLogin(phone, code) },
                    enabled = !busy,
                    modifier = Modifier
                        .tvFocusHighlight(RoundedCornerShape(50)),
                ) { Text(if (busy) "处理中…" else "登录") }
            }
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
 * 网页播放屏（三平台）：绿果内全屏 WebView 打开官方播放页
 * 原生化无感播放。共享登录 cookie（同 CookieManager，登录后
 * 不清副本；sessionWarm 只注入已有 cookie，绝不后台探活）、
 * 桌面 UA 与登录一致防会话跳变、自动播放免手势、onPageStarted
 * 即注入原生化 JS（藏导航/推荐/横幅、播放器 fixed 铺满只剩
 * 视频、自动播放+最高清+官方全屏钮优先，hints 选择器逐个
 * try、选不到不报错）、JS bridge 回报 playing 撤转圈、进度条、
 * 25 秒未播放出可重试小条（页面保持可见可操作）、渲染进程
 * 退出可重建、广告/统计域名拦截、常亮、外部 scheme 拦截不
 * 跳出、官方 App 兜底按钮。TV 遥控全映射（顶栏隐藏时）：
 * 确认/空格/媒体播停=播停、左右=∓10 秒（长按加速）、快进
 * 快退键=∓30 秒、上下=音量、下一首/频道+=+60 秒、上一首/
 * 频道-=-60 秒、停止=暂停+唤顶栏、MENU/INFO=顶栏开关、字幕
 * 键=切字幕轨、数字键=跳百分比；音量键交系统；顶栏可见时
 * 方向键走顶栏焦点。手机同口径原生化：横屏+藏系统栏+
 * 顶栏 overlay 4 秒自藏（点屏顶唤回），只剩视频画面。
 * 真机未验：各站 DOM 不同，JS 为 hints+通用
 * best-effort，失败仍可手动点页面播放/全屏。
 */
@Composable
fun WebPlaybackScreen(
    title: String,
    platform: String,
    url: String,
    hints: com.lvguo.video.module.WebNativeHints? = null,
    fallbackUrl: String = "",
    route: String = "",
    borderless: Boolean = false,
    onClose: () -> Unit,
    onOpenOfficialApp: () -> Unit,
) {
    // TV 遥控口径：初始焦点给顶栏「关闭」；顶栏可见时方向键
    // 在顶栏按钮间移动、确认=点击；顶栏隐藏（4 秒无操作自动
    // 隐藏或 MENU/INFO 关）后焦点归根节点吃播放键。WebView
    // 本身不抢初始焦点（桌面页无 TV 焦点设计）。
    val isTv = LocalIsTv.current
    val context = LocalContext.current
    var topBarVisible by remember { mutableStateOf(true) }
    val rootFocus = remember { FocusRequester() }
    var loading by remember { mutableStateOf(true) }
    var loadProgress by remember { mutableIntStateOf(0) }
    var playing by remember { mutableStateOf(false) }
    var stalled by remember { mutableStateOf(false) }
    var renderGone by remember { mutableStateOf(false) }
    var loadError by remember { mutableStateOf("") }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var webViewEpoch by remember { mutableIntStateOf(0) }
    var stallNonce by remember { mutableIntStateOf(0) }
    var autoReinjected by remember { mutableStateOf(false) }
    var lastStartedUrl by remember { mutableStateOf("") }
    // 1.0.4 无边框主路线（embed/lite）失败/超时回退原页一次
    var currentUrl by remember(url) { mutableStateOf(url) }
    var fellBack by remember(url) { mutableStateOf(false) }
    val effectiveBorderless = borderless ||
        hints?.borderless == true || route == "embed" ||
        hints?.route == "embed"
    var customView by remember {
        mutableStateOf<android.view.View?>(null)
    }
    var customCallback by remember {
        mutableStateOf<WebChromeClient.CustomViewCallback?>(null)
    }
    // hints 经 org.json 编码嵌入 JS（防选择器注入）；重注入脚本
    // 优先调已装 JS 的 kick(true) 复位重试，不整页重载
    val injectJs = remember(hints, effectiveBorderless) {
        buildWebNativeInjectJs(
            if (effectiveBorderless) {
                // embed 无边框：官方播放器本身铺满，不藏
                // 元素免误伤控件；hints 为空也要关通用藏
                // chrome（此前空 hints 反而默认开，与有
                // hints 口径不一致），锁滚动/播放/画质/
                // 全屏照常
                (hints ?: com.lvguo.video.module
                    .WebNativeHints()).copy(
                    hideSelectors = emptyList(),
                    hideChrome = false,
                )
            } else {
                hints
            },
        )
    }
    val reinjectJs = remember(injectJs) {
        "if(window.__lvguoKick){window.__lvguoKick(true);}" +
            "else{" + injectJs + "}"
    }
    // JS bridge 事件汇：bridge 只弱引用 sink，销毁时移除接口防泄漏
    val eventSink = remember { WebPlaybackEventSink() }
    eventSink.handler = { kind ->
        when (kind) {
            // playing 只认真实 playing 事件：卡死兜底据此判定
            "playing" -> {
                playing = true
                loading = false
                stalled = false
            }
            // ready（canplay）只撤转圈：自动播放被拦停在首帧
            // 时 canplay 照样来，置 playing 会让 25 秒可重试
            // 小条永不出现；也不清 stalled，已出小条不撤
            "ready" -> loading = false
        }
    }
    fun webVideoJs(script: String) {
        webViewRef?.evaluateJavascript(script, null)
    }
    fun resetForLoad() {
        loadError = ""
        loading = true
        loadProgress = 0
        playing = false
        stalled = false
        autoReinjected = false
        lastStartedUrl = ""
    }
    fun reloadPage() {
        resetForLoad()
        stallNonce++
        if (renderGone) {
            // 渲染进程已退出：销毁旧 WebView、epoch 变化重建
            renderGone = false
            runCatching { webViewRef?.destroy() }
            webViewRef = null
            webViewEpoch++
        } else {
            webViewRef?.loadUrl(currentUrl)
        }
    }
    /** 主路线切原页：只切一次，成功返回 true。 */
    fun switchToFallback(reason: String): Boolean {
        if (fellBack || fallbackUrl.isEmpty() ||
            fallbackUrl == currentUrl
        ) {
            return false
        }
        fellBack = true
        currentUrl = fallbackUrl
        resetForLoad()
        stallNonce++
        DiaryStore.add(
            "网页播放主路线" + reason + "，回退原播放页" +
                " route=" + route.ifEmpty { hints?.route ?: "" },
        )
        if (renderGone) {
            renderGone = false
            runCatching { webViewRef?.destroy() }
            webViewRef = null
            webViewEpoch++
        } else {
            webViewRef?.loadUrl(fallbackUrl)
        }
        return true
    }
    fun reinject() {
        stalled = false
        stallNonce++
        webVideoJs(reinjectJs)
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
    // 手机原生化沉浸：横屏+藏系统栏，只剩视频画面
    // （此前手机顶栏常驻+竖屏+状态/导航栏都在，不算
    // 全屏）。退出恢复进页前方向与系统栏，不抢
    // MainActivity 的方向设置。TV 恒横屏不参与。
    DisposableEffect(isTv) {
        if (isTv) {
            onDispose { }
        } else {
            val activity = context.findHostActivity()
            val previousOrientation =
                activity?.requestedOrientation
            activity?.requestedOrientation =
                android.content.pm.ActivityInfo
                    .SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            val window = activity?.window
            val controller = window?.let {
                androidx.core.view.WindowCompat
                    .getInsetsController(it, it.decorView)
            }
            controller?.systemBarsBehavior =
                androidx.core.view.WindowInsetsControllerCompat
                    .BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller?.hide(
                androidx.core.view.WindowInsetsCompat
                    .Type.systemBars(),
            )
            onDispose {
                controller?.show(
                    androidx.core.view.WindowInsetsCompat
                        .Type.systemBars(),
                )
                if (previousOrientation != null) {
                    activity?.requestedOrientation =
                        previousOrientation
                }
            }
        }
    }
    // 顶栏自动隐藏（手机/TV 同口径）：进页露 4 秒告知
    // 关闭/刷新/官方App 入口，之后只剩视频；点屏顶
    // 区域或卡死/报错时再露。TV 隐藏后焦点归根节点
    // 吃播放键，防焦点随顶栏移除丢失、遥控失联
    LaunchedEffect(
        isTv, topBarVisible, customView, stalled, loadError,
    ) {
        if (topBarVisible && customView == null &&
            !stalled && loadError.isEmpty()
        ) {
            kotlinx.coroutines.delay(4000L)
            topBarVisible = false
        }
        if (isTv && !topBarVisible && !stalled &&
            customView == null
        ) {
            runCatching { rootFocus.requestFocus() }
        }
    }
    // 卡死兜底：25 秒未回报 playing 显示可重试小条（不盖页面），
    // 并自动重注入一次；之后只等用户点重试，不整页重载循环
    LaunchedEffect(stallNonce, webViewEpoch) {
        // 主路线 25 秒未播放切原页；原页再等 15 秒出
        // 卡死小条（官方App 兜底），不让用户等满 50 秒
        kotlinx.coroutines.delay(
            if (fellBack) 15_000L else 25_000L,
        )
        if (!playing && !renderGone) {
            // 主路线超时未播放：先切原页，再不行才出小条
            if (switchToFallback("超时")) return@LaunchedEffect
            stalled = true
            if (!autoReinjected) {
                autoReinjected = true
                webViewRef?.evaluateJavascript(reinjectJs, null)
            }
        }
    }
    val showTopBar = topBarVisible && customView == null
    Box(
        Modifier.fillMaxSize().background(Color.Black)
            .then(
                if (isTv) {
                    Modifier.focusRequester(rootFocus).focusable()
                        .onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) {
                                return@onPreviewKeyEvent false
                            }
                            val code =
                                event.nativeKeyEvent.keyCode
                            val repeat =
                                event.nativeKeyEvent.repeatCount
                            // 长按加速：每 4 次 repeat 步进翻倍档
                            fun accel(base: Int, cap: Int): Int =
                                minOf(
                                    cap,
                                    base * (1 + repeat / 4),
                                )
                            when (code) {
                                AndroidKeyEvent.KEYCODE_MENU,
                                AndroidKeyEvent.KEYCODE_INFO -> {
                                    // 长按 repeat 不反复开关顶栏
                                    if (repeat == 0) {
                                        topBarVisible =
                                            !topBarVisible
                                    }
                                    true
                                }
                                // 媒体键顶栏可见时也生效
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_PLAY -> {
                                    webVideoJs(WEB_PLAY_ONLY_JS)
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_PAUSE -> {
                                    webVideoJs(WEB_PAUSE_ONLY_JS)
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_STOP -> {
                                    webVideoJs(WEB_PAUSE_ONLY_JS)
                                    topBarVisible = true
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_FAST_FORWARD -> {
                                    webVideoJs(
                                        webSeekJs(accel(30, 120)),
                                    )
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_REWIND -> {
                                    webVideoJs(
                                        webSeekJs(-accel(30, 120)),
                                    )
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_NEXT,
                                AndroidKeyEvent
                                    .KEYCODE_CHANNEL_UP -> {
                                    webVideoJs(webSeekJs(60))
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_PREVIOUS,
                                AndroidKeyEvent
                                    .KEYCODE_CHANNEL_DOWN -> {
                                    webVideoJs(webSeekJs(-60))
                                    true
                                }
                                AndroidKeyEvent
                                    .KEYCODE_CAPTIONS -> {
                                    if (!topBarVisible) {
                                        // 长按 repeat 不反复切字幕
                                        if (repeat == 0) {
                                            webVideoJs(
                                                WEB_SUBTITLE_JS,
                                            )
                                        }
                                        true
                                    } else {
                                        false
                                    }
                                }
                                in AndroidKeyEvent.KEYCODE_0..
                                    AndroidKeyEvent.KEYCODE_9 -> {
                                    if (!topBarVisible) {
                                        val digit = code -
                                            AndroidKeyEvent.KEYCODE_0
                                        webVideoJs(
                                            webPercentJs(digit * 10),
                                        )
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_CENTER,
                                AndroidKeyEvent.KEYCODE_ENTER,
                                AndroidKeyEvent.KEYCODE_SPACE,
                                AndroidKeyEvent
                                    .KEYCODE_MEDIA_PLAY_PAUSE -> {
                                    if (!topBarVisible) {
                                        // 长按 repeat 不反复播停
                                        if (repeat == 0) {
                                            webVideoJs(
                                                WEB_TOGGLE_JS,
                                            )
                                        }
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_LEFT -> {
                                    if (!topBarVisible) {
                                        webVideoJs(
                                            webSeekJs(
                                                -accel(10, 60),
                                            ),
                                        )
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_RIGHT -> {
                                    if (!topBarVisible) {
                                        webVideoJs(
                                            webSeekJs(accel(10, 60)),
                                        )
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_UP -> {
                                    if (!topBarVisible) {
                                        webVideoJs(webVolumeJs(1))
                                        true
                                    } else {
                                        false
                                    }
                                }
                                AndroidKeyEvent.KEYCODE_DPAD_DOWN -> {
                                    if (!topBarVisible) {
                                        webVideoJs(webVolumeJs(-1))
                                        true
                                    } else {
                                        false
                                    }
                                }
                                // 音量键交系统，不拦截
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
                .align(Alignment.TopCenter)
                .zIndex(2f)
                .background(Color.Black.copy(alpha = 0.55f))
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
                color = Color.White,
                maxLines = 1,
                modifier = Modifier.weight(1f),
            )
            TextButton(
                onClick = { reloadPage() },
                modifier = Modifier.tvFocusHighlight(
                    RoundedCornerShape(50),
                ),
            ) { Text("刷新") }
            TextButton(
                onClick = onOpenOfficialApp,
                modifier = Modifier.tvFocusHighlight(
                    RoundedCornerShape(50),
                ),
            ) {
                Text("官方App")
            }
        }
        if (loadError.isNotEmpty()) {
            Row(
                Modifier.fillMaxWidth()
                    .align(Alignment.TopCenter)
                    .zIndex(2f)
                    .padding(
                        start = 16.dp, end = 16.dp,
                        top = if (showTopBar) 52.dp else 4.dp,
                        bottom = 4.dp,
                    )
                    .background(
                        Color.Black.copy(alpha = 0.65f),
                        RoundedCornerShape(12.dp),
                    )
                    .padding(horizontal = 12.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    loadError,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.weight(1f),
                )
                TextButton(
                    onClick = { reloadPage() },
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) { Text("重新加载") }
                // 网页失败才官方App兜底：报错行直接给入口，
                // 不必先唤顶栏
                TextButton(
                    onClick = onOpenOfficialApp,
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) { Text("官方App") }
            }
        }
        Box(Modifier.fillMaxSize()) {
            androidx.compose.runtime.key(webViewEpoch) {
                AndroidView(
                    factory = { ctx ->
                        WebView(ctx).apply {
                            webViewRef = this
                            keepScreenOn = true
                            // 手机点屏顶区域唤顶栏（只观察
                            // 不拦截，播放器手势照常）；其余
                            // 区域点按不打扰画面
                            if (!isTv) {
                                setOnTouchListener { v, event ->
                                    if (event.action ==
                                        android.view.MotionEvent
                                            .ACTION_DOWN &&
                                        event.y < 72f *
                                        v.resources
                                            .displayMetrics.density
                                    ) {
                                        topBarVisible =
                                            !topBarVisible
                                    }
                                    false
                                }
                            }
                            // 可聚焦（点按/方向键下移可进页），
                            // 但初始焦点在顶栏，不主动抢焦点
                            isFocusable = true
                            isFocusableInTouchMode = true
                            // 会话时序：loadUrl 前先设好 cookie
                            // 接受策略（共享登录会话；sessionWarm
                            // 只注入已有 cookie，不探活不打接口）
                            val cookieManager =
                                CookieManager.getInstance()
                            cookieManager.setAcceptCookie(true)
                            cookieManager
                                .setAcceptThirdPartyCookies(
                                    this, true,
                                )
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            settings.allowFileAccess = false
                            settings.allowContentAccess = false
                            settings.mixedContentMode =
                                WebSettings
                                    .MIXED_CONTENT_COMPATIBILITY_MODE
                            settings.useWideViewPort = true
                            settings.loadWithOverviewMode = true
                            settings.setSupportZoom(true)
                            settings.builtInZoomControls = true
                            settings.displayZoomControls = false
                            settings.textZoom = 100
                            // 自动播放免手势（无感播放核心）
                            settings
                                .mediaPlaybackRequiresUserGesture =
                                false
                            settings.setSupportMultipleWindows(true)
                            settings
                                .javaScriptCanOpenWindowsAutomatically =
                                true
                            // 提速：默认缓存（复用已缓存静态资源）、
                            // 离屏预栅格化（首帧/滚动更顺）
                            settings.cacheMode =
                                WebSettings.LOAD_DEFAULT
                            settings.offscreenPreRaster = true
                            // 与三平台登录同桌面 UA：会话/设备
                            // 口径一致，不因 UA 跳变被风控
                            settings.userAgentString =
                                "Mozilla/5.0 (Windows NT 10.0; " +
                                "Win64; x64) AppleWebKit/537.36 " +
                                "(KHTML, like Gecko) " +
                                "Chrome/120.0.0.0 Safari/537.36"
                            val wv = this
                            var lastProgressInject = -1
                            // JS bridge：video playing/ready 回报
                            // 宿主撤转圈（不等 onPageFinished）
                            addJavascriptInterface(
                                WebPlaybackBridge(eventSink),
                                WEB_BRIDGE_NAME,
                            )
                            webChromeClient =
                                object : WebChromeClient() {
                                    override fun onProgressChanged(
                                        view: WebView?,
                                        newProgress: Int,
                                    ) {
                                        loadProgress = newProgress
                                        // DOM 渐成型时补注入一次
                                        // （JS 内 guard，重复调用
                                        // 只 tick 不复位）
                                        if (newProgress >= 20 &&
                                            !playing &&
                                            newProgress -
                                            lastProgressInject >= 30
                                        ) {
                                            lastProgressInject =
                                                newProgress
                                            view
                                                ?.evaluateJavascript(
                                                    injectJs, null,
                                                )
                                        }
                                    }

                                    override fun onShowCustomView(
                                        view: android.view.View?,
                                        callback:
                                            CustomViewCallback?,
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
                                        val transport =
                                            resultMsg?.obj as?
                                                WebView
                                                    .WebViewTransport
                                                ?: return false
                                        val popup = WebView(ctx)
                                        // popup 只接住新窗口首个
                                        // URL 就销毁，不真开窗口；
                                        // 走主线程 Handler 投递
                                        // （未 attach 的 View.post
                                        // 可能永不执行）。空白弹窗
                                        // 迟迟不导航也超时销毁，
                                        // 防 window.open 泄漏堆积
                                        val mainHandler =
                                            android.os.Handler(
                                                android.os.Looper
                                                    .getMainLooper(),
                                            )
                                        var popupDestroyed = false
                                        val destroyPopup =
                                            Runnable {
                                                if (!popupDestroyed) {
                                                    popupDestroyed =
                                                        true
                                                    runCatching {
                                                        popup.destroy()
                                                    }
                                                }
                                            }
                                        mainHandler.postDelayed(
                                            destroyPopup, 15_000L,
                                        )
                                        fun destroyPopupNow() {
                                            mainHandler
                                                .removeCallbacks(
                                                    destroyPopup,
                                                )
                                            mainHandler.post(
                                                destroyPopup,
                                            )
                                        }
                                        popup.webViewClient =
                                            object : WebViewClient() {
                                                override fun
                                                    shouldOverrideUrlLoading(
                                                    v: WebView?,
                                                    req:
                                                        WebResourceRequest?,
                                                ): Boolean {
                                                    val uri = req?.url
                                                    if (uri == null) {
                                                        destroyPopupNow()
                                                        return true
                                                    }
                                                    val scheme = uri
                                                        .scheme
                                                        ?.lowercase()
                                                    // window.open()
                                                    // 先开空白页再改
                                                    // location：暂留
                                                    // 等真实目标，
                                                    // 超时兜底销毁
                                                    if (scheme ==
                                                        "about"
                                                    ) {
                                                        return true
                                                    }
                                                    // 只放行同 host
                                                    // 或三平台域弹窗
                                                    // 进主 WebView，
                                                    // 其余（广告/劫
                                                    // 持/外部 scheme）
                                                    // 拦截丢弃，不冲
                                                    // 掉正在播的页面
                                                    val currentHost =
                                                        runCatching {
                                                            Uri.parse(
                                                                wv.url
                                                                    ?: "",
                                                            ).host
                                                                ?: Uri
                                                                    .parse(
                                                                        currentUrl,
                                                                    ).host
                                                        }.getOrNull()
                                                    if ((scheme ==
                                                            "http" ||
                                                            scheme ==
                                                            "https") &&
                                                        isAllowedWebPopupHost(
                                                            uri.host,
                                                            currentHost,
                                                        )
                                                    ) {
                                                        wv.loadUrl(
                                                            uri.toString(),
                                                        )
                                                    }
                                                    destroyPopupNow()
                                                    return true
                                                }
                                            }
                                        transport.webView = popup
                                        resultMsg.sendToTarget()
                                        return true
                                    }
                                }
                            webViewClient =
                                object : WebViewClient() {
                                    override fun
                                        shouldOverrideUrlLoading(
                                        view: WebView?,
                                        request: WebResourceRequest?,
                                    ): Boolean {
                                        val target = request?.url
                                            ?.toString()
                                            ?: return true
                                        // 外部 scheme（唤起官方App
                                        // 等）拦截留在绿果内
                                        if (!target.startsWith(
                                                "http://",
                                            ) &&
                                            !target.startsWith(
                                                "https://",
                                            )
                                        ) {
                                            DiaryStore.add(
                                                "网页播放拦截外部" +
                                                    "scheme：" +
                                                    target
                                                        .substringBefore(
                                                            ":",
                                                        ),
                                            )
                                            return true
                                        }
                                        return false
                                    }

                                    override fun
                                        shouldInterceptRequest(
                                        view: WebView?,
                                        request: WebResourceRequest?,
                                    ): WebResourceResponse? {
                                        // 拦截明显广告/统计域名
                                        // 提速；主框架与三平台
                                        // CDN 不在清单内不拦
                                        if (request == null ||
                                            request.isForMainFrame
                                        ) {
                                            return null
                                        }
                                        val host = request.url
                                            ?.host?.lowercase()
                                            ?: return null
                                        if (!isWebAdHost(host)) {
                                            return null
                                        }
                                        return WebResourceResponse(
                                            "text/plain",
                                            "utf-8",
                                            java.io
                                                .ByteArrayInputStream(
                                                    ByteArray(0),
                                                ),
                                        ).apply {
                                            setStatusCodeAndReasonPhrase(
                                                204, "No Content",
                                            )
                                        }
                                    }

                                    override fun onPageStarted(
                                        view: WebView?,
                                        startedUrl: String?,
                                        favicon:
                                            android.graphics.Bitmap?,
                                    ) {
                                        if (startedUrl.isNullOrEmpty() ||
                                            startedUrl ==
                                            "about:blank"
                                        ) {
                                            return
                                        }
                                        if (startedUrl !=
                                            lastStartedUrl
                                        ) {
                                            lastStartedUrl =
                                                startedUrl
                                            playing = false
                                            stalled = false
                                            autoReinjected = false
                                            stallNonce++
                                        }
                                        loading = true
                                        loadProgress = 0
                                        lastProgressInject = -1
                                        // 页面一开始就注入原生化
                                        // CSS/JS，不等加载完成，
                                        // 防整页网页先闪出来
                                        view?.evaluateJavascript(
                                            injectJs, null,
                                        )
                                    }

                                    override fun onPageFinished(
                                        view: WebView?,
                                        finishedUrl: String?,
                                    ) {
                                        CookieManager.getInstance()
                                            .flush()
                                        // 补注入（SPA 晚渲染）；
                                        // 转圈由 bridge playing
                                        // 回报撤除，不在此假装
                                        // 已播放
                                        view?.evaluateJavascript(
                                            injectJs, null,
                                        )
                                        if (loadProgress < 100) {
                                            loadProgress = 100
                                        }
                                    }

                                    override fun onReceivedError(
                                        view: WebView?,
                                        request: WebResourceRequest?,
                                        error: WebResourceError?,
                                    ) {
                                        if (request
                                                ?.isForMainFrame ==
                                            true
                                        ) {
                                            if (!switchToFallback(
                                                    "加载失败",
                                                )
                                            ) {
                                                loading = false
                                                loadError =
                                                    "官方网页没打开，可点" +
                                                    "重新加载或改用官方App"
                                            }
                                        }
                                    }

                                    override fun
                                        onReceivedHttpError(
                                        view: WebView?,
                                        request: WebResourceRequest?,
                                        errorResponse:
                                            WebResourceResponse?,
                                    ) {
                                        if (request
                                                ?.isForMainFrame ==
                                            true
                                        ) {
                                            if (switchToFallback(
                                                    "HTTP错误",
                                                )
                                            ) {
                                                return
                                            }
                                            loading = false
                                            val code = errorResponse
                                                ?.statusCode ?: 0
                                            loadError =
                                                "官方网页返回错误" +
                                                (if (code > 0) {
                                                    "（HTTP $code）"
                                                } else {
                                                    ""
                                                }) +
                                                "，可点重新加载或" +
                                                "改用官方App"
                                        }
                                    }

                                    override fun
                                        onRenderProcessGone(
                                        view: WebView?,
                                        detail: android.webkit
                                            .RenderProcessGoneDetail?,
                                    ): Boolean {
                                        // 渲染进程退出不崩宿主：
                                        // 提示+重新加载时重建
                                        renderGone = true
                                        loading = false
                                        playing = false
                                        stalled = false
                                        loadError =
                                            "网页播放进程已退出，" +
                                            "点重新加载重建"
                                        DiaryStore.add(
                                            "网页播放渲染进程退出" +
                                                " didCrash=" +
                                                (detail?.didCrash()
                                                    ?: false),
                                        )
                                        return true
                                    }
                                }
                            loadUrl(currentUrl)
                        }
                    },
                    modifier = Modifier.fillMaxSize(),
                )
            }
            val cv = customView
            if (cv != null) {
                AndroidView(
                    factory = { cv },
                    modifier = Modifier.fillMaxSize(),
                )
            }
            // 加载进度条（顶部细条，不盖页面）
            if (loading && !playing &&
                loadProgress in 1..99
            ) {
                androidx.compose.material3.LinearProgressIndicator(
                    progress = { loadProgress / 100f },
                    modifier = Modifier.fillMaxWidth()
                        .align(Alignment.TopCenter),
                )
            }
            // 单圈加载小卡（左下角，页面可见可操作；bridge
            // 回报 playing/ready 即撤）
            if (loading && !playing) {
                Row(
                    Modifier.align(Alignment.BottomStart)
                        .padding(16.dp)
                        .background(
                            Color.Black.copy(alpha = 0.55f),
                            RoundedCornerShape(50),
                        )
                        .padding(
                            horizontal = 14.dp, vertical = 8.dp,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    androidx.compose.material3
                        .CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            color = Color.White,
                        )
                    Spacer(Modifier.width(10.dp))
                    Text(
                        "正在打开${platform}官方网页…" +
                            if (loadProgress > 0) {
                                " $loadProgress%"
                            } else {
                                ""
                            },
                        fontSize = 13.sp,
                        color = Color.White,
                    )
                }
            }
            // 25 秒未播放小条：页面保持可见可操作，只占底部
            if (stalled && !playing && !renderGone) {
                Row(
                    Modifier.align(Alignment.BottomCenter)
                        .padding(16.dp)
                        .background(
                            Color.Black.copy(alpha = 0.65f),
                            RoundedCornerShape(50),
                        )
                        .padding(
                            horizontal = 14.dp, vertical = 4.dp,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "还没开始播放",
                        fontSize = 13.sp,
                        color = Color.White,
                    )
                    Spacer(Modifier.width(8.dp))
                    TextButton(
                        onClick = { reinject() },
                        modifier = Modifier
                            .tvInitialFocus(stalled)
                            .tvFocusHighlight(
                                RoundedCornerShape(50),
                            ),
                    ) { Text("重试播放") }
                    TextButton(
                        onClick = { reloadPage() },
                        modifier = Modifier.tvFocusHighlight(
                            RoundedCornerShape(50),
                        ),
                    ) { Text("重新加载") }
                    TextButton(
                        onClick = onOpenOfficialApp,
                        modifier = Modifier.tvFocusHighlight(
                            RoundedCornerShape(50),
                        ),
                    ) { Text("官方App") }
                }
            }
        }
    }
    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose {
            eventSink.handler = null
            webViewRef?.apply {
                runCatching {
                    removeJavascriptInterface(WEB_BRIDGE_NAME)
                }
                stopLoading()
                loadUrl("about:blank")
                destroy()
            }
            webViewRef = null
        }
    }
}

/** Context 链里找 Activity（沉浸横屏/藏系统栏用）。 */
private fun android.content.Context.findHostActivity():
    android.app.Activity? {
    var ctx: android.content.Context? = this
    while (ctx is android.content.ContextWrapper) {
        if (ctx is android.app.Activity) return ctx
        ctx = ctx.baseContext
    }
    return ctx as? android.app.Activity
}

/** JS bridge 名（注入 JS 经此回报 playing/ready 撤转圈）。 */
private const val WEB_BRIDGE_NAME = "lvguoWebBridge"

/** bridge 事件汇：组合内强引用持有 handler，bridge 只弱引用它。 */
private class WebPlaybackEventSink {
    @Volatile
    var handler: ((String) -> Unit)? = null
}

/** 网页播放 JS bridge：binder 线程回调切回主线程再写状态。 */
private class WebPlaybackBridge(sink: WebPlaybackEventSink) {
    private val sinkRef =
        java.lang.ref.WeakReference(sink)
    private val mainHandler = android.os.Handler(
        android.os.Looper.getMainLooper(),
    )

    @android.webkit.JavascriptInterface
    fun onEvent(kind: String) {
        val handler = sinkRef.get()?.handler ?: return
        mainHandler.post { handler(kind) }
    }
}

/** 广告/统计域名清单（后缀匹配）：只拦明显广告统计，
 *  三平台页面/CDN 域名不在清单内，绝不误拦播放链路。 */
private val WEB_AD_HOSTS = listOf(
    "doubleclick.net",
    "googlesyndication.com",
    "google-analytics.com",
    "googletagmanager.com",
    "googleadservices.com",
    "adservice.google.com",
    "amazon-adsystem.com",
    "scorecardresearch.com",
    "ads.yahoo.com",
    "cnzz.com",
    "umeng.com",
    "growingio.com",
    "sensorsdata.cn",
    "talkingdata.com",
)

private fun isWebAdHost(host: String): Boolean =
    WEB_AD_HOSTS.any { host == it || host.endsWith(".$it") }

/** window.open 弹窗放行域：与当前页同 host，或三平台域
 *  （qq.com/iqiyi.com/youku.com 及子域，后缀匹配防
 *  evilqq.com 这类仿冒）；其余一律拦截丢弃。 */
private val WEB_POPUP_DOMAINS = listOf(
    "qq.com",
    "iqiyi.com",
    "youku.com",
)

private fun isAllowedWebPopupHost(
    targetHost: String?,
    currentHost: String?,
): Boolean {
    val target = targetHost?.lowercase()?.trimEnd('.')
    if (target.isNullOrEmpty()) return false
    val current = currentHost?.lowercase()?.trimEnd('.')
    if (!current.isNullOrEmpty() && target == current) {
        return true
    }
    return WEB_POPUP_DOMAINS.any {
        target == it || target.endsWith(".$it")
    }
}

/** TV 键桥 JS：找当前 video 播停/快进退/音量/百分比/字幕
 *  （多 video 取未暂停或面积最大者）。 */
private const val WEB_VIDEO_PICK_JS =
    "var vs=document.querySelectorAll('video');" +
        "var v=null,best=-1;for(var i=0;i<vs.length;i++)" +
        "{var r=vs[i].getBoundingClientRect();" +
        "var a=r.width*r.height;" +
        "if(!vs[i].paused){v=vs[i];break;}" +
        "if(a>best){best=a;v=vs[i];}}"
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
private const val WEB_SUBTITLE_JS =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v&&v.textTracks){var ts=v.textTracks,showing=-1," +
        "first=-1;for(var i=0;i<ts.length;i++)" +
        "{if(ts[i].kind==='subtitles'||" +
        "ts[i].kind==='captions')" +
        "{if(first<0)first=i;" +
        "if(ts[i].mode==='showing')showing=i;}}" +
        "for(var j=0;j<ts.length;j++)ts[j].mode='disabled';" +
        "if(showing<0&&first>=0)ts[first].mode='showing';}" +
        "}catch(e){}})()"

private fun webSeekJs(seconds: Int): String =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v){var t=v.currentTime+(" + seconds + ");" +
        "if(t<0)t=0;" +
        "if(isFinite(v.duration)&&t>v.duration)" +
        "t=v.duration;v.currentTime=t;}" +
        "}catch(e){}})()"

private fun webVolumeJs(steps: Int): String =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v){var d=(" + steps + ")*0.1;" +
        "var nv=v.volume+d;if(nv<0)nv=0;if(nv>1)nv=1;" +
        "v.volume=nv;if(d>0)v.muted=false;}" +
        "}catch(e){}})()"

private fun webPercentJs(percent: Int): String =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v&&isFinite(v.duration)&&v.duration>0)" +
        "v.currentTime=v.duration*(" + percent + ")/100;" +
        "}catch(e){}})()"

/**
 * 原生化注入脚本构建：hints 全部经 org.json JSONArray/JSONObject
 * 编码嵌入（选择器/文案里有引号、反斜杠也不会破 JS），
 * U+2028/U+2029 再转义防旧 WebView 字符串字面量截断。
 * hideChrome/lockScroll 三态：hints 为空或源未给该字段
 * （null）时默认开通用藏 chrome/锁滚动，源明确给 false
 * 才关——部分 hints 不把通用原生化误关。
 */
private fun buildWebNativeInjectJs(
    hints: com.lvguo.video.module.WebNativeHints?,
): String {
    fun arr(values: List<String>): org.json.JSONArray {
        val out = org.json.JSONArray()
        values.forEach { out.put(it) }
        return out
    }
    val json = org.json.JSONObject()
        .put("bridge", WEB_BRIDGE_NAME)
        .put("hide", arr(hints?.hideSelectors.orEmpty()))
        .put("play", arr(hints?.playSelectors.orEmpty()))
        .put("quality", arr(hints?.qualitySelectors.orEmpty()))
        .put(
            "qualityItems",
            arr(hints?.qualityItemSelectors.orEmpty()),
        )
        .put("qualityLabels", arr(hints?.qualityLabels.orEmpty()))
        .put(
            "fullscreen",
            arr(hints?.fullscreenSelectors.orEmpty()),
        )
        .put("player", arr(hints?.playerSelectors.orEmpty()))
        .put("video", arr(hints?.videoSelectors.orEmpty()))
        .put("close", arr(hints?.closeSelectors.orEmpty()))
        .put("hideChrome", hints?.hideChrome ?: true)
        .put("lockScroll", hints?.lockScroll ?: true)
        .put(
            "preconnect",
            arr(
                (hints?.preconnectOrigins.orEmpty() +
                    hints?.preloadUrls.orEmpty()).distinct(),
            ),
        )
    val encoded = json.toString()
        .replace("\u2028", "\\u2028")
        .replace("\u2029", "\\u2029")
    return WEB_NATIVE_JS_TEMPLATE.replace(
        "__HINTS_JSON__", encoded,
    )
}

/**
 * 原生化注入 JS（ES5 兼容低端 TV WebView）：
 * document-start 风格 CSS 藏边框+播放器 fixed 铺满+video
 * 100%/contain+锁滚动；JS 藏通用 chrome 时跳过 video 祖先
 * 防误藏播放器，并救援被 CSS 误藏的祖先；closeSelectors 关
 * 横幅；600ms 轻量轮询（30 秒上限）自动播放（先 video.play，
 * 点播放优先 hints、通用只点播放器容器内大钮，绝不全页乱点
 * play 文本钮）→最高清（labels 最高档在前，跳 disabled/
 * aria-disabled/开通购买升级项，有限次）→全屏（优先官方
 * 全屏钮，requestFullscreen 只试一次）；MutationObserver
 * 节流补刀，播放稳定或超时全停，不拖垮低端 TV。
 * preconnect 只注入 link 预连接（不带 cookie、不打接口）。
 */
private const val WEB_NATIVE_JS_TEMPLATE = """
(function(){
try{
var H=__HINTS_JSON__;
if(window.__lvguoNative&&window.__lvguoKick){
  window.__lvguoKick(false);return;
}
window.__lvguoNative=true;
function notify(k){
  try{var b=window[H.bridge];if(b&&b.onEvent)b.onEvent(k);}
  catch(e){}
}
function safeSels(list){
  var out=[];
  for(var i=0;i<(list||[]).length;i++){
    var s=String(list[i]||'').trim();
    if(!s||s.length>300||/[{}<>]/.test(s))continue;
    // 逐个试探：一个非法选择器混进 join 的 CSS 规则会让
    // 整条规则失效（藏 chrome/播放器铺满全丢），先剔除
    try{document.querySelector(s);}catch(e){continue;}
    out.push(s);
  }
  return out;
}
var hideSels=safeSels(H.hide);
var playSels=safeSels(H.play);
var qualitySels=safeSels(H.quality);
var qualityItemSels=safeSels(H.qualityItems);
var qualityLabels=H.qualityLabels||[];
var fsSels=safeSels(H.fullscreen);
var playerSels=safeSels(H.player);
var videoSels=safeSels(H.video);
var closeSels=safeSels(H.close);
var GENERIC_HIDE_CSS=['header','footer','nav',
  '[role="banner"]','[role="navigation"]',
  '[role="contentinfo"]'];
var GENERIC_HIDE_JS=[
  '[class*="header"]','[class*="Header"]',
  '[class*="footer"]','[class*="Footer"]',
  '[class*="navbar"]','[class*="topbar"]',
  '[class*="top-bar"]','[class*="recommend"]',
  '[class*="Recommend"]','[class*="related"]',
  '[class*="comment"]','[class*="Comment"]',
  '[class*="download-app"]','[class*="app-download"]',
  '[class*="open-app"]','[class*="banner"]',
  '[class*="Banner"]','[id*="banner"]'];
var QUALITY_RANK=['4K','臻彩','蓝光','1080','超清','720',
  '高清','流畅','标清'];
var state={played:false,notified:false,playClicks:0,
  closeClicks:0,qualityTries:0,qualityDone:false,
  qualityTimer:null,fsTried:false,fsTries:0,ticks:0,stable:0,
  mutedTried:false,unmuteTried:false,
  deadline:Date.now()+30000,poll:null,observer:null,
  lastObs:0,obsTimer:null,container:null,video:null};
function injectCss(){
  try{
    var css='';
    var hideCss=hideSels.slice();
    if(H.hideChrome)hideCss=hideCss.concat(GENERIC_HIDE_CSS);
    if(hideCss.length){
      css+=hideCss.join(',')+'{display:none !important;}';
    }
    css+='html,body{margin:0 !important;padding:0 !important;'+
      'background:#000 !important;width:100% !important;'+
      'height:100% !important;'+
      (H.lockScroll?'overflow:hidden !important;':'')+'}';
    if(playerSels.length){
      css+=playerSels.join(',')+
        '{position:fixed !important;inset:0 !important;'+
        'width:100vw !important;height:100vh !important;'+
        'z-index:2147483647 !important;'+
        'background:#000 !important;}';
    }
    var vs=videoSels.length?videoSels.join(',')+',video':'video';
    css+=vs+'{width:100% !important;height:100% !important;'+
      'object-fit:contain !important;background:#000 !important;}';
    var st=document.getElementById('lvguo-native-style');
    if(!st){
      st=document.createElement('style');
      st.id='lvguo-native-style';
      (document.head||document.documentElement).appendChild(st);
    }
    if(st.textContent!==css)st.textContent=css;
  }catch(e){}
}
function preconnect(){
  try{
    var head=document.head||document.documentElement;
    var list=H.preconnect||[];
    for(var i=0;i<list.length&&i<16;i++){
      var origin='';
      try{origin=new URL(String(list[i])).origin;}catch(e){}
      if(!origin||origin.indexOf('https://')!==0)continue;
      if(document.querySelector(
        'link[data-lvguo-pre="'+origin+'"]'))continue;
      var l1=document.createElement('link');
      l1.rel='preconnect';l1.href=origin;
      l1.setAttribute('data-lvguo-pre',origin);
      head.appendChild(l1);
      var l2=document.createElement('link');
      l2.rel='dns-prefetch';l2.href=origin;
      head.appendChild(l2);
    }
  }catch(e){}
}
function visible(el){
  try{
    if(!el||!el.getClientRects().length)return false;
    var cs=window.getComputedStyle(el);
    return cs.display!=='none'&&cs.visibility!=='hidden';
  }catch(e){return false;}
}
function disabledEl(el){
  try{
    if(el.disabled)return true;
    if(el.getAttribute('aria-disabled')==='true')return true;
    var c=' '+(el.className||'')+' ';
    return /(^|[-_ ])(disabled|lock|locked)([-_ ]|$)/
      .test(c);
  }catch(e){return false;}
}
function tryClick(sels){
  for(var i=0;i<sels.length;i++){
    try{
      var els=document.querySelectorAll(sels[i]);
      for(var j=0;j<els.length&&j<4;j++){
        if(visible(els[j])&&!disabledEl(els[j])){
          els[j].click();return true;
        }
      }
    }catch(e){}
  }
  return false;
}
function pickVideo(){
  var i,j,els,v,best=null,bestArea=-1;
  for(i=0;i<videoSels.length;i++){
    try{
      els=document.querySelectorAll(videoSels[i]);
      for(j=0;j<els.length;j++){
        v=els[j];
        if(v.tagName!=='VIDEO'){
          v=v.querySelector?v.querySelector('video'):null;
        }
        if(v)return v;
      }
    }catch(e){}
  }
  els=document.querySelectorAll('video');
  for(i=0;i<els.length;i++){
    var r=els[i].getBoundingClientRect();
    var a=r.width*r.height+(els[i].readyState>=2?1:0);
    if(a>bestArea){bestArea=a;best=els[i];}
  }
  return best;
}
function isAncestorOfVideo(el,v){
  var n=v;
  while(n){if(n===el)return true;n=n.parentElement;}
  return false;
}
function hideGeneric(v){
  if(!H.hideChrome)return;
  try{
    var els=document.querySelectorAll(GENERIC_HIDE_JS.join(','));
    for(var i=0;i<els.length;i++){
      var el=els[i];
      if(v&&isAncestorOfVideo(el,v))continue;
      if(el.style.display!=='none'){
        el.style.setProperty('display','none','important');
      }
    }
  }catch(e){}
}
function rescueAncestors(v){
  var n=v.parentElement;
  while(n&&n!==document.body){
    try{
      if(window.getComputedStyle(n).display==='none'){
        n.style.setProperty('display','block','important');
      }
    }catch(e){}
    n=n.parentElement;
  }
}
function fillPlayer(v){
  var box=null,i,els;
  for(i=0;i<playerSels.length&&!box;i++){
    try{
      els=document.querySelectorAll(playerSels[i]);
      for(var j=0;j<els.length;j++){
        if(isAncestorOfVideo(els[j],v)){box=els[j];break;}
      }
    }catch(e){}
  }
  if(!box){
    var n=v.parentElement,hops=0;
    while(n&&n!==document.body&&hops<6){
      var tag=(n.id||'')+' '+(n.className||'');
      if(/player|video|container/i.test(tag)){box=n;break;}
      n=n.parentElement;hops++;
    }
  }
  if(!box)box=v.parentElement||v;
  if(state.container!==box){
    state.container=box;
    try{
      box.style.setProperty('position','fixed','important');
      box.style.setProperty('inset','0','important');
      box.style.setProperty('width','100vw','important');
      box.style.setProperty('height','100vh','important');
      box.style.setProperty('z-index','2147483647','important');
      box.style.setProperty('background','#000','important');
      box.style.setProperty('margin','0','important');
    }catch(e){}
  }
  try{
    v.style.setProperty('width','100%','important');
    v.style.setProperty('height','100%','important');
    v.style.setProperty('object-fit','contain','important');
    v.style.setProperty('background','#000','important');
  }catch(e){}
  return box;
}
function bindVideo(v){
  if(state.video===v)return;
  state.video=v;
  try{
    v.setAttribute('playsinline','');
    v.addEventListener('playing',function(){
      state.played=true;notify('playing');
    });
    v.addEventListener('canplay',function(){
      notify('ready');
    });
  }catch(e){}
}
function genericPlayClick(box){
  if(!box||state.playClicks>=6)return false;
  try{
    var els=box.querySelectorAll(
      '[class*="play"],[class*="Play"],button');
    for(var i=0;i<els.length;i++){
      var el=els[i];
      if(!visible(el)||disabledEl(el))continue;
      var t=((el.className||'')+' '+
        (el.textContent||'')).trim();
      if(!/play|播放/i.test(t))continue;
      if(/pause|playing|replay|playlist|暂停/i.test(t))continue;
      var r=el.getBoundingClientRect();
      if(r.width<40||r.height<40)continue;
      state.playClicks++;el.click();return true;
    }
  }catch(e){}
  return false;
}
function qualityItems(box){
  var out=[],i,els;
  if(qualityItemSels.length){
    for(i=0;i<qualityItemSels.length;i++){
      try{
        els=document.querySelectorAll(qualityItemSels[i]);
        for(var j=0;j<els.length;j++)out.push(els[j]);
      }catch(e){}
    }
    if(out.length)return out;
  }
  var scope=box||document;
  els=scope.querySelectorAll('li,button,div,span,a');
  for(i=0;i<els.length&&out.length<80;i++){
    var t=(els[i].textContent||'').trim();
    if(t.length>0&&t.length<=20&&
      /4K|臻彩|蓝光|1080|超清|720|高清|流畅|标清/.test(t)&&
      visible(els[i]))out.push(els[i]);
  }
  return out;
}
function pickQuality(box){
  var items=qualityItems(box);
  if(!items.length)return false;
  var labels=qualityLabels.length?qualityLabels:QUALITY_RANK;
  for(var i=0;i<labels.length;i++){
    var label=String(labels[i]||'').trim();
    if(!label)continue;
    for(var j=0;j<items.length;j++){
      var el=items[j];
      var t=(el.textContent||'').trim();
      if(t.indexOf(label)!==0&&t.indexOf(label)<0)continue;
      if(/开通|购买|升级|付费|专享|星钻|SVIP/i.test(t))continue;
      if(disabledEl(el))continue;
      var c=' '+(el.className||'')+' ';
      if(/ active | selected | current /.test(c)||
        el.getAttribute('aria-selected')==='true'){
        state.qualityDone=true;return true;
      }
      try{el.click();}catch(e){}
      state.qualityDone=true;return true;
    }
  }
  return false;
}
function tryQuality(box){
  if(state.qualityDone||state.qualityTries>=6)return;
  state.qualityTries++;
  if(pickQuality(box))return;
  var opened=tryClick(qualitySels);
  if(!opened&&box){
    try{
      var els=box.querySelectorAll('button,div,span,a,li');
      for(var i=0;i<els.length;i++){
        var t=(els[i].textContent||'').trim();
        if(t.length<=12&&visible(els[i])&&
          /清晰度|画质|quality|1080P|720P|超清|高清|蓝光/i
            .test(t)){
          els[i].click();opened=true;break;
        }
      }
    }catch(e){}
  }
  if(state.qualityTimer)clearTimeout(state.qualityTimer);
  state.qualityTimer=setTimeout(function(){
    try{
      if(!pickQuality(state.container)&&
        state.qualityTries>=3){
        state.qualityDone=true;
      }
    }catch(e){}
  },400);
}
function tryFullscreen(box,v){
  // 已进 HTML5 全屏（宿主 customView）不再点；官方钮
  // 晚渲染/首点没生效时有限重试，不再一试定终身
  // （手机无手势 requestFullscreen 常被拒，官方钮
  // 才是主路，点不到要等它出现再点）
  if(document.fullscreenElement){state.fsTried=true;return;}
  if(state.fsTries>=3){state.fsTried=true;return;}
  state.fsTries++;
  if(tryClick(fsSels)){
    // 点中官方钮多半已切全屏；仍给后续 tick 复核机会
    if(state.fsTries>=2)state.fsTried=true;
    return;
  }
  try{
    if(box&&box.requestFullscreen){
      var p=box.requestFullscreen();
      if(p&&p.catch)p.catch(function(){});
    }
  }catch(e){}
}
function stopAll(){
  if(state.poll){clearInterval(state.poll);state.poll=null;}
  if(state.observer){
    try{state.observer.disconnect();}catch(e){}
    state.observer=null;
  }
  if(state.obsTimer){
    clearTimeout(state.obsTimer);state.obsTimer=null;
  }
}
function tick(){
  try{
    state.ticks++;
    injectCss();
    if(closeSels.length&&state.closeClicks<8){
      if(tryClick(closeSels))state.closeClicks++;
      else state.closeClicks+=0.34;
    }
    var v=pickVideo();
    if(!v){
      if(Date.now()>state.deadline)stopAll();
      return;
    }
    bindVideo(v);
    rescueAncestors(v);
    var box=fillPlayer(v);
    if(!state.played||state.ticks%3===0)hideGeneric(v);
    if(v.paused){
      try{
        var p=v.play();
        if(p&&p.catch)p.catch(function(){});
      }catch(e){}
      if(v.paused&&state.ticks%2===0){
        if(!tryClick(playSels))genericPlayClick(box);
      }
      // 有声自动播放与播放钮都推不动时静音兜底先出
      // 画面（无感优先于有声），播起来再试恢复声音
      if(v.paused&&!state.mutedTried&&state.ticks>=8){
        state.mutedTried=true;
        try{
          v.muted=true;
          var mp=v.play();
          if(mp&&mp.catch)mp.catch(function(){});
        }catch(e){}
      }
    }
    if(!v.paused&&state.mutedTried&&v.muted&&
      !state.unmuteTried){
      state.unmuteTried=true;
      setTimeout(function(){
        try{v.muted=false;if(v.volume===0)v.volume=1;}
        catch(e){}
      },1000);
    }
    if(!v.paused){
      state.played=true;
      if(!state.notified){
        state.notified=true;notify('playing');
      }
    }
    if(state.played){
      tryQuality(box);
      if(state.qualityDone||state.qualityTries>=2){
        tryFullscreen(box,v);
      }
      if(state.qualityDone&&state.fsTried){
        state.stable++;
        if(state.stable>=3){stopAll();return;}
      }
    }
    if(Date.now()>state.deadline)stopAll();
  }catch(e){}
}
function start(){
  if(!state.poll){
    state.poll=setInterval(tick,600);
  }
  if(!state.observer&&window.MutationObserver&&
    document.documentElement){
    try{
      state.observer=new MutationObserver(function(){
        var now=Date.now();
        if(now-state.lastObs<500){
          if(!state.obsTimer){
            state.obsTimer=setTimeout(function(){
              state.obsTimer=null;
              state.lastObs=Date.now();tick();
            },500);
          }
          return;
        }
        state.lastObs=now;tick();
      });
      state.observer.observe(document.documentElement,
        {childList:true,subtree:true});
    }catch(e){}
  }
}
window.__lvguoKick=function(reset){
  try{
    if(reset){
      state.deadline=Date.now()+30000;
      state.qualityTries=0;state.qualityDone=false;
      state.fsTried=false;state.fsTries=0;state.playClicks=0;
      state.mutedTried=false;state.unmuteTried=false;
      state.closeClicks=0;state.stable=0;
      state.notified=false;
    }
    injectCss();preconnect();start();tick();
  }catch(e){}
};
injectCss();preconnect();start();tick();
}catch(e){}
})();
"""
