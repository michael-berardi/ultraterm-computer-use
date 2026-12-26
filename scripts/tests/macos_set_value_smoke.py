#!/usr/bin/env python3
"""set_value is verified against a real AppKit receiver. Usage: <signed executable> [--ignored-only]"""
import json
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

assert sys.platform == "darwin"
APP = "OCUTextInputFixture"
root = workspace("ocu-set-value-", "/tmp")
state_path, command_path = root / "state.json", root / "command.json"
state = lambda: read_json(state_path)
env = environment(root, ULTRATERM_COMPUTER_USE_DEBUG_INPUT_FALLBACKS="1")
(root / "config.json").write_text("{}")
fixture = peer = None
serial = 0


def configure(**args):
    global serial
    serial += 1
    command_path.write_text(json.dumps({"serial": serial, **args}))
    wait_for(lambda: state()["serial"] == serial, 5)
    time.sleep(0.08)


ITEMS = [("normal", " \t中文🙂\n", False), ("normal", "", False), ("normal", "hello world", False), ("delay", "delayed", False),
         ("ignore", "new", True), ("trim", " padded ", True), ("numeric", "0015", True)]
try:
    path = build("MacOSTextInputFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_path, command_path])
    wait_for(state_path.exists, 5)
    for read_back in ["0", "1"]:
        peer = Peer(sys.argv[1], dict(env, ULTRATERM_COMPUTER_USE_ACTION_READ_BACK=read_back))
        for mode, value, error in ITEMS:
            if "--ignored-only" in sys.argv and mode != "ignore":
                continue
            configure(reset=True, target="view", valueMode=mode)
            snapshot = text(peer.tool(APP, "get_app_state", {"include_screenshot": False}))
            index = find(r"^\s*(\d+) .*Document input", snapshot)
            result = peer.tool(APP, "set_value", {"element_index": index, "value": value}, error=error)
            if error:
                assert "could not verify" in text(result), text(result)
            else:
                wait_for(lambda: state()["view"] == value, 5)
            wait_for(lambda: state()["valueWrites"] == 1, 5)
            assert state()["selectedWrites"] == 0
            print(json.dumps({"readBack": read_back, "mode": mode, "expectedError": error, "passed": True}))
        peer.close()
        peer = None
    print("Real AppKit/native MCP set_value verification passed.")
finally:
    cleanup(root, fixture, peers=[peer])
