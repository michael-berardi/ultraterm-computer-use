#!/usr/bin/env python3
"""Real AppKit receiver; pass an OCU executable with Accessibility/Screen Recording access.
Usage: <executable> [--allow-desktop-activity] [--descendant-guards]"""
import json
import re
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, images, png_size, read_json, text, wait_for, workspace

APP = "OCUHitTestFixture"
# Active desktops cannot establish whether foreground/pointer changes came from the test.
allow_activity = "--allow-desktop-activity" in sys.argv
guards = "--descendant-guards" in sys.argv
binary = next((a for a in sys.argv[1:] if not a.startswith("--")), ".build/debug/UltraTermComputerUse")
root = workspace("ocu-hit-test-")
state_path = root / "state.json"
state = lambda: read_json(state_path)
env = environment(root, ULTRATERM_COMPUTER_USE_DEBUG_INPUT_FALLBACKS="1")
fixture = peer = None
HIT = r"hit test window=\(([^,]+), ([^)]+)\) screen=\(([^,]+), ([^)]+)\) result=0"


def call(name, args=None, error=False):
    return peer.tool(APP, name, args, error=error)


try:
    path = build("MacOSHitTestFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_path] + (["--descendant-guards"] if guards else []))
    wait_for(state_path.exists, 5)
    time.sleep(0.5)
    initial = state()
    peer = Peer(binary, env)
    for cap in [4096, 300, None]:
        (root / "config.json").write_text(json.dumps({"image": {"maxLongEdgePixels": cap or 4096}}))
        result = call("get_app_state", {"include_screenshot": cap is not None})
        tree = text(result)
        row = find(r"^\s*(\d+)\s+[^\n]*Hit target row", tree)
        if guards:
            untouched = state()
            if cap is not None:
                w, h = png_size(images(result)[0])
                call("click", {"x": 500 * w / untouched["windowSize"][0], "y": 330 * h / untouched["windowSize"][1]})
                time.sleep(0.15)
                assert state()["closeAttempts"] == 0, "Blank coordinate click pressed Close"
                assert state()["wrongClicks"] == untouched["wrongClicks"], "Blank coordinate click pressed another button"
            window = find(r"^\s*(\d+)\s+dialog OCU Hit Test Fixture", tree)
            for method in ["auto", "accessibility"]:
                call("click", {"element_index": window, "click_method": method})
                time.sleep(0.1)
                assert state()["closeAttempts"] == 0, "Window-index click pressed Close"
                assert state()["wrongClicks"] == untouched["wrongClicks"], "Window-index click pressed its contents"
        before = state()
        peer.stderr = ""
        call("click", {"element_index": row})
        time.sleep(0.1)
        hit = re.search(HIT, peer.stderr)
        assert hit, peer.stderr
        assert abs(float(hit[3]) - before["screenPoint"][0]) < 2 and abs(float(hit[4]) - before["screenPoint"][1]) < 2, \
            f"AX hit test missed the target: {hit[0]} expected {before['screenPoint']}"
        assert state()["wrongClicks"] == before["wrongClicks"], "Hit test pressed the unrelated button"
        if guards:
            assert state()["closeAttempts"] == 0, "Row click pressed Close"
        if cap is not None:
            w, h = png_size(images(result)[0])
            if cap == 300:
                assert max(w, h) == 300
            else:
                assert w > initial["windowSize"][0], "Retina coverage requires a >1x screenshot"
            print(json.dumps({"cap": cap, "screenshot": [w, h], "window": initial["windowSize"], "indexedHitTest": "passed"}))
            peer.stderr = ""
            call("click", {"x": before["buttonPoint"][0] * w / before["windowSize"][0],
                           "y": before["buttonPoint"][1] * h / before["windowSize"][1]})
            wait_for(lambda: state()["wrongClicks"] == before["wrongClicks"] + 1, 5)
            hit = re.search(r"screen=\(([^,]+), ([^)]+)\) result=0", peer.stderr)
            assert hit, peer.stderr
            assert abs(float(hit[1]) - before["buttonScreenPoint"][0]) < 2 and abs(float(hit[2]) - before["buttonScreenPoint"][1]) < 2, \
                "Screenshot coordinates were converted more than once"
        else:
            assert not images(result)
            refusal = call("click", {"x": 10, "y": 10}, True)
            assert re.search("screenshot", text(refusal), re.I)
            print("AX-only indexed hit test passed; screenshot-coordinate click correctly refused")
        # A real AXPress receiver verifies that actions actually reach this fixture.
        button = find(r"^\s*(\d+)\s+button Wrong target", tree)
        count = state()["wrongClicks"]
        call("click", {"element_index": button, "click_method": "accessibility"})
        wait_for(lambda: state()["wrongClicks"] == count + 1, 5)
        # Explicit window-index clicks may raise/focus the window by design.
        if not allow_activity:
            assert state()["frontPID"] == (before if guards else initial)["frontPID"], "Foreground app changed during control clicks"
            assert state()["pointer"] == initial["pointer"], "Physical pointer moved"
    if guards:
        full = text(call("get_app_state"))
        close = next(l for l in full.split("\n") if re.search("close", l, re.I) and "button" in l)
        call("click", {"element_index": close.split()[0], "click_method": "accessibility"})
        wait_for(lambda: state()["closeAttempts"] == 1, 5)
        print("Blank points, actionless row, window indexes and explicit Close passed.")
    if allow_activity:
        print("Desktop activity allowed: foreground/pointer stability was not asserted.")
    print("Real AppKit/native MCP hit-test smoke passed.")
finally:
    cleanup(root, fixture, peers=[peer])
