#!/usr/bin/env python3
"""Only fixture buttons are pressed. Run against baseline and patched signed apps.
Usage: macos_click_outcome_smoke.py <executable> [--expect-repeat]"""
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

APP = "OCUSlowClickFixture"
baseline = "--expect-repeat" in sys.argv
root = workspace("ocu-click-outcome-", "/tmp")
state_file, fixture, peer = root / "state.json", None, None
try:
    path = build("MacOSSlowClickFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_file])
    wait_for(state_file.exists, message="fixture startup")
    peer = Peer(sys.argv[1], environment(root))
    snapshot = text(peer.tool(APP, "get_app_state", {"include_screenshot": False}))
    index = lambda label: find(r"(\d+) button " + label, snapshot)
    for round_ in range(1, 4):
        before, start = read_json(state_file)["slow"], time.time()
        result = peer.tool(APP, "click", {"element_index": index("Slow action")}, error=None)
        elapsed = time.time() - start
        time.sleep(2.5)  # permit the handler and any incorrectly queued fallback to finish
        delta = read_json(state_file)["slow"] - before
        if baseline:
            assert delta > 1, f"baseline did not reproduce duplicate action: {delta}"
        else:
            assert delta == 1, "click repeated"
            assert result.get("isError") and "may have acted" in text(result), text(result)
        print(f"Slow action round {round_}: deliveries={delta}, responseMs={elapsed * 1000:.0f}, error={bool(result.get('isError'))}")
    before = read_json(state_file)["fast"]
    for count, total in [(1, 1), (2, 3)]:
        peer.tool(APP, "click", {"element_index": index("Fast action"), "click_count": count})
        time.sleep(0.15)
        assert read_json(state_file)["fast"] == before + total
    print("Fast single and intentional double clicks delivered exactly once/twice.")
finally:
    cleanup(root, fixture, peers=[peer])
