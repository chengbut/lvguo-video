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
import com.lvguo.video.playback.WebPlatformAdapter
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Slider
import com.qyin.liquidglass.GlassStyle
import com.qyin.liquidglass.compose.GlassSlider
import androidx.compose.foundation.layout.heightIn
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
 * 显示，并检测已扫码/已过期/已登录文本标记。爱优腾登录
 * 页是桌面站首页：找不到二维码时先自动点右上「登录」开
 * 弹窗，再点「扫码登录」tab/扫码图标（均节流）；过期时
 * 自动点页面「点击刷新」。跨域 iframe 里的二维码提取不
 * 到，hint=iframe，宿主超时自动显示网页兜底。返回 JSON。
 */
private const val TV_QR_POLL_JS = """
(function(){try{
var out={state:'waiting',qr:'',hint:''};
var H=__QR_HINTS__;
var LVGUO_TV=__LVGUO_TV__;
// 1.0.9 视口宽 1280：wide viewport 无 meta 时布局宽
// 默认 980、meta device-width 时按屏宽，爱奇艺窄屏
// 响应式收起顶栏/藏扫码 tab。TV 按源 viewport.width
// 钉 meta（幂等），innerWidth 才真到 1280；手机呈现
// 脚本另钉 device-width，不在此抢
try{
if(LVGUO_TV&&H&&H.viewportWidth>=800){
var vm=document.querySelector('meta[name="viewport"]');
var want='width='+H.viewportWidth+',initial-scale=1';
if(!vm){vm=document.createElement('meta');vm.name='viewport';
(document.head||document.documentElement).appendChild(vm);}
if(vm.getAttribute('content')!==want)
vm.setAttribute('content',want);
}}catch(vpErr){}
// 防风控：源 autoOpenQr=false（已登录）绝不点登录入口、
// 不重复登录；只观察提取
var canClick=!H||H.autoOpenQr!==false;
// 源 1.0.7 loginCss：登录弹窗居中放大（腾讯），
// 宿主已清洗，只作 style 文本注入，每轮幂等
try{
if(H&&H.loginCss){
var lst=document.getElementById('lvguo-login-style');
if(!lst){lst=document.createElement('style');
lst.id='lvguo-login-style';
(document.head||document.documentElement).appendChild(lst);}
if(lst.textContent!==H.loginCss)lst.textContent=H.loginCss;
}}catch(cssErr){}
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
if(!H)return '';
var allSels=(H.qrImgSelectors||[]).concat(H.qrSelectors||[]);
for(var i=0;i<allSels.length;i++){
var els;
try{els=document.querySelectorAll(allSels[i]);}
catch(selErr){continue;}
for(var j=0;j<els.length;j++){
var r=els[j].getBoundingClientRect();
if(r.width<40||r.height<40)continue;
if(!shown(window,els[j]))continue;
var got=extractEl(els[j]);
if(got){out.hint='hint-qr';return got;}}}
return '';}
function clickEl(el){try{
var r=el.getBoundingClientRect();
var cx=Math.round(r.left+r.width/2);
var cy=Math.round(r.top+r.height/2);
try{if(el.focus)el.focus();}catch(fe){}
['pointerdown','mousedown','pointerup','mouseup','click']
.forEach(function(t){try{
var ev;
if(window.PointerEvent&&t.indexOf('pointer')===0){
ev=new PointerEvent(t,{bubbles:true,cancelable:true,
view:window,clientX:cx,clientY:cy,pointerId:1,
pointerType:'mouse',isPrimary:true});
}else{
ev=new MouseEvent(t,{bubbles:true,cancelable:true,
view:window,clientX:cx,clientY:cy,button:0});
}
el.dispatchEvent(ev);}catch(e){}});
}catch(e){try{el.click();}catch(e2){}}}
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
clickEl(els[j]);return true;}}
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
clickEl(els[i]);return true;}
return false;}
out.qr=hintQr()||scanDoc(document);
if(!out.qr){
var frames=document.querySelectorAll('iframe');
for(var f=0;f<frames.length&&!out.qr;f++){
try{
var fd=frames[f].contentDocument;
if(fd&&fd.body)out.qr=scanDoc(fd);
}catch(cross){
var fs=frames[f].src||'';
if(/qr|login|passport/i.test(fs))out.hint='iframe';}}}
// 1.0.9 diagnostics 回报：trigger/dialog/qr 是否找到、
// 最终 URL（只 host+path，query 可能带票据不回报）、
// innerWidth、UA。宿主记日记排查不出码卡在哪一步
try{
function anyVisible(sels){
if(!sels)return false;
for(var di=0;di<sels.length;di++){
try{var dels=document.querySelectorAll(sels[di]);
for(var dj=0;dj<dels.length;dj++){
var dr=dels[dj].getBoundingClientRect();
if(dr.width>=10&&dr.height>=10&&shown(window,dels[dj]))
return true;}}catch(de){}}
return false;}
out.triggerFound=H?anyVisible(H.loginTriggerSelectors):false;
out.dialogFound=/扫码登录|短信登录|验证码登录|密码登录|微信登录|QQ登录/
.test(text)||(H?anyVisible(H.loginMethodSelectors):false);
out.qrFound=!!out.qr;
out.finalUrl=location.protocol+'//'+location.host+
location.pathname;
out.innerWidth=window.innerWidth||0;
out.userAgent=navigator.userAgent||'';
}catch(diagErr){}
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
if(canClick&&H&&clickSelectors(H.refreshSelectors,
'__lvguoHintRefresh',10)){
out.hint='clicked-hint-refresh';
return JSON.stringify(out);}
var now=Date.now();
if(canClick&&now-(window.__lvguoQrRefreshAt||0)>5000){
var btns=document.querySelectorAll('div,span,a,button');
for(var k=0;k<btns.length;k++){
if((btns[k].innerText||'').trim()==='点击刷新'){
window.__lvguoQrRefreshAt=now;
clickEl(btns[k]);out.hint='clicked-refresh';break;}}}
return JSON.stringify(out);}
if(out.qr){out.state='qr';return JSON.stringify(out);}
// hints 点选顺序：先登录入口开弹窗，再切扫码（二维码
// 已可见时上面已返回，不会 toggle 切回去）；全 miss
// 落回下面通用文案点选。弹窗已开（tab 文案在页）时
// 绝不再点登录入口：爱奇艺顶栏按钮弹窗开着仍在 DOM，
// 旧版每 4 秒重点击入口把弹窗 toggle 关掉，且入口
// 点击成功即 return，扫码 tab 永远轮不到点
var modalOpenHint=/扫码登录|短信登录|验证码登录|密码登录|微信登录|QQ登录/.test(text);
// 1.0.9 waitForTriggerMs=30000：点击重试窗口须覆盖
// SPA 渲染全程（4s 节流下旧上限 5 次约 20s 就停手）
var waitMs=(H&&H.waitForTriggerMs)||0;
var trigCap=Math.max(5,Math.ceil(waitMs/4000)+2);
var methCap=Math.max(6,Math.ceil(waitMs/4000)+2);
if(canClick&&H&&!modalOpenHint&&clickSelectors(
H.loginTriggerSelectors,'__lvguoHintTrigger',trigCap)){
out.hint='clicked-hint-trigger';
return JSON.stringify(out);}
if(canClick&&H&&!modalOpenHint&&clickTexts(
H.loginTriggerTexts,'__lvguoHintTriggerText',trigCap)){
out.hint='clicked-hint-trigger-text';
return JSON.stringify(out);}
if(canClick&&H&&clickSelectors(H.loginMethodSelectors,
'__lvguoHintMethod',methCap)){
out.hint='clicked-hint-method';
return JSON.stringify(out);}
if(canClick&&H&&clickTexts(H.loginMethodTexts,
'__lvguoHintMethodText',methCap)){
out.hint='clicked-hint-method-text';
return JSON.stringify(out);}
var now2=Date.now();
var modalOpen=modalOpenHint||/手机号登录|请使用.*扫码|打开.*扫一扫/.test(text);
if(canClick&&!modalOpen&&
(window.__lvguoLoginBtnClicks||0)<trigCap&&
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
clickEl(best);out.hint='clicked-login-btn';
return JSON.stringify(out);}}
if(canClick&&(window.__lvguoScanTabClicks||0)<methCap+2&&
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
clickEl(tabs[t]);out.hint='clicked-scan-tab';
return JSON.stringify(out);}}
if(canClick&&modalOpen&&
(window.__lvguoScanIconClicks||0)<6&&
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
clickEl(icons[s]);out.hint='clicked-scan-icon';break;}}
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
els[i].style.setProperty('width','300px','important');
els[i].style.setProperty('height','300px','important');
els[i].style.setProperty('min-width','300px','important');
els[i].style.setProperty('min-height','300px','important');
if(/qr|qrcode|scan/i.test(hint))first=els[i];
else if(!first)first=els[i];
n++;}}
if(first&&first.scrollIntoView)
first.scrollIntoView({block:'center',inline:'center'});
return 'qr'+n;
}catch(e){return 'err';}})()
"""


/**
 * 手机爱优腾扫码呈现 JS（390）：桌面站首页在手机上整页
 * 缩小、登录框缩角落、二维码空白、VIP/广告浮层盖屏
 * （腾讯/爱奇艺/优酷真机截图）。按 qrHints 点登录/切扫码
 * 由轮询 JS 负责，本脚本只做呈现：藏广告浮层、关横幅、
 * 登录卡片钉屏中央铺满可用宽度、二维码放大居中、空白
 * 二维码点刷新/重载 iframe。只观察 DOM，不探活不打接口。
 */
private const val PHONE_QR_PRESENT_JS = """
(function(){try{
var H=__QR_HINTS__;
function set(el,p,v){try{el.style.setProperty(p,v,'important');}catch(e){}}
function shown(el){try{var cs=getComputedStyle(el);
return cs.display!=='none'&&cs.visibility!=='hidden'&&
parseFloat(cs.opacity||'1')>0.05;}catch(e){return true;}}
function clickEl(el){try{
['pointerdown','mousedown','pointerup','mouseup','click']
.forEach(function(t){try{el.dispatchEvent(
new MouseEvent(t,{bubbles:true,cancelable:true}));}catch(e){}});
}catch(e){try{el.click();}catch(e2){}}}
function closeBanners(){
var texts=['知道了','我知道了','跳过','暂不','以后再说','关闭广告'];
var els=document.querySelectorAll('div,span,a,button');
for(var i=0;i<els.length;i++){
var t=(els[i].innerText||'').trim();
if(texts.indexOf(t)<0)continue;
var r=els[i].getBoundingClientRect();
if(r.width<16||r.height<12||r.width>240||r.height>90)continue;
if(shown(els[i]))clickEl(els[i]);}}
function findQr(){
var i,j,els;
// 390 源 qrImgSelectors 优先（腾讯 #qrlogin_img 在
// ptlogin2 iframe 内，顶层取不到时退 qrSelectors 的 iframe）
if(H&&H.qrImgSelectors){
for(i=0;i<H.qrImgSelectors.length;i++){
try{els=document.querySelectorAll(H.qrImgSelectors[i]);}
catch(e){continue;}
for(j=0;j<els.length;j++){
var r0=els[j].getBoundingClientRect();
if(shown(els[j])&&r0.width>=30)return els[j];}}}
if(H&&H.qrSelectors){
for(i=0;i<H.qrSelectors.length;i++){
try{els=document.querySelectorAll(H.qrSelectors[i]);}
catch(e){continue;}
for(j=0;j<els.length;j++){
var r=els[j].getBoundingClientRect();
if(shown(els[j])&&(r.width>=30||els[j].tagName==='IFRAME'))
return els[j];}}}
els=document.querySelectorAll('canvas,img,iframe');
var best=null,bestScore=-1;
for(i=0;i<els.length;i++){
var el=els[i],rr=el.getBoundingClientRect();
if(rr.width<50||rr.height<50||!shown(el))continue;
if(Math.abs(rr.width-rr.height)>Math.max(rr.width,rr.height)*0.4)
continue;
var hint=((el.className&&el.className.baseVal!==undefined)?
el.className.baseVal:(el.className||''))+' '+(el.id||'')+' '+
(el.getAttribute('src')||'')+' '+
((el.parentElement&&el.parentElement.className)||'');
if(!/qr|qrcode|二维码|scan|ptlogin|qrconnect/i.test(hint))continue;
var sc=rr.width*rr.height;
if(sc>bestScore){bestScore=sc;best=el;}}
return best;}
function isAnc(a,el){var n=el;while(n){if(n===a)return true;
n=n.parentElement;}return false;}
function hideAds(qr){
var sels=['[class*="vip"]','[class*="VIP"]','[class*="advert"]',
'[class*="ad-pop"]','[class*="pop-ad"]','[class*="banner"]',
'[class*="guide"]','[class*="download-app"]',
'[class*="app-download"]','[class*="open-app"]',
'[id*="banner"]','[class*="toast"]'];
try{
var els=document.querySelectorAll(sels.join(','));
for(var i=0;i<els.length;i++){
var el=els[i];
if(qr&&(isAnc(el,qr)||isAnc(qr,el)))continue;
var cs=getComputedStyle(el);
if(cs.position==='fixed'||cs.position==='absolute'||
parseInt(cs.zIndex||'0',10)>=100){
set(el,'display','none');}}
}catch(e){}}
function refreshBlank(qr){
var now=Date.now();
if(now-(window.__lvguoQrBlankAt||0)<6000)return;
var blank=false;
try{
if(qr.tagName==='IMG'&&qr.complete&&qr.naturalWidth===0)
blank=true;
if(qr.tagName==='CANVAS'&&(qr.width<40||qr.height<40))
blank=true;
if(qr.tagName==='IFRAME'){
try{var d=qr.contentDocument;
if(d&&d.body&&!(d.body.innerText||'').trim()&&
!d.querySelector('canvas,img'))blank=true;
}catch(cx){}}
}catch(e){}
if(!blank)return;
window.__lvguoQrBlankAt=now;
var clicked=false;
if(H&&H.refreshSelectors){
for(var i=0;i<H.refreshSelectors.length&&!clicked;i++){
try{var els=document.querySelectorAll(H.refreshSelectors[i]);
for(var j=0;j<els.length;j++){
if(shown(els[j])){clickEl(els[j]);clicked=true;break;}}
}catch(e){}}}
if(!clicked){
var btns=document.querySelectorAll('div,span,a,button');
for(var k=0;k<btns.length;k++){
var t=(btns[k].innerText||'').trim();
if(t==='点击刷新'||t==='刷新二维码'||t==='重新获取'){
clickEl(btns[k]);clicked=true;break;}}}
if(!clicked&&qr.tagName==='IFRAME'&&qr.src){
try{var src=qr.src;qr.src='about:blank';
setTimeout(function(){try{qr.src=src;}catch(e){}},300);
}catch(e){}}
if(!clicked&&qr.tagName==='IMG'&&qr.src){
try{var s2=qr.src;
qr.src=s2+(s2.indexOf('?')>=0?'&':'?')+'_lv='+now;
}catch(e){}}}
function present(){
try{
if(H&&H.loginCss&&!document.getElementById('lvguo-login-css')){
var st=document.createElement('style');
st.id='lvguo-login-css';st.textContent=H.loginCss;
(document.head||document.documentElement).appendChild(st);}
}catch(e){}
try{
var meta=document.querySelector('meta[name="viewport"]');
if(!meta){meta=document.createElement('meta');
meta.name='viewport';
(document.head||document.documentElement).appendChild(meta);}
meta.setAttribute('content',
'width=device-width'+
',initial-scale=1,maximum-scale=1');
}catch(e){}
closeBanners();
// 407 出码前不加遮罩，方式选择/协议全可见可点
// 403 协议默认勾同意
try{document.querySelectorAll(
'input[type=checkbox]').forEach(function(c){
var s=(c.id+' '+c.className+' '+
((c.parentElement||{}).innerText||''));
if(/agree|protocol|privacy|同意|协议|隐私/i.test(s)&&!c.checked){
c.checked=true;c.dispatchEvent(new Event('change',{bubbles:true}));}});}catch(e){}
var qr=findQr();
hideAds(qr);
if(!qr)return 'noqr';
var vw=window.innerWidth||360;
var vh=window.innerHeight||640;
var card=null,el=qr.parentElement,depth=0;
while(el&&el!==document.body&&
el!==document.documentElement&&depth<14){
depth++;
var r=el.getBoundingClientRect();
var txt=el.innerText||'';
if(r.width>=200&&r.height>=180&&
/扫码|登录|二维码|微信|QQ/.test(txt))card=el;
el=el.parentElement;}
if(!card)card=qr.parentElement||qr;
var n=card.parentElement;
while(n&&n!==document.documentElement){
set(n,'transform','none');
set(n,'overflow','visible');
n=n.parentElement;}
set(document.body,'background','#111');
set(document.body,'overflow','hidden');
set(card,'position','fixed');
set(card,'left','50%');set(card,'top','50%');
set(card,'transform','translate(-50%,-50%)');
set(card,'width','min(94vw,440px)');
set(card,'max-width','94vw');
set(card,'max-height','94vh');
set(card,'overflow-y','auto');
set(card,'overflow-x','hidden');
set(card,'margin','0');
set(card,'background','#fff');
set(card,'z-index','2147483647');
set(card,'box-sizing','border-box');
var size=Math.min(Math.round(vw*0.72),320);
var target=qr;
if(qr.tagName!=='IMG'&&qr.tagName!=='CANVAS'&&
qr.tagName!=='IFRAME'){
var inner=qr.querySelector('canvas,img,iframe');
if(inner)target=inner;}
set(target,'width',size+'px');
set(target,'height',size+'px');
set(target,'min-width',size+'px');
set(target,'min-height',size+'px');
set(target,'display','block');
set(target,'margin','12px auto');
set(target,'object-fit','contain');
set(target,'background','#fff');
refreshBlank(target);
return 'qr'+size;}
if(!window.__lvguoPhoneQr){
window.__lvguoPhoneQr=1;
var ticks=0;
var timer=setInterval(function(){
try{present();}catch(e){}
if(++ticks>=50)clearInterval(timer);
},800);
try{
var pending=false;
new MutationObserver(function(){
if(pending)return;pending=true;
setTimeout(function(){pending=false;
try{present();}catch(e){}},250);
}).observe(document.documentElement,
{childList:true,subtree:true});
}catch(e){}}
return present();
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

private val WEB_RATES = listOf(
    0.75f to "0.75x", 1f to "1x", 1.25f to "1.25x",
    1.5f to "1.5x", 2f to "2x",
)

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
 * 为「完成」。关页后由数据层 importCookie/pullSession/
 * verifyStatus 核验，核验通过才报登录成功。
 */
/**
 * 434 账号页资料观察JS（源1.2.0回传契约）：只读当前
 * 官方账号/会员页DOM的昵称/头像/VIP文案+到期日，
 * 字段名与源reportSession契约一致
 * {nickname,avatar,vipInfo:{isVip,memberType,expiresAt}}。
 * 保守判定：VIP只认会员档位文案+到期日同现（开通
 * upsell不认），昵称/头像选不到回空不猜。
 */
private const val ACCOUNT_PROFILE_JS = """
(function(){
try{
function vis(el){
  try{
    if(!el||!el.getClientRects().length)return false;
    var cs=window.getComputedStyle(el);
    return cs.display!=='none'&&cs.visibility!=='hidden';
  }catch(e){return false;}
}
var nickname='';
var nickSels=['[class*="nickname"]','[class*="nick-name"]',
  '[class*="user-name"]','[class*="username"]',
  '[class*="account-name"]','[class*="userName"]'];
for(var i=0;i<nickSels.length&&!nickname;i++){
  var els=document.querySelectorAll(nickSels[i]);
  for(var j=0;j<els.length;j++){
    var t=(els[j].innerText||els[j].textContent||'')
      .trim();
    if(vis(els[j])&&t.length>=1&&t.length<=30&&
      !/登录|注册|会员|VIP|开通|账号|设置|退出/i.test(t)){
      nickname=t;break;
    }
  }
}
var avatar='';
var avSels=['img[class*="avatar"]','[class*="avatar"] img',
  'img[class*="head"]','[class*="user"] img'];
for(var a=0;a<avSels.length&&!avatar;a++){
  var imgs=document.querySelectorAll(avSels[a]);
  for(var b=0;b<imgs.length;b++){
    var src=imgs[b].currentSrc||imgs[b].src||'';
    if(vis(imgs[b])&&src.indexOf('https://')===0&&
      !/logo|icon|default|placeholder/i.test(src)){
      avatar=src;break;
    }
  }
}
var text=((document.body&&document.body.innerText)||'')
  .slice(0,20000);
var memberType='';
var types=['超级会员','SVIP','黄金会员','白金会员',
  '钻石会员','酷喵会员','88VIP','优酷VIP','VIP会员'];
for(var k=0;k<types.length;k++){
  if(text.indexOf(types[k])>=0){memberType=types[k];break;}
}
var expiresAt=0;
var m=text.match(
  /(?:到期|有效期至|至)\s*(\d{4})[-\/](\d{1,2})[-\/](\d{1,2})/);
if(!m){
  m=text.match(
    /(?:到期|有效期至|至)\s*(\d{4})年(\d{1,2})月(\d{1,2})日/);
}
if(m){
  var d=new Date(parseInt(m[1],10),
    parseInt(m[2],10)-1,parseInt(m[3],10));
  if(!isNaN(d.getTime()))expiresAt=d.getTime();
}
var out={nickname:nickname,avatar:avatar};
if(memberType&&expiresAt>0){
  out.vipInfo={isVip:true,memberType:memberType,
    expiresAt:expiresAt};
}
return JSON.stringify(out);
}catch(e){return '{}';}
})()
"""

@Composable
fun LoginWebViewScreen(
    moduleName: String,
    url: String,
    // 309 登录桥：UA 与模块 fetch 一致（模块给的或宿主
    // 默认 UA）；cookieHosts 非空时关页导出该域 Cookie
    userAgent: String = "",
    cookieHosts: List<String> = emptyList(),
    // 爱优腾扫码提示（loginPage.qrHints）：TV 轮询 JS
    // 按选择器点登录/切扫码/提取二维码，无 hints 走通用
    qrHints: com.lvguo.video.module.QrLoginHints? = null,
    // 434 第三参=账号页观察资料JSON（nickname/avatar/
    // vipInfo，源1.2.0回传契约字段名），无观察为空
    onClose: (String, String, String) -> Unit =
        { _, _, _ -> },
    // TV 取消：直接关页不核验、不标记登录（宿主接
    // dismissLoginRequest）；手机不走此路
    onCancel: () -> Unit = {},
) {
    // TV 登录口径与手机相反：大屏摆二维码、手机扫，零输入；
    // 不自动切验证码 tab（见桌面模态 JS 的 lvguoTv 分支），
    // 完成钮带初始焦点，方向键下移进 WebView
    val isTv = LocalIsTv.current
    // 爱优腾（腾讯/爱奇艺/优酷）登录页是桌面站首页，
    // 二维码只在桌面/PAD 登录弹窗里出；模块没给 UA 时
    // 宿主默认手机 UA 打开只会拿到移动页、无二维码
    // （真机三家都不显示）。TV 扫码登录对这三家改用
    // 与模块 fetch 同串桌面 UA，桌面模态修正（自动点
    // 登录开弹窗/钉卡片）随之生效。模块给了 UA 不动，
    // 手机端不动。
    val loginHost = runCatching { Uri.parse(url).host }
        .getOrNull()?.lowercase() ?: ""
    // 440 登录域判定读适配器（本家根域点边界）
    val tvDesktopLoginHost = isTv && userAgent.isEmpty() &&
        WebPlatformAdapter.platformOf(loginHost)
            .isNotEmpty()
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
    // 源 qrHints.viewport.width（腾讯/爱奇艺 1280 桌面宽）
    val qrViewportWidth = qrHints?.viewportWidth ?: 0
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
    var tvDiagLogged by remember { mutableStateOf("") }
    var tvQrStartMs by remember {
        mutableStateOf(System.currentTimeMillis())
    }
    val tvScope = rememberCoroutineScope()
    // 轮询 JS 注入 hints JSON（org.json 编码+U+2028/29
    // 转义防注入，同网页原生化口径）；无 hints 注 null
    // 走通用提取
    val qrHintsJson = remember(qrHints) {
        qrHints?.let { h ->
            fun arr(list: List<String>) =
                org.json.JSONArray(list)
            org.json.JSONObject()
                .put(
                    "loginTriggerSelectors",
                    arr(h.loginTriggerSelectors),
                )
                .put(
                    "loginTriggerTexts",
                    arr(h.loginTriggerTexts),
                )
                .put(
                    "loginMethodSelectors",
                    arr(h.loginMethodSelectors),
                )
                .put("viewportWidth", h.viewportWidth)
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
                .put(
                    "qrIframeSelectors",
                    arr(h.qrIframeSelectors),
                )
                .put("qrImgSelectors", arr(h.qrImgSelectors))
                .put("loginCss", h.loginCss)
                // 1.0.9：等入口上限/已登录不点/诊断字段
                .put("waitForTriggerMs", h.waitForTriggerMs)
                .put("autoOpenQr", h.autoOpenQr)
                .put("diagnostics", arr(h.diagnostics))
                .toString()
                .replace("\u2028", "\\u2028")
                .replace("\u2029", "\\u2029")
        } ?: "null"
    }
    // __LVGUO_TV__：TV 才钉 1280 meta 视口，手机轮询
    // 同脚本但不抢呈现脚本的 device-width
    val tvQrPollJs = remember(qrHintsJson) {
        TV_QR_POLL_JS.replace("__QR_HINTS__", qrHintsJson)
            .replace("__LVGUO_TV__", "1")
    }
    val phoneQrPollJs = remember(qrHintsJson) {
        TV_QR_POLL_JS.replace("__QR_HINTS__", qrHintsJson)
            .replace("__LVGUO_TV__", "0")
    }
    // 1.0.9 源 injectScript（已清洗禁网络/探活）：页面
    // 加载后透传注入，脚本自带 500ms 重试至 30s 点
    // 官方登录入口/扫码 tab；已登录 autoOpenQr=false
    // 不注入不重复登录
    val qrInjectScript = qrHints?.injectScript.orEmpty()
    val qrAutoOpen = qrHints?.autoOpenQr != false
    // 390 手机爱优腾扫码呈现脚本（同 hints JSON）
    val phoneQrPresentJs = remember(qrHintsJson) {
        PHONE_QR_PRESENT_JS.replace("__QR_HINTS__", qrHintsJson)
    }
    // 390/triple 1.0.7 整组证据：requiredCookieGroups
    // 任一整组关键 cookie 非空值齐全才算登录成功；
    // 单个/设备 cookie 不关页。源没给整组（旧版）回
    // true 走旧口径，最终核验仍在数据层。只读本地
    // cookie，不探活不打接口。
    fun cookieEvidenceOk(): Boolean {
        val groups = qrHints?.requiredCookieGroups
            .orEmpty().filter { it.isNotEmpty() }
        if (groups.isEmpty() || cookieHosts.isEmpty()) {
            return true
        }
        val manager = CookieManager.getInstance()
        val names = HashSet<String>()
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
                    if (eq > 0 &&
                        kv.substring(eq + 1).isNotBlank()
                    ) {
                        names.add(kv.substring(0, eq))
                    }
                }
            }
        }
        return groups.any { group ->
            group.all { it in names }
        }
    }
    var loginWebViewRef by remember {
        mutableStateOf<WebView?>(null)
    }
    fun exportCookiesAndClose(profileJson: String) {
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
        onClose(cookieHeader, effectiveUa, profileJson)
    }
    fun closeWithCookies() {
        if (tvClosed) return
        tvClosed = true
        // 434 关页前观察账号页资料（昵称/头像/VIP）：
        // 用户主动打开的官方账号/会员页DOM只读观察，
        // 不打接口不探活；提取不到/超时照常关页核验，
        // 资料经onClose第三参交数据层reportSession
        var finished = false
        fun finish(profileJson: String) {
            if (finished) return
            finished = true
            if (cookieHosts.isEmpty()) {
                onClose("", effectiveUa, profileJson)
                return
            }
            exportCookiesAndClose(profileJson)
        }
        val wv = loginWebViewRef
        if (wv == null) {
            finish("")
            return
        }
        android.os.Handler(
            android.os.Looper.getMainLooper(),
        ).postDelayed({ finish("") }, 1500L)
        wv.evaluateJavascript(
            ACCOUNT_PROFILE_JS,
        ) { result ->
            val json = result?.trim()?.trim('"')
                ?.replace("\\\"", "\"").orEmpty()
            finish(
                if (json.startsWith("{")) json else "",
            )
        }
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
    var autoRetryCount by remember { mutableIntStateOf(0) }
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
        // 1.0.7：源给 requiredCookieGroups 时，页面文案/
        // 单个 cookie 都不算成功，任一整组关键 cookie
        // 齐全（值非空）才放行关页核验；无组走旧口径
        fun cookieGroupSatisfied(
            cookies: Map<String, String>,
        ): Boolean {
            val groups = qrHints?.requiredCookieGroups
                .orEmpty()
            if (groups.isEmpty()) return true
            return groups.any { group ->
                group.isNotEmpty() && group.all { name ->
                    (cookies[name]?.length ?: 0) >= 4
                }
            }
        }
        fun onLoggedInSignal(source: String) {
            if (tvClosed) return
            if (!cookieGroupSatisfied(cookieMap())) {
                // 轮询会反复命中同一文案，日记只记一次
                if (tvQrHintLogged != "group-wait") {
                    tvQrHintLogged = "group-wait"
                    DiaryStore.add(
                        "登录页TV成功信号未达整组cookie" +
                            "证据（$source），继续等待不关页",
                    )
                }
                return
            }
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
            // 1.0.9 waitForTriggerMs=30000 时揭开兜底
            // 不早于源等入口窗口（旧 25s 会在脚本还在
            // 等 SPA 渲染时就把网页弹出来）
            val revealSec = maxOf(
                25,
                ((qrHints?.waitForTriggerMs ?: 0L) + 999L)
                    .div(1000L).toInt(),
            )
            if (tvQrBitmap == null && !tvQrRevealed &&
                !tvQrAutoRevealed && tvQrWaitSec >= revealSec &&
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
                    TV_QR_ENLARGE_JS, null,
                )
            }
            // 会话 cookie 信号：只在已扫码后认，防误报。
            // 1.0.7 有整组要求时只认整组齐全且组内至少
            // 一个是扫码后新出现（基线外），单个关键/
            // 设备 cookie 出现不关页
            if (tvScannedSeen && tvCookieBaseline != null &&
                qrHints?.requiredCookieGroups
                    ?.isNotEmpty() == true
            ) {
                val cookiesNow = cookieMap()
                val groupFresh = qrHints
                    .requiredCookieGroups.any { group ->
                        group.all { name ->
                            (cookiesNow[name]?.length ?: 0) >= 4
                        } && group.any { name ->
                            name !in tvCookieBaseline!!
                        }
                    }
                if (groupFresh) {
                    onLoggedInSignal("整组cookie齐全")
                    break
                }
            } else if (tvScannedSeen &&
                tvCookieBaseline != null
            ) {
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
                // 1.0.9 diagnostics：状态变化才记（防刷屏），
                // 只记 host+path/innerWidth/UA 类型，不记
                // query/cookie。查不出码卡在 UA 重定向移动
                // 页、视口没到 1280、还是触发器没找到
                val diagUa = obj.optString("userAgent")
                val diag = "trigger=" +
                    obj.optBoolean("triggerFound") +
                    " dialog=" + obj.optBoolean("dialogFound") +
                    " qr=" + obj.optBoolean("qrFound") +
                    " innerWidth=" + obj.optInt("innerWidth") +
                    " ua=" + if (
                        diagUa.contains("Windows NT") ||
                        diagUa.contains("Macintosh")
                    ) {
                        "desktop"
                    } else {
                        "mobile/other"
                    } +
                    " url=" + obj.optString("finalUrl")
                if (diag != tvDiagLogged &&
                    (obj.optBoolean("triggerFound") ||
                        obj.optBoolean("dialogFound") ||
                        obj.optBoolean("qrFound") ||
                        tvQrWaitSec >= 10)
                ) {
                    tvDiagLogged = diag
                    DiaryStore.add("登录页TV诊断：$diag")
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
    // 390 手机爱优腾扫码：轮询点登录/切扫码（同 TV 轮询
    // JS，只观察 DOM 不探活）+ 呈现脚本放大居中二维码、
    // 藏广告浮层；检测到已登录自动关页走核验，不让用户
    // 在桌面整页里双指缩放找二维码。45 秒上限防耗电。
    LaunchedEffect(isTv, effectiveUrl, qrHints) {
        if (isTv || qrHints == null) return@LaunchedEffect
        var loggedHint = ""
        var loggedSeen = 0
        repeat(38) {
            kotlinx.coroutines.delay(1200L)
            if (tvClosed) return@LaunchedEffect
            val webView = loginWebViewRef ?: return@repeat
            webView.evaluateJavascript(phoneQrPresentJs) { result ->
                val state = result.orEmpty().trim('"')
                if (state.startsWith("qr") && state != loggedHint) {
                    loggedHint = state
                    DiaryStore.add("登录页手机二维码已放大居中：$state")
                }
            }
            webView.evaluateJavascript(phoneQrPollJs) { result ->
                if (tvClosed) return@evaluateJavascript
                val raw = runCatching {
                    org.json.JSONTokener(result ?: "null")
                        .nextValue() as? String
                }.getOrNull() ?: return@evaluateJavascript
                val obj = runCatching {
                    org.json.JSONObject(raw)
                }.getOrNull() ?: return@evaluateJavascript
                if (obj.optString("state") == "loggedin") {
                    // 390 整组 cookie 证据齐全才关页；页面
                    // 标记连续 3 轮（cookie 域导出不到时）
                    // 也关页交数据层终局核验，不假报成功
                    loggedSeen++
                    if (cookieEvidenceOk() ||
                        loggedSeen >= 3
                    ) {
                        DiaryStore.add(
                            "登录页手机检测到已登录，关页核验",
                        )
                        closeWithCookies()
                    }
                } else {
                    loggedSeen = 0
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
                        } else if (qrHints != null) {
                            "扫码登录：二维码会自动放大居中，" +
                                "扫完成功会自动核验"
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
                    // 390 爱优腾扫码页静态资源走默认缓存
                    // 提速（票据页仍 NO_CACHE 防错误页顶回）
                    settings.cacheMode = if (qrHints != null) {
                        WebSettings.LOAD_DEFAULT
                    } else {
                        WebSettings.LOAD_NO_CACHE
                    }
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
                    // 源 qrHints.viewport.width（腾讯/爱奇艺
                    // 1280）：旧版解析了 viewportWidth 却从不
                    // 使用，TV 窄布局视口下爱奇艺按移动/窄屏
                    // 排版、扫码 tab 可被藏（移动+深色
                    // hideQrTab）。源明确给桌面宽时开 wide
                    // viewport+overview 按该宽排版再整页适配
                    // 屏宽，二维码 DOM 提取不受缩放影响
                    settings.useWideViewPort =
                        qrViewportWidth >= 800 ||
                        !desktopModalPage
                    // 332 桌面页不用 overview 整页缩(与官方
                    // fixed 模态打架、顶部被裁):同 iOS
                    // WKWebView 默认排版+双指缩放+页面滚动；
                    // 340 模态比视口高时靠注入 JS 顶部对齐+
                    // 限高滚动救回被裁的手机号行。移动登录
                    // 页同样不 overview、不缩放，防输入框错位。
                    settings.loadWithOverviewMode =
                        qrViewportWidth >= 800
                    settings.setSupportZoom(desktopLoginPage)
                    settings.builtInZoomControls = desktopLoginPage
                    settings.displayZoomControls = false
                    settings.textZoom = 100
                    // 347 初始缩放钉100:双指缩放残留会让
                    // 视口翻倍(日记720x1376),模态定位全错
                    if (desktopModalPage &&
                        qrViewportWidth < 800
                    ) setInitialScale(100)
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
                    // TV 通用扫码放大（sso/爱优腾等非桌面模态
                    // 登录页）：近方形 canvas/img 二维码放大到
                    // 280px 大屏可扫；找不到不硬改页面结构。
                    fun injectTvQrFix(target: WebView) {
                        if (!isTv) return
                        if (loginWebViewRef !== target) return
                        val script = TV_QR_ENLARGE_JS
                        runCatching {
                            target.evaluateJavascript(script) { result ->
                                DiaryStore.add(
                                    "登录页TV二维码放大：" +
                                        result.orEmpty().trim('"'),
                                )
                            }
                        }
                    }
                    // 1.0.9 源 injectScript 透传注入：脚本
                    // 自带重试点官方入口/tab，宿主只负责在
                    // 页面加载后送进去。页内守卫防延迟重注入
                    // 叠出多条定时器；新导航守卫随文档重置。
                    // 已登录 autoOpenQr=false 不注入（不重复
                    // 登录不探活）；脚本已清洗禁网络 API
                    var qrScriptLogged = false
                    fun injectQrHintsScript(target: WebView) {
                        if (qrInjectScript.isEmpty() ||
                            !qrAutoOpen
                        ) {
                            return
                        }
                        if (loginWebViewRef !== target) return
                        val script = "(function(){try{" +
                            "if(window.__lvguoQrInjected)" +
                            "return 'dup';" +
                            "window.__lvguoQrInjected=1;" +
                            qrInjectScript +
                            ";return 'injected';" +
                            "}catch(e){return 'err';}})()"
                        runCatching {
                            target.evaluateJavascript(script) {
                                result ->
                                if (!qrScriptLogged) {
                                    qrScriptLogged = true
                                    DiaryStore.add(
                                        "登录页qrHints注入脚本：" +
                                            result.orEmpty()
                                                .trim('"'),
                                    )
                                }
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
                            var lvguoQrHints=${if (qrHints != null) 1 else 0};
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
                            // qrHints 页点击归轮询 JS 独占：
                            // 两处同点登录钮会把爱奇艺弹窗
                            // toggle 关掉（开弹窗后 dlg 判
                            // 不到时尤其）
                            if(loginInputs.length===0&&dlg===0&&!lvguoQrHints){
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

                        override fun shouldInterceptRequest(
                            view: WebView?,
                            request: WebResourceRequest?,
                        ): WebResourceResponse? {
                            // 390 登录页拦广告/统计域名提速，
                            // 主框架与登录链路域名不在清单内
                            if (request == null ||
                                request.isForMainFrame
                            ) {
                                return null
                            }
                            val host = request.url?.host
                                ?.lowercase() ?: return null
                            if (!isWebAdHost(host)) return null
                            return WebResourceResponse(
                                "text/plain", "utf-8",
                                java.io.ByteArrayInputStream(
                                    ByteArray(0),
                                ),
                            ).apply {
                                setStatusCodeAndReasonPhrase(
                                    204, "No Content",
                                )
                            }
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
                            // 390 手机扫码页一开始就注入呈现
                            // 脚本藏浮层/钉卡片，不等全页加载
                            if (!isTv && qrHints != null &&
                                view != null &&
                                loginWebViewRef === view
                            ) {
                                view.evaluateJavascript(
                                    phoneQrPresentJs, null,
                                )
                            }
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
                            if (!isTv && qrHints != null &&
                                view != null
                            ) {
                                view.evaluateJavascript(
                                    phoneQrPresentJs, null,
                                )
                                view.postDelayed(
                                    {
                                        if (loginWebViewRef ===
                                            view
                                        ) {
                                            view.evaluateJavascript(
                                                phoneQrPresentJs,
                                                null,
                                            )
                                        }
                                    },
                                    1500L,
                                )
                            }
                            // 1.0.9 injectScript：加载完成
                            // 注入（SPA 空壳 finished 早，
                            // 脚本内 500ms 重试至 30s 等
                            // 顶栏渲染）；延迟两发兜底文档
                            // 被换，页内守卫防重复定时器
                            if (view != null) {
                                injectQrHintsScript(view)
                                view.postDelayed(
                                    {
                                        injectQrHintsScript(view)
                                    },
                                    1500L,
                                )
                                view.postDelayed(
                                    {
                                        injectQrHintsScript(view)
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
                        qrViewportWidth >= 800 ||
                        !desktopModalPage
                    view.settings.loadWithOverviewMode =
                        qrViewportWidth >= 800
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
            if (isTv) {
                Spacer(Modifier.height(16.dp))
                GlassCard(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 16.dp),
                ) {
                    TvSelfTestCard()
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
 * 网页播放屏（爱优腾）：绿果内全屏 WebView 打开官方播放页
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
 * 方向键走顶栏焦点。真机未验：各站 DOM 不同，JS 为 hints+
 * 通用 best-effort，失败仍可手动点页面播放/全屏。
 */
@Composable
fun WebPlaybackScreen(
    title: String,
    platform: String,
    url: String,
    // 440 适配器键：三新源 moduleId 直认，旧
    // triple 按 platform 选本家（迁移期 shim）
    moduleId: String = "",
    hints: com.lvguo.video.module.WebNativeHints? = null,
    fallbackUrl: String = "",
    route: String = "",
    borderless: Boolean = false,
    onClose: () -> Unit,
    onOpenOfficialApp: () -> Unit,
    onSessionRefreshed: () -> Unit = {},
    currentEpisode: Int = -1,
    episodes: List<UiChapter> = emptyList(),
    resumeSec: Int = 0,
    // 434 源1.2.0播放契约：referer原样/桌面UA/1280视口
    referer: String = "",
    userAgent: String = "",
    viewportWidth: Int = 0,
    onSelectEpisode: (Int) -> Unit = {},
    onStreamCaptured: (
        String, Map<String, String>, Long, Long, String,
    ) -> Unit = { _, _, _, _, _ -> },
) {
    // TV 遥控口径：初始焦点给顶栏「关闭」；顶栏可见时方向键
    // 在顶栏按钮间移动、确认=点击；顶栏隐藏（4 秒无操作自动
    // 隐藏或 MENU/INFO 关）后焦点归根节点吃播放键。WebView
    // 本身不抢初始焦点（桌面页无 TV 焦点设计）。
    val isTv = LocalIsTv.current
    var topBarVisible by remember { mutableStateOf(true) }
    val rootFocus = remember { FocusRequester() }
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
    // 390 网页播放耗时日记：定位腾讯加载慢卡在哪一段
    var loadStartMs by remember {
        mutableStateOf(System.currentTimeMillis())
    }
    var playingLogged by remember { mutableStateOf(false) }
    // 431 嵌入播放页先保证能播：embed/lite 是主路线
    // 直接开（TV 1.0.38 实证出画面），不再对调原页；
    // 原页只作失败/超时兜底切一次。embed 铺满藏边框
    var currentUrl by remember(url) {
        mutableStateOf(url)
    }
    var fellBack by remember(url) {
        mutableStateOf(false)
    }
    // 433 正片曾真正playing（按集记，不随回退清）：
    // 已播过正片后绝不因广告计时/超时回退原页重开，
    // 回退只限正片从未开始（#481广告循环根因）
    var everPlayed by remember(url) {
        mutableStateOf(false)
    }
    // 419 embed 路线放贴片广告信号：分享播放器不认
    // VIP 免广告时切原播放页（主站会话/VIP 生效处）
    // 433 状态随currentUrl重置：回退原页/切集后旧
    // 广告/进度/选集/续播状态不串到新页面
    var adSeen by remember(currentUrl) {
        mutableStateOf(false)
    }
    val capturedStreams = remember(url) { java.util.Collections.synchronizedMap(mutableMapOf<String, Long>()) }
    // TV 原生底栏：进度/播停/快进退/画质/选集/全屏，
    // 官方控件遥控够不着，宿主补齐正常播放控件
    var posSec by remember(currentUrl) {
        mutableIntStateOf(0)
    }
    var durSec by remember(currentUrl) {
        mutableIntStateOf(0)
    }
    // 432 影院模式自绘控件状态
    var paused by remember(currentUrl) {
        mutableStateOf(false)
    }
    var rateIdx by remember { mutableIntStateOf(1) }
    var showEpisodes by remember(currentUrl) {
        mutableStateOf(false)
    }
    var seekDrag by remember(currentUrl) {
        mutableStateOf<Float?>(null)
    }
    var resumeApplied by remember(currentUrl) {
        mutableStateOf(false)
    }
    // 433 影院栏交互序号：点控件重置4秒自动隐藏计时
    var topBarNonce by remember { mutableIntStateOf(0) }
    // 440 本家适配器：origin/cookie名/广告容器
    // 选择器/截流 profile 全读它，不再三家并集
    val adapter = remember(moduleId, platform, url) {
        WebPlatformAdapter.forModule(
            moduleId,
            WebPlatformAdapter.platformOf(
                platform,
                runCatching {
                    Uri.parse(url).host.orEmpty()
                }.getOrNull().orEmpty(),
            ),
        )
    }
    val effectiveBorderless =
        borderless || hints?.borderless == true ||
            route == "embed" || hints?.route == "embed"
    // 438 对齐 TV 1.0.38：embed/lite 按屏宽排版
    // （device-width），不吃源 1280 视口整页缩放；
    // 1280 只留原页 route=page
    // 439 回退原页按原页口径：hideChrome+1280视口
    // （源给>=800用源值，没给默认1280桌面排版）
    val effectiveViewportWidth = when {
        fellBack ->
            if (viewportWidth >= 800) viewportWidth else 1280
        route in setOf("embed", "lite") ||
            hints?.route in setOf("embed", "lite") -> 0
        else -> viewportWidth
    }
    var customView by remember {
        mutableStateOf<android.view.View?>(null)
    }
    var customCallback by remember {
        mutableStateOf<WebChromeClient.CustomViewCallback?>(null)
    }
    // hints 经 org.json 编码嵌入 JS（防选择器注入）；重注入脚本
    // 优先调已装 JS 的 kick(true) 复位重试，不整页重载
    val injectJs = remember(
        hints, effectiveBorderless, fellBack,
        effectiveViewportWidth, adapter,
    ) {
        webStreamHookJs(adapter) + "\n;" +
            buildWebNativeInjectJs(
            when {
                // 433 回退原页优先藏边框：此前
                // effectiveBorderless分支先命中，
                // fellBack藏边框分支永远走不到，
                // 原页导航/推荐残留（#481）
                fellBack && hints != null ->
                    hints.copy(hideChrome = true)
                effectiveBorderless && hints != null ->
                    hints.copy(
                        hideSelectors = emptyList(),
                        hideChrome = false,
                    )
                else -> hints
            },
            effectiveViewportWidth, adapter,
        ) + "\n;" + (hints?.injectScript ?: "")
    }
    val reinjectJs = remember(injectJs, hints) {
        // 428 重注入复活源脚本：清一次性守卫再执行
        // injectScript，SPA 换 video/轮询过期可恢复
        "if(window.__lvguoKick){window.__lvguoKick(true);" +
            "window.__triplePlayInject=0;" +
            (hints?.injectScript ?: "") +
            "}else{" + injectJs + "}"
    }
    // JS bridge 事件汇：bridge 只弱引用 sink，销毁时移除接口防泄漏
    androidx.compose.runtime.DisposableEffect(Unit) {
        onDispose {
            // 退出播放页落盘刷新后的 cookie 并同步最新
            runCatching { CookieManager.getInstance().flush() }
            onSessionRefreshed()
        }
    }
    // 433 影院续播：playing与进度回报两路都触发
    // （首播时durSec常还没回报，只靠playing会漏跳）
    fun tryResume() {
        if (!resumeApplied && resumeSec > 10 &&
            durSec > resumeSec + 10
        ) {
            resumeApplied = true
            webViewRef?.evaluateJavascript(
                webSeekToJs(resumeSec), null,
            )
            DiaryStore.add(
                "影院续播 平台=" + platform +
                    " 跳到=" + resumeSec + "秒",
            )
        }
    }
    // 433 正片成立统一落态：遮罩撤（playing）、
    // 影院栏显示（首播/广告转正片亮4秒）、续播触发。
    // JS playing/正片诊断/长时长进度三路都走这里，
    // 任一路到都不再影院0行（#481）
    fun markPlaying() {
        val first = !everPlayed
        val wasAd = adSeen
        everPlayed = true
        playing = true
        paused = false
        stalled = false
        adSeen = false
        if (first || wasAd) {
            // 播放成立即官方已认会话：flush+同步最新
            onSessionRefreshed()
            topBarVisible = true
            topBarNonce++
        }
        tryResume()
        if (!playingLogged) {
            playingLogged = true
            DiaryStore.add(
                "网页播放已开始：平台=" + platform +
                    " route=" +
                    route.ifEmpty { hints?.route ?: "" } +
                    " 耗时=" +
                    (System.currentTimeMillis() -
                        loadStartMs) + "ms",
            )
        }
    }
    val eventSink = remember { WebPlaybackEventSink() }
    eventSink.handler = handler@{ kind ->
        // 进度回报（底栏进度条/时间/播停态）
        if (kind.startsWith("time:")) {
            val parts = kind.split(":")
            posSec = parts.getOrNull(1)?.toIntOrNull() ?: posSec
            durSec = parts.getOrNull(2)?.toIntOrNull() ?: durSec
            paused = parts.getOrNull(3) == "1"
            // 433 长时长（>5分钟）进度=正片强证据：
            // JS playing漏报时宿主据此落正片态，
            // 广告短时长不冒充；暂停的正片也算已播
            if (durSec > 100) { // 437 209秒短正片也认正片
                if (!paused && !playing) {
                    markPlaying()
                } else {
                    everPlayed = true
                    adSeen = false
                    if (playing) tryResume()
                }
            }
        }
        if (kind.startsWith("stream:")) {
            // 421 JS hook 从 API JSON 抽出的主流/内嵌清单
            runCatching {
                val obj = org.json.JSONObject(
                    kind.removePrefix("stream:"),
                )
                val streamUrl = obj.optString("url")
                val playlist = obj.optString("playlist")
                // 421 桥 stream 白名单：来源页须三家域，
                // 流地址 https 且非广告域，清单限长，
                // 防任意 frame 伪造 stream 事件灌假流
                val baseHost = runCatching {
                    Uri.parse(obj.optString("base")).host
                        ?.lowercase()
                }.getOrNull().orEmpty()
                // 440 来源校验只认本家根域；Generic
                // 只认当前页同 host（hints/hosts 口径）
                val baseOk = if (
                    adapter.rootDomain.isNotEmpty()
                ) {
                    adapter.ownsHost(baseHost)
                } else {
                    baseHost.isNotEmpty() && baseHost ==
                        runCatching {
                            Uri.parse(currentUrl).host
                                ?.lowercase()
                        }.getOrNull().orEmpty()
                }
                val urlOk = streamUrl.isEmpty() ||
                    (streamUrl.startsWith("https://") &&
                        streamUrl.length < 4096 &&
                        !isWebAdHost(
                            runCatching {
                                Uri.parse(streamUrl).host
                                    ?.lowercase()
                            }.getOrNull().orEmpty(),
                        ))
                if (baseOk && urlOk &&
                    playlist.length <= 700_000 &&
                    (streamUrl.isNotEmpty() ||
                        playlist.contains("#EXTM3U"))
                ) {
                    DiaryStore.add(
                        "截流JS抽主流 平台=" + platform +
                            " 清单文本=" +
                            if (playlist.isEmpty()) "无" else "有",
                    )
                    onStreamCaptured(
                        streamUrl,
                        mapOf("Referer" to currentUrl),
                        posSec * 1000L, durSec * 1000L,
                        playlist,
                    )
                }
            }
            return@handler
        }
        when (kind) {
            // playing 只认真实 playing 事件：卡死兜底据此判定
            "playing" -> markPlaying()
            // 390 点画面唤回顶栏（关闭/刷新/官方App）
            "tap" -> {
                topBarVisible = true
                topBarNonce++
            }
            // 409 广告/画面诊断进日记（定位黑屏广告声）
            else -> if (kind.startsWith("diag:")) {
                DiaryStore.add(
                    "网页播放诊断 平台=" + platform + " " +
                        kind.removePrefix("diag:"),
                )
                // 433 广告判定强弱证据：dur>300是正片
                // 误判广告，绝不遮罩/静音/回退；正片
                // 已稳定后只有强证据（可跳过+短时长
                // 1..180秒）才认广告遮罩，弱证据
                // （残留广告容器/无跳过）不打断正片
                val diagDur = Regex("dur=(\\d+)")
                    .find(kind)?.groupValues?.get(1)
                    ?.toIntOrNull() ?: 0
                val strongAd = kind.contains("skip=有") &&
                    diagDur in 1..180
                when {
                    kind.contains("正片playing") ->
                        markPlaying()
                    kind.contains("广告结束") -> {
                        adSeen = false
                        if (durSec > 100 && !paused) {
                            markPlaying()
                        }
                    }
                    kind.contains("贴片广告中") ||
                        kind.contains("广告playing") -> {
                        when {
                            diagDur > 100 -> markPlaying()
                            everPlayed && !strongAd -> {
                                // 弱证据不打断已播正片
                            }
                            else -> {
                                adSeen = true
                                if (everPlayed) {
                                    // 强证据中插广告：
                                    // 遮罩盖住等正片回来
                                    playing = false
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    fun webVideoJs(script: String) {
        webViewRef?.evaluateJavascript(script, null)
    }
    fun resetForLoad() {
        loadError = ""
        loadProgress = 0
        playing = false
        stalled = false
        autoReinjected = false
        lastStartedUrl = ""
        loadStartMs = System.currentTimeMillis()
        playingLogged = false
        // 421 回退/重载清截流去重集：原页主流与 embed
        // 同 path 时不被旧集吞掉永不进原生播放器
        capturedStreams.clear()
    }
    var lastReloadAt by remember { mutableStateOf(0L) }
    // 434 顶层加载embed不套iframe + referer原样：
    // WebView直接loadUrl主url（第三方cookie不被拦），
    // Referer头原样带源给的originalPageUrl；
    // 回退原页时referer即自身不重复带
    fun loadTopLevel(target: String) {
        val wv = webViewRef ?: return
        if (referer.isNotEmpty() && referer != target) {
            wv.loadUrl(
                target, mapOf("Referer" to referer),
            )
        } else {
            wv.loadUrl(target)
        }
    }
    fun reloadPage() {
        // 防风控：刷新 3 秒冷却，连按不刷官方页
        val now = System.currentTimeMillis()
        if (now - lastReloadAt < 3000L) return
        lastReloadAt = now
        resetForLoad()
        stallNonce++
        if (renderGone) {
            // 渲染进程已退出：销毁旧 WebView、epoch 变化重建
            renderGone = false
            runCatching { webViewRef?.destroy() }
            webViewRef = null
            webViewEpoch++
        } else {
            loadTopLevel(currentUrl)
        }
    }
    /** 主路线切原页：只切一次，成功返回 true。
     *  433 正片已playing后绝不回退重开（广告计时/
     *  超时/加载错误都不切），回退只限从未开始。 */
    fun switchToFallback(reason: String): Boolean {
        if (everPlayed || fellBack ||
            fallbackUrl.isEmpty() ||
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
        // 439 回退原页必须重建 WebView：旧 factory 闭包
        // 冻住 embed 版 injectJs（hideChrome=false/视口0）
        // 与 wide-viewport 设置，同 WebView loadUrl 原页
        // 注入的仍是 embed 口径→原页边框残留/黑屏。
        // epoch++ 重跑 factory：fellBack=true 的
        // hideChrome 注入+1280 视口+原页 URL 全生效
        renderGone = false
        runCatching { webViewRef?.destroy() }
        webViewRef = null
        webViewEpoch++
        return true
    }
    fun reinject() {
        stalled = false
        // 439 手动重注入清自动标记：看门狗重启后仍可
        // 再自动重注入一次，不被旧标记永久挡住
        autoReinjected = false
        stallNonce++
        webVideoJs(reinjectJs)
    }
    // 434 播放诊断+trial回退只一次：8秒/18秒读源
    // __triplePlayDiag进日记；trial=true且非广告期
    // （adPlaying=false，源1.2.0广告期不判trial）
    // 且正片从未playing时回退原页一次（fellBack+
    // everPlayed双守卫，绝不循环回退/打断正片），
    // 只观察页面诊断不探活
    androidx.compose.runtime.LaunchedEffect(currentUrl) {
        for (waitMs in listOf(8_000L, 10_000L)) {
            kotlinx.coroutines.delay(waitMs)
            if (everPlayed || fellBack) break
            webViewRef?.evaluateJavascript(
                "JSON.stringify(" +
                    "window.__triplePlayDiag||null)",
            ) { result ->
                val diag = result?.trim()?.trim('"')
                    ?.replace("\\\"", "\"").orEmpty()
                if (diag.isNotEmpty() && diag != "null") {
                    DiaryStore.add(
                        "网页播放出画面诊断 平台=" +
                            platform + " " +
                            diag.take(300),
                    )
                    val obj = runCatching {
                        org.json.JSONObject(diag)
                    }.getOrNull()
                    val trial = obj?.optBoolean(
                        "trial",
                    ) == true
                    val adPlaying = obj?.optBoolean(
                        "adPlaying",
                    ) == true
                    if (trial && !adPlaying &&
                        !everPlayed && !fellBack &&
                        route in setOf("embed", "lite")
                    ) {
                        DiaryStore.add(
                            "网页播放trial回退原页一次" +
                                " 平台=" + platform +
                                " route=" + route,
                        )
                        switchToFallback("试看")
                    }
                }
            }
        }
    }
    // 438 对齐 TV 1.0.38 成功路线：删 431 的
    // 「广告等满45秒再回退原页」。#492 实证 dur=71
    // 贴片熬不过45秒，回退 reload 原页又发一轮
    // 15/34秒广告，94秒才正片。TV 版没有广告计时
    // 回退，只有下方 9 秒未播卡死兜底切原页一次
    // （广告期不豁免），原页认 VIP 出正片。
    // 正片已播后 switchToFallback 仍被 everPlayed
    // 守卫，绝不打断正片重开。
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
    // 390 顶栏自动隐藏（手机+TV）：播放画面只剩视频，
    // 点画面或点顶部条唤回；TV 隐藏后焦点归根节点吃播放键
    LaunchedEffect(
        isTv, topBarVisible, customView, stalled,
        showEpisodes, seekDrag, topBarNonce,
    ) {
        // 433 选集面板打开/拖进度中不自动隐藏打断；
        // 点控件经topBarNonce重置计时
        if (topBarVisible && customView == null &&
            !showEpisodes && seekDrag == null
        ) {
            kotlinx.coroutines.delay(4000L)
            if (!showEpisodes && seekDrag == null) {
                topBarVisible = false
            }
        }
        if (isTv && !topBarVisible && !stalled &&
            customView == null
        ) {
            runCatching { rootFocus.requestFocus() }
        }
    }
    // 390 预热：只做 DNS 解析预热主路线与 hints origin
    // （不发 HTTP、不带 cookie、不探活，防封口径不变），
    // WebView 真加载时省一截解析等待
    LaunchedEffect(url, hints) {
        val hosts = buildSet {
            runCatching { Uri.parse(url).host }
                .getOrNull()?.let { add(it) }
            runCatching { Uri.parse(fallbackUrl).host }
                .getOrNull()?.let { add(it) }
            hints?.preconnectOrigins.orEmpty().forEach { origin ->
                runCatching { Uri.parse(origin).host }
                    .getOrNull()?.let { add(it) }
            }
            hints?.preconnectOrigins.orEmpty().forEach { origin ->
                runCatching { Uri.parse(origin).host }
                    .getOrNull()?.let { add(it) }
            }
        }
        if (hosts.isNotEmpty()) {
            Thread {
                hosts.forEach { host ->
                    runCatching {
                        java.net.InetAddress
                            .getAllByName(host)
                    }
                }
            }.apply { isDaemon = true }.start()
        }
    }
    // 390 卡死快速兜底（真机腾讯卡 70% 黑屏长等）：
    // 无边框主路线 9 秒未 playing 直接切原页 fallback，
    // 不等 25 秒；原页 16 秒未播出可重试小条+自动重注入
    // 一次。进度卡在高位（>=50）同样按超时处理。
    LaunchedEffect(stallNonce, webViewEpoch) {
        val startedAt = System.currentTimeMillis()
        var lastProgress = -1
        var progressStuckSince = startedAt
        while (true) {
            kotlinx.coroutines.delay(1000L)
            if (playing || renderGone) return@LaunchedEffect
            val now = System.currentTimeMillis()
            if (loadProgress != lastProgress) {
                lastProgress = loadProgress
                progressStuckSince = now
            }
            val elapsed = now - startedAt
            val progressStuck = loadProgress >= 50 &&
                now - progressStuckSince >= 6000L
            // 438 对齐 TV 1.0.38：主路线 9 秒未播
            // （playing 只认正片，广告期不豁免）即切
            // 原页一次。431 的 embed 20 秒+广告豁免+
            // 45 秒广告回退把一轮贴片拖成两轮（#492）
            val stallLimit = 9_000L
            if (!fellBack && !everPlayed &&
                fallbackUrl.isNotEmpty() &&
                (elapsed >= stallLimit || progressStuck)
            ) {
                DiaryStore.add(
                    "网页播放主路线未播：平台=" + platform +
                        " 进度=" + loadProgress +
                        "% 耗时=" + elapsed + "ms，切 fallback",
                )
                if (switchToFallback("超时")) {
                    return@LaunchedEffect
                }
            }
            // 439 stalled 广告豁免：广告期不判卡死不撤
            // 遮罩逻辑/不出重试小条，等正片；60 秒仍
            // 广告未转正片才判卡死给重试入口防永久黑
            if (elapsed >= 16000L &&
                !(adSeen && elapsed < 60_000L)
            ) {
                stalled = true
                if (!autoReinjected) {
                    autoReinjected = true
                    webViewRef?.evaluateJavascript(
                        reinjectJs, null,
                    )
                }
                return@LaunchedEffect
            }
        }
    }
    val showTopBar = topBarVisible && customView == null
    Column(
        Modifier.fillMaxSize()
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
                                        // 下键唤出顶/底栏控件
                                        // （音量走系统音量键）
                                        topBarVisible = true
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
                    onClick = { reloadPage() },
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) { Text("重新加载") }
            }
        }
        Box(Modifier.fillMaxSize()) {
            androidx.compose.runtime.key(webViewEpoch) {
                AndroidView(
                    factory = { ctx ->
                        WebView(ctx).apply {
                            webViewRef = this
                            keepScreenOn = true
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
                            // 434 契约1280视口：源给桌面宽
                            // 开wide+overview按1280排版
                            // 整页适配屏宽（桌面UA同口径）
                            settings.useWideViewPort =
                                effectiveViewportWidth >= 800
                            settings.loadWithOverviewMode =
                                effectiveViewportWidth >= 800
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
                            settings.offscreenPreRaster = false
                            setBackgroundColor(
                                android.graphics.Color.BLACK,
                            )
                            // 434 桌面UA原样用源契约给的
                            // （与登录同串，会话/设备口径
                            // 一致不因UA跳变被风控）；源
                            // 没给才宿主桌面UA兜底
                            settings.userAgentString =
                                userAgent.ifEmpty {
                                    "Mozilla/5.0 " +
                                        "(Windows NT 10.0; " +
                                        "Win64; x64) " +
                                        "AppleWebKit/537.36 " +
                                        "(KHTML, like Gecko) " +
                                        "Chrome/120.0.0.0 " +
                                        "Safari/537.36"
                                }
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
                                        // TV 慢修：注入脚本几十 KB，
                                        // 旧版进度每涨 15 就整段
                                        // 重解析一遍，低端 TV 主
                                        // 线程被占、首帧更慢。只在
                                        // DOM 初成与近完成各注一次，
                                        // 页内 observer/poll 补刀。
                                        if (!playing &&
                                            ((lastProgressInject < 5 &&
                                                newProgress >= 5) ||
                                                (lastProgressInject < 70 &&
                                                    newProgress >= 70))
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
                                        // 409 手动全屏 custom view
                                        // 必须 MATCH_PARENT，否则
                                        // 尺寸 0 只剩声音没画面
                                        view?.layoutParams =
                                            android.widget.FrameLayout
                                                .LayoutParams(
                                                    android.view.ViewGroup
                                                        .LayoutParams
                                                        .MATCH_PARENT,
                                                    android.view.ViewGroup
                                                        .LayoutParams
                                                        .MATCH_PARENT,
                                                )
                                        view?.setBackgroundColor(
                                            android.graphics.Color.BLACK,
                                        )
                                        customView = view
                                        customCallback = callback
                                        DiaryStore.add(
                                            "网页播放进入手动全屏" +
                                                " customView",
                                        )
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
                                                    // 或爱优腾域弹窗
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
                                                            adapter,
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
                                        // 提速；主框架与爱优腾
                                        // CDN 不在清单内不拦
                                        if (request == null ||
                                            request.isForMainFrame
                                        ) {
                                            return null
                                        }
                                        val host = request.url
                                            ?.host?.lowercase()
                                            ?: return null
                                        // 截流进原生播放器：官方页
                                        // 请求的 m3u8/mpd/mp4 主流
                                        // 上报宿主（广告域名/路径
                                        // 排除，时长在宿主侧再验
                                        // 滤贴片/分片）。420 按
                                        // path 扩展名判定，不认
                                        // query 里偶然出现的扩展名；
                                        // 去重用完整地址哈希，签名
                                        // query 不同的画质变体不
                                        // 被同 path 吞掉。
                                        val reqUrl = request.url
                                            .toString()
                                        val lowerUrl =
                                            reqUrl.lowercase()
                                        val lowerPath = request.url
                                            ?.path?.lowercase()
                                            .orEmpty()
                                        // 421 分类器：优酷清单
                                        // /playlist/m3u8 无点扩展
                                        // 名、腾讯/爱奇艺主流藏
                                        // API JSON（JS hook 抽），
                                        // 只看扩展名结构上截不到。
                                        // 段名 m3u8/mpd 也认清单；
                                        // API 只记日记触发定位；
                                        // .ts/.m4s 分片只计数。
                                        val segments = lowerPath
                                            .split("/")
                                        val isManifest =
                                            lowerPath.endsWith(
                                                ".m3u8",
                                            ) || lowerPath.endsWith(
                                                ".mpd",
                                            ) || "m3u8" in segments ||
                                                "mpd" in segments
                                        val isStream =
                                            (isManifest ||
                                                lowerPath.endsWith(
                                                    ".mp4",
                                                )) &&
                                                !isWebAdHost(host) &&
                                                "/ad/" !in lowerUrl &&
                                                "advert" !in lowerUrl &&
                                                "/ads/" !in lowerUrl
                                        if (!isStream &&
                                            (lowerPath.contains(
                                                "getvinfo",
                                            ) || lowerPath.contains(
                                                "dash",
                                            ) || lowerPath.contains(
                                                "ups",
                                            ) || lowerPath.contains(
                                                "playlist",
                                            )) &&
                                            capturedStreams.put(
                                                "api:" + host +
                                                    lowerPath,
                                                System.currentTimeMillis(),
                                            ) == null
                                        ) {
                                            DiaryStore.add(
                                                "截流API 主机=" +
                                                    host + " 路径=" +
                                                    lowerPath.take(80),
                                            )
                                        }
                                        // 422 去重 TTL：验流失败
                                        // 20 秒后可重报，不再一次
                                        // 瞬时失败永不进原生；完整
                                        // URL 作键防 hash 碰撞吞流
                                        val nowMs =
                                            System.currentTimeMillis()
                                        val lastSeen =
                                            capturedStreams[reqUrl]
                                        if (isStream &&
                                            (lastSeen == null ||
                                                nowMs - lastSeen >
                                                20_000L) &&
                                            capturedStreams.put(
                                                reqUrl, nowMs,
                                            ) != nowMs
                                        ) {
                                            val hdrs =
                                                (request.requestHeaders
                                                    ?: emptyMap())
                                                    .toMutableMap()
                                            hdrs.putIfAbsent(
                                                "Referer", currentUrl,
                                            )
                                            // 网页当前进度一并带
                                            // 进原生播放器续播；
                                            // 广告期短时长在宿主
                                            // 侧丢弃不污染正片点
                                            val webPosMs =
                                                posSec * 1000L
                                            val webDurMs =
                                                durSec * 1000L
                                            DiaryStore.add(
                                                "截流候选 主机=" +
                                                    host + " 类型=" +
                                                    lowerPath
                                                        .substringAfterLast(
                                                            ".",
                                                        ),
                                            )
                                            android.os.Handler(
                                                android.os.Looper
                                                    .getMainLooper(),
                                            ).post {
                                                onStreamCaptured(
                                                    reqUrl, hdrs,
                                                    webPosMs,
                                                    webDurMs, "",
                                                )
                                            }
                                        }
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
                                            // 439 onPageStarted
                                            // 不重置看门狗：
                                            // 官方页重定向/SPA
                                            // 跳转反复触发，
                                            // stallNonce++ 把
                                            // 9秒回退/16秒卡死
                                            // 永久推迟→黑屏无
                                            // 兜底。看门狗只认
                                            // 进页/回退/手动刷新
                                            playing = false
                                        }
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
                            // 410 诊断：播放页打开时该站
                            // cookie 条数（只记条数不记值），
                            // 0 条即会话没注入、必放广告
                            runCatching {
                                val c = CookieManager
                                    .getInstance()
                                    .getCookie(currentUrl)
                                // 419 关键登录 cookie 名是否
                                // 齐全（只记名不记值）：条数多
                                // 但关键名缺=会话没进播放域，
                                // VIP 不认必放广告，据此定位
                                val names = c.orEmpty()
                                    .split(";")
                                    .map {
                                        it.trim()
                                            .substringBefore("=")
                                    }.toSet()
                                // 440 关键名只查本家
                                val keyNames = adapter
                                    .cookieKeyNames
                                    .filter { it in names }
                                DiaryStore.add(
                                    "网页播放打开 平台=" +
                                        platform + " cookie条数=" +
                                        (c?.split(";")
                                            ?.count {
                                                it.contains("=")
                                            } ?: 0) +
                                        " 关键名=" +
                                        keyNames.joinToString(
                                            ",",
                                        ).ifEmpty { "无" },
                                )
                            }
                            // 421 document-start 进每
                            // frame（含跨域 iframe）装
                            // hook，赶在官方 JS 发取流
                            // 请求前；不支持则 injectJs
                            // 兜底（主 frame）
                            runCatching {
                                if (!androidx.webkit
                                        .WebViewFeature
                                        .isFeatureSupported(
                                            androidx.webkit
                                                .WebViewFeature
                                                .DOCUMENT_START_SCRIPT,
                                        )
                                ) {
                                    // TV WebView 不支持时 hook
                                    // 只能主 frame 晚注入，跨域
                                    // iframe 取流已发完截不到，
                                    // 落日记定位别猜
                                    DiaryStore.add(
                                        "截流hook不支持document-start" +
                                            " 平台=" + platform,
                                    )
                                } else {
                                    androidx.webkit
                                        .WebViewCompat
                                        .addDocumentStartJavaScript(
                                            this,
                                            webStreamHookJs(
                                                adapter,
                                            ),
                                            // 440 origin 只收窄
                                            // 本家域，不进任意
                                            // 跨域 frame；Generic
                                            // 无预置 origin 时
                                            // 只进当前页 origin
                                            adapter
                                                .documentStartOrigins
                                                .ifEmpty {
                                                    setOf(
                                                        "https://" +
                                                            (runCatching {
                                                                Uri.parse(
                                                                    currentUrl,
                                                                ).host
                                                            }.getOrNull()
                                                                ?: ""),
                                                    )
                                                },
                                        )
                                }
                            }
                            // 434 顶层加载不套iframe +
                            // referer原样（cookie已在
                            // 发布前注入，见AppState）
                            if (referer.isNotEmpty() &&
                                referer != currentUrl
                            ) {
                                loadUrl(
                                    currentUrl,
                                    mapOf(
                                        "Referer" to referer,
                                    ),
                                )
                            } else {
                                loadUrl(currentUrl)
                            }
                        }
                    },
                    modifier = Modifier.fillMaxSize(),
                )
            }
            // 423 原生加载遮罩：截流/出画面前盖住网页
            // 界面与官方加载页，只显原生标题/集数/单圈，
            // 和其他源一样；出画面（playing）才撤，卡住/
            // 出错撤下露出网页可操作
            if (!playing && !paused && !stalled && !adSeen &&
                loadError.isEmpty() && !renderGone
            ) {
                Box(
                    Modifier.fillMaxSize()
                        .background(Color.Black)
                        // 439 遮罩点击触发 play：自动播放被
                        // 拦/手势门控时点遮罩即用户手势，
                        // 主 frame 点播放钮+video.play，
                        // 跨域 iframe 由 hook 轮询 play
                        .clickable {
                            webVideoJs(reinjectJs)
                            webVideoJs(
                                "(function(){try{" +
                                    "var vs=document" +
                                    ".querySelectorAll('video');" +
                                    "for(var i=0;i<vs.length;i++)" +
                                    "{var pr=vs[i].play();" +
                                    "if(pr&&pr.catch)pr.catch" +
                                    "(function(){});}}catch(e){}})()",
                            )
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment =
                            Alignment.CenterHorizontally,
                        verticalArrangement =
                            Arrangement.spacedBy(12.dp),
                    ) {
                        Text(
                            title.ifEmpty { platform } +
                                if (currentEpisode >= 0) {
                                    " · 第${currentEpisode + 1}集"
                                } else {
                                    ""
                                },
                            color = Color.White, fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                        )
                        androidx.compose.material3
                            .CircularProgressIndicator(
                                modifier = Modifier.size(28.dp),
                                color = Color.White,
                            )
                        if (durSec > 0) {
                            Text(
                                "已播 ${posSec}秒 / 共${durSec}秒",
                                color = Color.White.copy(
                                    alpha = 0.7f,
                                ),
                                fontSize = 12.sp,
                            )
                        }
                    }
                }
            }
            // 顶栏悬浮覆盖不占画面：进页即全屏画面，
            // 不等顶栏 4 秒隐藏才铺满
            if (showTopBar) Row(
                Modifier.fillMaxWidth()
                    .align(Alignment.TopCenter)
                    .background(Color.Black.copy(alpha = 0.45f))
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
                ) { Text("关闭", color = Color.White) }
                Text(
                    title.ifEmpty { platform } +
                        if (currentEpisode >= 0) {
                            " · 第${currentEpisode + 1}集"
                        } else {
                            ""
                        },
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
                ) { Text("刷新", color = Color.White) }
                TextButton(
                    onClick = onOpenOfficialApp,
                    modifier = Modifier.tvFocusHighlight(
                        RoundedCornerShape(50),
                    ),
                ) {
                    Text("官方App", color = Color.White)
                }
            }
            // 432 影院模式底栏：藏官方控件后自绘
            // 进度拖拽/播停/快进退/倍速/选集/上下集，
            // JS 驱动 video，不等截正片地址
            if (showTopBar &&
                (playing || paused ||
                    (everPlayed && durSec > 0))
            ) {
                Column(
                    Modifier.fillMaxWidth()
                        .align(Alignment.BottomCenter)
                        .background(
                            Color.Black.copy(alpha = 0.55f),
                        )
                        .padding(horizontal = 8.dp),
                ) {
                    if (showEpisodes &&
                        episodes.isNotEmpty()
                    ) {
                        Column(
                            Modifier.fillMaxWidth()
                                .heightIn(max = 180.dp)
                                .verticalScroll(
                                    rememberScrollState(),
                                ),
                        ) {
                            episodes.withIndex().chunked(6)
                                .forEach { rowEps ->
                                    Row(
                                        Modifier.fillMaxWidth(),
                                    ) {
                                        rowEps.forEach { (idx, ep) ->
                                            TextButton(
                                                onClick = {
                                                    showEpisodes =
                                                        false
                                                    onSelectEpisode(
                                                        idx,
                                                    )
                                                },
                                                modifier =
                                                    Modifier
                                                        .weight(1f),
                                            ) {
                                                Text(
                                                    ep.episodeLabel
                                                        .ifEmpty {
                                                            "${idx + 1}"
                                                        },
                                                    color = if (
                                                        idx ==
                                                        currentEpisode
                                                    ) {
                                                        Color.Yellow
                                                    } else {
                                                        Color.White
                                                    },
                                                    fontSize = 13.sp,
                                                )
                                            }
                                        }
                                    }
                                }
                        }
                    }
                    Row(
                        verticalAlignment =
                            Alignment.CenterVertically,
                    ) {
                        Text(
                            "${posSec / 60}:" +
                                "%02d".format(posSec % 60),
                            color = Color.White,
                            fontSize = 12.sp,
                        )
                        if (!isTv) {
                            // 493 qyin 上游玻璃进度杆:deferred 拖动
                            // 预览(seekDrag 显时间),松手提交才 web seek
                            GlassSlider(
                                value = seekDrag ?: if (durSec > 0) {
                                    posSec.toFloat() / durSec
                                } else {
                                    0f
                                },
                                onValueChange = { f ->
                                    seekDrag = null
                                    if (durSec > 0) {
                                        webVideoJs(
                                            webSeekToJs(
                                                (f * durSec).toInt(),
                                            ),
                                        )
                                    }
                                },
                                deferred = true,
                                onPreview = { seekDrag = it },
                                onCancel = { seekDrag = null },
                                modifier = Modifier.weight(1f),
                                style = lvGlassStyle(
                                    reflection =
                                        GlassStyle.Reflection.CRYSTAL,
                                    onDark = true,
                                ),
                            )
                        } else Slider(
                            value = seekDrag ?: if (
                                durSec > 0
                            ) {
                                posSec.toFloat() / durSec
                            } else {
                                0f
                            },
                            onValueChange = {
                                seekDrag = it
                            },
                            onValueChangeFinished = {
                                val f = seekDrag
                                seekDrag = null
                                if (f != null &&
                                    durSec > 0
                                ) {
                                    webVideoJs(
                                        webSeekToJs(
                                            (f * durSec)
                                                .toInt(),
                                        ),
                                    )
                                }
                            },
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            "${durSec / 60}:" +
                                "%02d".format(durSec % 60),
                            color = Color.White,
                            fontSize = 12.sp,
                        )
                    }
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement =
                            Arrangement.SpaceEvenly,
                        verticalAlignment =
                            Alignment.CenterVertically,
                    ) {
                        TextButton(onClick = {
                            topBarNonce++
                            if (currentEpisode > 0) {
                                onSelectEpisode(
                                    currentEpisode - 1,
                                )
                            }
                        }) {
                            Text("上集", color = Color.White)
                        }
                        TextButton(onClick = {
                            topBarNonce++
                            webVideoJs(webSeekJs(-10))
                        }) {
                            Text("-10", color = Color.White)
                        }
                        TextButton(onClick = {
                            topBarNonce++
                            webVideoJs(WEB_TOGGLE_JS)
                        }) {
                            Text(
                                if (paused) "播放" else "暂停",
                                color = Color.White,
                            )
                        }
                        TextButton(onClick = {
                            topBarNonce++
                            webVideoJs(webSeekJs(10))
                        }) {
                            Text("+10", color = Color.White)
                        }
                        TextButton(onClick = {
                            topBarNonce++
                            if (currentEpisode >= 0 &&
                                currentEpisode + 1 <
                                episodes.size
                            ) {
                                onSelectEpisode(
                                    currentEpisode + 1,
                                )
                            }
                        }) {
                            Text("下集", color = Color.White)
                        }
                        TextButton(onClick = {
                            topBarNonce++
                            rateIdx = (rateIdx + 1) %
                                WEB_RATES.size
                            webVideoJs(
                                webRateJs(WEB_RATES[rateIdx].first),
                            )
                        }) {
                            Text(
                                WEB_RATES[rateIdx].second,
                                color = Color.White,
                            )
                        }
                        TextButton(onClick = {
                            topBarNonce++
                            showEpisodes = !showEpisodes
                        }) {
                            Text("选集", color = Color.White)
                        }
                    }
                }
            }
            val cv = customView
            if (cv != null) {
                AndroidView(
                    factory = { cv },
                    modifier = Modifier.fillMaxSize(),
                )
            }
            // 390 只留单圈小卡（进度写在小卡文案里），
            // 不再进度条+转圈双指示
            if (!showTopBar) {
                Box(
                    Modifier.fillMaxWidth().height(28.dp)
                        .align(Alignment.TopCenter)
                        .clickable { topBarVisible = true },
                )
            }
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
 *  爱优腾页面/CDN 域名不在清单内，绝不误拦播放链路。 */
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

/** window.open 弹窗放行域：与当前页同 host，或本家
 *  适配器根域（后缀匹配防 evilqq.com 仿冒）；其余
 *  一律拦截丢弃。440 不再三家并集放行。 */
private fun isAllowedWebPopupHost(
    targetHost: String?,
    currentHost: String?,
    adapter: WebPlatformAdapter,
): Boolean {
    val target = targetHost?.lowercase()?.trimEnd('.')
    if (target.isNullOrEmpty()) return false
    val current = currentHost?.lowercase()?.trimEnd('.')
    if (!current.isNullOrEmpty() && target == current) {
        return true
    }
    return adapter.ownsHost(target)
}

/** TV 键桥 JS：找当前 video 播停/快进退/音量/百分比/字幕
 *  （多 video 取未暂停或面积最大者）。 */
// 433 影院JS选video与进度回报同一pick逻辑：收集
// 本页+同源iframe全部video，按正片强证据打分
// （时长>300秒最优先、其次有画面ready、未暂停、
// 面积），广告短video不抢影院控件/进度
private const val WEB_VIDEO_PICK_JS =
    "var vs=[];var __lvCollect=function(d){" +
        "try{var q=d.querySelectorAll('video');" +
        "for(var i=0;i<q.length;i++)vs.push(q[i]);" +
        "var fr=d.querySelectorAll('iframe');" +
        "for(var j=0;j<fr.length;j++){try{" +
        "if(fr[j].contentDocument)" +
        "__lvCollect(fr[j].contentDocument);" +
        "}catch(e){}}}catch(e){}};" +
        "__lvCollect(document);" +
        "var v=null,best=-1;for(var i=0;i<vs.length;i++)" +
        "{var r=vs[i].getBoundingClientRect();" +
        "var a=r.width*r.height;" +
        "var dur=isFinite(vs[i].duration)?" +
        "vs[i].duration:0;var s=a;" +
        // 437 MSE时长Infinity时认seekable尾+blob源
        "try{if(!(dur>0)&&vs[i].seekable&&" +
        "vs[i].seekable.length)dur=" +
        "vs[i].seekable.end(vs[i].seekable.length-1);" +
        "}catch(e){}" +
        "try{if((vs[i].src||'').indexOf('blob:')===0)" +
        "s+=500000000;}catch(e){}" +
        "if(vs[i].readyState>=2&&vs[i].videoWidth>0)" +
        "s+=100000000;" +
        "if(dur>100)s+=1000000000+" +
        "Math.min(dur,14400)*1000;" +
        "else if(dur>0)s+=Math.min(dur,100)*100;" +
        "if(!vs[i].paused)s+=1000000;" +
        "if(s>best){best=s;v=vs[i];}}"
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

/** 432 影院 seek 到绝对秒/倍速（JS 驱动 video）。 */
private fun webSeekToJs(seconds: Int): String =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v)v.currentTime=" + seconds + ";" +
        "}catch(e){}})()"

private fun webRateJs(rate: Float): String =
    "(function(){try{" + WEB_VIDEO_PICK_JS +
        "if(v)v.playbackRate=" + rate + ";" +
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
    viewportWidth: Int = 0,
    adapter: WebPlatformAdapter =
        WebPlatformAdapter.generic(""),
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
        .put("fillCss", hints?.fillCss ?: "")
        // 440 本家广告/容器选择器（+通用段在适配器内）
        .put("adSelectors", arr(adapter.adSelectors))
        .put(
            "containerSelectors",
            arr(adapter.containerSelectors),
        )
        .put("hideChrome", hints?.hideChrome ?: true)
        .put("lockScroll", hints?.lockScroll ?: true)
        .put("viewportWidth", viewportWidth)
        .put(
            "preconnect",
            arr(
                (hints?.preconnectOrigins.orEmpty() +
                    hints?.preconnectOrigins.orEmpty()).distinct(),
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

/**
 * 421 document-start hook（每 frame，含跨域 iframe）：
 * fetch/XHR 只读官方已发响应抽主流（优酷 m3u8_url、
 * 腾讯 ul+fn+vkey、爱奇艺内嵌 #EXTM3U 清单文本），
 * 不重发取流接口防风控；广告守护递归静音本 frame
 * 全部 video/audio，事件重静音，哨兵不随 stopAll 停。
 */
/** 440 截流 hook 按 profile 只装本家段：腾讯
 *  getvinfo ul/fn/vkey、爱奇艺内嵌清单、优酷
 *  m3u8_url 路径提示；广告选择器/api 提示读适配器。
 *  __triplePlayDiag/__triplePlayInject 源仍写此名，
 *  保留不改名（待源同步改名）。 */
private fun webStreamHookJs(
    adapter: WebPlatformAdapter,
): String {
    val adJson = org.json.JSONArray(
        adapter.adSelectors,
    ).toString()
    val apiPattern = (adapter.apiPathHints +
        listOf("playlist", "m3u8", "vod", "play",
            "video", "stream"))
        .distinct().joinToString("|") {
            Regex.escape(it)
        }
    return WEB_STREAM_HOOK_JS
        .replace("__LV_PROFILE__", adapter.streamProfile)
        .replace("__LV_AD_SELECTORS__", adJson)
        .replace("__LV_API_PATTERN__", apiPattern)
}

private const val WEB_STREAM_HOOK_JS = """
(function(){
try{
if(window.__lvguoStreamHook)return;
window.__lvguoStreamHook=true;
var seen={},adMuted=false,adGone=0,mseDone=false,adStart=0,muteCool=0,adTextAt=0,adTextHit=false;
var PROFILE='__LV_PROFILE__';
function notify(k){try{var b=window.lvguoWebBridge;
if(b&&b.onEvent)b.onEvent(k);}catch(e){}}
function report(url,playlist){
  try{
    var key=(url||'')+'|'+(playlist?playlist.length:0);
    if(seen[key])return;seen[key]=1;
    notify('stream:'+JSON.stringify(
      {url:url||'',playlist:playlist||'',
       base:String(location.href||'').slice(0,512)}));
  }catch(e){}
}
function clean(t){
  return String(t||'').replace(/\\\//g,'/')
    .replace(/\\u0026/g,'&').replace(/&amp;/g,'&');
}
function scan(raw){
  try{
    if(!raw||typeof raw!=='string')return;
    var t=clean(raw.length>3000000?raw.slice(0,3000000):raw);
    // 爱奇艺内嵌清单段只装爱奇艺/generic
    var mi=(PROFILE==='iqiyi'||PROFILE==='generic')?t.indexOf('#EXTM3U'):-1;
    if(mi>=0){
      var end=t.indexOf('#EXT-X-ENDLIST',mi);
      var pl=end>mi?t.slice(mi,end+15):t.slice(mi,mi+600000);
      if(pl.indexOf('#EXTINF')>=0)report('',pl);
    }
    var re=/https?:\/\/[^\s"'<>\\]+/g,m,count=0;
    while((m=re.exec(t))&&count<80){
      var u=m[0].replace(/[),.;]+$/,'');
      var low=u.toLowerCase(),path=low.split('?')[0];
      if(path.indexOf('.m3u8')>=0||path.indexOf('.mpd')>=0||
        path.indexOf('.mp4')>=0||
        /\/(m3u8|mpd)(\/|$)/.test(path)){
        if(low.indexOf('/ad/')<0&&low.indexOf('advert')<0){
          report(u,'');count++;
        }
      }
    }
    // 腾讯 getvinfo 段只装腾讯/generic：ul/fn/vkey
    // 逐档同序配对拼主流，不拿第一档 ul 配别档
    if(PROFILE!=='tencent'&&PROFILE!=='generic')return;
    var uls=[],fns=[],vks=[],mm;
    var reUl=/\"ul\"\s*:\s*\"([^\"]+)\"/g;
    while((mm=reUl.exec(t))&&uls.length<16)uls.push(mm[1]);
    var reFn=/\"fn\"\s*:\s*\"([^\"]+\.(?:mp4|m3u8))\"/g;
    while((mm=reFn.exec(t))&&fns.length<16)fns.push(mm[1]);
    var reVk=/\"(?:vkey|fvkey)\"\s*:\s*\"([^\"]+)\"/g;
    while((mm=reVk.exec(t))&&vks.length<16)vks.push(mm[1]);
    for(var ti=0;ti<uls.length&&ti<fns.length;ti++){
      var base=clean(uls[ti]),file=clean(fns[ti]);
      var joined=base.replace(/\/?$/,'/')+
        file.replace(/^\//,'');
      if(vks[ti])joined+=(joined.indexOf('?')>=0?'&':'?')+
        'vkey='+clean(vks[ti]);
      report(joined,'');
    }
  }catch(e){}
}
function relevant(u){
  var low=String(u||'').toLowerCase();
  // 分片/图片大响应不 clone 扫描，防拖垮播放与内存
  if(/\.(ts|m4s|m4a|aac|jpg|jpeg|png|webp|gif|woff2?)(\?|$)/.test(low))return false;
  return /__LV_API_PATTERN__/.test(low);
}
try{
  var origFetch=window.fetch;
  if(origFetch){
    window.fetch=function(){
      var args=arguments;
      var url=args[0]&&(args[0].url||args[0]);
      var pr=origFetch.apply(this,args);
      try{
        if(relevant(url)&&pr&&pr.then){
          pr.then(function(resp){
            try{
              var ct=(resp.headers&&resp.headers.get(
                'content-type'))||'';
              var cl=parseInt((resp.headers&&resp.headers.get(
                'content-length'))||'0',10);
              // 只 clone 小文本/JSON/清单，分片与大响应跳过
              if(cl>3000000)return;
              if(/video\/|audio\/|octet-stream|mp2t|image\//.test(ct))return;
              if(/json|text|mpegurl|dash/.test(ct)||relevant(url)){
                resp.clone().text().then(scan).catch(function(){});
              }
            }catch(e){}
          }).catch(function(){});
        }
      }catch(e){}
      return pr;
    };
  }
}catch(e){}
try{
  var XO=XMLHttpRequest.prototype.open;
  var XS=XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open=function(m,u){
    this.__lvguoUrl=u;return XO.apply(this,arguments);
  };
  XMLHttpRequest.prototype.send=function(){
    try{
      var xhr=this;
      xhr.addEventListener('load',function(){
        try{
          if(!relevant(xhr.__lvguoUrl))return;
          if(!xhr.responseType||xhr.responseType==='text'){
            scan(xhr.responseText);
          }else if(xhr.responseType==='json'&&xhr.response){
            try{scan(JSON.stringify(xhr.response));}catch(e){}
          }
        }catch(e){}
      });
    }catch(e){}
    return XS.apply(this,arguments);
  };
}catch(e){}
try{
  if(window.MediaSource&&MediaSource.prototype.addSourceBuffer){
    var ASB=MediaSource.prototype.addSourceBuffer;
    MediaSource.prototype.addSourceBuffer=function(mime){
      if(!mseDone){mseDone=true;
        notify('diag:MSE mime='+String(mime).slice(0,80));}
      return ASB.apply(this,arguments);
    };
  }
}catch(e){}
try{
  if(window.PerformanceObserver){
    var po=new PerformanceObserver(function(list){
      var es=list.getEntries();
      for(var i=0;i<es.length;i++)scan(es[i].name);
    });
    po.observe({entryTypes:['resource']});
  }
}catch(e){}
function adHere(){
  try{
    var els=document.querySelectorAll(
      __LV_AD_SELECTORS__.join(','));
    var adVis=false;
    for(var i=0;i<els.length;i++){
      var r=els[i].getBoundingClientRect();
      if(r.width>40&&r.height>20){adVis=true;break;}
    }
    // TV 慢修：innerText 强制整页布局，每 300ms
    // 在每 frame 读一遍会拖垮低端 TV 播放；文案
    // 判定节流到 1.2s，容器判定仍每 tick。
    var nowMs=Date.now();
    if(nowMs-adTextAt>=1200){
      adTextAt=nowMs;
      var tx=(document.body&&document.body.innerText)||'';
      adTextHit=/(跳过广告|剩余\s*\d+\s*秒|秒后跳过)/.test(tx);
    }
    if(adTextHit)return 2;
    if(adVis)return 1;
  }catch(e){}
  return 0;
}
function muteFrame(m,level){
  try{
    var vs=document.querySelectorAll('video,audio');
    for(var i=0;i<vs.length;i++){
      // 433 长正片豁免：>300秒任何证据都不静音
      // （该元素播的是正片不是贴片），>180秒弱
      // 证据（仅广告容器）不静音，防误判正片无声
      if(m&&vs[i].duration>100)continue;
      if(m&&level<2&&vs[i].duration>180)continue;
      vs[i].muted=m;
      if(m)vs[i].volume=0;
      else if(vs[i].volume===0)vs[i].volume=1;
      if(m&&!vs[i].__lvguoMuteBound){
        vs[i].__lvguoMuteBound=true;
        var remute=function(){
          if(adMuted){this.muted=true;this.volume=0;}
        };
        vs[i].addEventListener('play',remute);
        vs[i].addEventListener('volumechange',remute);
        vs[i].addEventListener('playing',remute);
      }
    }
    var fr=document.querySelectorAll('iframe');
    for(var j=0;j<fr.length;j++){
      try{
        var fd=fr[j].contentDocument;
        if(fd){
          var fvs=fd.querySelectorAll('video,audio');
          for(var k=0;k<fvs.length;k++){
            if(m&&fvs[k].duration>100)continue;
            if(m&&level<2&&fvs[k].duration>180)continue;
            fvs[k].muted=m;
            if(m)fvs[k].volume=0;
          }
        }
      }catch(e){}
    }
  }catch(e){}
}
// 439 跨域 iframe hook play：document-start 每 frame
// 装本 hook，主 frame 原生注入进不了跨域子 frame，
// 子 frame 的 video 无人点 play、正片 playing 也无人
// 回报宿主（遮罩不撤/误判卡死回退）。子 frame 内：
// ①playing 事件时长>100秒回报宿主认正片（广告短时
// 长不冒充）；②暂停且有源的 video 轮询 play（40秒
// 上限，用户暂停影院栏走主 frame 不受此扰——子
// frame 播放器本就够不着影院栏）；③hook play() 本身
// 记 diag 定位子 frame 是否真被调用
try{
  if(window.top!==window.self){
    var framePlayTries=0;
    document.addEventListener('playing',function(e){
      try{
        var v=e.target;
        if(v&&v.tagName==='VIDEO'&&
          (v.duration>100||v.duration===Infinity)){
          notify('playing');
        }
      }catch(err){}
    },true);
    var framePlayTimer=setInterval(function(){
      try{
        framePlayTries++;
        if(framePlayTries>50){clearInterval(framePlayTimer);return;}
        var vs=document.querySelectorAll('video');
        for(var i=0;i<vs.length;i++){
          var v=vs[i];
          if(v.paused&&!v.ended&&
            (v.currentSrc||v.src||v.readyState>=2)){
            var pr=v.play();
            if(pr&&pr.catch)pr.catch(function(){});
          }
        }
      }catch(err){}
    },800);
  }
}catch(e){}
setInterval(function(){
  try{
    var lv=adHere(),now=Date.now();
    if(lv&&now>=muteCool){
      if(!adMuted){adMuted=true;adStart=now;}
      // 静音上限 90 秒：误判/广告容器常驻不永久静音，
      // 到上限放声并冷却 60 秒再判
      if(now-adStart>90000){
        adMuted=false;muteCool=now+60000;muteFrame(false);
        return;
      }
      adGone=0;muteFrame(true,lv);
    }else if(adMuted){
      adGone++;
      muteFrame(true,2);
      if(adGone>=4){adMuted=false;muteFrame(false);}
    }
  }catch(e){}
},300);
}catch(e){}
})();
"""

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
try{
var vm=document.querySelector('meta[name="viewport"]');
if(!vm){vm=document.createElement('meta');vm.name='viewport';
(document.head||document.documentElement).appendChild(vm);}
// 434 源1.2.0契约1280视口：源给桌面宽就按该宽
// 排版（桌面UA同口径），没给才device-width
vm.setAttribute('content',
H.viewportWidth>=800?
'width='+H.viewportWidth+',initial-scale=1':
'width=device-width,initial-scale=1,maximum-scale=1');
}catch(e){}
// 390 源 fillCss document-start 注入（腾讯 txp 铺满，
 // 防视频缩右下角）；已清洗纯样式，id 防重复
try{
if(H.fillCss&&!document.getElementById('lvguo-fill-css')){
var fst=document.createElement('style');
fst.id='lvguo-fill-css';fst.textContent=H.fillCss;
(document.head||document.documentElement).appendChild(fst);}
}catch(e){}
var hideSels=safeSels(H.hide);
var playSels=safeSels(H.play);
var qualitySels=safeSels(H.quality);
var qualityItemSels=safeSels(H.qualityItems);
var qualityLabels=H.qualityLabels||[];
var playerSels=safeSels(H.player);
var videoSels=safeSels(H.video);
var closeSels=safeSels(H.close);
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
var state={played:false,playClicks:0,
  closeClicks:0,qualityTries:0,qualityDone:false,
  qualityTimer:null,fsTried:false,ticks:0,stable:0,
  deadline:Date.now()+30000,poll:null,observer:null,
  lastObs:0,obsTimer:null,container:null,video:null,
  adSince:0,adMuted:false,adActive:false,adGone:0,diagDone:false,adDiagDone:false,iframeDiagDone:false,srcDiagDone:false,needPlayingNotify:true};
function injectCss(){
  try{
    var css='';
    // 藏 chrome 全走 JS hideGeneric：逐个排除 video 祖先
    // 与播放器容器，CSS 一刀切曾藏掉播放器祖先只剩声音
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
      'object-fit:contain !important;background:#000 !important;'+
      'display:block !important;visibility:visible !important;'+
      'opacity:1 !important;}';
    // 390 腾讯 txp 小窗：内层容器/iframe 按原始尺寸钉死
    // 缩在右下角，全部强制铺满并清 max 限制
    // 440 容器选择器读适配器本家段+通用段
    var contSels=safeSels(H.containerSelectors);
    if(contSels.length)css+=contSels.join(',')+
      '{width:100% !important;height:100% !important;'+
      'max-width:none !important;max-height:none !important;'+
      'margin:0 !important;}';
    css+='iframe{border:0 !important;}';
    // 源 1.0.7 fillCss 最后叠加（腾讯 embed 铺满），
    // 已在宿主清洗，仍只作 style 文本注入
    if(H.fillCss)css+=H.fillCss;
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
    return / disabled | lock | locked /.test(c);
  }catch(e){return false;}
}
function tryClick(sels){
  for(var i=0;i<sels.length;i++){
    try{
      var els=document.querySelectorAll(sels[i]);
      for(var j=0;j<els.length&&j<4;j++){
        if(visible(els[j])&&!disabledEl(els[j])){
          clickEl(els[j]);return true;
        }
      }
    }catch(e){}
  }
  return false;
}
function collectVideos(doc,out,depth){
  try{
    var q=doc.querySelectorAll('video');
    for(var i=0;i<q.length;i++){
      if(out.indexOf(q[i])<0)out.push(q[i]);
    }
    if(depth<3){
      var fr=doc.querySelectorAll('iframe');
      for(var j=0;j<fr.length;j++){
        try{
          if(fr[j].contentDocument){
            collectVideos(fr[j].contentDocument,out,depth+1);
          }
        }catch(e){}
      }
    }
  }catch(e){}
}
function effDur(v){
  // 437 HTML5 MSE duration常Infinity：认seekable/
  // buffered尾作有效时长，影院进度/正片判定不报0
  try{
    if(isFinite(v.duration)&&v.duration>0)return v.duration;
    if(v.seekable&&v.seekable.length)
      return v.seekable.end(v.seekable.length-1);
    if(v.buffered&&v.buffered.length)
      return v.buffered.end(v.buffered.length-1);
  }catch(e){}
  return 0;
}
function videoScore(v){
  // 433 与影院控件WEB_VIDEO_PICK_JS同一打分：
  // 时长>300秒正片最优先、其次有画面ready、
  // 未暂停、面积；广告短video不抢进度回报
  var r=v.getBoundingClientRect();
  var s=r.width*r.height;
  var dur=effDur(v);
  if(v.readyState>=2&&v.videoWidth>0)s+=100000000;
  // 437 MSE blob源是正片强证据，209秒短正片>100优先
  try{if((v.src||'').indexOf('blob:')===0)s+=500000000;}catch(e){}
  if(dur>100)s+=1000000000+Math.min(dur,14400)*1000;
  else if(dur>0)s+=Math.min(dur,100)*100;
  if(!v.paused)s+=1000000;
  return s;
}
function pickVideo(){
  var i,j,els,v,cands=[];
  for(i=0;i<videoSels.length;i++){
    try{
      els=document.querySelectorAll(videoSels[i]);
      for(j=0;j<els.length;j++){
        v=els[j];
        if(v.tagName!=='VIDEO'){
          v=v.querySelector?v.querySelector('video'):null;
        }
        if(v&&cands.indexOf(v)<0)cands.push(v);
      }
    }catch(e){}
  }
  collectVideos(document,cands,0);
  var best=null,bestScore=-1;
  for(i=0;i<cands.length;i++){
    var sc=videoScore(cands[i]);
    if(sc>bestScore){bestScore=sc;best=cands[i];}
  }
  return best;
}
function clickEl(el){
  try{
    var types=['pointerdown','mousedown','touchstart',
      'pointerup','mouseup','touchend','click'];
    for(var i=0;i<types.length;i++){
      try{
        var ev;
        if(types[i].indexOf('touch')===0){
          ev=new Event(types[i],
            {bubbles:true,cancelable:true});
        }else{
          ev=new MouseEvent(types[i],
            {bubbles:true,cancelable:true});
        }
        el.dispatchEvent(ev);
      }catch(e){}
    }
  }catch(e){try{el.click();}catch(e2){}}
}
function closeBannerText(){
  var texts=['知道了','我知道了','跳过广告','跳过','暂不',
    '以后再说','关闭广告'];
  try{
    var els=document.querySelectorAll('div,span,a,button');
    for(var i=0;i<els.length;i++){
      var t=(els[i].innerText||'').trim();
      if(texts.indexOf(t)<0)continue;
      var r=els[i].getBoundingClientRect();
      if(r.width<16||r.height<12||r.width>260||
        r.height>100)continue;
      if(visible(els[i]))clickEl(els[i]);
    }
  }catch(e){}
}
function isAncestorOfVideo(el,v){
  var n=v;
  while(n){if(n===el)return true;n=n.parentElement;}
  return false;
}
function hideGeneric(v){
  try{
    var allHide=hideSels.concat(H.hideChrome?GENERIC_HIDE_JS:[]);
    if(!allHide.length)return;
    var els=document.querySelectorAll(allHide.join(','));
    for(var i=0;i<els.length;i++){
      var el=els[i];
      if(v&&isAncestorOfVideo(el,v))continue;
      // 播放器容器内的官方控件条不藏（class 带
      // banner/header 也可能是控制层）
      if(state.container&&state.container.contains(el))continue;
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
      var cs=window.getComputedStyle(n);
      if(cs.display==='none'){
        n.style.setProperty('display','block','important');
      }
      if(cs.visibility==='hidden'){
        n.style.setProperty('visibility','visible','important');
      }
      if(cs.opacity==='0'){
        n.style.setProperty('opacity','1','important');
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
  // 390 小窗展开：video 到 box 的中间层与 box 的祖先
  // 全部清 mini/小窗类名与尺寸钉死，中间层铺满，
  // 祖先清 transform/max 限制，防缩在右下角
  try{
    var chain=[],cn=v;
    while(cn&&cn!==document.body&&
      cn!==document.documentElement){
      chain.push(cn);
      if(cn===box)break;
      cn=cn.parentElement;
    }
    for(var ci=0;ci<chain.length;ci++){
      var ce=chain[ci];
      try{
        if(ce.className&&typeof ce.className==='string'&&
          /mini|small|float|pip|corner/i.test(ce.className)){
          ce.className=ce.className.replace(
            /\S*(mini|small|float|pip|corner)\S*/gi,'');
        }
      }catch(e){}
      if(ce!==v){
        ce.style.setProperty('width','100%','important');
        ce.style.setProperty('height','100%','important');
        ce.style.setProperty('max-width','none','important');
        ce.style.setProperty('max-height','none','important');
        ce.style.setProperty('margin','0','important');
        ce.style.setProperty('transform','none','important');
      }
    }
    var anc=box.parentElement;
    while(anc&&anc!==document.documentElement){
      anc.style.setProperty('transform','none','important');
      anc.style.setProperty('max-width','none','important');
      anc=anc.parentElement;
    }
    var frames2=document.querySelectorAll('iframe');
    for(var fi=0;fi<frames2.length;fi++){
      var fr=frames2[fi].getBoundingClientRect();
      if(fr.width>40&&fr.height>40){
        frames2[fi].style.setProperty(
          'width','100%','important');
        frames2[fi].style.setProperty(
          'height','100%','important');
      }
    }
  }catch(e){}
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
    // 尺寸变了通知播放器重排（txp 按容器尺寸算画面）
    window.dispatchEvent(new Event('resize'));
  }catch(e){}
  return box;
}
function bindVideo(v){
  if(state.video===v)return;
  state.video=v;
  try{
    v.setAttribute('playsinline','');
    v.addEventListener('playing',function(){
      if(state.video&&v!==state.video)return;
      var dur=effDur(v);
      // 419 广告 playing 不算正片：广告期只报诊断。
      // 433 dur>300是正片强证据：广告判定残留也
      // 立刻认正片补发playing（遮罩撤/影院栏显示）
      if(state.adActive&&dur<=100){
        state.needPlayingNotify=true;
        notify('diag:广告playing dur='+
          Math.floor(dur));
        return;
      }
      if(state.adActive&&dur>100){
        state.adActive=false;state.adSince=0;
      }
      // 433 正片已稳定后短时长playing可能是中插
      // 广告：只报弱诊断不冒充正片playing，宿主
      // 弱证据不打断；正片回来dur>300再补发
      if(state.played&&dur>0&&dur<=180){
        var ai2=adInfo();
        if(ai2.ad&&ai2.strong){
          state.needPlayingNotify=true;
          notify('diag:广告playing dur='+
            Math.floor(dur));
          return;
        }
      }
      // 先认画面再报 playing：videoWidth=0/readyState<2
      // 是黑屏缓冲，报了会骗过卡死兜底永不回退
      if(v.videoWidth>0&&v.readyState>=2){
        state.played=true;
        state.needPlayingNotify=false;
        notify('playing');
      }
    });
    var lastTime=0;
    function reportTime(){
      if(state.video&&v!==state.video)return;
      var now=Date.now();
      if(now-lastTime<500)return;
      lastTime=now;
      notify('time:'+Math.floor(v.currentTime||0)+':'+
        Math.floor(effDur(v))+
        ':'+(v.paused?'1':'0'));
    }
    v.addEventListener('timeupdate',reportTime);
    v.addEventListener('pause',function(){
      lastTime=0;reportTime();
    });
    v.addEventListener('play',function(){
      lastTime=0;reportTime();
    });
  }catch(e){}
}
function genericPlayClick(box){
  if(!box||state.playClicks>=6)return false;
  try{
    var els=box.querySelectorAll(
      '[class*="play"],[class*="Play"],'+
      '[class*="poster"],[class*="preplay"],button');
    for(var i=0;i<els.length;i++){
      var el=els[i];
      if(!visible(el)||disabledEl(el))continue;
      var t=((el.className||'')+' '+
        (el.textContent||'')).trim();
      if(!/play|poster|preplay|播放/i.test(t))continue;
      if(/pause|playing|replay|playlist|暂停/i.test(t))continue;
      var r=el.getBoundingClientRect();
      if(r.width<24||r.height<24)continue;
      state.playClicks++;clickEl(el);return true;
    }
    // 390 还没播：点播放器中央（腾讯大播放钮/封面层
    // 常只认中央点按，JS click 免手势靠宿主设置）
    var br=box.getBoundingClientRect();
    if(br.width>80&&br.height>60){
      var cx=br.left+br.width/2,cy=br.top+br.height/2;
      var hit=document.elementFromPoint(cx,cy);
      if(hit&&hit!==box){
        state.playClicks++;clickEl(hit);return true;
      }
      state.playClicks++;clickEl(box);return true;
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
      if(/开通|购买|升级/.test(t))continue;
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
  // 409 不再自动点官方全屏/requestFullscreen：播放器已
  // CSS fixed 铺满全屏，自动进 HTML5 custom view 在
  // 魅族 WebView 上只剩声音没画面（黑屏）。手动点官方
  // 全屏钮仍走宿主 custom view MATCH_PARENT 处理。
  state.fsTried=true;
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
function adInfo(){
  // 409 贴片广告检测：广告层/跳过钮/倒计时文案。
  // 广告期间绝不藏广告层、不拿黑盒盖它（黑屏广告声
  // 根因）、不点画质全屏，只静音等待+可跳时点跳过。
  var skip=null,adEl=null,adText=null,i,els;
  try{
    els=document.querySelectorAll(
      '[class*="skip"],[class*="Skip"],[id*="skip"]');
    for(i=0;i<els.length;i++){
      var t=(els[i].textContent||'').trim();
      if(visible(els[i])&&t.length<=16&&
        /跳过|skip/i.test(t)&&
        !/秒后|倒计时|\d+\s*s/i.test(t)){skip=els[i];break;}
    }
    if(!skip){
      els=document.querySelectorAll('div,span,a,button');
      for(i=0;i<els.length;i++){
        var t2=(els[i].textContent||'').trim();
        if((t2==='跳过广告'||t2==='跳过')&&visible(els[i])){
          skip=els[i];break;
        }
      }
    }
    // 440 广告选择器读适配器本家段+通用段，
    // 补 ad_container/pre-roll/id 形态
    els=document.querySelectorAll(
      safeSels(H.adSelectors).concat([
        '[class*="ad_container"]',
        '[class*="pre-roll"]',
        '[id*="ad-container"]']).join(','));
    for(i=0;i<els.length;i++){
      if(visible(els[i])){adEl=els[i];break;}
    }
    // 433 倒计时文案是强证据：正片已播后也要查
    // （区分残留广告容器弱证据与真中插广告）
    if(!adEl||state.played){
      els=document.querySelectorAll('div,span');
      for(i=0;i<els.length&&i<400;i++){
        var t3=(els[i].textContent||'').trim();
        if(t3.length<=24&&visible(els[i])&&
          /(剩余\s*\d+\s*秒|秒后跳过|广告.*\d+\s*秒)/.test(t3)&&
          els[i].children.length===0){adText=els[i];break;}
      }
    }
  }catch(e){}
  return {ad:!!(adEl||skip||adText),skip:skip,
    strong:!!(skip||adText)};
}
function muteAll(m){
  // 421 递归静音 video/audio+同源 iframe；跨域靠
  // document-start hook 每 frame 守护。广告期每 tick
  // 无条件调用，播放器写回 muted=false 也压回去。
  try{
    var vs=document.querySelectorAll('video,audio');
    for(var i=0;i<vs.length;i++){
      // 433 >300秒元素播的是正片，广告误判不静音它
      if(m&&effDur(vs[i])>100)continue;
      vs[i].muted=m;
      if(m)vs[i].volume=0;
      else if(vs[i].volume===0)vs[i].volume=1;
    }
    var fr=document.querySelectorAll('iframe');
    for(var j=0;j<fr.length;j++){
      try{
        var fd=fr[j].contentDocument;
        if(fd){
          var fvs=fd.querySelectorAll('video,audio');
          for(var k=0;k<fvs.length;k++){
            if(m&&effDur(fvs[k])>100)continue;
            fvs[k].muted=m;
            if(m)fvs[k].volume=0;
            else if(fvs[k].volume===0)fvs[k].volume=1;
          }
        }
      }catch(e){}
    }
  }catch(e){}
}
function fillIframe(){
  try{
    var frames=document.querySelectorAll('iframe'),best=null,ba=-1;
    for(var i=0;i<frames.length;i++){
      var r=frames[i].getBoundingClientRect();
      var a=Math.max(r.width,1)*Math.max(r.height,1);
      if(a>ba){ba=a;best=frames[i];}
    }
    if(!best)return false;
    best.style.setProperty('position','fixed','important');
    best.style.setProperty('inset','0','important');
    best.style.setProperty('width','100vw','important');
    best.style.setProperty('height','100vh','important');
    best.style.setProperty('max-width','none','important');
    best.style.setProperty('max-height','none','important');
    best.style.setProperty('z-index','2147483646','important');
    best.style.setProperty('background','#000','important');
    best.style.setProperty('visibility','visible','important');
    best.style.setProperty('opacity','1','important');
    var anc=best.parentElement;
    while(anc&&anc!==document.documentElement){
      anc.style.setProperty('transform','none','important');
      anc.style.setProperty('visibility','visible','important');
      anc.style.setProperty('opacity','1','important');
      anc=anc.parentElement;
    }
    if(!state.iframeDiagDone){
      state.iframeDiagDone=true;
      notify('diag:跨域iframe铺满 '+
        Math.round(best.getBoundingClientRect().width)+'x'+
        Math.round(best.getBoundingClientRect().height));
    }
    return true;
  }catch(e){return false;}
}
function tick(){
  try{
    state.ticks++;
    injectCss();
    closeBannerText();
    if(closeSels.length&&state.closeClicks<8){
      if(tryClick(closeSels))state.closeClicks++;
      else state.closeClicks+=0.34;
    }
    var v=pickVideo();
    if(!v){
      fillIframe();
      if(Date.now()>state.deadline)stopAll();
      return;
    }
    bindVideo(v);
    rescueAncestors(v);
    var ai=adInfo();
    // 433 广告判定别把正片误判广告：dur>300必正片；
    // dur>180且弱证据（仅残留容器）不认广告；
    // 正片已稳定后只有强证据（跳过钮/倒计时文案）
    // 才遮罩静音，弱证据不打断正片。旧20秒强制
    // 正片会把真广告放声露脸再循环，改90秒上限
    if(ai.ad&&effDur(v)>100)ai.ad=false;
    if(ai.ad&&!ai.strong&&isFinite(v.duration)&&
      v.duration>180)ai.ad=false;
    if(ai.ad&&state.played&&!ai.strong)ai.ad=false;
    if(ai.ad&&state.adSince&&
      Date.now()-state.adSince>90000)ai.ad=false;
    if(ai.ad){
      state.adActive=true;
      state.needPlayingNotify=true;
      state.diagDone=false;
      if(!state.adSince)state.adSince=Date.now();
      state.adMuted=true;state.adGone=0;muteAll(true);
      // 419 广告期也要出画面铺满：此前广告分支直接
      // return，fillPlayer 从没跑，广告视频缩在页面
      // 布局里只剩黑屏+进度。先铺满再等跳过/结束
      fillPlayer(v);
      if(v.paused){
        try{
          var ap=v.play();
          if(ap&&ap.catch)ap.catch(function(){});
        }catch(e){}
      }
      if(!state.adDiagDone){
        state.adDiagDone=true;
        var avr=v.getBoundingClientRect();
        notify('diag:贴片广告中 已静音等待跳过 skip='+
          (ai.skip?'有':'无')+
          ' dur='+Math.floor(isFinite(v.duration)?v.duration:0)+
          ' rect='+Math.round(avr.width)+'x'+
          Math.round(avr.height)+
          ' video='+v.videoWidth+'x'+v.videoHeight);
      }
      if(ai.skip)clickEl(ai.skip);
      if(Date.now()>state.deadline){
        state.deadline=Date.now()+30000;
      }
      return;
    }
    // 421 恢复防抖：检测闪烁不立刻放声，连续 4 tick
    // 无广告才恢复；中插广告 hook 哨兵继续静音
    if(state.adMuted){
      state.adGone=(state.adGone||0)+1;
      muteAll(true);
      if(state.adGone<4){
        fillPlayer(v);
        return;
      }
      state.adMuted=false;state.adSince=0;state.adGone=0;
      state.adDiagDone=false;
      muteAll(false);
      notify('diag:广告结束 已恢复声音播正片');
      // 433 广告转正片补发playing：遮罩撤/影院栏
      // 显示/续播触发，不等下一次playing事件
      if(!v.paused&&v.videoWidth>0&&v.readyState>=2){
        state.played=true;
        state.needPlayingNotify=false;
        notify('playing');
      }
    }
    state.adActive=false;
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
    }
    if(!v.paused&&v.videoWidth>0&&v.readyState>=2){
      // 433 tick确认正片played时补发playing：首播/
      // 广告转正片都通知宿主（此前只置played不报，
      // 遮罩不撤影院栏0行，#481）
      var wasPlayed=state.played;
      state.played=true;
      if(!wasPlayed||state.needPlayingNotify){
        state.needPlayingNotify=false;
        notify('playing');
      }
    }
    if(state.played){
      // 正片已播：藏封面/poster 黑层（盖住画面只剩声）
      try{
        var ps=box.querySelectorAll(
          '[class*="poster"],[class*="preplay"],'+
          '[class*="overlay_play"],[class*="cover-play"]');
        for(var pi=0;pi<ps.length;pi++){
          if(!isAncestorOfVideo(ps[pi],v)){
            ps[pi].style.setProperty(
              'display','none','important');
          }
        }
      }catch(e){}
      if(!state.srcDiagDone&&window.__triplePlayDiag){
        state.srcDiagDone=true;
        try{notify('diag:源hints '+
          JSON.stringify(window.__triplePlayDiag));}catch(e){}
      }
      if(!state.diagDone){
        state.diagDone=true;
        var vr=v.getBoundingClientRect();
        notify('diag:正片playing rect='+
          Math.round(vr.width)+'x'+Math.round(vr.height)+
          ' video='+v.videoWidth+'x'+v.videoHeight+
          ' ready='+v.readyState+' muted='+v.muted);
      }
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
    state.poll=setInterval(tick,400);
  }
  if(!window.__lvguoTapBound){
    window.__lvguoTapBound=true;
    document.addEventListener('click',function(e){
      // 419 只认真人点击：tick 每400ms 的跳过广告/
      // 关横幅/播放/画质合成点击 isTrusted=false，
      // 此前无条件 notify tap 把顶栏反复唤回，
      // 4秒自动隐藏形同虚设（顶栏一直存在根因）
      if(e.isTrusted)notify('tap');
    },true);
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
      state.fsTried=false;state.playClicks=0;
      state.closeClicks=0;state.stable=0;
      state.adActive=false;
      state.adSince=0;state.adGone=0;
      state.adMuted=false;state.adDiagDone=false;
      state.needPlayingNotify=true;
    }
    injectCss();preconnect();start();tick();
  }catch(e){}
};
injectCss();preconnect();start();tick();
}catch(e){}
})();
"""
