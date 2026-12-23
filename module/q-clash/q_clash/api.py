"""Clash external controller client. Each request connects directly to the configured host."""

import http.client
import json
import os
from pathlib import Path
from urllib.parse import quote, urlencode, urlsplit

DEFAULT_SERVER = "http://192.168.1.1:9090"
TEST_URL = "https://www.gstatic.com/generate_204"


class Error(Exception):
    pass


class Controller:
    @classmethod
    def load(cls):
        path = Path(os.getenv("XDG_CONFIG_HOME") or Path.home() / ".config") / "q-clash/config.json"
        try:
            config = json.loads(path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            config = {}
        except (OSError, ValueError) as exc:
            raise Error(f"无法读取 {path}，请检查权限和 JSON 格式") from exc
        if not isinstance(config, dict):
            raise Error(f"{path} 应为 JSON 对象")
        server = config.get("server", DEFAULT_SERVER)
        # An alternate host must supply its own credentials.
        if "CLASH_SERVER" in os.environ:
            server = os.environ["CLASH_SERVER"]
            secret = os.getenv("CLASH_SECRET", "")
        else:
            secret = os.getenv("CLASH_SECRET", config.get("secret", ""))
        return cls(server, secret)

    def __init__(self, server, secret):
        try:
            url = urlsplit(server)
            if (url.scheme not in ("http", "https") or not url.hostname or url.username is not None
                    or url.query or url.fragment or url.path.strip("/") or not url.netloc.isprintable()):
                raise ValueError
            self.port = url.port
        except (AttributeError, TypeError, ValueError) as exc:
            raise Error("控制器地址应为 http(s)://主机:端口") from exc
        if not isinstance(secret, str) or (secret and (not secret.isascii() or not secret.isprintable())):
            raise Error("密钥格式错误")
        self.server = server.rstrip("/")
        self.host = url.hostname
        self.connection = http.client.HTTPSConnection if url.scheme == "https" else http.client.HTTPConnection
        self.headers = {"Authorization": f"Bearer {secret}"} if secret else {}

    def request(self, path, method="GET", data=None, timeout=4):
        headers = self.headers.copy()
        body = None
        if data is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(data).encode()
        conn = self.connection(self.host, self.port, timeout=timeout)
        try:
            conn.request(method, path, body, headers)
            response = conn.getresponse()
            if response.status in (401, 403):
                raise Error("认证失败，请检查 q-clash/config.json 或 CLASH_SECRET")
            if not 200 <= response.status < 300:
                raise Error(f"{method} {path.split('?')[0]} · HTTP {response.status}")
            if method != "GET":
                return
            result = json.load(response)
            if not isinstance(result, dict):
                raise ValueError
            return result
        except TimeoutError as exc:
            raise Error("请求超时") from exc
        except (OSError, http.client.HTTPException) as exc:
            raise Error(f"无法连接 {self.server} · {type(exc).__name__}") from exc
        except ValueError as exc:
            raise Error("控制器返回的 JSON 格式异常") from exc
        finally:
            conn.close()

    def snapshot(self):
        mode = self.request("/configs").get("mode", "?")
        try:
            proxies = {group["name"]: group for group in self.request("/group")["proxies"]}
            # Mihomo returns groups in varying order. GLOBAL lists them in configuration order.
            groups = [name for name in proxies["GLOBAL"]["all"] if name in proxies]
            groups.append("GLOBAL")
            missing = {name for group in proxies.values() for name in group["all"]} - proxies.keys()
        except (KeyError, TypeError) as exc:
            raise Error("控制器 /group 返回的策略组格式异常") from exc
        warning = ""
        subscriptions = {}
        try:
            providers = self.request("/providers/proxies").get("providers") or {}
            for name, provider in providers.items():
                if provider.get("vehicleType") == "HTTP":
                    subscriptions[name] = provider
                for node in provider.get("proxies") or []:
                    if node.get("name") in missing:
                        proxies[node["name"]] = node
        except Error as exc:
            warning = f"订阅详情不可用 · {exc}"
        return {"mode": mode, "groups": groups, "proxies": proxies,
                "providers": subscriptions, "warning": warning}

    def update_provider(self, name):
        self.request("/providers/proxies/" + quote(name, safe=""), "PUT", timeout=30)

    def select(self, group, name):
        self.request("/proxies/" + quote(group, safe=""), "PUT", {"name": name})

    def set_mode(self, mode):
        self.request("/configs", "PATCH", {"mode": mode})

    def delay(self, name, provider=None):
        query = urlencode({"timeout": 5000, "url": TEST_URL})
        target = quote(name, safe="")
        if provider:
            path = f"/providers/proxies/{quote(provider, safe='')}/{target}/healthcheck"
        else:
            path = f"/proxies/{target}/delay"
        result = self.request(f"{path}?{query}", timeout=12)
        if not isinstance(result.get("delay"), int):
            raise Error("未收到延迟数据")
        return result["delay"]
