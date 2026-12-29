"""Reader → production Worker in workerd → simulated Victron → reader dashboard."""
import json
import re
import subprocess
import unittest
from urllib.parse import parse_qs, urlencode, urlsplit

from oauth_flow import CLIENT, CODE, OAuthBase, ORIGIN, VIC
from reader_host import ROOT

BRIDGE = """
import { createInterface } from 'node:readline';
import { worker } from './worker/support/local.js';
let close;
const fetch = worker({after: fn => {close = fn;}}, 'reader-test');
try {
  for await (const line of createInterface({input:process.stdin})) {
    const {url,...init} = JSON.parse(line);
    const res = await fetch(url, init);
    console.log(JSON.stringify([res.status, Object.fromEntries(res.headers), await res.text()]));
  }
} finally {await close();}
"""


class Handoff(OAuthBase):
    def setUp(self):
        super().setUp()
        self.node = subprocess.Popen(["node", "--input-type=module", "-e", BRIDGE],
                                     cwd=ROOT, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.addCleanup(self.stop)

    def stop(self):
        self.node.stdin.close()
        try:
            self.assertEqual(self.node.wait(timeout=10), 0)
        finally:
            self.node.stdout.close()
            if self.node.poll() is None:
                self.node.kill()
                self.node.wait()

    def worker(self, url, **options):
        self.assertTrue(url.startswith(ORIGIN + "/"))
        print(json.dumps(dict(url=url, **options)), file=self.node.stdin, flush=True)
        return json.loads(self.node.stdout.readline())

    def send_reader_request(self, path, expected):
        req = self.req(ORIGIN + path)
        status, headers, data = self.worker(req.url, method=req.method, headers=dict(req.headers), body=req.body)
        self.assertEqual(status, expected)
        self.respond(data, status, headers)

    def test_reader_and_phone(self):
        self.challenges = self.pair()
        self.send_reader_request("/pair", 201)
        link = self.g.qr
        status, headers, html = self.worker(link)
        self.assertEqual(status, 200)
        code = re.search(r"<code>([0-9]{6})</code>", html)[1]
        self.expects(code[:3] + " " + code[3:])
        self.g.advance(4)
        self.send_reader_request("/poll", 202)
        csrf = re.search(r'name="csrf" value="([^"]+)"', html)[1]
        cookie = headers["set-cookie"].split(";")[0]
        status, headers, _ = self.worker(link, method="POST", body=urlencode({"csrf": csrf}),
            headers={"cookie": cookie, "content-type": "application/x-www-form-urlencoded"})
        self.assertEqual(status, 303)
        dest = headers["location"]
        self.assertTrue(dest.startswith(VIC + "/authorize?"))
        params = parse_qs(urlsplit(dest).query)
        self.assertEqual(params["scope"], ["vrm:read"])
        self.assertEqual(params["code_challenge"], [self.challenges["code_challenge"]])
        self.assertEqual(params["client_id"], [CLIENT])
        self.assertEqual(params["redirect_uri"], [ORIGIN + "/oauth/callback"])
        # The test never visits Victron or submits a real credential.
        callback = params["redirect_uri"][0] + "?" + urlencode(dict(state=params["state"][0], code=CODE))
        status, headers, _ = self.worker(callback, headers={"cookie": cookie})
        self.assertEqual((status, headers["location"]), (303, ORIGIN + "/complete"))
        self.g.advance(4)
        self.send_reader_request("/poll", 200)
        self.check_exchange()
        self.sites()
        self.readings()
        self.g.advance(60)
        self.readings(daily=False)


if __name__ == "__main__":
    unittest.main()
