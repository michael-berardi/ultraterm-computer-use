#!/usr/bin/env python3
"""Minimal stdio MCP server standing in for the native runtime in installer tests."""
import json
import os
import sys

DEFAULT_TOOLS = "click,drag,get_app_state,list_apps,perform_secondary_action,press_key,scroll,set_value,type_text"
server = os.environ.get("OCU_TEST_SERVER_NAME", "ultraterm-computer-use")
tools = [{"name": n, "inputSchema": {"type": "object"}} for n in os.environ.get("OCU_TEST_TOOL_NAMES", DEFAULT_TOOLS).split(",")]

for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    reply = {"jsonrpc": "2.0", "id": request["id"]}
    if request["method"] == "initialize":
        reply["result"] = {"protocolVersion": "2025-03-26", "capabilities": {"tools": {"listChanged": False}},
                           "serverInfo": {"name": server, "version": "test"}}
    elif request["method"] == "tools/list":
        reply["result"] = {"tools": tools}
    else:
        reply["error"] = {"code": -32601, "message": "Method not found"}
    print(json.dumps(reply), flush=True)
