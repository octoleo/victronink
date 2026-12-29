"""Single-process victronink pairing and display service."""
from __future__ import annotations

import asyncio
from collections import deque
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass, field
from hashlib import sha256
import json
import logging
import os
import secrets
import time
from urllib.parse import urlparse
from weakref import WeakValueDictionary

from cryptography.fernet import Fernet, InvalidToken
from fastapi import FastAPI, Form, HTTPException, Request, Response
from fastapi.responses import JSONResponse, RedirectResponse

from database import open_database
from display import Display
import phone
from provider import Challenge, Demo, ISSUER, ProviderError, Victron, installations

PAIR_SECONDS, MANAGE_SECONDS = 600, 300
COOKIE = "energy_session"


def secret():
    return secrets.token_urlsafe(32)


def digest(value):
    return sha256(value.encode()).hexdigest()


def bearer(request):
    method, _, token = request.headers.get("authorization", "").partition(" ")
    if method.lower() != "bearer" or not token or len(token) > 256:
        raise HTTPException(401, "reconnect_required")
    return digest(token)


def clock():
    return int(time.time())


@dataclass
class Session:
    ref: str
    expires: int
    revision: str | None = None
    csrf: str = field(default_factory=secret)
    login: Challenge | None = None
    sites: dict | None = None
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)

    @property
    def manage(self):
        return self.revision is not None


class Service:
    def __init__(self, provider, filename, key):
        self.provider = provider
        self.box = Fernet(key)
        self.db = open_database(filename)
        # Never overwrite live authorization records under a wrong key.
        with self.db:
            self.db.execute("INSERT INTO settings(name,value) VALUES ('key-check',?) ON CONFLICT(name) DO NOTHING",
                            (self.box.encrypt(b"victronink-1"),))
            check = self.db.execute("SELECT value FROM settings WHERE name='key-check'").fetchone()["value"]
        try:
            self.box.decrypt(check)
        except InvalidToken:
            self.db.close()
            raise RuntimeError("ENERGY_KEY does not match this database.") from None
        # Browser sessions are memory-only, so release unfinished logins on restart.
        with self.db:
            self.db.execute("UPDATE pending SET expires=0")
            self.db.execute("UPDATE readers SET phone=NULL WHERE status='pending'")
        self.sessions = {}
        self.links = {}
        self.limits = {}
        self.locks = WeakValueDictionary()
        self.display = Display()

    def lock(self, ref):
        return self.locks.setdefault(ref, asyncio.Lock())

    def seal(self, value):
        return self.box.encrypt(json.dumps(value).encode())

    def unseal(self, value):
        return json.loads(self.box.decrypt(value))

    def limit(self, request, purpose, count, period=60):
        # Apply proxy header handling only to explicitly trusted proxy IPs.
        key = (request.client.host if request.client else "unknown", purpose)
        now = clock()
        if key not in self.limits and len(self.limits) >= 10_000:
            raise HTTPException(429, "busy", headers={"Retry-After": "60"})
        times = self.limits.setdefault(key, deque())
        while times and times[0] <= now - period:
            times.popleft()
        if len(times) >= count:
            raise HTTPException(429, "slow_down", headers={"Retry-After": str(period)})
        times.append(now)

    def row(self, ref):
        return self.db.execute("SELECT * FROM readers WHERE ref=?", (ref,)).fetchone()

    def reader(self, request):
        row = self.db.execute("SELECT * FROM readers WHERE token=?", (bearer(request),)).fetchone()
        if not row or (row["status"] != "active" and (
                row["status"] != "approved" or row["expires"] <= clock())):
            raise HTTPException(401, "reconnect_required")
        return row

    def paired(self, request, ref):
        proof = bearer(request)
        row = self.row(digest(ref))
        if not row or not row["proof"] or not secrets.compare_digest(proof, row["proof"]):
            raise HTTPException(401, "invalid_pairing")
        return row

    def queue(self, credential):
        if credential:
            self.db.execute("INSERT INTO revocations(credential,due) VALUES (?,?)",
                            (credential, clock()))

    def remove(self, row, status=None):
        # Called inside a local transaction. No remote dependency for revocation.
        self.queue(row["credential"])
        self.db.execute("UPDATE pending SET expires=0 WHERE ref=?", (row["ref"],))
        if status:
            self.db.execute("""UPDATE readers SET status=?,token=NULL,delivery=NULL,
                credential=NULL,site=NULL,name=NULL,phone=NULL WHERE ref=?""", (status, row["ref"]))
        else:
            self.db.execute("DELETE FROM readers WHERE ref=?", (row["ref"],))
        if row["revision"]:
            self.display.invalidate(row["revision"])

    def open_phone(self, session):
        if len(self.sessions) >= 2000:
            raise HTTPException(429)
        key = secret()
        self.sessions[digest(key)] = session
        response = RedirectResponse("/phone", status_code=303)
        response.set_cookie(COOKIE, key, max_age=max(1, session.expires-clock()), httponly=True,
                            samesite="lax", secure=self.provider.origin.startswith("https://"))
        return response

    def check(self, request, csrf=None):
        sid = digest(request.cookies.get(COOKIE, ""))
        s = self.sessions.get(sid)
        if not s or s.expires <= clock():
            raise HTTPException(410, "This session has expired.")
        if csrf is not None and (
            not secrets.compare_digest(s.csrf.encode(), csrf.encode()) or
            request.headers.get("origin", self.provider.origin) != self.provider.origin
        ):
            raise HTTPException(403, "Request could not be verified.")
        row = self.row(s.ref)
        if s.manage:
            valid = row and row["status"] == "active" and s.revision == row["revision"]
        else:
            valid = row and row["status"] == "pending" and row["phone"] in (None, sid)
        if not valid:
            raise HTTPException(410, "This reader connection has changed.")
        return sid, s, row

    def finish(self, sid):
        self.sessions.pop(sid, None)
        self.db.execute("UPDATE pending SET expires=0 WHERE sid=?", (sid,))

    async def cleanup(self):
        now = clock()
        with self.db:
            for sid, session in list(self.sessions.items()):
                if session.expires <= now:
                    self.finish(sid)
            for key, s in list(self.links.items()):
                if s.expires <= now:
                    self.links.pop(key)
            for row in self.db.execute(
                "SELECT * FROM readers WHERE status IN ('approved','pending') AND expires<=?", (now,)
            ).fetchall():
                self.remove(row, "expired")
            self.db.execute("DELETE FROM readers WHERE status IN ('expired','denied') AND expires<=?",
                            (now - PAIR_SECONDS,))
            self.db.execute("""INSERT INTO revocations(credential,due)
                             SELECT credential,? FROM pending WHERE expires<=?""", (now, now))
            self.db.execute("DELETE FROM pending WHERE expires<=?", (now,))
        self.limits = {k: q for k, q in self.limits.items() if q and q[-1] > now-60}

        for record in self.db.execute("SELECT * FROM revocations WHERE due<=? LIMIT 10", (now,)).fetchall():
            try:
                async with asyncio.timeout(10):
                    await self.provider.revoke(self.unseal(record["credential"]))
            except Exception:
                if record["attempts"] < 4:
                    with self.db:
                        self.db.execute("UPDATE revocations SET attempts=attempts+1, due=? WHERE id=?",
                                        (now + 60 * (2 ** record["attempts"]), record["id"]))
                    continue
                logging.warning("Could not confirm remote revocation after retries")
            with self.db:
                self.db.execute("DELETE FROM revocations WHERE id=?", (record["id"],))

    async def janitor(self):
        while True:
            try:
                await self.cleanup()
            except Exception:
                logging.error("Session cleanup failed")
            await asyncio.sleep(5)


def build(service):
    db, provider = service.db, service.provider
    demo, origin = provider.demo, provider.origin

    @asynccontextmanager
    async def lifespan(app):
        job = asyncio.create_task(service.janitor())
        try:
            yield
        finally:
            job.cancel()
            with suppress(asyncio.CancelledError):
                await job
            db.close()

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

    @app.middleware("http")
    async def safe_headers(request, call_next):
        try:
            response = await call_next(request)
        except Exception:
            logging.error("Service request failed")
            if request.url.path.startswith("/v1/"):
                response = JSONResponse({"detail": "unavailable"}, 503, headers={"Retry-After": "60"})
            else:
                response = phone.page("Temporarily unavailable",
                                      "<p>Start a new connection from your reader.</p>", demo, 503)
        response.headers.update({
            "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; "
                                       "form-action 'self' https://mcp.victronenergy.com; "
                                       "base-uri 'none'; frame-ancestors 'none'",
            "X-Content-Type-Options": "nosniff",
        })
        return response

    @app.exception_handler(HTTPException)
    async def error_page(request, error):
        if request.url.path.startswith("/v1/"):
            return JSONResponse({"detail": error.detail}, error.status_code, headers=error.headers)
        return phone.page("Couldn’t continue", "<p>Open a new QR code on your reader and try again.</p>",
                          demo, error.status_code)

    @app.exception_handler(ProviderError)
    async def provider_error(request, error):
        if not request.url.path.startswith("/v1/"):
            return phone.page("Connection unavailable",
                              "<p>Use your reader to start a new connection.</p>", demo, error.status)
        return JSONResponse({"detail": "reconnect_required" if error.status == 403 else "unavailable"},
                            error.status, headers={"Retry-After": str(error.retry)})

    @app.get("/health")
    async def health():
        db.execute("SELECT 1")
        return {"status": "ok", "demo": demo}

    @app.post("/v1/pairings")
    async def new(request: Request):
        service.limit(request, "pair", 12)
        key, proof, code = secret(), secret(), f"{secrets.randbelow(1000000):06d}"
        with db:
            db.execute("INSERT INTO readers(ref,proof,code,expires,status) VALUES (?,?,?,?,'pending')",
                       (digest(key), digest(proof), code, clock()+PAIR_SECONDS))
        return {"id": key, "code": code, "phone_url": f"{origin}/pair/{key}", "poll_token": proof,
                "expires_in": PAIR_SECONDS, "interval": 5}

    @app.get("/v1/pairings/{ref}")
    async def poll(request: Request, ref: str):
        service.limit(request, "poll", 240)
        row = service.paired(request, ref)
        return {"status": row["status"] if row["expires"] > clock() else "expired"}

    @app.post("/v1/pairings/{ref}/claim")
    async def claim(request: Request, ref: str):
        service.limit(request, "claim", 60)
        row = service.paired(request, ref)
        if row["expires"] <= clock():
            raise HTTPException(410, "expired")
        if row["status"] != "approved":
            raise HTTPException(409, row["status"])
        return {"reader_token": service.unseal(row["delivery"])}

    @app.delete("/v1/pairings/{ref}")
    async def cancel(request: Request, ref: str):
        row = service.paired(request, ref)
        with db:
            service.remove(row, "denied")
        return Response(status_code=204)

    @app.get("/v1/display")
    async def display(request: Request):
        ref = service.reader(request)["ref"]
        service.limit(request, "display_" + ref, 12)
        async with service.lock(ref):
            row = service.reader(request)
            if row["status"] == "approved":
                with db:
                    db.execute("""UPDATE readers SET status='active',proof=NULL,delivery=NULL,
                               phone=NULL,code=NULL WHERE ref=?""", (ref,))
            async with asyncio.timeout(20):
                credential = service.unseal(row["credential"])
                renewed = await provider.renew(credential)
                if renewed != credential:
                    with db:
                        updated = db.execute("""UPDATE readers SET credential=? WHERE ref=?
                                             AND revision=? AND credential=?""",
                                             (service.seal(renewed), ref, row["revision"], row["credential"]))
                        if updated.rowcount != 1:
                            raise HTTPException(401, "reconnect_required")
                snapshot = await service.display.fetch(
                    provider, renewed, id_site=row["site"], site_name=row["name"],
                    binding_revision=row["revision"])
            response = JSONResponse(snapshot)
            if len(response.body) > 16384:
                raise ProviderError()
            return response

    @app.post("/v1/reader/management-link")
    async def management(request: Request):
        row = service.reader(request)
        if row["status"] != "active":
            raise HTTPException(409, "activate_first")
        service.limit(request, "manage", 15)
        key = secret()
        service.links[digest(key)] = Session(row["ref"], clock()+MANAGE_SECONDS, row["revision"])
        return {"phone_url": f"{origin}/manage/{key}", "expires_in": MANAGE_SECONDS}

    @app.delete("/v1/reader")
    async def delete(request: Request):
        async with service.lock(service.reader(request)["ref"]):
            with db:
                service.remove(service.reader(request))
        return Response(status_code=204)

    @app.get("/pair/{key}")
    async def pair(key: str, request: Request):
        service.limit(request, "scan", 60)
        row = service.row(digest(key))
        if not row or row["status"] != "pending" or row["expires"] <= clock():
            raise HTTPException(410)
        if row["phone"] and row["phone"] == digest(request.cookies.get(COOKIE, "")):
            return RedirectResponse("/phone", 303)
        return service.open_phone(Session(row["ref"], row["expires"]))

    @app.get("/manage/{key}")
    async def manage(key: str):
        session = service.links.pop(digest(key), None)
        if not session or session.expires <= clock():
            raise HTTPException(410)
        return service.open_phone(session)

    @app.get("/phone")
    async def home(request: Request):
        _, s, row = service.check(request)
        return phone.start(s, row, demo) if s.sites is None else phone.choose(s, row, demo)

    @app.post("/phone/connect")
    async def connect(request: Request, csrf: str = Form()):
        _, s, _ = service.check(request, csrf)
        async with s.lock:
            sid, s, row = service.check(request, csrf)
            if s.sites is not None or s.login:
                return RedirectResponse("/phone", 303)
            if not s.manage:
                with db:
                    db.execute("UPDATE readers SET phone=? WHERE ref=?", (sid, row["ref"]))
            s.login = await provider.begin(sid)
            return RedirectResponse(s.login.location, 303)

    @app.get("/oauth/callback")
    async def callback(request: Request, state: str, code: str = "", error: str = "", iss: str = ""):
        sid, s, _ = service.check(request)
        async with s.lock:
            service.check(request)
            if (not s.login or not secrets.compare_digest(state.encode(), s.login.state.encode())
                    or iss and iss != ISSUER):
                raise HTTPException(400)
            if error or not code:
                with db:
                    service.finish(sid)
                    if not s.manage:
                        service.remove(service.row(s.ref), "denied")
                return phone.page("Connection cancelled", "<p>Return to your reader.</p>", demo)
            login, s.login = s.login, None
            async with asyncio.timeout(18):
                grant = await login.complete(str(request.url), sid)
                sealed = service.seal(grant)
                try:
                    service.check(request)
                    with db:
                        db.execute("INSERT INTO pending VALUES(?,?,?,?)", (sid, s.ref, s.expires, sealed))
                    s.sites = await installations(provider, grant)
                    service.check(request)
                except BaseException:
                    with db:
                        db.execute("DELETE FROM pending WHERE sid=?", (sid,))
                        service.queue(sealed)
                        service.finish(sid)
                        if not s.manage:
                            db.execute("UPDATE readers SET phone=NULL WHERE ref=? AND phone=?", (s.ref, sid))
                    raise
            return RedirectResponse("/phone", 303)

    @app.post("/phone/confirm")
    async def confirm(request: Request, csrf: str = Form(), choice: int = Form()):
        sid, s, _ = service.check(request, csrf)
        async with s.lock, service.lock(s.ref):
            _, _, row = service.check(request, csrf)
            if not s.sites or not 0 <= choice < len(s.sites):
                raise HTTPException(400)
            site = list(s.sites)[choice]
            pending = db.execute("SELECT credential FROM pending WHERE sid=?", (sid,)).fetchone()
            if not pending:
                raise HTTPException(410)
            grant = service.unseal(pending["credential"])
            async with asyncio.timeout(18):
                grant = await provider.renew(grant)
                service.check(request)
                with db:
                    db.execute("UPDATE pending SET credential=? WHERE sid=?", (service.seal(grant), sid))
                fresh = await installations(provider, grant)
            service.check(request)
            if site not in fresh:
                raise HTTPException(403)
            with db:
                if s.manage:
                    service.queue(row["credential"])
                    service.display.invalidate(row["revision"])
                else:
                    reader = secret()
                    db.execute("UPDATE readers SET token=?,delivery=?,status='approved' WHERE ref=?",
                               (digest(reader), service.seal(reader), s.ref))
                db.execute("""UPDATE readers SET site=?,name=?,credential=?,revision=?,phone=NULL
                              WHERE ref=?""", (site, fresh[site], service.seal(grant), secret(), s.ref))
                db.execute("DELETE FROM pending WHERE sid=?", (sid,))
                service.finish(sid)
            return phone.page("Installation selected",
                              "<p>Return to your reader. You can now close this page.</p>", demo)

    @app.post("/phone/cancel")
    async def decline(request: Request, csrf: str = Form()):
        sid, s, _ = service.check(request, csrf)
        async with s.lock:
            _, _, row = service.check(request, csrf)
            with db:
                service.finish(sid)
                if not s.manage:
                    service.remove(row, "denied")
        return phone.page("Cancelled", "<p>You can close this page.</p>", demo)

    @app.post("/phone/disconnect")
    async def disconnect(request: Request, csrf: str = Form()):
        sid, s, _ = service.check(request, csrf)
        if not s.manage:
            raise HTTPException(403)
        async with s.lock, service.lock(s.ref):
            _, _, row = service.check(request, csrf)
            with db:
                service.finish(sid)
                service.remove(row)
        return phone.page("Reader disconnected", "<p>Reader access has been removed.</p>", demo)

    return app


def create_app():
    # Deliberately no implicit fixture/production fallback.
    os.umask(0o077)
    # Keep dependency diagnostics from printing request URLs and upstream data.
    for name in ("mcp", "httpx", "httpcore", "httpx2", "httpcore2", "uvicorn.access"):
        logger = logging.getLogger(name)
        logger.handlers = [logging.NullHandler()]
        logger.propagate = False
    mode = os.environ.get("ENERGY_MODE")
    origin = os.environ.get("ENERGY_ORIGIN", "http://127.0.0.1:8000").rstrip("/")
    parsed = urlparse(origin)
    if not parsed.hostname or parsed.path or parsed.query or parsed.fragment or parsed.username is not None:
        raise RuntimeError("ENERGY_ORIGIN must be a bare origin.")
    if mode == "demo" and parsed.scheme in ("http", "https") and parsed.hostname in ("localhost", "127.0.0.1", "::1"):
        return build(Service(Demo(origin), ":memory:", Fernet.generate_key()))
    if mode != "victron" or parsed.scheme != "https":
        raise RuntimeError("Choose demo on loopback or victron with an HTTPS origin.")
    key = os.environ["ENERGY_KEY"]
    registration = os.getenv("VRM_REGISTRATION_FILE")
    if registration:
        from register import load_registration
        if any(os.getenv(k) for k in ("VRM_CLIENT_ID", "VRM_CLIENT_SECRET", "VRM_AUTH_METHOD")):
            raise RuntimeError("Use either VRM_REGISTRATION_FILE or individual OAuth settings.")
        try:
            client_id, secret_value, method = load_registration(registration, origin)
        except (ValueError, OSError, TypeError, OverflowError):
            raise RuntimeError("Registration unavailable. Check permissions, origin and expiry.") from None
    else:
        client_id = os.environ["VRM_CLIENT_ID"]
        method, secret_value = os.getenv("VRM_AUTH_METHOD"), os.getenv("VRM_CLIENT_SECRET")
    if not key or not client_id:
        raise RuntimeError("Both ENERGY_KEY and VRM_CLIENT_ID are required.")
    if method is not None and (
        method not in ("client_secret_basic", "client_secret_post", "none") or
        (method == "none") == bool(secret_value)
    ):
        raise RuntimeError("VRM_AUTH_METHOD does not match the client credential type.")
    provider = Victron(origin, client_id, secret_value, method)
    filename = os.environ.get("ENERGY_DB", "victronink.sqlite3")
    return build(Service(provider, filename, key))
