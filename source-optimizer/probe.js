// 源仿真探活（零AI）：mock宿主真调官方接口，分类/搜索逐源验。
// 用法: node probe.js [module-config目录]  失败只报警不改代码（官方变化信号）。
var fs=require("fs"),vm=require("vm"),crypto=require("crypto"),cp=require("child_process"),path=require("path"),os=require("os");
var cfg=process.argv[2]||"module-config";
function unzipMain(zip){
  var dir=fs.mkdtempSync(path.join(os.tmpdir(),"probe-"));
  cp.execFileSync("python3",["-c","import zipfile,sys;zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])",zip,dir]);
  var found=[];
  (function walk(d){fs.readdirSync(d).forEach(function(f){var p=path.join(d,f);
    if(fs.statSync(p).isDirectory())walk(p);else if(f==="main.js")found.push(p);});})(dir);
  return found[0];
}
function makeHost(id){
  return {source:id,
    dramaId:function(x){return id+":"+x;},chapterId:function(x,k){return id+":"+x+":"+k;},
    cache:{},state:{},
    cacheGet:function(k){return this.cache[k]||null;},cacheSet:function(k,v){this.cache[k]=v;},
    loadState:function(k){return this.state[k]||null;},saveState:function(k,v){this.state[k]=v;return true;},
    sleep:function(){},log:function(){},
    utf8Encode:function(x){return new Uint8Array(Buffer.from(String(x),"utf8"));},
    utf8Decode:function(b){return Buffer.from(b).toString("utf8");},
    base64Encode:function(b){return Buffer.from(b).toString("base64");},
    base64Decode:function(x){return new Uint8Array(Buffer.from(String(x),"base64"));},
    hexEncode:function(b){return Buffer.from(b).toString("hex");},
    hexDecode:function(x){return new Uint8Array(Buffer.from(String(x),"hex"));},
    md5:function(v){return new Uint8Array(crypto.createHash("md5").update(Buffer.from(v)).digest());},
    sha256:function(v){return new Uint8Array(crypto.createHash("sha256").update(Buffer.from(v)).digest());},
    exclusive:function(fn){return fn();},reserve:function(){return {};},
    finishMedia:function(x){return x;},preserveIntegers:function(r){return r;},
    resolveUrl:function(u){return u;},preferredSite:function(){return null;},
    reportProgress:function(){},catalogContext:function(){return {};},
    fetchText:function(req){var r=this.fetch(req);return {status:r.status,headers:r.headers,
      body:Buffer.from(r.body).toString("utf8"),text:Buffer.from(r.body).toString("utf8")};},
    randomBytes:function(n){return new Uint8Array(crypto.randomBytes(n));},
    aesCbcDecrypt:function(key,iv,data){var d=crypto.createDecipheriv("aes-256-cbc",Buffer.from(key),Buffer.from(iv));
      d.setAutoPadding(false);return new Uint8Array(Buffer.concat([d.update(Buffer.from(data)),d.final()]));},
    fetch:function(req){
      var hdrFile=path.join(os.tmpdir(),"probe-hdr-"+process.pid+".txt");
      var args=["-sS","-k","-m",String(Math.max(3,Math.ceil((req.timeoutMs||10000)/1000))),
        "-X",req.method||"GET","-D",hdrFile];
      var headers=req.headers||{};
      Object.keys(headers).forEach(function(k){args.push("-H",k+": "+headers[k]);});
      if(req.body)args.push("--data-binary",typeof req.body==="string"?req.body:Buffer.from(req.body).toString());
      args.push(req.url);
      var body=cp.execFileSync("curl",args,{maxBuffer:32*1024*1024});
      var raw="";try{raw=fs.readFileSync(hdrFile,"utf8");}catch(e){}
      var status=Number((/HTTP\/[\d.]+ (\d+)/.exec(raw)||[])[1]||0);
      var hdrs={};raw.split(/\r?\n/).forEach(function(line){var i=line.indexOf(":");
        if(i>0)hdrs[line.substring(0,i).trim().toLowerCase()]=line.substring(i+1).trim();});
      return {status:status,headers:hdrs,body:new Uint8Array(body)};
    }};
}
var modules=JSON.parse(fs.readFileSync(path.join(cfg,"modules.json"),"utf8"));
var items=Array.isArray(modules)?modules:(modules.modules||[]);
var warn=0;
var only=(process.argv[3]||"").split(",").filter(Boolean);
items.forEach(function(m){
  var id=m.id,zip=path.join(cfg,id+".zip");
  if(only.length&&only.indexOf(id)<0)return;
  // 风控保护：账号/登录源绝不探活（不拿账号冒险），只探匿名源
  // 能力从包内 manifest 读，清单里没有 capabilities
  var caps=[];
  try{var manJson=cp.execFileSync("python3",["-c",
    "import zipfile,sys,json;z=zipfile.ZipFile(sys.argv[1]);n=[x for x in z.namelist() if x.endswith('manifest.json')][0];print(z.read(n).decode())",
    zip],{encoding:"utf8"});caps=JSON.parse(manJson).capabilities||[];}catch(e){}
  if(caps.indexOf("account")>=0||caps.indexOf("login")>=0){
    console.log("[跳过]",id,"账号源不探活，防风控");return;}
  try{
    var main=unzipMain(zip);
    var sandbox={host:makeHost(id),module:{exports:{}},console:{log:function(){},error:function(){}}};
    sandbox.exports=sandbox.module.exports;vm.createContext(sandbox);
    vm.runInContext(fs.readFileSync(main,"utf8"),sandbox,{timeout:30000});
    var api=sandbox.module.exports,notes=[];
    if(api.categories){var c=api.categories(false);notes.push("分类"+(c&&c.length||0));}
    // 只验分类一个请求，不搜索不取流，请求量压到最低
    console.log("[探活]",id,notes.join(" ")||"无可探接口");
    if(notes.some(function(x){return /(^|[^0-9])0$/.test(x);})){warn++;console.log("[警告]",id,"分类返回空，官方可能变化");}
  }catch(e){warn++;console.log("[警告]",id,"探活失败:",String(e&&e.message||e).slice(0,160));}
});
console.log("探活完成，警告",warn);
process.exit(0); // 探活只报警，巡检不因官方抖动变红
