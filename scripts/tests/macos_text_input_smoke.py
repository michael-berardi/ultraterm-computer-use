#!/usr/bin/env python3
"""type_text semantics against real AppKit controls (fixture-owned text only). Pass the signed executable."""
import json
import re
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, find, read_json, text, wait_for, workspace

assert sys.platform == "darwin"
binary = sys.argv[1]
APP = "OCUTextInputFixture"
root = workspace("ocu-text-input-", "/tmp")
state_path, command_path = root / "state.json", root / "command.json"
state = lambda: read_json(state_path)
env = environment(root, ULTRATERM_COMPUTER_USE_DEBUG_INPUT_FALLBACKS="1")
(root / "config.json").write_text("{}")
fixture = peer = None
serial = 0


def configure(**args):
    global serial
    serial += 1
    command_path.write_text(json.dumps({"serial": serial, **args}))
    wait_for(lambda: state()["serial"] == serial, 5)
    time.sleep(0.08)


def call(name, args, error=False):
    return peer.tool(APP, name, args, error=error)


def observe():
    return call("get_app_state", {"include_screenshot": False})


def reset(**args):
    configure(**{"reset": True, "target": "view", "selection": [0, 5], **args})
    observe()


def expect_view(value, selection=None):
    # The fixture publishes on a timer; one sample can precede the final caret write.
    wait_for(lambda: state()["view"] == value and (not selection or state()["selection"] == selection), 5,
             lambda: f"expected {value!r}: {state()}")


def type_text(value, error=False):
    return call("type_text", {"text": value}, error)


try:
    path = build("MacOSTextInputFixture.swift", root / APP)
    fixture = subprocess.Popen([path, state_path, command_path])
    wait_for(state_path.exists, 5)
    peer = Peer(binary, env)

    reset()
    type_text("X")
    expect_view("X world")
    print("Selection replacement passed.")

    reset()
    type_text("", True)
    time.sleep(0.15)
    assert state()["view"] == "hello world", "Empty input deleted the selection"
    assert state()["selection"] == [0, 5]
    print("Empty native input is rejected without changing the selection.")

    reset(text="中🙂文e\u0301尾", selection=[1, 2])
    type_text("新🚀")
    expect_view("中新🚀文e\u0301尾")
    type_text("!")
    expect_view("中新🚀!文e\u0301尾")
    reset(text="中🙂文", selection=[3, 0])
    type_text("<")
    expect_view("中🙂<文")
    print("Unicode replacement, caret insertion and consecutive typing passed.")

    reset()
    configure(target="field", text="field", selection=[0, 5])
    type_text("Y")
    wait_for(lambda: state()["field"] == "Y", 5)
    assert state()["view"] == "hello world"
    configure(target="sheet", selection=[0, 4])
    type_text("新名")
    wait_for(lambda: state()["sheet"] == "新名.txt", 5)
    assert state()["view"] == "hello world" and state()["field"] == "Y"
    print("Live focus follows a field and a sheet without refreshing the snapshot.")

    reset()
    configure(target="none")
    assert re.search("current focused|focus", text(type_text("WRONG", True)), re.I)
    assert state()["view"] == "hello world" and state()["valueWrites"] == 0 and state()["selectedWrites"] == 0
    print("Unavailable live focus refuses input without using cached focus.")

    reset(valueWritable=False)
    type_text("Selected only")
    expect_view("Selected only world")
    assert state()["valueWrites"] == 0 and state()["selectedWrites"] == 1
    print("AXSelectedText works without writable AXValue.")

    reset(selectedWritable=False)
    type_text("K")
    expect_view("K world", [1, 0])
    assert state()["valueWrites"] == 1 and state()["selection"] == [1, 0]
    reset(selectedWritable=False, selection=[11, 0])
    type_text("1")
    expect_view("hello world1")
    type_text("2")
    expect_view("hello world12")
    reset(selectedWritable=False, text="中🙂文e\u0301尾", selection=[1, 2])
    type_text("新🚀")
    expect_view("中新🚀文e\u0301尾", [4, 0])
    type_text("!")
    expect_view("中新🚀!文e\u0301尾")
    print("Value fallback preserves selection, Unicode and caret across consecutive calls.")

    for failure in ["rejectValueWrite", "rejectCaretWrite"]:
        reset(selectedWritable=False, **{failure: True})
        assert "before retrying" in text(type_text("ONCE", True))
        time.sleep(0.15)
        assert state()["valueWrites"] == 1 and state()["selectedWrites"] == 0
        assert state()["view"] == ("hello world" if failure == "rejectValueWrite" else "ONCE world")
    print("Value/caret write failures are reported without a second input attempt.")

    reset()
    configure(target="view", rejectSelectedWrite=True, selection=[0, 5])
    assert re.search("AXSelectedText|before retrying", text(type_text("NO RETRY", True)))
    time.sleep(0.2)
    assert fixture.poll() is None, "Failure injection must not crash the receiver"
    assert state()["view"] == "hello world"
    assert state()["selectedWrites"] == 1, "Selected-text write was retried"
    assert state()["valueWrites"] == 0, "Failed write fell back to full-value append"
    print("Failed selected-text write does not append or resend.")

    reset()
    configure(target="view", moveFocusOnProbe=True, selection=[0, 5])
    assert re.search("focus changed", text(type_text("WRONG", True)), re.I)
    assert state()["view"] == "hello world" and state()["field"] == "untouched"
    print("Focus change during capability lookup is rejected before writing.")

    reset()
    configure(target="secure", selection=[7, 0])
    type_text("X")
    wait_for(lambda: state()["secure"] == "hunter2X", 5)
    secure = text(observe())
    assert "hunter2" not in secure
    call("set_value", {"element_index": find(r"(\d+) secure text field", secure), "value": "newpass"})
    wait_for(lambda: state()["secure"] == "newpass", 5)
    assert state()["view"] == "hello world"
    print("Password field: typing inserts at the caret, set_value succeeds, and the value never reaches the snapshot.")

    configure(target="secure", exposeSecureValue=True)
    secret = state()["secure"]
    assert secret not in json.dumps(observe(), ensure_ascii=False)
    assert secret not in json.dumps(call("query", {"text": "Password input"}), ensure_ascii=False)
    assert "Password input" not in json.dumps(call("query", {"text": secret, "exact": True})), "Password matched by value"
    configure(target="secure")  # publish any reads made during snapshot/query
    assert state()["secretReads"] == 0, "Snapshot/query requested a password value or selection"
    print("Password provider: snapshot, selected text and query do not request secret attributes.")

    reset()
    cli = subprocess.run([binary, "call", "type_text", "--json", "--args", json.dumps({"app": APP, "text": "CLI"})],
                         env=env, capture_output=True, text=True, timeout=15)
    assert cli.returncode == 0, cli.stderr
    assert not json.loads(cli.stdout).get("isError"), cli.stdout
    expect_view("CLI world")
    print("Real AppKit text-input smoke passed; active-desktop foreground/pointer stability not asserted.")
except Exception:
    time.sleep(0.15)
    print(peer.stderr if peer else "", file=sys.stderr)
    if state_path.exists():
        print(state(), file=sys.stderr)
    raise
finally:
    cleanup(root, fixture, peers=[peer])
