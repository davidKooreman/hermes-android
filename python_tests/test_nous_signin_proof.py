"""Scripted device server contract used by the on-phone OAuth proof."""
from __future__ import annotations

import json
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request

from tools.nous_signin_proof import DEVICE_GRANT, State, handler_for


class NousSigninProofServerTest(unittest.TestCase):
    def setUp(self):
        from http.server import ThreadingHTTPServer

        self.state = State()
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler_for(self.state, "https://provider.test"))
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.origin = f"http://127.0.0.1:{self.server.server_address[1]}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)

    def request(self, path, *, form=None):
        data = urllib.parse.urlencode(form).encode() if form is not None else None
        try:
            with urllib.request.urlopen(self.origin + path, data=data) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as error:
            with error:
                return error.code, json.loads(error.read())

    def test_browser_approval_gates_grant_and_inference(self):
        status, device = self.request("/api/oauth/device/code", form={"client_id": "scripted"})
        self.assertEqual(status, 200)
        self.assertEqual(device["user_code"], "NOUS-LOOP-42")
        self.assertTrue(device["verification_uri_complete"].startswith("https://provider.test/device"))
        status, pending = self.request("/api/oauth/token", form={
            "grant_type": DEVICE_GRANT, "device_code": "scripted-device-code",
        })
        self.assertEqual((status, pending["error"]), (400, "authorization_pending"))
        with urllib.request.urlopen(self.origin + "/approve") as response:
            self.assertIn(b"Return to Ares", response.read())
        status, grant = self.request("/api/oauth/token", form={
            "grant_type": DEVICE_GRANT, "device_code": "scripted-device-code",
        })
        self.assertEqual(status, 200)
        self.assertIn("access_token", grant)
        status, _ = self.request("/api/oauth/token", form={"grant_type": "refresh_token"})
        # No raw token logging or header fixture: the server requires its rotation header.
        self.assertEqual(status, 400)
        request = urllib.request.Request(
            self.origin + "/v1/chat/completions", data=b"{}", headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(request) as response:
            body = json.loads(response.read())
        self.assertEqual(body["choices"][0]["message"]["content"], "NOUS-SCRIPTED-CLOUD-OK")
        self.assertEqual(self.state.inference_calls, 1)


if __name__ == "__main__":
    unittest.main()
