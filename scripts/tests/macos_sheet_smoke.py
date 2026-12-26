#!/usr/bin/env python3
"""Real NSOpenPanel sheets. Requires a signed executable with AX/Screen Recording permissions. [--verbose]"""
import json
import re
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, images, png_size, read_json, text, wait_for, workspace

assert sys.platform == "darwin"
APP = "OCUSheetFixture"
verbose = "--verbose" in sys.argv
# Column view also exposes ancestor directories; avoid macOS's large per-user cache tree.
root = workspace("ocu-sheet-", "/tmp")
state_file, command_file, files = root / "state.json", root / "command.txt", root / "files"
files.mkdir()
(files / "sample.txt").write_text("Fixture-only file.")
state = lambda: read_json(state_file)
env = environment(root, ULTRATERM_COMPUTER_USE_DEBUG_INPUT_FALLBACKS="1")
fixture = peer = None
serial = 0


def call(name, args=None, error=False):
    if verbose:
        print(name, args)
    return peer.tool(APP, name, args, error=error)


try:
    path = build("MacOSSheetFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_file, command_file, files])
    wait_for(state_file.exists)
    peer = Peer(sys.argv[1], env)
    for mode in ["custom", "filtered", "plain", "modal"]:
        for method in ["snapshot", "query", "coordinate"]:
            cap = 300 if method == "coordinate" else 4096
            (root / "config.json").write_text(json.dumps({"image": {"maxLongEdgePixels": cap}}))
            completed = state()["completed"]
            serial += 1
            command_file.write_text(f"open:{mode}:{serial}")
            wait_for(lambda: state()["visible"])
            time.sleep(0.7)
            ax_only = method == "query"
            snapshot = call("get_app_state", {"include_screenshot": not ax_only})
            tree = text(snapshot)
            if verbose:
                print(tree)
            assert "Parent-only content" not in tree, "Snapshot still roots at the underlying window"
            cancel = next((l for l in tree.split("\n") if re.search(r"\bbutton Cancel\b", l)), None)
            assert cancel, tree
            receiver = state()
            if mode == "filtered":
                assert receiver["parentIncludesPanel"] is False
            if mode == "plain":
                assert receiver["parentIncludesPanel"] is True
            assert receiver["windowID"] != receiver["parentID"]
            size = None
            if ax_only:
                assert not images(snapshot)
            else:
                assert images(snapshot), tree
                size = png_size(images(snapshot)[0])
                scale = min(receiver["scale"], cap / max(receiver["size"]))
                assert all(abs(size[i] - receiver["size"][i] * scale) <= 2 for i in (0, 1)), \
                    f"Screenshot {size} differs from panel {receiver['size']} at scale {scale}"
            # A sheet/window index must never select a descendant such as Cancel.
            root_match = re.search(r"^\s*(\d+)\s+(?:sheet|dialog|standard window)\b", tree, re.M)
            assert root_match, tree
            for click_method in ["auto", "accessibility"]:
                result = call("click", {"element_index": root_match[1], "click_method": click_method}, error=None)
                # AXRaise/focus can be unsupported. Refusal is safe; activating content is not.
                if result.get("isError"):
                    assert re.search("accessibility|click|action", text(result), re.I)
                time.sleep(0.25)
                assert state()["completed"] == completed, "Clicking the root dismissed its panel"
                assert state()["open"] is True, "Clicking the root selected panel content"
            if method == "snapshot":
                call("click", {"element_index": cancel.split()[0], "click_method": "accessibility"})
            else:
                queried = json.loads(text(call("query", {"role": "AXButton", "text": "Cancel", "exact": True})))
                assert len(queried["matches"]) == 1, queried
                assert queried["window_id"] == receiver["windowID"], queried
                if method == "query":
                    index = queried["matches"][0]["index"]
                    call("click", {"element_index": index, "click_method": "accessibility"})
                    wait_for(lambda: state()["completed"] == completed + 1)
                    stale = call("click", {"element_index": index, "click_method": "accessibility"}, True)
                    assert re.search("no longer|not a current|expired|changed|unavailable", text(stale), re.I)
                else:
                    b = queried["matches"][0]["bounds"]
                    call("click", {"x": (b["x"] + b["w"] / 2) * size[0] / receiver["size"][0],
                                   "y": (b["y"] + b["h"] / 2) * size[1] / receiver["size"][1]})
            wait_for(lambda: state()["completed"] == completed + 1)
            assert state()["response"] == 0, "Panel must be cancelled, never accept a file"
            time.sleep(0.2)
            assert "Parent-only content" in text(call("get_app_state", {"include_screenshot": False}))
            print(json.dumps({"mode": mode, "method": method, "panel": receiver["size"], "screenshot": size, "passed": True}))
    print("Real NSOpenPanel/native MCP smoke passed. Global pointer fallback disabled; foreground/pointer stability not asserted on active desktop.")
except Exception:
    print(peer.stderr if peer else "", file=sys.stderr)
    if state_file.exists():
        print(state(), file=sys.stderr)
    raise
finally:
    cleanup(root, fixture, peers=[peer])
