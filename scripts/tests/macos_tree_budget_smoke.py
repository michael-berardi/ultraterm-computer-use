#!/usr/bin/env python3
"""Real NSOpenPanel with an owned large directory; signed native executable required."""
import json
import re
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

APP = "OCUSheetFixture"
root = workspace("ocu-tree-budget-")
files, state_path, command = root / "files", root / "state.json", root / "command.txt"
files.mkdir()
for i in range(2000):
    (files / f"budget-{i:04}.txt").write_text("fixture")
fixture = peer = None
try:
    path = build("MacOSSheetFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_path, command, files])
    wait_for(state_path.exists)
    peer = Peer(sys.argv[1], environment(root))
    for budget in [1200, 40]:
        completed = read_json(state_path)["completed"]
        command.write_text(f"open:modal:{budget}")
        wait_for(lambda: read_json(state_path)["visible"])
        time.sleep(0.8)
        start = time.perf_counter()
        tree = text(peer.tool(APP, "get_app_state", {"include_screenshot": False, "max_tree_nodes": budget}))
        cancel = find(r"^\s*(\d+) button Cancel\b", tree)
        assert re.search(r"button.*Choose test file", tree)
        count = len(re.findall(r"^\s*\d+ ", tree, re.M))
        assert count <= budget
        peer.tool(APP, "click", {"element_index": cancel, "click_method": "accessibility"})
        wait_for(lambda: read_json(state_path)["completed"] == completed + 1)
        print(json.dumps({"budget": budget, "rendered": count, "elapsedMs": (time.perf_counter() - start) * 1000, "cancelReached": True}))
    print("Real large-directory NSOpenPanel: action buttons retained and indexed Cancel reached the receiver.")
finally:
    cleanup(root, fixture, peers=[peer])
