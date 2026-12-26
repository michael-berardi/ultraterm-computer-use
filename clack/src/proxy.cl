//! Ultra-fast macOS App Agent Unix domain socket proxy & persistent daemon.
//! - Inside a LaunchServices-launched UltraTerm Computer Use.app instance (getppid() == 1)
//!   or when ULTRATERM_COMPUTER_USE_NO_PROXY=1: executes directly in-process.
//! - From any terminal CLI (including exec'ing the binary inside .app/Contents/MacOS/):
//!   connects to the warm owner-only (0600, peer-UID verified) Unix domain socket hosted by
//!   the LaunchServices-launched .app bundle so macOS TCC attributes Accessibility + Screen
//!   Recording to the signed app bundle instead of the calling terminal.

use crate::native;
use crate::tools;
use crate::util;
use serde_json::{json, Value};

#[cfg(target_os = "macos")]
use std::io::{BufRead, BufReader, Write};
#[cfg(target_os = "macos")]
use std::os::unix::io::AsRawFd;
#[cfg(target_os = "macos")]
use std::os::unix::net::{UnixListener, UnixStream};
#[cfg(target_os = "macos")]
use std::path::PathBuf;

const AGENT_PROTOCOL: &str = "utcu-clack-v1";

pub fn socket_path() -> String {
    if let Some(p) = util::env_var("ULTRATERM_COMPUTER_USE_AGENT_SOCKET") {
        return p;
    }
    let tmp = util::env_var("TMPDIR").unwrap_or_else(|| "/tmp".to_string());
    let base = tmp.trim_end_matches('/');
    format!("{}/ultraterm-computer-use-clack-agent-{}.sock", base, native::own_uid())
}

#[cfg(target_os = "macos")]
pub fn find_app_bundle() -> Option<String> {
    if let Some(p) = util::env_var("ULTRATERM_COMPUTER_USE_APP") {
        if PathBuf::from(&p).is_dir() {
            return Some(p);
        }
    }
    let exe_fast = util::exe_path();
    if let Some(pos) = exe_fast.find(".app/Contents/") {
        return Some(exe_fast[..pos + 4].to_string());
    }
    let mut candidates: Vec<String> = Vec::new();
    // Prefer the newer installed bundle between /Applications and ~/Applications
    let sys_app = "/Applications/UltraTerm Computer Use.app".to_string();
    let usr_app = format!("{}/Applications/UltraTerm Computer Use.app", util::home());
    let sys_mt = std::fs::metadata(format!("{}/Contents/MacOS/UltraTermComputerUse", sys_app))
        .and_then(|m| m.modified()).ok();
    let usr_mt = std::fs::metadata(format!("{}/Contents/MacOS/UltraTermComputerUse", usr_app))
        .and_then(|m| m.modified()).ok();
    match (sys_mt, usr_mt) {
        (Some(sm), Some(um)) if um > sm => {
            candidates.push(usr_app);
            candidates.push(sys_app);
        }
        _ => {
            candidates.push(sys_app);
            candidates.push(usr_app);
        }
    }
    let exe = util::exe_path();
    let mut cur = PathBuf::from(&exe);
    for _ in 0..4 {
        if !cur.pop() {
            break;
        }
        candidates.push(format!("{}/dist/UltraTerm Computer Use.app", cur.to_string_lossy()));
        candidates.push(format!("{}/dist/UltraTerm Computer Use (Dev).app", cur.to_string_lossy()));
    }
    for c in candidates {
        let bin = format!("{}/Contents/MacOS/UltraTermComputerUse", c);
        if util::is_executable(&bin) {
            return Some(c);
        }
    }
    None
}

#[cfg(not(target_os = "macos"))]
pub fn find_app_bundle() -> Option<String> {
    None
}

fn proxy_disabled_by_env() -> bool {
    for key in ["ULTRATERM_COMPUTER_USE_NO_PROXY", "ULTRATERM_COMPUTER_USE_DISABLE_APP_AGENT_PROXY"] {
        if let Some(v) = util::env_var(key) {
            let lower = v.to_lowercase();
            if lower == "1" || lower == "true" || lower == "yes" || lower == "on" {
                return true;
            }
        }
    }
    false
}

pub fn should_execute_directly() -> bool {
    if !native::is_native_macos() {
        return true;
    }
    // CRITICAL: Only execute directly inside a LaunchServices-launched .app instance (ppid == 1).
    // Invoking .app/Contents/MacOS/UltraTermComputerUse directly from a terminal inherits the
    // terminal's TCC responsible process and fails Screen Recording unless proxied!
    if native::is_launchservices_app() {
        return true;
    }
    proxy_disabled_by_env()
}

#[cfg(target_os = "macos")]
fn roundtrip(stream: &mut UnixStream, req: &Value) -> Result<Value, String> {
    let mut payload = serde_json::to_string(req).map_err(|e| e.to_string())?;
    payload.push('\n');
    stream.write_all(payload.as_bytes()).map_err(|e| format!("agent write failed: {}", e))?;
    let _ = stream.flush();

    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    let n = reader.read_line(&mut line).map_err(|e| format!("agent read failed: {}", e))?;
    if n == 0 {
        return Err("agent closed connection".to_string());
    }
    serde_json::from_str::<Value>(line.trim()).map_err(|e| format!("invalid agent JSON: {}", e))
}

#[cfg(target_os = "macos")]
fn launch_and_connect(sock: &str, bundle: &str) -> Result<UnixStream, String> {
    let _ = std::fs::remove_file(sock);
    let rc = native::launch_agent_bundle(bundle.to_string(), sock.to_string());
    if rc != 0 {
        return Err(format!("Failed to launch {} agent", bundle));
    }
    for attempt in 0..120 {
        let wait_ms = if attempt < 30 { 4 } else { 15 };
        std::time::sleep_ms(wait_ms);
        if let Ok(s) = UnixStream::connect(sock) {
            return Ok(s);
        }
    }
    Err("Timed out connecting to UltraTerm Computer Use.app agent".to_string())
}

#[cfg(target_os = "macos")]
fn send_agent_request(req: &Value, force_relaunch: bool) -> Result<Value, String> {
    let sock = socket_path();
    let bundle = find_app_bundle();
    let expected_stamp = bundle
        .as_ref()
        .map(|b| native::exe_stamp(format!("{}/Contents/MacOS/UltraTermComputerUse", b)))
        .unwrap_or_default();

    let mut tagged = req.clone();
    if let Some(m) = tagged.as_object_mut() {
        m.insert("protocol".to_string(), json!(AGENT_PROTOCOL));
        if !expected_stamp.is_empty() {
            m.insert("expected_stamp".to_string(), json!(expected_stamp));
        }
    }

    if let Ok(mut s) = UnixStream::connect(&sock) {
        if !force_relaunch {
            // Ultra-fast single-roundtrip warm path (0 extra handshake hops!)
            if let Ok(resp) = roundtrip(&mut s, &tagged) {
                if resp["stale"].as_bool() == Some(true) {
                    let old_pid = resp["pid"].as_i64().unwrap_or(0);
                    if old_pid > 1 {
                        let _ = native::retire_pid(old_pid);
                    }
                } else if resp["_proto"].as_str() == Some(AGENT_PROTOCOL) {
                    let mut clean = resp;
                    if let Some(m) = clean.as_object_mut() { m.remove("_proto"); }
                    return Ok(clean);
                }
            }
        } else if let Ok(info) = roundtrip(&mut s, &json!({"op": "agent_info"})) {
            let old_pid = info["pid"].as_i64().unwrap_or(0);
            let _ = roundtrip(&mut s, &json!({"op": "terminate"}));
            if old_pid > 1 {
                let _ = native::retire_pid(old_pid);
            }
        }
    }

    let b = bundle.ok_or_else(|| "UltraTerm Computer Use.app not found".to_string())?;
    let mut stream = launch_and_connect(&sock, &b)?;
    let resp = roundtrip(&mut stream, &tagged)?;
    if resp["_proto"].as_str() != Some(AGENT_PROTOCOL) {
        return Err("incompatible app agent protocol".to_string());
    }
    let mut clean = resp;
    if let Some(m) = clean.as_object_mut() { m.remove("_proto"); }
    Ok(clean)
}

#[cfg(not(target_os = "macos"))]
fn send_agent_request(_req: &Value, _force_relaunch: bool) -> Result<Value, String> {
    Err("app agent proxy is macOS only".to_string())
}

pub fn dispatch_tool(name: &str, args: &Value) -> Value {
    if should_execute_directly() {
        return tools::execute_local_tool(name, args);
    }
    let req = json!({"op": "tool", "name": name, "args": args});
    match send_agent_request(&req, false) {
        Ok(v) => v,
        Err(e) => {
            if find_app_bundle().is_some() {
                json!({
                    "ok": false,
                    "code": "agent_unavailable",
                    "retryable": true,
                    "message": format!("UltraTerm Computer Use.app agent error: {}", e)
                })
            } else {
                tools::execute_local_tool(name, args)
            }
        }
    }
}

pub fn dispatch_permissions() -> Value {
    if should_execute_directly() {
        let raw = native::permissions_json();
        return serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"allGranted": false}));
    }
    let req = json!({"op": "permissions"});
    match send_agent_request(&req, false) {
        Ok(v) => {
            // macOS caches CGPreflightScreenCaptureAccess() per-process at launch.
            // If a previously-running warm agent reports screenRecording missing, relaunch
            // the signed .app agent ONCE so freshly granted TCC permissions take effect!
            let sr = v["screenCaptureGranted"].as_bool().or_else(|| v["screenRecording"].as_bool()).unwrap_or(false);
            let uptime_ms = v["agentUptimeMs"].as_i64().unwrap_or(0);
            if !sr && uptime_ms > 2000 {
                if let Ok(mut fresh) = send_agent_request(&req, true) {
                    if let Some(m) = fresh.as_object_mut() { m.remove("agentUptimeMs"); }
                    return fresh;
                }
            }
            let mut clean = v;
            if let Some(m) = clean.as_object_mut() { m.remove("agentUptimeMs"); }
            clean
        }
        Err(e) => {
            // CRITICAL: Never silently fall back to checking the unbundled CLI/terminal's TCC
            // permissions when UltraTerm Computer Use.app is installed — that causes false
            // "Screen Recording: missing" prompts even when the app already has permission!
            if find_app_bundle().is_some() {
                json!({
                    "platform": "macos",
                    "accessibility": false,
                    "accessibilityTrusted": false,
                    "screenRecording": false,
                    "screenCaptureGranted": false,
                    "allGranted": false,
                    "missing": [],
                    "missingPermissions": [],
                    "proxyError": e,
                    "summary": format!("Permissions unavailable: could not reach UltraTerm Computer Use.app agent ({})", e)
                })
            } else {
                let raw = native::permissions_json();
                serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"allGranted": false}))
            }
        }
    }
}

pub fn dispatch_onboard() -> Result<(), String> {
    if should_execute_directly() {
        native::launch_onboarding();
        return Ok(());
    }
    let req = json!({"op": "onboard"});
    send_agent_request(&req, false).map(|_| ())
}

pub fn dispatch_targets(running_only: bool) -> Value {
    if should_execute_directly() {
        let raw = native::list_apps_json(running_only);
        return serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"ok": false}));
    }
    let req = json!({"op": "targets", "running_only": running_only});
    match send_agent_request(&req, false) {
        Ok(v) => v,
        Err(_) => {
            let raw = native::list_apps_json(running_only);
            serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"ok": false}))
        }
    }
}

pub fn dispatch_preview(req_json: String) -> String {
    if should_execute_directly() {
        return native::preview_json(req_json);
    }
    let parsed: Value = serde_json::from_str(&req_json).unwrap_or_else(|_| json!({}));
    match send_agent_request(&json!({"op": "preview", "args": parsed}), false) {
        Ok(v) => serde_json::to_string(&v).unwrap_or_else(|_| "{\"status\":\"failed\"}".to_string()),
        Err(e) => serde_json::to_string(&json!({"status": "failed", "error": e})).unwrap_or_default(),
    }
}

pub fn dispatch_record(req_json: String) -> String {
    if should_execute_directly() {
        return native::record_json(req_json);
    }
    let parsed: Value = serde_json::from_str(&req_json).unwrap_or_else(|_| json!({}));
    match send_agent_request(&json!({"op": "record", "args": parsed}), false) {
        Ok(v) => serde_json::to_string(&v).unwrap_or_else(|_| "{\"status\":\"failed\"}".to_string()),
        Err(e) => serde_json::to_string(&json!({"status": "failed", "error": e})).unwrap_or_default(),
    }
}

#[cfg(target_os = "macos")]
pub fn run_agent(socket_arg: &str) -> Result<i32, String> {
    let sock = if socket_arg.is_empty() { socket_path() } else { socket_arg.to_string() };
    let _ = std::fs::remove_file(&sock);
    let listener = UnixListener::bind(&sock).map_err(|e| format!("cannot bind {}: {}", sock, e))?;
    util::set_mode(&sock, 0o600);
    let my_uid = native::own_uid();
    let my_pid = native::own_pid();
    let started_ms = native::monotonic_ms();
    let my_stamp = native::exe_stamp(String::new());
    let my_bundle = native::bundle_path();

    native::boost_agent_qos();
    native::warm_caches();

    for incoming in listener.incoming() {
        let stream = match incoming {
            Ok(s) => s,
            Err(_) => continue,
        };
        let peer = native::peer_uid(stream.as_raw_fd() as i64);
        if peer < 0 || peer != my_uid {
            continue;
        }
        let mut reader = BufReader::new(stream);
        let mut line = String::new();
        let mut should_exit = false;
        while let Ok(n) = reader.read_line(&mut line) {
            if n == 0 {
                break;
            }
            let trimmed = line.trim();
            if !trimmed.is_empty() {
                let (resp, exit_now) = handle_agent_req(trimmed, my_pid, started_ms, &my_stamp, &my_bundle);
                let mut out = serde_json::to_string(&resp).unwrap_or_else(|_| "{}".to_string());
                out.push('\n');
                if reader.get_mut().write_all(out.as_bytes()).is_err() {
                    break;
                }
                let _ = reader.get_mut().flush();
                if exit_now {
                    should_exit = true;
                    break;
                }
            }
            line.clear();
        }
        if should_exit {
            break;
        }
    }
    let _ = std::fs::remove_file(&sock);
    Ok(0)
}

#[cfg(not(target_os = "macos"))]
pub fn run_agent(_socket_arg: &str) -> Result<i32, String> {
    Err("app agent is macOS only".to_string())
}

fn stamp_proto(mut v: Value) -> Value {
    if let Some(m) = v.as_object_mut() {
        m.insert("_proto".to_string(), json!(AGENT_PROTOCOL));
    }
    v
}

fn handle_agent_req(line: &str, pid: i64, started_ms: i64, stamp: &str, bundle: &str) -> (Value, bool) {
    let req: Value = match serde_json::from_str(line) {
        Ok(v) => v,
        Err(e) => return (stamp_proto(json!({"ok": false, "code": "error", "message": format!("bad request: {}", e)})), false),
    };
    let op = req["op"].as_str().unwrap_or("");
    if op != "agent_info" && op != "terminate" {
        if let Some(exp) = req["expected_stamp"].as_str() {
            if !exp.is_empty() && !stamp.is_empty() && exp != stamp {
                return (stamp_proto(json!({"ok": false, "stale": true, "pid": pid})), true);
            }
        }
    }
    let (resp, exit_now) = match op {
        "ping" => (json!({"ok": true, "protocol": AGENT_PROTOCOL}), false),
        "agent_info" => (json!({
            "ok": true,
            "protocol": AGENT_PROTOCOL,
            "pid": pid,
            "bundle": bundle,
            "exe_stamp": stamp,
            "uptime_ms": native::monotonic_ms() - started_ms
        }), false),
        "terminate" => (json!({"ok": true}), true),
        "permissions" => {
            let raw = native::permissions_json();
            let mut val = serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"allGranted": false}));
            if let Some(m) = val.as_object_mut() {
                m.insert("agentUptimeMs".to_string(), json!(native::monotonic_ms() - started_ms));
            }
            (val, false)
        }
        "onboard" => {
            native::launch_onboarding();
            (json!({"ok": true}), false)
        }
        "targets" => {
            let ro = req["running_only"].as_bool().unwrap_or(false);
            let raw = native::list_apps_json(ro);
            (serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"ok": false})), false)
        }
        "tool" => {
            let name = req["name"].as_str().unwrap_or("");
            let args = req.get("args").cloned().unwrap_or_else(|| json!({}));
            (tools::execute_local_tool(name, &args), false)
        }
        "preview" => {
            let args = req.get("args").cloned().unwrap_or_else(|| json!({}));
            let raw = native::preview_json(serde_json::to_string(&args).unwrap_or_else(|_| "{}".to_string()));
            (serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"status": "failed"})), false)
        }
        "record" => {
            let args = req.get("args").cloned().unwrap_or_else(|| json!({}));
            let raw = native::record_json(serde_json::to_string(&args).unwrap_or_else(|_| "{}".to_string()));
            (serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"status": "failed"})), false)
        }
        _ => (json!({"ok": false, "code": "error", "message": format!("unknown agent op: {}", op)}), false),
    };
    (stamp_proto(resp), exit_now)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agent_protocol_tags_replies_and_detects_stale_bundle() {
        let (ping, exit_ping) = handle_agent_req("{\"op\":\"ping\"}", 42, 0, "stamp-a", "/Applications/UltraTerm Computer Use.app");
        assert!(!exit_ping);
        assert_eq!(ping["ok"], json!(true));
        assert_eq!(ping["_proto"], json!(AGENT_PROTOCOL));

        let (stale, exit_stale) = handle_agent_req("{\"op\":\"permissions\",\"expected_stamp\":\"stamp-b\"}", 42, 0, "stamp-a", "/Applications/UltraTerm Computer Use.app");
        assert!(exit_stale);
        assert_eq!(stale["stale"], json!(true));
        assert_eq!(stale["pid"], json!(42));
    }
}
