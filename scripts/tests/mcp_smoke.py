"""Shared pieces of the live smoke scripts: a stdio MCP client for the native runtime and fixture helpers."""
import base64
import json
import os
import queue
import re
import shutil
import subprocess
import tempfile
import threading
import time
from pathlib import Path

FIXTURES = Path(__file__).resolve().parent / "fixtures"


class Peer:
    def __init__(self, command, env=None):
        self.child = subprocess.Popen([str(command), "mcp"], env=env or dict(os.environ),
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.stderr = ""
        self._next = 0
        self._lines = queue.Queue()
        threading.Thread(target=self._read_out, daemon=True).start()
        threading.Thread(target=self._read_err, daemon=True).start()
        self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                    "clientInfo": {"name": "ultraterm-computer-use-smoke", "version": "1"}})
        self._send({"method": "notifications/initialized", "params": {}})

    def _read_out(self):
        for line in self.child.stdout:
            self._lines.put(line.decode("utf-8"))
        self._lines.put(None)

    def _read_err(self):
        for line in self.child.stderr:
            self.stderr = (self.stderr + line.decode("utf-8", "replace"))[-65536:]

    def _send(self, message):
        self.child.stdin.write((json.dumps({"jsonrpc": "2.0", **message}) + "\n").encode("utf-8"))
        self.child.stdin.flush()

    def request(self, method, params=None, timeout=30):
        self._next += 1
        self._send({"id": self._next, "method": method, "params": params or {}})
        deadline = time.time() + timeout
        while True:
            line = self._lines.get(timeout=max(0.1, deadline - time.time()))
            if line is None:
                raise RuntimeError(f"native MCP exited: {self.stderr}")
            message = json.loads(line)
            if message.get("id") == self._next:
                if "error" in message:
                    raise RuntimeError(json.dumps(message["error"]))
                return message["result"]

    def tool(self, app, name, args=None, error=False, match=None, timeout=30):
        """Call a tool; `error` is whether it must fail, `match` a pattern its text must contain."""
        result = self.request("tools/call", {"name": name, "arguments": {"app": app, **(args or {})}}, timeout)
        if error is not None:
            assert bool(result.get("isError")) == error, text(result)
        if match:
            assert re.search(match, text(result), re.I), text(result)
        return result

    def close(self):
        if self.child.poll() is None:
            self.child.stdin.close()
            self.child.terminate()
            try:
                self.child.wait(2)
            except subprocess.TimeoutExpired:
                self.child.kill()


def text(result):
    return "\n".join(c.get("text", "") for c in result.get("content", []) if c.get("type") == "text")


def images(result):
    return [base64.b64decode(c["data"]) for c in result.get("content", []) if c.get("type") == "image"]


def png_size(data):
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    return int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big")


def find(pattern, value, group=1):
    match = re.search(pattern, value, re.M)
    assert match, f"{pattern!r} not found in:\n{value}"
    return match.group(group)


def wait_for(predicate, timeout=10, message="fixture state timeout"):
    deadline = time.time() + timeout
    while True:
        try:
            if predicate():
                return
        except (OSError, ValueError, KeyError):
            pass  # the fixture is still writing its state file
        assert time.time() < deadline, message() if callable(message) else message
        time.sleep(0.03)


def read_json(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def workspace(prefix, parent=None):
    return Path(tempfile.mkdtemp(prefix=prefix, dir=parent)).resolve()


def build(source, output):
    subprocess.run(["swiftc", str(FIXTURES / source), "-o", str(output)], check=True)
    return output


def stop(process):
    if process and process.poll() is None:
        process.terminate()
        try:
            process.wait(3)
        except subprocess.TimeoutExpired:
            process.kill()


def cleanup(root, *processes, peers=()):
    for peer in peers:
        if peer:
            peer.close()
    for process in processes:
        stop(process)
    shutil.rmtree(root, ignore_errors=True)


def environment(root=None, **extra):
    """The runtime environment of a smoke run: no app agent, no cursor, no read-back, its own config."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("ULTRATERM_COMPUTER_USE_IMAGE_")}
    env.update({"ULTRATERM_COMPUTER_USE_DISABLE_APP_AGENT_PROXY": "1", "ULTRATERM_COMPUTER_USE_VISUAL_CURSOR": "0",
                "ULTRATERM_COMPUTER_USE_ACTION_READ_BACK": "0", "ULTRATERM_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS": "0"})
    if root:
        env["ULTRATERM_COMPUTER_USE_CONFIG_FILE"] = str(Path(root) / "config.json")
    env.update(extra)
    return env
