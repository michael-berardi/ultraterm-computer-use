#!/usr/bin/env python3
"""The PowerShell desktop smoke owns this fixture and its lifecycle."""
import os
import sys

from mcp_smoke import Peer, read_json, wait_for

native, app, state_file = sys.argv[1:4]
peer = Peer(native, dict(os.environ, ULTRATERM_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS="1"))
try:
    peer.tool(app, "get_app_state", {"include_screenshot": False})
    for key in ["ctrl+a", "j"]:
        peer.tool(app, "press_key", {"key": key, "key_method": "global"}, timeout=20)
    wait_for(lambda: read_json(state_file)["text"] == "j", 8, "global key did not update the real fixture")
    print("Windows native MCP → SendInput → real WPF keyboard update passed.")
finally:
    peer.close()
