#!/usr/bin/env python3
"""Exercise the real CLI -> app-agent path with an isolated socket namespace. Usage: <executable>
ULTRATERM_COMPUTER_USE_LIVE_SMOKE=1 also checks cross-invocation state on the observation fixture."""
import hashlib
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from mcp_smoke import build, stop, wait_for, workspace

binary = os.path.abspath(sys.argv[1])
root = workspace("ocu-cli-path-")
cwd = root / "caller 中文"
cwd.mkdir()
namespace = f"cli-path-{os.getpid()}-{int(time.time() * 1000)}"
socket_path = Path(tempfile.gettempdir()) / f"ultraterm-computer-use-agent-{hashlib.sha256(namespace.encode()).hexdigest()[:16]}.sock"
env = dict(os.environ, ULTRATERM_COMPUTER_USE_DISABLE_APP_AGENT_PROXY="0", ULTRATERM_COMPUTER_USE_AGENT_SOCKET_NAMESPACE=namespace,
           ULTRATERM_COMPUTER_USE_VISUAL_CURSOR="0", ULTRATERM_COMPUTER_USE_CONFIG_FILE=str(root / "config.json"))
(cwd / "calls 中文.json").write_text(json.dumps([{"tool": "list_apps"}]))
(cwd / "args 中文.json").write_text("{}")


def run(args, expected=0):
    result = subprocess.run([binary, *args], cwd=cwd, env=env, capture_output=True, text=True, timeout=30)
    assert result.returncode == expected, f"{' '.join(args)}\n{result.stderr}\n{result.stdout}"
    return result


try:
    run(["call", "--calls-file", "./calls 中文.json", "--sleep", "0"])
    assert socket_path.exists(), "Test did not use the app-agent socket"
    run(["call", "list_apps", "--args-file", "args 中文.json"])
    run(["call", "--calls-file", str(cwd / "calls 中文.json")])
    run(["call", "list_apps", "--args-file", "../caller 中文/args 中文.json"])
    missing = run(["call", "list_apps", "--args-file", "missing.json"], 1)
    assert str(cwd / "missing.json") in missing.stderr, missing.stderr
    # Resolving paths must not change the caller's or agent's global cwd.
    run(["call", "list_apps", "--args-file", "args 中文.json"])
    # Cross-invocation state needs a desktop with the app's grants and builds a fixture window.
    if os.environ.get("ULTRATERM_COMPUTER_USE_LIVE_SMOKE") == "1":
        state_file = root / "fixture-state.json"
        path = build("MacOSObservationFixture.swift", root / "OCUObservationFixture")
        fixture = subprocess.Popen([path, state_file], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            wait_for(state_file.exists, 6, "fixture did not start")
            state = run(["get_app_state", "--app", "OCUObservationFixture", "--include-screenshot", "false"]).stdout
            state_id = re.search(r"State-ID:\s*([0-9a-f]+)", state, re.I)
            index = re.search(r"^\s*(\d+)\s+[^\n]*Read-back input(?:[\s,]|$)", state, re.M)
            assert state_id and index, f"no State-ID or input index in:\n{state}"
            # A second, separate process must still know the first one's state: a wrong id is refused with status 7.
            click = ["click", "--app", "OCUObservationFixture", "--element-index", index[1], "--state-id"]
            assert "stale_state" in run([*click, "00000000"], 7).stderr
            fresh = subprocess.run([binary, *click, state_id[1]], cwd=cwd, env=env, capture_output=True, text=True, timeout=30)
            assert "stale_state" not in fresh.stderr, f"state was not shared across invocations:\n{fresh.stderr}"
            print("Real app-agent CLI: state_id shared across separate invocations.")
        finally:
            stop(fixture)
    print("Real app-agent CLI: relative, absolute, parent, Unicode/space paths and missing-file diagnostics passed.")
finally:
    if socket_path.exists():
        try:
            client = socket.socket(socket.AF_UNIX)
            client.settimeout(3)
            client.connect(str(socket_path))
            client.sendall(b'{"kind":"terminate"}\n')
            client.close()
        except OSError:
            pass
    shutil.rmtree(root, ignore_errors=True)
