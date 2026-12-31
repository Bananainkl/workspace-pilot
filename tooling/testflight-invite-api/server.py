#!/usr/bin/env python3
"""Zero-dependency TestFlight self-service invite API for Workspace Pilot.

Exposes:
  - GET  /workspace_pilot/api/health
  - GET  /workspace_pilot/api/testflight/status
  - POST /workspace_pilot/api/testflight/invite
"""

from __future__ import annotations

import base64
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable, Deque, Dict, Optional, Tuple

EMAIL_RE = re.compile(r"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$")
MAX_BODY_BYTES = 4096
MAX_EMAIL_LEN = 254
MAX_NAME_LEN = 60
IP_WINDOW_SEC = 600.0
IP_MAX_REQUESTS = 6
EMAIL_WINDOW_SEC = 3600.0
EMAIL_MAX_REQUESTS = 3
STATUS_CACHE_TTL_SEC = 60.0
ASC_BASE = "https://api.appstoreconnect.apple.com"


def mask_email(email: str) -> str:
    if "@" not in email:
        return "***"
    local, domain = email.split("@", 1)
    if len(local) <= 1:
        masked = "*"
    elif len(local) == 2:
        masked = local[0] + "*"
    else:
        masked = local[0] + "***" + local[-1]
    return f"{masked}@{domain}"


def validate_email(raw: Any) -> Optional[str]:
    if not isinstance(raw, str):
        return None
    email = raw.strip().lower()
    if not email or len(email) > MAX_EMAIL_LEN:
        return None
    if not EMAIL_RE.match(email):
        return None
    local, domain = email.split("@", 1)
    if not local or len(local) > 64 or ".." in email or domain.startswith("-") or domain.endswith("-"):
        return None
    tld = domain.rsplit(".", 1)[-1]
    if len(tld) < 2:
        return None
    return email


def split_name(raw: Any) -> Tuple[Optional[str], Optional[str]]:
    if not isinstance(raw, str):
        return None, None
    cleaned = " ".join(raw.strip().split())
    if not cleaned:
        return None, None
    cleaned = cleaned[:MAX_NAME_LEN]
    parts = cleaned.split(" ", 1)
    if len(parts) == 1:
        return parts[0], None
    return parts[0], parts[1]


def _b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _der_to_raw_ecdsa(sig: bytes) -> bytes:
    if not sig or sig[0] != 0x30:
        raise ValueError("Invalid DER signature header")
    idx = 2 if sig[1] < 0x80 else 2 + (sig[1] & 0x7F)
    if sig[idx] != 0x02:
        raise ValueError("Invalid DER R marker")
    r_len = sig[idx + 1]
    r = sig[idx + 2 : idx + 2 + r_len].lstrip(b"\x00")
    idx = idx + 2 + r_len
    if sig[idx] != 0x02:
        raise ValueError("Invalid DER S marker")
    s_len = sig[idx + 1]
    s = sig[idx + 2 : idx + 2 + s_len].lstrip(b"\x00")
    return r.rjust(32, b"\x00") + s.rjust(32, b"\x00")


class SlidingWindowLimiter:
    def __init__(self, time_fn: Callable[[], float] = time.monotonic) -> None:
        self._time = time_fn
        self._lock = threading.Lock()
        self._ip_hits: Dict[str, Deque[float]] = defaultdict(deque)
        self._email_hits: Dict[str, Deque[float]] = defaultdict(deque)

    def _prune_and_check(self, bucket: Deque[float], now: float, window: float, limit: int) -> bool:
        cutoff = now - window
        while bucket and bucket[0] <= cutoff:
            bucket.popleft()
        return len(bucket) < limit

    def allow(self, ip: str, email: str) -> Tuple[bool, str]:
        now = self._time()
        with self._lock:
            ip_q = self._ip_hits[ip]
            if not self._prune_and_check(ip_q, now, IP_WINDOW_SEC, IP_MAX_REQUESTS):
                return False, "請求過於頻繁，請於 10 分鐘後再試。"
            email_q = self._email_hits[email]
            if not self._prune_and_check(email_q, now, EMAIL_WINDOW_SEC, EMAIL_MAX_REQUESTS):
                return False, "此電郵已於 1 小時內申請多次，請先查收收件箱及垃圾郵件夾。"
            ip_q.append(now)
            email_q.append(now)
            return True, ""


class AppStoreConnectClient:
    def __init__(self, key_id: str, issuer_id: str, key_path: str, app_id: str, external_group_id: str) -> None:
        self.key_id = key_id
        self.issuer_id = issuer_id
        self.key_path = key_path
        self.app_id = app_id
        self.external_group_id = external_group_id
        self._jwt_lock = threading.Lock()
        self._cached_jwt: Optional[str] = None
        self._jwt_exp: float = 0.0

    def _get_jwt(self) -> str:
        now = time.time()
        with self._jwt_lock:
            if self._cached_jwt and now < self._jwt_exp - 60:
                return self._cached_jwt
            header = {"alg": "ES256", "kid": self.key_id, "typ": "JWT"}
            exp = int(now) + 900
            payload = {
                "iss": self.issuer_id,
                "iat": int(now),
                "exp": exp,
                "aud": "appstoreconnect-v1",
            }
            signing_input = (
                f"{_b64u(json.dumps(header, separators=(',', ':')).encode())}."
                f"{_b64u(json.dumps(payload, separators=(',', ':')).encode())}"
            ).encode("ascii")
            der = subprocess.check_output(
                ["openssl", "dgst", "-sha256", "-sign", self.key_path],
                input=signing_input,
                timeout=10,
            )
            token = signing_input.decode("ascii") + "." + _b64u(_der_to_raw_ecdsa(der))
            self._cached_jwt = token
            self._jwt_exp = float(exp)
            return token

    def request(self, method: str, path: str, body: Optional[Dict[str, Any]] = None) -> Tuple[int, Dict[str, Any]]:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {
            "Authorization": f"Bearer {self._get_jwt()}",
            "Accept": "application/json",
        }
        if data is not None:
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(f"{ASC_BASE}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=20) as resp:
                raw = resp.read().decode("utf-8")
                return resp.status, (json.loads(raw) if raw else {})
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8", errors="replace")
            try:
                parsed = json.loads(raw) if raw.startswith("{") else {"raw": raw[:300]}
            except json.JSONDecodeError:
                parsed = {"raw": raw[:300]}
            return exc.code, parsed


class InviteService:
    def __init__(
        self,
        asc: Any,
        app_id: str,
        external_group_id: str,
        limiter: Optional[SlidingWindowLimiter] = None,
        time_fn: Callable[[], float] = time.monotonic,
        logger: Optional[Callable[[str], None]] = None,
    ) -> None:
        self.asc = asc
        self.app_id = app_id
        self.external_group_id = external_group_id
        self.limiter = limiter or SlidingWindowLimiter(time_fn=time_fn)
        self._time = time_fn
        self._log = logger or (lambda msg: print(msg, file=sys.stderr, flush=True))
        self._status_lock = threading.Lock()
        self._status_cache: Optional[Dict[str, Any]] = None
        self._status_cached_at: float = 0.0

    def get_status(self, force_refresh: bool = False) -> Dict[str, Any]:
        now = self._time()
        with self._status_lock:
            if not force_refresh and self._status_cache and (now - self._status_cached_at) < STATUS_CACHE_TTL_SEC:
                return self._status_cache

        st_grp, grp_data = self.asc.request("GET", f"/v1/betaGroups/{self.external_group_id}")
        public_link = None
        if st_grp == 200:
            ga = (grp_data.get("data") or {}).get("attributes") or {}
            if ga.get("publicLinkEnabled") and ga.get("publicLink"):
                public_link = ga.get("publicLink")

        st_b, b_data = self.asc.request(
            "GET",
            f"/v1/builds?filter[app]={urllib.parse.quote(self.app_id)}&filter[processingState]=VALID"
            "&sort=-uploadedDate&limit=10&include=preReleaseVersion,buildBetaDetail,betaAppReviewSubmission",
        )
        version = None
        build_number = None
        external_state = "UNKNOWN"
        beta_review_state = None
        ready = False
        if st_b == 200:
            builds = b_data.get("data") or []
            inc = {(item.get("type"), item.get("id")): item for item in (b_data.get("included") or [])}
            if builds:
                b = builds[0]
                build_number = (b.get("attributes") or {}).get("version")
                rel = b.get("relationships") or {}
                prv_ref = (rel.get("preReleaseVersion") or {}).get("data")
                if prv_ref:
                    version = ((inc.get(("preReleaseVersions", prv_ref.get("id"))) or {}).get("attributes") or {}).get("version")
                bbd_ref = (rel.get("buildBetaDetail") or {}).get("data")
                if bbd_ref:
                    external_state = (
                        ((inc.get(("buildBetaDetails", bbd_ref.get("id"))) or {}).get("attributes") or {}).get("externalBuildState")
                        or "UNKNOWN"
                    )
                bar_ref = (rel.get("betaAppReviewSubmission") or {}).get("data")
                if bar_ref:
                    beta_review_state = (
                        ((inc.get(("betaAppReviewSubmissions", bar_ref.get("id"))) or {}).get("attributes") or {}).get("betaReviewState")
                    )
            for candidate in builds:
                c_attrs = candidate.get("attributes") or {}
                if c_attrs.get("expired"):
                    continue
                c_rel = candidate.get("relationships") or {}
                c_bbd = (c_rel.get("buildBetaDetail") or {}).get("data")
                if not c_bbd:
                    continue
                c_state = (
                    ((inc.get(("buildBetaDetails", c_bbd.get("id"))) or {}).get("attributes") or {}).get("externalBuildState")
                )
                if c_state in ("IN_BETA_TESTING", "BETA_APPROVED"):
                    ready = True
                    break
        payload = {
            "ok": True,
            "appName": "Workspace Pilot",
            "version": version,
            "buildNumber": build_number,
            "externalBuildState": external_state,
            "betaReviewState": beta_review_state,
            "publicLink": public_link,
            "readyForImmediateEmail": ready,
        }
        with self._status_lock:
            self._status_cache = payload
            self._status_cached_at = now
        return payload

    def invite(self, ip: str, payload: Dict[str, Any]) -> Tuple[int, Dict[str, Any]]:
        honeypot = payload.get("website")
        if isinstance(honeypot, str) and honeypot.strip():
            # Pretend success silently for bots.
            return 200, {
                "ok": True,
                "state": "queued_pending_review",
                "message": "已收到申請，請稍後查收電郵。",
                "publicLink": None,
            }

        email = validate_email(payload.get("email"))
        if not email:
            return 400, {"ok": False, "message": "請輸入有效的電郵地址（例如 name@company.com）。"}

        first_name, last_name = split_name(payload.get("name"))
        allowed, err_msg = self.limiter.allow(ip, email)
        if not allowed:
            self._log(f"[invite] rate_limited email={mask_email(email)}")
            return 429, {"ok": False, "message": err_msg}

        try:
            status = self.get_status()
        except Exception as exc:
            self._log(f"[invite] status_error={type(exc).__name__}")
            status = {"externalBuildState": "UNKNOWN", "publicLink": None, "readyForImmediateEmail": False}

        ready_now = bool(status.get("readyForImmediateEmail"))
        public_link = status.get("publicLink")

        attrs: Dict[str, Any] = {"email": email}
        if first_name:
            attrs["firstName"] = first_name
        if last_name:
            attrs["lastName"] = last_name

        st, res = self.asc.request(
            "POST",
            "/v1/betaTesters",
            {
                "data": {
                    "type": "betaTesters",
                    "attributes": attrs,
                    "relationships": {
                        "betaGroups": {
                            "data": [{"type": "betaGroups", "id": self.external_group_id}],
                        }
                    },
                }
            },
        )

        tester_id: Optional[str] = None
        if st in (200, 201):
            tester_id = (res.get("data") or {}).get("id")
        elif st == 409:
            q_email = urllib.parse.quote(email, safe="")
            st_find, found = self.asc.request("GET", f"/v1/betaTesters?filter[email]={q_email}&limit=5")
            if st_find == 200 and (found.get("data") or []):
                tester_id = found["data"][0].get("id")
                if tester_id:
                    st_rel, _ = self.asc.request(
                        "POST",
                        f"/v1/betaGroups/{self.external_group_id}/relationships/betaTesters",
                        {"data": [{"type": "betaTesters", "id": tester_id}]},
                    )
                    if st_rel not in (200, 204, 409):
                        self._log(f"[invite] attach_failed email={mask_email(email)} status={st_rel}")
                        return 502, {"ok": False, "message": "加入測試群組失敗，請稍後重試。"}
            else:
                self._log(f"[invite] conflict_lookup_failed email={mask_email(email)} status={st_find}")
                return 502, {"ok": False, "message": "暫時無法建立測試邀請，請稍後重試。"}
        else:
            err_detail = ((res.get("errors") or [{}])[0] or {}).get("detail", "")
            self._log(f"[invite] create_failed email={mask_email(email)} status={st} detail={err_detail[:80]}")
            return 502, {"ok": False, "message": "Apple TestFlight 服務暫時繁忙，請稍後再試。"}

        if ready_now and tester_id:
            st_inv, inv_res = self.asc.request(
                "POST",
                "/v1/betaTesterInvitations",
                {
                    "data": {
                        "type": "betaTesterInvitations",
                        "relationships": {
                            "app": {"data": {"type": "apps", "id": self.app_id}},
                            "betaTester": {"data": {"type": "betaTesters", "id": tester_id}},
                        },
                    }
                },
            )
            if st_inv not in (200, 201, 409, 422):
                err_detail = ((inv_res.get("errors") or [{}])[0] or {}).get("detail", "")
                self._log(f"[invite] send_email_warn email={mask_email(email)} status={st_inv} detail={err_detail[:80]}")
            self._log(f"[invite] invited email={mask_email(email)} create_status={st} inv_status={st_inv}")
            return 200, {
                "ok": True,
                "state": "invited",
                "message": "已向此電郵發送 TestFlight 邀請信，請查收收件箱（或垃圾郵件夾）並點擊連結加入。",
                "publicLink": public_link,
            }

        self._log(f"[invite] queued email={mask_email(email)} create_status={st}")
        return 200, {
            "ok": True,
            "state": "queued_pending_review",
            "message": "已登記至 Workspace Pilot 外部測試名單；待 Apple 完成首次 Beta 審核後，系統將自動向此電郵發送 TestFlight 邀請連結。",
            "publicLink": public_link,
        }


def make_handler(service: InviteService):
    class InviteHTTPHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: Any) -> None:
            # Suppress default stdout request logs containing client details.
            return

        def _client_ip(self) -> str:
            for hdr in ("CF-Connecting-IP", "X-Real-IP"):
                val = self.headers.get(hdr, "").strip()
                if val:
                    return val.split(",", 1)[0].strip()
            return self.client_address[0] if self.client_address else "unknown"

        def _send_json(self, code: int, data: Dict[str, Any]) -> None:
            raw = json.dumps(data, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:
            path = urllib.parse.urlsplit(self.path).path
            if path == "/workspace_pilot/api/health":
                self._send_json(200, {"ok": True})
                return
            if path == "/workspace_pilot/api/testflight/status":
                try:
                    self._send_json(200, service.get_status())
                except Exception as exc:
                    print(f"[status] error={type(exc).__name__}", file=sys.stderr, flush=True)
                    self._send_json(502, {"ok": False, "message": "暫時未能讀取 TestFlight 狀態。"})
                return
            self._send_json(404, {"ok": False, "message": "Not found"})

        def do_POST(self) -> None:
            path = urllib.parse.urlsplit(self.path).path
            if path != "/workspace_pilot/api/testflight/invite":
                self._send_json(404, {"ok": False, "message": "Not found"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self._send_json(400, {"ok": False, "message": "無效的請求長度。"})
                return
            if length <= 0 or length > MAX_BODY_BYTES:
                self._send_json(400, {"ok": False, "message": "請求內容格式無效或超出限制。"})
                return
            try:
                body = json.loads(self.rfile.read(length).decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError):
                self._send_json(400, {"ok": False, "message": "請求內容必須為有效 JSON。"})
                return
            if not isinstance(body, dict):
                self._send_json(400, {"ok": False, "message": "請求內容必須為 JSON 物件。"})
                return
            code, resp = service.invite(self._client_ip(), body)
            self._send_json(code, resp)

    return InviteHTTPHandler


def main() -> None:
    required = ["ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH", "WORKSPACE_PILOT_APP_ID", "WORKSPACE_PILOT_EXTERNAL_GROUP_ID"]
    missing = [k for k in required if not os.environ.get(k, "").strip()]
    if missing:
        raise SystemExit(f"Missing required env vars: {', '.join(missing)}")

    bind_host = os.environ.get("BIND_HOST", "127.0.0.1")
    port = int(os.environ.get("PORT", "8793"))
    asc = AppStoreConnectClient(
        key_id=os.environ["ASC_KEY_ID"].strip(),
        issuer_id=os.environ["ASC_ISSUER_ID"].strip(),
        key_path=os.environ["ASC_KEY_PATH"].strip(),
        app_id=os.environ["WORKSPACE_PILOT_APP_ID"].strip(),
        external_group_id=os.environ["WORKSPACE_PILOT_EXTERNAL_GROUP_ID"].strip(),
    )
    service = InviteService(
        asc=asc,
        app_id=os.environ["WORKSPACE_PILOT_APP_ID"].strip(),
        external_group_id=os.environ["WORKSPACE_PILOT_EXTERNAL_GROUP_ID"].strip(),
    )
    server = ThreadingHTTPServer((bind_host, port), make_handler(service))
    print(f"workspace-pilot-tf-api listening on http://{bind_host}:{port}", file=sys.stderr, flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
