#!/usr/bin/env python3
"""Signed OCU with existing macOS permissions; isolated receiver, agent and socket.
Usage: macos_request_lifecycle_smoke.py <executable> [--measure-only]"""
import json
import os
import socket
import subprocess
import sys
import time

from mcp_smoke import Peer, build, cleanup, environment, read_json, wait_for, workspace

binary = os.path.abspath(sys.argv[1])
measure_only = "--measure-only" in sys.argv
root = workspace("ocu-lifecycle-", "/tmp")
env = environment(root)
env.pop("ULTRATERM_COMPUTER_USE_ACTION_READ_BACK")
env.pop("ULTRATERM_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS")
children, sockets, peer = [], [], None


def connect(path):
    client = socket.socket(socket.AF_UNIX)
    client.settimeout(30)
    client.connect(str(path))
    sockets.append(client)
    return client


def request(client, message):
    client.sendall((json.dumps(message) + "\n").encode())
    buffer = b""
    while b"\n" not in buffer:
        chunk = client.recv(1 << 20)
        assert chunk, "Agent disconnected"
        buffer += chunk
    return json.loads(buffer.split(b"\n")[0])


try:
    probe = build("MacOSResourceProbe.swift", root / "probe")
    receiver = build("MacOSHitTestFixture.swift", root / "OCUHitTestFixture")
    children.append(subprocess.Popen([receiver, root / "state.json"]))
    wait_for((root / "state.json").exists)

    def usage(pid):
        return json.loads(subprocess.run([probe, str(pid)], capture_output=True, text=True, check=True).stdout)

    params = {"name": "get_app_state", "arguments": {"app": "OCUHitTestFixture", "include_screenshot": True}}

    def memory(label, pid, call):
        samples = []
        for i in range(1, 101):
            result = call(i)
            assert not result.get("isError"), json.dumps(result)
            assert any(c["type"] == "image" for c in result["content"]), "Missing screenshot"
            if i in (20, 100):
                samples.append(usage(pid)["footprint"])
        growth = (samples[1] - samples[0]) / 1024 / 1024
        print(json.dumps({"label": label, "samplesMiB": [n / 1024 / 1024 for n in samples], "growthMiB": growth}))
        if not measure_only:
            assert growth < 30, f"{label} retains screenshot objects across requests"

    peer = Peer(binary, env)
    memory("stdio", peer.child.pid, lambda i: peer.request("tools/call", params))
    peer.close()
    agent_path = root / "agent.sock"
    agent = subprocess.Popen([binary, "__ultraterm-computer-use-app-agent", agent_path], env=env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    children.append(agent)
    wait_for(agent_path.exists)
    client = connect(agent_path)

    def through_agent(i):
        envelope = request(client, {"kind": "mcp", "environment": env,
                                    "line": json.dumps({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": params})})
        assert not envelope.get("error"), envelope.get("error")
        return json.loads(envelope["response"])["result"]

    memory("agent", agent.pid, through_agent)
    start = usage(agent.pid)
    time.sleep(3)
    wakeups = usage(agent.pid)["wakeups"] - start["wakeups"]
    print(json.dumps({"idleWakeupsPerSecond": wakeups / 3}))
    if not measure_only:
        assert wakeups < 12, "Idle client still polls at 10 Hz"

    # An idle close must release its descriptor; repeated connections must not accumulate.
    def unix_fds():
        out = subprocess.run(["/usr/sbin/lsof", "-a", "-p", str(agent.pid), "-U", "-Fn"], capture_output=True, text=True).stdout
        return sum(1 for line in out.split("\n") if line.startswith("n"))

    client.close()
    time.sleep(0.2)
    baseline = unix_fds()
    for _ in range(10):
        each = connect(agent_path)
        request(each, {"kind": "agentInfo"})
        each.close()
    wait_for(lambda: unix_fds() == baseline)
    # Disconnect while a response is being generated/written, then verify the agent still serves others.
    abrupt = connect(agent_path)
    for i in range(40):
        abrupt.sendall((json.dumps({"kind": "mcp", "line": json.dumps({"jsonrpc": "2.0", "id": i, "method": "tools/list"})}) + "\n").encode())
    time.sleep(0.2)
    abrupt.close()
    time.sleep(0.3)
    assert agent.poll() is None, "Agent died after client disconnected during a response"
    after = connect(agent_path)
    assert request(after, {"kind": "agentInfo"})["buildIdentifier"]
    after.close()
    wait_for(lambda: unix_fds() == baseline)
    print("Idle and in-flight disconnect cleanup passed (unlocked desktop; no protected-session lease assertion).")
finally:
    for client in sockets:
        client.close()
    cleanup(root, *children, peers=[peer])
