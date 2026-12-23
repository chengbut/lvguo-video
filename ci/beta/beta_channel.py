"""绿果内测通道：服务端参考实现（标准库 only）。

并入 lvguo-sync/server.py 的方式：
- 账号记录新增可选字段 "beta": bool，缺失即非内测，
  旧 data.json 无需迁移、旧客户端忽略未知字段。
- GET /update/manifest?platform=ios|android|tv
  可选 Authorization: Bearer <绿果账号 token>；
  用现有会话校验得到 account/username 后调
  select_manifest() 返回 JSON。未登录/非内测只回
  正式通道，且响应里绝不出现 beta 包信息。
- GET /update/download?platform=&file=&exp=&sig=
  先用现有会话校验得到 username，再 verify_download()
  通过才从内测包目录流式返回文件（不要 302 到公开
  直链，否则签名形同虚设）。secret 用服务端私有
  配置（环境变量/私有文件），绝不进仓库。
- 管理开关：POST /admin/accounts/<username>/beta
  {"beta": true|false}，复用现有 admin 鉴权，
  内部调 set_beta() 后走现有 data.json 原子写。
"""

import hashlib
import hmac
from urllib.parse import quote


def is_beta(account) -> bool:
    """仅 beta 字段严格为 True 才算内测（fail-closed）。"""
    return isinstance(account, dict) and account.get("beta") is True


def set_beta(accounts: dict, username: str, beta: bool) -> bool:
    """给已有账号开关内测标记；账号不存在不新建。"""
    account = accounts.get(username)
    if not isinstance(account, dict):
        return False
    account["beta"] = bool(beta)
    return True


def sign_download(secret: bytes, username: str, platform: str,
                  file: str, exp: int) -> str:
    msg = f"{username}|{platform}|{file}|{exp}".encode("utf-8")
    return hmac.new(secret, msg, hashlib.sha256).hexdigest()


def verify_download(secret: bytes, username: str, platform: str,
                    file: str, exp, sig, now: int) -> bool:
    try:
        exp = int(exp)
    except (TypeError, ValueError):
        return False
    if exp < now or not isinstance(sig, str) or not sig:
        return False
    expected = sign_download(secret, username, platform, file, exp)
    return hmac.compare_digest(expected, sig)


def _entry(pkg: dict, download_url: str) -> dict:
    entry = dict(pkg)
    entry["downloadUrl"] = download_url
    return entry


def select_manifest(account, username: str, platform: str,
                    stable_pkg: dict, beta_pkg,
                    secret: bytes, now: int, ttl: int = 600) -> dict:
    """按账号内测标记选通道清单。

    pkg 字段：version(str) build(int，统一递增构建号)
    file(str) size(int) sha256(str) url(str，正式包
    公开直链；内测包留空，下载只走签名接口)。
    生效包取正式/内测中 build 较大者：内测号与正式号
    同一计数器递增，内测转正不重编、正式反超内测时
    内测账号自动收到正式版。stable 条目恒返回，
    供客户端「回滚正式版」入口使用。
    """
    entitled = is_beta(account)
    use_beta = bool(
        entitled and beta_pkg
        and int(beta_pkg.get("build", 0)) > int(stable_pkg.get("build", 0))
    )
    stable_entry = _entry(stable_pkg, stable_pkg.get("url", ""))
    result = {
        "ok": True,
        "platform": platform,
        "channel": "beta" if use_beta else "stable",
        "betaEntitled": entitled,
        "stable": stable_entry,
    }
    if entitled and beta_pkg:
        result["beta"] = _entry(beta_pkg, "")
    if use_beta:
        exp = now + ttl
        sig = sign_download(secret, username, platform,
                            beta_pkg["file"], exp)
        url = ("/update/download"
               f"?platform={quote(platform)}"
               f"&file={quote(beta_pkg['file'])}"
               f"&exp={exp}&sig={sig}")
        package = _entry(beta_pkg, url)
        package["expiresAt"] = exp
        result["package"] = package
    else:
        result["package"] = dict(stable_entry)
    return result
