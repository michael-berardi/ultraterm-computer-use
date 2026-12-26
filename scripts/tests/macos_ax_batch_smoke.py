#!/usr/bin/env python3
"""Compare cached/uncached real AppKit AX output and timing, then verify a live action.
Usage: macos_ax_batch_smoke.py <executable> [<baseline executable>]"""
import json
import statistics
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

APP = "OCUAXBatchFixture"
root = workspace("ocu-ax-batch-", "/tmp")
state, fixture, peers = root / "state.json", None, []
env = environment(root)
READ = {"include_screenshot": False, "text_limit": "max"}
try:
    path = build("MacOSAXBatchFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state])
    wait_for(state.exists)
    for disabled in ["1", "0"]:
        peers.append(Peer(sys.argv[1], dict(env, ULTRATERM_COMPUTER_USE_DISABLE_AX_READ_CACHE=disabled)))
    durations, reference = [[], []], None
    if len(sys.argv) > 2:
        peers.append(Peer(sys.argv[2], env))
        reference = text(peers[-1].tool(APP, "get_app_state", READ))
    # Interleave modes to reduce warm-up/order bias; ignore the first pair.
    for round_ in range(6):
        for index in ([1, 0] if round_ % 2 else [0, 1]):
            start = time.perf_counter()
            output = text(peers[index].tool(APP, "get_app_state", READ))
            if round_:
                durations[index].append((time.perf_counter() - start) * 1000)
            assert "Item 299" in output
            reference = reference or output
            assert output == reference, "Batching changed AX output"
    target = find(r"^\s*(\d+) button Item 0(?:\s|$)", reference)
    peers[1].tool(APP, "click", {"element_index": target, "click_method": "accessibility"})
    wait_for(lambda: read_json(state)["clicks"] == 1)
    fresh = text(peers[1].tool(APP, "get_app_state", READ))
    assert "Changed 1" in fresh and "button Item 0 " not in fresh
    assert fresh == text(peers[0].tool(APP, "get_app_state", READ))
    print(json.dumps({"uncachedMedianMs": statistics.median(durations[0]), "cachedMedianMs": statistics.median(durations[1]), "samples": durations}))
    print("300 real AppKit controls: identical full AX output, live indexed click and fresh subsequent state passed.")
finally:
    cleanup(root, fixture, peers=peers)
