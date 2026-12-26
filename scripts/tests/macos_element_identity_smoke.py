#!/usr/bin/env python3
"""A changed or renamed element must be refused. Usage: <executable> [--baseline]"""
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

APP = "OCUIdentityFixture"
baseline = "--baseline" in sys.argv
root = workspace("ocu-identity-", "/tmp")
state = lambda: read_json(root / "state.json")
fixture = peer = None


def apply(value):
    (root / "command").write_text(value)
    wait_for(lambda: state()["applied"] == value)


def observe():
    return text(peer.tool(APP, "get_app_state", {"include_screenshot": False}))


try:
    path = build("MacOSIdentityFixture.swift", root / APP)
    fixture = subprocess.Popen([path, root])
    wait_for((root / "state.json").exists)
    peer = Peer(sys.argv[1], environment(root))
    alpha = lambda tree: find(r"(\d+) button Alpha", tree)
    old = alpha(observe())
    apply("swap")
    result = peer.tool(APP, "click", {"element_index": old}, error=not baseline)
    time.sleep(0.12)
    if baseline:
        assert state()["pressed"] == ["Beta"]
        print("Baseline: stale Alpha index pressed Beta.")
    else:
        assert "get_app_state again" in text(result) and state()["pressed"] == []
        peer.tool(APP, "click", {"element_index": alpha(observe())})
        wait_for(lambda: len(state()["pressed"]) == 1)
        assert state()["pressed"] == ["Alpha"]
        field = find(r"(\d+) text field .*identity-input", observe())
        for value in ["first", "second"]:
            peer.tool(APP, "set_value", {"element_index": field, "value": value})
            wait_for(lambda: state()["text"] == value)
        before, stale = len(state()["pressed"]), alpha(observe())
        apply("rename")
        peer.tool(APP, "click", {"element_index": stale}, error=True)
        assert len(state()["pressed"]) == before
        print("Changed/renamed identity refused without delivery; fresh observation and repeated native text writes passed.")
finally:
    cleanup(root, fixture, peers=[peer])
