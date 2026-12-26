#!/usr/bin/env python3
"""The PowerShell desktop smoke owns this fixture and its lifecycle."""
import sys

from mcp_smoke import Peer, find, images, read_json, text, wait_for

native, app, state_file = sys.argv[1:4]
peer = Peer(native)
INDEX = r"^\s*(\d+)\s+[^\r\n]+? Observation input(?:\s|$)"
try:
    ax = peer.tool(app, "get_app_state", {"include_screenshot": False}, timeout=20)
    assert not images(ax)
    old = find(INDEX, text(ax))
    assert len(images(peer.tool(app, "get_app_state", {"include_ax": False}, timeout=20))) == 1
    peer.tool(app, "set_value", {"element_index": old, "value": "must-not-write"}, error=True, match="unknown element_index")
    fresh = peer.tool(app, "get_app_state", {"include_screenshot": False}, timeout=20)
    peer.tool(app, "set_value", {"element_index": find(INDEX, text(fresh)), "value": "native-live-中文"})
    wait_for(lambda: read_json(state_file)["text"] == "native-live-中文", 8, "real Windows text did not update")
    full = peer.tool(app, "get_app_state", timeout=20)
    assert len(images(full)) == 1 and "native-live-中文" in text(full)
    print("Windows native MCP → WPF: channels, stale-index errors, Unicode update and default full observation passed.")
finally:
    peer.close()
