#!/usr/bin/env python3
"""Collection gates, PNG, invalidation and recovery. Pass the normally signed app executable."""
import json
import re
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, images, read_json, text, wait_for, workspace

assert sys.platform == "darwin"
binary = sys.argv[1]
APP = "OCUObservationFixture"
root = workspace("ocu-observation-")
state_file = root / "state.json"
env = environment(root, ULTRATERM_COMPUTER_USE_DEBUG_TIMING="1")
(root / "config.json").write_text("{}")
INDEX = r"^\s*(\d+)\s+[^\n]*Read-back input(?:[\s,]|$)"
fixture = peer = None


def call(name, args, match=None):
    return peer.tool(APP, name, args, error=match is not None, match=match)


def observe(args):
    peer.stderr = ""
    result = call("get_app_state", args)
    time.sleep(0.05)
    if args.get("include_screenshot") is False:
        assert not images(result)
        assert not re.search(r"timing snapshot\.capture_(?:hw|sck) ", peer.stderr)
        assert re.search(r"timing snapshot\.tree_walk ", peer.stderr)
    else:
        assert len(images(result)) == 1 and images(result)[0][:8] == b"\x89PNG\r\n\x1a\n", text(result)
        assert re.search(r"timing snapshot\.capture_(?:hw|sck) ", peer.stderr)
    if args.get("include_ax") is False:
        assert not re.search(r"timing snapshot\.tree_walk ", peer.stderr)
        assert "Read-back input" not in text(result) and "indexes invalidated" in text(result)
    return result


try:
    path = build("MacOSObservationFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_file], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    wait_for(state_file.exists, 8)
    peer = Peer(binary, env)
    old = find(INDEX, text(observe({})))
    queried = json.loads(text(call("query", {"role": "AXTextField"})))
    assert len(queried["matches"]) == 1
    observe({"include_ax": False})
    call("set_value", {"element_index": old, "value": "bad"}, "unknown element_index")
    call("set_value", {"element_index": queried["matches"][0]["index"], "value": "bad"}, "expired|no longer available")
    ax = observe({"include_screenshot": False})
    call("click", {"x": 10, "y": 10}, "include_screenshot=false")
    call("set_value", {"element_index": find(INDEX, text(ax)), "value": "native-live-中文🙂"})
    wait_for(lambda: read_json(state_file)["text"] == "native-live-中文🙂", 8)
    for command in [["snapshot", "--include-screenshot", "false", APP],
                    ["call", "get_app_state", "--json", "--args", json.dumps({"app": APP, "include_screenshot": False})]]:
        cli = subprocess.run([binary, *command], env=env, capture_output=True, text=True, timeout=15)
        assert cli.returncode == 0, cli.stderr
        assert "include_screenshot=false" in cli.stdout
        if command[0] == "call":
            assert not images(json.loads(cli.stdout))
    print("macOS real AX/native MCP/CLI: collection gates, PNG, snapshot/query invalidation, coordinate refusal and element recovery passed.")
finally:
    cleanup(root, fixture, peers=[peer])
