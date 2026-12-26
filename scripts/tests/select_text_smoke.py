#!/usr/bin/env python3
"""select_text against the headless fixture app. Run `swift build` first."""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

from mcp_smoke import Peer, environment, find, read_json, stop, text, wait_for

assert sys.platform == "darwin", "select-text smoke requires macOS"
repo = Path(__file__).resolve().parents[2]
native = Path(sys.argv[1] if len(sys.argv) > 1 else repo / ".build/debug/UltraTermComputerUse").resolve()
fixture_path = native.parent / "UltraTermComputerUseFixture"
assert native.exists() and fixture_path.exists(), "Run swift build first"
APP = "UltraTermComputerUseFixture"
namespace = str(uuid.uuid4()).upper()
directory = Path(tempfile.gettempdir()) / f"ultraterm-computer-use-fixture-{namespace}"
env = environment(ULTRATERM_COMPUTER_USE_FIXTURE_NAMESPACE=namespace, ULTRATERM_COMPUTER_USE_FIXTURE_HEADLESS="1")
state_file = directory / "state.json"
state = lambda: read_json(state_file)
fixture = subprocess.Popen([fixture_path], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
peer = None


def select(index, value, match=None, **options):
    result = peer.tool(APP, "select_text", {"element_index": index, "text": value, **options}, error=match is not None, match=match)
    if match is None:
        assert result["content"] == [{"type": "text", "text": "ok"}], "Selection must honor no-read-back mode"


try:
    wait_for(state_file.exists, 5)
    peer = Peer(native, env)
    ax = text(peer.tool(APP, "get_app_state"))
    index = int(find(r"^\s*(\d+).*ID: fixture-input(?:\s|$)", ax))
    peer.tool(APP, "set_value", {"element_index": str(index), "value": "a👍中文|中文"})
    select(index, "中文", "matches.*prefix or suffix")
    select(index, "missing", "could not find")
    select(index, "中文", prefix="a👍")
    assert (state()["selectedRangeLocation"], state()["selectedRangeLength"], state()["selectedText"]) == (3, 2, "中文")
    assert re.search(r"Selected text: \[中文\]", text(peer.tool(APP, "get_app_state")))
    select(index, "中文", prefix="|", selection="cursor_before")
    assert (state()["selectedRangeLocation"], state()["selectedRangeLength"]) == (6, 0)
    select(index, "中文", prefix="|", selection="cursor_after")
    assert (state()["selectedRangeLocation"], state()["selectedRangeLength"]) == (8, 0)
    assert next(e for e in state()["elements"] if e["identifier"] == "fixture-input")["value"] == "a👍中文|中文"
    print("Native MCP → fixture: ambiguity, missing text, Unicode selection, both caret modes and no-read-back passed.")
finally:
    if peer:
        peer.close()
    stop(fixture)
    shutil.rmtree(directory, ignore_errors=True)
