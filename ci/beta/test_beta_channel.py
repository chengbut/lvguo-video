"""内测通道实测：造内测/非内测/未登录三类账号，
经本地 HTTP 端点（模拟 lvguo-sync 契约）拉 manifest，
断言三者拿到不同通道；签名链接验过期/篡改/串号。
运行：python3 -m unittest test_beta_channel -v
"""

import json
import threading
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

import beta_channel as bc

SECRET = b"test-secret-not-for-production"
NOW = 1_797_900_000

STABLE = {"version": "2.7.0", "build": 234, "file": "lvguo-ios-latest.ipa",
          "size": 16397523, "sha256": "d" * 64,
          "url": "https://example.invalid/stable.ipa"}
BETA = {"version": "2.7.0-beta.235", "build": 235,
        "file": "lvguo-ios-beta-235.ipa", "size": 16400000,
        "sha256": "e" * 64, "url": ""}

# 模拟 data.json 账号表：旧账号无 beta 字段
ACCOUNTS = {
    "beta_user": {"beta": True},
    "normal_user": {},
    "weird_user": {"beta": "yes"},
}
TOKENS = {"tok-beta": "beta_user", "tok-normal": "normal_user",
          "tok-weird": "weird_user"}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        parsed = urlparse(self.path)
        auth = self.headers.get("Authorization", "")
        username = TOKENS.get(auth.removeprefix("Bearer ").strip(), "")
        account = ACCOUNTS.get(username)
        if parsed.path == "/update/manifest":
            platform = parse_qs(parsed.query).get("platform", ["ios"])[0]
            body = bc.select_manifest(account, username, platform,
                                      STABLE, BETA, SECRET, NOW)
            return self._json(200, body)
        if parsed.path == "/update/download":
            q = {k: v[0] for k, v in parse_qs(parsed.query).items()}
            ok = bool(username) and bc.verify_download(
                SECRET, username, q.get("platform", ""),
                q.get("file", ""), q.get("exp"), q.get("sig"), NOW)
            return self._json(200 if ok else 403, {"ok": ok})
        return self._json(404, {"ok": False})

    def _json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class BetaChannelTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(("127.0.0.1", 0), Handler)
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"
        threading.Thread(target=cls.server.serve_forever,
                         daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def get(self, path, token=None):
        req = urllib.request.Request(self.base + path)
        if token:
            req.add_header("Authorization", f"Bearer {token}")
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, json.loads(resp.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read())

    def test_beta_account_gets_beta_manifest(self):
        status, body = self.get("/update/manifest?platform=ios", "tok-beta")
        self.assertEqual(status, 200)
        self.assertEqual(body["channel"], "beta")
        self.assertEqual(body["package"]["build"], 235)
        self.assertIn("/update/download?", body["package"]["downloadUrl"])
        self.assertEqual(body["stable"]["build"], 234)  # 回滚入口恒在

    def test_normal_and_anonymous_get_stable_only(self):
        for token in ("tok-normal", "tok-weird", None, "tok-bogus"):
            status, body = self.get("/update/manifest?platform=ios", token)
            self.assertEqual(status, 200, token)
            self.assertEqual(body["channel"], "stable", token)
            self.assertEqual(body["package"]["build"], 234, token)
            self.assertNotIn("beta", body, token)  # 不泄露内测包信息

    def test_signed_download_and_tamper(self):
        _, body = self.get("/update/manifest?platform=ios", "tok-beta")
        url = body["package"]["downloadUrl"]
        status, _ = self.get(url, "tok-beta")
        self.assertEqual(status, 200)
        status, _ = self.get(url, "tok-normal")  # 串号使用签名链接
        self.assertEqual(status, 403)
        status, _ = self.get(url.replace("235", "236"), "tok-beta")
        self.assertEqual(status, 403)  # 篡改文件名
        status, _ = self.get(url, None)  # 未登录
        self.assertEqual(status, 403)

    def test_expired_signature_rejected(self):
        sig = bc.sign_download(SECRET, "beta_user", "ios",
                               BETA["file"], NOW - 1)
        self.assertFalse(bc.verify_download(
            SECRET, "beta_user", "ios", BETA["file"], NOW - 1, sig, NOW))

    def test_stable_overtakes_beta(self):
        newer_stable = dict(STABLE, build=240)
        body = bc.select_manifest({"beta": True}, "beta_user", "ios",
                                  newer_stable, BETA, SECRET, NOW)
        self.assertEqual(body["channel"], "stable")
        self.assertEqual(body["package"]["build"], 240)

    def test_set_beta_lazy_and_no_create(self):
        accounts = {"old": {"username": "old"}}
        self.assertFalse(bc.is_beta(accounts["old"]))
        self.assertTrue(bc.set_beta(accounts, "old", True))
        self.assertTrue(bc.is_beta(accounts["old"]))
        self.assertFalse(bc.set_beta(accounts, "ghost", True))
        self.assertNotIn("ghost", accounts)

    def test_inputs_not_mutated(self):
        bc.select_manifest({"beta": True}, "beta_user", "ios",
                           STABLE, BETA, SECRET, NOW)
        self.assertNotIn("downloadUrl", STABLE)
        self.assertNotIn("downloadUrl", BETA)


if __name__ == "__main__":
    unittest.main()
