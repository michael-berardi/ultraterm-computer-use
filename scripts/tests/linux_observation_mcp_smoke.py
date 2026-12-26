#!/usr/bin/env python3
"""Runs inside the private GTK smoke session; the caller owns the fixture lifecycle."""
import os
import sys

from mcp_smoke import Peer, find, images, read_json, text, wait_for

native, app, state_file = sys.argv[1:4]
peer = Peer(native, dict(os.environ, ULTRATERM_COMPUTER_USE_ACTION_READ_BACK="0"))
INDEX = r"^\s*(\d+)\s+[^\n]*Read-back input(?:\s|$)"
try:
    ax = peer.tool(app, "get_app_state", {"include_screenshot": False})
    assert not images(ax)
    old = find(INDEX, text(ax))
    shot = peer.tool(app, "get_app_state", {"include_ax": False})
    assert len(images(shot)) == 1 and images(shot)[0][:8] == b"\x89PNG\r\n\x1a\n"
    peer.tool(app, "set_value", {"element_index": old, "value": "must-not-write"}, error=True, match="unknown element_index")
    fresh = peer.tool(app, "get_app_state", {"include_screenshot": False})
    peer.tool(app, "set_value", {"element_index": find(INDEX, text(fresh)), "value": "native-live-中文🙂"})
    wait_for(lambda: read_json(state_file)["text"] == "native-live-中文🙂", 5, "GTK value did not update")
    full = peer.tool(app, "get_app_state")
    assert len(images(full)) == 1 and "native-live-中文🙂" in text(full)
    print("Native MCP → GTK: selective collection, PNG output, stale-index error and AX recovery passed.")
finally:
    peer.close()
