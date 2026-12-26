#!/usr/bin/env python3
"""Real AppKit controls; pass an OCU executable with Accessibility access. [--baseline]"""
import subprocess
import sys

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

APP = "OCUDisabledFixture"
baseline = "--baseline" in sys.argv
root = workspace("ocu-disabled-", "/tmp")
state, command = lambda: read_json(root / "state.json"), root / "command"
fixture = peer = None


def apply(value):
    command.write_text(value)
    wait_for(lambda: state()["applied"] == value)


try:
    path = build("MacOSDisabledFixture.swift", root / APP)
    fixture = subprocess.Popen([path, root])
    wait_for((root / "state.json").exists)
    peer = Peer(sys.argv[1], environment(root))
    tree = text(peer.tool(APP, "get_app_state", {"include_screenshot": False}))
    button = find(r"(\d+) button Disabled target", tree)
    slider = find(r"(\d+) slider .*disabled-slider", tree)

    def press(**kw):
        return peer.tool(APP, "click", {"element_index": button, "click_method": "accessibility"}, **kw)

    def increment(**kw):
        return peer.tool(APP, "perform_secondary_action", {"element_index": slider, "action": "Increment"}, **kw)

    for action in [press, increment]:
        if baseline:
            action()
        else:
            action(error=True, match="is disabled, so nothing was sent")
    assert state()["clicks"] == 0 and state()["value"] == 20
    if baseline:
        print("Baseline reproduced: disabled button and slider reported success without changing state.")
    else:
        # Keep the disabled snapshot: the action must consult live AXEnabled.
        apply("enable")
        press()
        wait_for(lambda: state()["clicks"] == 1)
        increment()
        wait_for(lambda: state()["value"] > 20)
        # Observe enabled, then disable without refreshing: the converse must refuse too.
        peer.tool(APP, "get_app_state", {"include_screenshot": False})
        apply("disable")
        before = state()
        for action in [press, increment]:
            action(error=True, match="is disabled")
        assert state()["clicks"] == before["clicks"] and state()["value"] == before["value"]
        print("Disabled AppKit button/slider refused; live re-enable and disable after observation verified.")
finally:
    cleanup(root, fixture, peers=[peer])
