#!/usr/bin/env python3
"""Offscreen and invalid AX geometry against a real AppKit receiver. Usage: <signed executable> [--expect-regression]
The workspace is kept as evidence and its path is printed."""
import json
import subprocess
import sys
import time

from mcp_smoke import Peer, build, environment, find, images, png_size, read_json, stop, text, wait_for, workspace

APP = "OCUSnapshotGeometryFixture"
expect_regression = "--expect-regression" in sys.argv
root = workspace("ocu-snapshot-geometry-")
config = root / "config.json"
state = lambda: read_json(root / "state.json")
results, fixture, peer = [], None, None


def call(name, args=None):
    return peer.tool(APP, name, args)


def mode(value):
    (root / "command").write_text(value)
    wait_for(lambda: state()["mode"] == value, 5)
    time.sleep(0.3)


def check(name, run):
    try:
        results.append({"name": name, "passed": True, **run()})
    except Exception as error:
        results.append({"name": name, "passed": False, "error": str(error)[:1500]})
    print(json.dumps(results[-1]))


def placed(placement, cap):
    config.write_text(json.dumps({"image": {"format": "png", "maxLongEdgePixels": cap, "scaleDownAfterMaxSize": True}}))
    start = time.perf_counter()
    result = call("get_app_state", {"text_limit": "max"})
    duration = round((time.perf_counter() - start) * 1000)
    (root / f"{placement}-{cap}.txt").write_text(text(result))
    assert images(result), text(result)
    screenshot = root / f"{placement}-{cap}.png"
    screenshot.write_bytes(images(result)[0])
    width, height = png_size(images(result)[0])
    before = state()
    ww, wh = before["windowSize"]
    assert abs(width - height * ww / wh) <= 2, f"Cropped screenshot: {width}x{height}, window {ww}x{wh}"
    if cap == 300:
        assert max(width, height) == 300
    points = [value for x in (100, 300, 500) for value in (str(x / ww), str(before["markerY"] / wh))]
    pixels = subprocess.run([path, "--pixels", screenshot, *points], capture_output=True, text=True, check=True)
    colors = json.loads(pixels.stdout)
    for index, rgb in enumerate(colors):
        assert rgb[index] > 220 and all(v < 65 for i, v in enumerate(rgb) if i != index), f"Missing/misaligned marker {index}: {rgb}"
    side = "right" if placement == "left-offscreen" else "left"
    x, y = before[f"{side}Point"]
    call("click", {"x": x * width / ww, "y": y * height / wh})
    wait_for(lambda: state()[f"{side}Clicks"] == before[f"{side}Clicks"] + 1, 5)
    other = "right" if side == "left" else "left"
    assert state()[f"{other}Clicks"] == before[f"{other}Clicks"]
    return {"screenshot": [width, height], "window": [ww, wh], "colors": colors, "click": side, "durationMs": duration}


def invalid(kind):
    mode(kind)
    result = call("get_app_state", {"include_screenshot": False, "text_limit": "max"})
    (root / f"{kind}.txt").write_text(text(result))
    assert "Invalid geometry probe" in text(result)
    query = json.loads(text(call("query", {"text": "Invalid geometry probe"})))
    assert len(query["matches"]) == 1
    assert "bounds" not in query["matches"][0], "Invalid query geometry must be omitted"
    button = find(r"^\s*(\d+) button Left target", text(result))
    before = state()["leftClicks"]
    call("click", {"element_index": button, "click_method": "accessibility"})
    wait_for(lambda: state()["leftClicks"] == before + 1, 5)
    mode("normal")
    assert "Left target" in text(call("get_app_state", {"include_screenshot": False}))
    return {"subsequentReadAndClick": "passed"}


try:
    path = build("MacOSSnapshotGeometryFixture.swift", root / APP)
    fixture = subprocess.Popen([path, root])
    wait_for((root / "state.json").exists, 5)
    peer = Peer(sys.argv[1], environment(root))
    for placement in ["normal", "right-offscreen", "left-offscreen"]:
        mode(placement)
        for cap in [4096, 300]:
            check(f"{placement}-{cap}", lambda: placed(placement, cap))
    for kind in ["bad-position", "bad-size"]:
        check(kind, lambda: invalid(kind))
    (root / "results.json").write_text(json.dumps(results, indent=2))
    failures = [r for r in results if not r["passed"]]
    if expect_regression:
        assert all(r["passed"] for r in results if r["name"].startswith("normal")), "Baseline control failed"
        assert any("offscreen" in r["name"] for r in failures), "Baseline did not reproduce offscreen cropping"
        assert any(r["name"].startswith("bad-") for r in failures), "Baseline did not reproduce invalid AX geometry"
    else:
        assert failures == [], "Snapshot geometry regression"
finally:
    if peer:
        peer.close()
    stop(fixture)
    print(f"Fixture evidence: {root}")
