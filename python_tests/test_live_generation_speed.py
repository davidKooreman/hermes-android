"""Synthetic native counters on the actual phone Python HTTP path, not inference."""
import importlib.util
import json
from pathlib import Path
import threading
import unittest
import urllib.request

_PATH = Path(__file__).resolve().parents[1] / 'android/local-runtime-android/src/main/python/ares_local_runtime/local_llama_server.py'
_spec = importlib.util.spec_from_file_location('phone_llama_server', _PATH)
assert _spec is not None and _spec.loader is not None
phone = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(phone)


class NumericFixtureBackend:
    def __init__(self):
        self.release = threading.Event()
        self.steps = 0

    def begin_generation(self, messages_json, **kwargs):
        self.messages_json = messages_json
        return {'ok': True, 'prompt_tokens': 7}

    def next_delta(self):
        self.steps += 1
        if self.steps == 1:
            # Deliberately unrelated text length and actual numeric counter.
            return {'ok': True, 'text': 'x', 'completion_tokens': 17, 'done': False}
        self.release.wait(10)
        return {'ok': True, 'text': '', 'completion_tokens': 23, 'done': True}

    def end_generation(self):
        return {'ok': True}

    def cancel(self):
        self.release.set()


class LiveNumericHttpTest(unittest.TestCase):
    def test_numeric_observation_arrives_before_terminal_usage(self):
        backend = NumericFixtureBackend()
        server = phone.LocalLlamaHttpServer(backend)
        server.start()
        request = urllib.request.Request(
            f'http://127.0.0.1:{server.port}/v1/chat/completions',
            data=json.dumps({'messages': [{'role': 'user', 'content': ' café\n EXACT '}], 'stream': True}).encode(),
            headers={'Authorization': f'Bearer {server.token}', 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                frames = []
                # Initial role + first step; must not wait for backend completion.
                while len(frames) < 2:
                    line = response.readline().decode()
                    if line.startswith('data: '):
                        frames.append(json.loads(line[6:]))
                self.assertFalse(backend.release.is_set())
                live = frames[-1].get('ares_generation')
                self.assertIsNotNone(live, 'base has no numeric observation before terminal')
                self.assertEqual(live['output_tokens'], 17)
                self.assertGreater(live['elapsed_s'], 0)
                self.assertEqual(live['sequence'], 1)
                self.assertEqual(live['call_id'], frames[-1]['id'])
                self.assertNotIn('usage', frames[-1])  # standard usage is terminal-only
                self.assertEqual(json.loads(backend.messages_json)[0]['content'], ' café\n EXACT ')
                backend.release.set()
                rest = response.read().decode()
                self.assertEqual(rest.count('"usage"'), 1)
                self.assertIn('"completion_tokens": 23', rest)
        finally:
            backend.release.set()
            server.stop()
