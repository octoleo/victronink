"""Offline Lua host for QR login, the Victron MCP reader and Worker integration tests."""
import base64
import hashlib
import secrets
from urllib.parse import urlencode, quote
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.exceptions import InvalidTag
import json
from pathlib import Path
import unittest

from lupa.lua55 import LuaRuntime, lua_type

ROOT = Path(__file__).resolve().parents[1]


class ReaderHost(unittest.TestCase):
    directory = ROOT / "reader"
    answer = None
    epoch = None

    def setUp(self):
        self.files = {}
        self.start()

    def start(self, touch=True, lock=False, locale="en", net=True, epoch=None, wifi=True):
        """Start a new reader VM without discarding previous private files."""
        vm = self.vm = LuaRuntime(unpack_returned_tuples=True)
        g = self.g = vm.globals()
        g.reader = self.directory.as_posix()
        g.touch, g.lock, g.network, g.wifi = touch, lock, net, wifi
        g.epoch = self.epoch if epoch is None else epoch
        g.answer = self.answer
        g.locale = locale
        messages = {}
        codes = ["en", "zh", "zh-TW"] if locale == "zh-TW" else ["en", locale]
        for code in dict.fromkeys(codes):
            language = self.directory / "lang" / f"{code}.tsv"
            if language.is_file():
                messages.update(line.split("\t") for line in language.read_text(encoding="utf-8").splitlines() if line)
        g.translations = vm.table_from(messages)
        g.read = self.files.get
        g.write = self.files.__setitem__
        g.remove = lambda k: self.files.pop(k, None)
        g.has_asset = lambda key: (self.directory / "assets" / (key + ".png")).is_file()
        g.sha256 = lambda s: hashlib.sha256(s.encode()).digest()
        g.null = object()
        g.random_bytes = secrets.token_bytes
        g.b64 = lambda data, url: (base64.urlsafe_b64encode(bytes.fromhex(data)).rstrip(b"=")
                                   if url else base64.b64encode(bytes.fromhex(data))).decode()
        g.query = lambda table: urlencode(sorted(table.items()), quote_via=quote)
        g.encrypt = lambda k, iv, plain, aad: AESGCM(bytes.fromhex(k)).encrypt(
            bytes.fromhex(iv), plain.encode(), aad.encode())

        def decrypt(key, iv, ciphertext, aad):
            try:
                return AESGCM(bytes.fromhex(key)).decrypt(bytes.fromhex(iv), bytes.fromhex(ciphertext), aad.encode())
            except InvalidTag:
                return None

        g.decrypt = decrypt

        def cast(x):
            if x is None:
                return g.null
            if isinstance(x, dict):
                return vm.table_from({k: cast(v) for k, v in x.items()})
            if isinstance(x, list):
                return vm.table_from([cast(v) for v in x])
            return x

        def plain(x):
            if x is g.null:
                return None
            if lua_type(x) != "table":
                return x
            # XTApp encodes contiguous integer keys (including {}) as arrays.
            keys = list(x.keys())
            if all(type(k) is int and 1 <= k <= len(keys) for k in keys):
                return [plain(x[i]) for i in range(1, len(keys) + 1)]
            if not all(isinstance(k, str) for k in keys):
                raise ValueError("mixed or sparse Lua table")
            return {k: plain(v) for k, v in x.items()}

        def encode(x):
            try:
                text = json.dumps(plain(x), ensure_ascii=False, allow_nan=False,
                                  separators=(",", ":"), sort_keys=True)
            except (ValueError, TypeError, RecursionError):
                return None, "invalid_argument"
            if len(text.encode()) > 262144:
                return None, "limit_exceeded"
            return text

        def invalid_number(token):
            # Python's decoder accepts NaN and Infinity unless explicitly told otherwise.
            raise ValueError(token)

        def decode(s):
            try:
                return cast(json.loads(s, parse_constant=invalid_number))
            except (ValueError, TypeError, RecursionError):
                return None, "invalid_argument"

        g.encode, g.decode = encode, decode
        vm.execute((ROOT / "tests/host.lua").read_text(encoding="utf-8"))
        entry = self.directory / ("lock.lua" if lock else "index.lua")
        vm.execute(entry.read_text(encoding="utf-8"))
        g.on_load(g.ctx)
        self.draw()

    def draw(self):
        self.g.frame()
        self.labels = list(self.g.labels.values())

    def expects(self, *parts):
        for part in parts:
            self.assertTrue(any(part in s for s in self.labels), (part, self.labels))

    def tap(self, x, y):
        self.g.tap(x, y)
        self.draw()

    def key(self, k):
        status = self.g.key(k)
        self.draw()
        return status
