//! Unified native Clack command runner for macOS (zero Swift dependency).
//! Handles doctor, list-apps, targets, tools, snapshot, inspect, call/batch,
//! direct tool invocations, mcp, preview, record, turn-ended, and onboarding.

use crate::mcp;
use crate::native;
use crate::proxy;
use crate::tools;
use crate::update;
use crate::util;
use serde_json::{json, Map, Value};
use std::fs;

fn print_tool_result(resp: &Value, as_json: bool, media_dir: Option<&str>, stem: &str) -> i32 {
    let ok = resp["ok"].as_bool().unwrap_or(false);
    if !ok {
        let code = resp["code"].as_str().unwrap_or("error");
        let msg = resp["message"].as_str().unwrap_or("Command failed");
        let retryable = resp["retryable"].as_bool().unwrap_or(false);
        let hint = resp["hint"].as_str();
        if as_json {
            let mut err_obj = json!({
                "ok": false,
                "error": {
                    "code": code,
                    "phase": "execute",
                    "retryable": retryable,
                    "message": msg
                }
            });
            if let Some(h) = hint {
                err_obj["error"]["hint"] = json!(h);
            }
            println!("{}", serde_json::to_string_pretty(&err_obj).unwrap_or_default());
        } else {
            let retry_s = if retryable { ", retryable" } else { "" };
            eprintln!("error[{}] (execute{}): {}", code, retry_s, msg);
            if let Some(h) = hint {
                eprintln!("hint: {}", h);
            }
        }
        return tools::exit_code_for(code);
    }

    let mut img_path: Option<String> = None;
    if let Some(dir) = media_dir {
        match tools::write_media_image(resp, dir, stem) {
            Ok(p) => img_path = p,
            Err(e) => eprintln!("warning: {}", e),
        }
    }

    if as_json {
        let mut out = resp.clone();
        if let Some(p) = &img_path {
            if let Some(m) = out.as_object_mut() {
                m.remove("image_base64");
                m.insert("image_path".to_string(), json!(p));
            }
        }
        println!("{}", serde_json::to_string_pretty(&out).unwrap_or_default());
    } else {
        if let Some(txt) = resp["text"].as_str() {
            println!("{}", txt);
        }
        if let Some(p) = &img_path {
            println!("image: {}", p);
        }
    }
    0
}

fn run_doctor(args: &[String]) -> Result<i32, String> {
    let mut status_only = false;
    let mut as_json = false;
    for a in args {
        match a.as_str() {
            "--status-only" => status_only = true,
            "--json" => as_json = true,
            other => return Err(format!("Unknown doctor option: {}", other)),
        }
    }
    // Always query permissions via the signed .app agent (even for --status-only) so
    // macOS TCC reports the app bundle permissions rather than the calling terminal.
    let perms = proxy::dispatch_permissions();
    let has_proxy_err = perms["proxyError"].as_str().is_some();
    if as_json {
        println!("{}", serde_json::to_string_pretty(&perms).map_err(|e| e.to_string())?);
    } else {
        println!("{}", perms["summary"].as_str().unwrap_or("Permissions: unknown"));
        let allow_onboard = !status_only
            && !has_proxy_err
            && perms["allGranted"].as_bool() != Some(true)
            && native::is_tty()
            && util::env_var("ULTRATERM_COMPUTER_USE_NO_ONBOARDING").as_deref() != Some("1");
        if allow_onboard {
            let _ = proxy::dispatch_onboard();
        }
    }
    Ok(if has_proxy_err { 1 } else { 0 })
}

fn run_targets(args: &[String]) -> Result<i32, String> {
    let mut running_only = false;
    let mut as_json = false;
    for a in args {
        match a.as_str() {
            "--running-only" => running_only = true,
            "--json" => as_json = true,
            other => return Err(format!("Unknown targets option: {}", other)),
        }
    }
    let res = proxy::dispatch_targets(running_only);
    if as_json {
        println!("{}", serde_json::to_string_pretty(&res).map_err(|e| e.to_string())?);
    } else if let Some(txt) = res["text"].as_str() {
        println!("{}", txt);
    }
    Ok(0)
}

fn run_tools(args: &[String]) -> Result<i32, String> {
    let mut as_json = false;
    let mut name: Option<String> = None;
    for a in args {
        if a == "--json" {
            as_json = true;
        } else if a.starts_with("--") {
            return Err(format!("Unknown tools option: {}", a));
        } else if name.is_none() {
            name = Some(a.clone());
        } else {
            return Err(format!("Unexpected argument: {}", a));
        }
    }
    let out = if as_json {
        tools::tools_json(name.as_deref())?
    } else {
        tools::tools_text(name.as_deref())?
    };
    println!("{}", out);
    Ok(0)
}

fn run_snapshot(args: &[String], inspect_mode: bool) -> Result<i32, String> {
    if args.is_empty() {
        return Err(format!("Usage: ultraterm-computer-use {} <app> [options]", if inspect_mode { "inspect" } else { "snapshot" }));
    }
    let mut app = String::new();
    let mut flags: Vec<String> = Vec::new();
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        if a == "--window" && i + 1 < args.len() {
            flags.push("--window-title".to_string());
            flags.push(args[i + 1].clone());
            i += 2;
        } else if a == "--no-launch" || a == "--no-activate" {
            // Background-by-default invariant: already never launches or activates!
            i += 1;
        } else if !a.starts_with("--") && app.is_empty() {
            app = a.to_string();
            i += 1;
        } else {
            flags.push(args[i].clone());
            i += 1;
        }
    }
    if !app.is_empty() {
        flags.push("--app".to_string());
        flags.push(app.clone());
    }
    let (mut parsed, as_json, media_dir) = tools::parse_tool_flags("get_app_state", &flags)?;
    if let Some(m) = parsed.as_object_mut() {
        if !inspect_mode && !m.contains_key("include_screenshot") {
            m.insert("include_screenshot".to_string(), json!(false));
        }
    }
    let resp = proxy::dispatch_tool("get_app_state", &parsed);
    let stem = format!("{}-{}", if app.is_empty() { "app" } else { app.as_str() }, if inspect_mode { "inspect" } else { "snapshot" });
    Ok(print_tool_result(&resp, as_json, media_dir.as_deref(), &stem))
}

fn run_call(args: &[String]) -> Result<i32, String> {
    if args.is_empty() {
        return Err("Usage: ultraterm-computer-use call <tool> [flags] | call --calls '<json>' | --calls-file <path>".to_string());
    }
    // Check sequence mode (--calls or --calls-file)
    let mut calls_json: Option<String> = None;
    let mut sleep_ms: u64 = 0;
    let mut as_json = false;
    let mut media_dir: Option<String> = None;

    if args[0] == "--calls" || args[0] == "--calls-file" || args.iter().any(|a| a == "--calls" || a == "--calls-file") {
        let mut i = 0;
        while i < args.len() {
            match args[i].as_str() {
                "--calls" => {
                    if i + 1 >= args.len() { return Err("--calls requires a JSON array".to_string()); }
                    calls_json = Some(args[i + 1].clone());
                    i += 2;
                }
                "--calls-file" => {
                    if i + 1 >= args.len() { return Err("--calls-file requires a path".to_string()); }
                    let raw = fs::read_to_string(&args[i + 1]).map_err(|e| format!("Cannot read {}: {}", args[i + 1], e))?;
                    calls_json = Some(raw);
                    i += 2;
                }
                "--sleep" => {
                    if i + 1 >= args.len() { return Err("--sleep requires seconds".to_string()); }
                    let s: f64 = args[i + 1].parse().map_err(|_| "--sleep must be a number".to_string())?;
                    sleep_ms = (s.max(0.0) * 1000.0) as u64;
                    i += 2;
                }
                "--json" => { as_json = true; i += 1; }
                "--media-dir" | "--media_dir" => {
                    if i + 1 >= args.len() { return Err("--media-dir requires a path".to_string()); }
                    media_dir = Some(args[i + 1].clone());
                    i += 2;
                }
                other => return Err(format!("Unknown call option: {}", other)),
            }
        }
        let raw = calls_json.ok_or_else(|| "Missing --calls or --calls-file".to_string())?;
        let arr: Value = serde_json::from_str(&raw).map_err(|e| format!("Invalid calls JSON: {}", e))?;
        let list = arr.as_array().ok_or_else(|| "--calls must be a JSON array".to_string())?;
        let mut results: Vec<Value> = Vec::with_capacity(list.len());
        let mut exit_code = 0;
        for (idx, item) in list.iter().enumerate() {
            let tool = item["tool"].as_str().or_else(|| item["name"].as_str()).unwrap_or("");
            let targs = item.get("arguments").or_else(|| item.get("args")).cloned().unwrap_or_else(|| json!({}));
            let resp = proxy::dispatch_tool(tool, &targs);
            let ok = resp["ok"].as_bool().unwrap_or(false);
            if as_json {
                results.push(json!({"index": idx, "tool": tool, "result": resp}));
            } else {
                let rc = print_tool_result(&resp, false, media_dir.as_deref(), &format!("call-{}-{}", idx, tool));
                if rc != 0 {
                    return Ok(rc);
                }
            }
            if !ok {
                exit_code = tools::exit_code_for(resp["code"].as_str().unwrap_or("error"));
                break;
            }
            if sleep_ms > 0 && idx + 1 < list.len() {
                std::time::sleep_ms(sleep_ms);
            }
        }
        if as_json {
            println!("{}", serde_json::to_string_pretty(&json!({"ok": exit_code == 0, "results": results})).map_err(|e| e.to_string())?);
        }
        return Ok(exit_code);
    }

    // Single tool call
    let tool = &args[0];
    if !tools::is_known_tool(tool) {
        return Err(format!("Unknown tool: {}", tool));
    }
    let (parsed, as_json, media_dir) = tools::parse_tool_flags(tool, &args[1..])?;
    let resp = proxy::dispatch_tool(tool, &parsed);
    Ok(print_tool_result(&resp, as_json, media_dir.as_deref(), tool))
}

fn run_preview(args: &[String]) -> Result<i32, String> {
    if args.is_empty() { return Err("Usage: ultraterm-computer-use preview <app> --output-dir <dir> [options]".to_string()); }
    let mut obj = Map::new();
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        if !a.starts_with("--") && !obj.contains_key("app") {
            obj.insert("app".to_string(), json!(a));
            i += 1;
        } else if a.starts_with("--") && i + 1 < args.len() {
            let k = a[2..].replace('-', "_");
            let v = &args[i + 1];
            match k.as_str() {
                "duration" | "fps" | "quality" => obj.insert(k, json!(v.parse::<f64>().unwrap_or(0.0))),
                "max_width" => obj.insert(k, json!(v.parse::<i64>().unwrap_or(960))),
                _ => obj.insert(k, json!(v)),
            };
            i += 2;
        } else {
            i += 1;
        }
    }
    let req = serde_json::to_string(&Value::Object(obj)).map_err(|e| e.to_string())?;
    let raw = proxy::dispatch_preview(req);
    println!("{}", raw);
    let ok = serde_json::from_str::<Value>(&raw).ok().and_then(|v| v["status"].as_str().map(|s| s == "completed")).unwrap_or(false);
    Ok(if ok { 0 } else { 1 })
}

fn run_record(args: &[String]) -> Result<i32, String> {
    if args.is_empty() { return Err("Usage: ultraterm-computer-use record <app> --output <path.mp4> [options]".to_string()); }
    let mut obj = Map::new();
    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        if !a.starts_with("--") && !obj.contains_key("app") {
            obj.insert("app".to_string(), json!(a));
            i += 1;
        } else if a.starts_with("--") && i + 1 < args.len() {
            let k = a[2..].replace('-', "_");
            let v = &args[i + 1];
            match k.as_str() {
                "duration" | "fps" => obj.insert(k, json!(v.parse::<f64>().unwrap_or(0.0))),
                "max_width" | "bitrate" => obj.insert(k, json!(v.parse::<i64>().unwrap_or(0))),
                _ => obj.insert(k, json!(v)),
            };
            i += 2;
        } else {
            i += 1;
        }
    }
    let req = serde_json::to_string(&Value::Object(obj)).map_err(|e| e.to_string())?;
    let raw = proxy::dispatch_record(req);
    println!("{}", raw);
    let ok = serde_json::from_str::<Value>(&raw).ok().and_then(|v| v["status"].as_str().map(|s| s == "completed")).unwrap_or(false);
    Ok(if ok { 0 } else { 1 })
}

pub fn dispatch_native_macos(command: &str, rest: &[String]) -> Result<i32, String> {
    match command {
        "" => {
            let perms = proxy::dispatch_permissions();
            let forced = util::env_var("ULTRATERM_COMPUTER_USE_SHOW_ONBOARDING").as_deref() == Some("1");
            let granted = perms["allGranted"].as_bool() == Some(true);
            let has_proxy_err = perms["proxyError"].as_str().is_some();
            if has_proxy_err {
                eprintln!("{}", perms["summary"].as_str().unwrap_or("Permissions unavailable"));
                return Ok(1);
            }
            if !granted || forced {
                let _ = proxy::dispatch_onboard();
            } else if native::is_tty() {
                println!("{}", perms["summary"].as_str().unwrap_or("Permissions: accessibility=granted, screenRecording=granted"));
            }
            Ok(0)
        }
        "__ultraterm-computer-use-app-agent" => {
            let sock = rest.first().map(|s| s.as_str()).unwrap_or("");
            proxy::run_agent(sock)
        }
        "mcp" => mcp::run_stdio_server(),
        "doctor" => run_doctor(rest),
        "list-apps" | "list_apps" => {
            let resp = proxy::dispatch_tool("list_apps", &json!({}));
            Ok(print_tool_result(&resp, rest.iter().any(|a| a == "--json"), None, "list_apps"))
        }
        "targets" => run_targets(rest),
        "tools" => run_tools(rest),
        "snapshot" => run_snapshot(rest, false),
        "inspect" => run_snapshot(rest, true),
        "call" | "batch" => run_call(rest),
        "preview" => run_preview(rest),
        "record" => run_record(rest),
        "turn-ended" => {
            native::post_turn_ended();
            println!("turn-ended acknowledged");
            Ok(0)
        }
        "locked-use" => {
            let as_json = rest.iter().any(|a| a == "--json");
            if as_json {
                println!("{}", serde_json::to_string_pretty(&json!({"available": false, "installed": false})).unwrap_or_default());
            } else {
                println!("Locked Use: not installed");
            }
            Ok(0)
        }
        "update" => update::command(rest),
        other if tools::is_known_tool(other) => {
            let mut full = Vec::with_capacity(rest.len() + 1);
            full.push(other.to_string());
            for r in rest {
                full.push(r.clone());
            }
            run_call(&full)
        }
        other => Err(format!("Unknown command: {}. Run 'ultraterm-computer-use help' for usage.", other)),
    }
}
