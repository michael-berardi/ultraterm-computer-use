//! Ultra-fast stdio JSON-RPC 2.0 MCP server for UltraTerm Computer Use.

use crate::native;
use crate::proxy;
use crate::tools;
use crate::update;
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};

const SERVER_INSTRUCTIONS: &str = "UltraTerm Computer Use operates macOS apps in the background by default without taking focus or moving the user's pointer. Start with list_apps, call get_app_state before acting on an app, pass state_id when mutating state, and never read or request password fields.";

pub fn run_stdio_server() -> Result<i32, String> {
    if native::is_native_macos() && native::is_in_app_bundle() {
        native::warm_caches();
    }
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = stdout.lock();

    for line_res in stdin.lock().lines() {
        let line = match line_res {
            Ok(l) => l,
            Err(_) => break,
        };
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(reply) = handle_line(trimmed) {
            let encoded = serde_json::to_string(&reply).unwrap_or_else(|_| "{}".to_string());
            if writeln!(out, "{}", encoded).is_err() {
                break;
            }
            let _ = out.flush();
        }
    }
    Ok(0)
}

pub fn handle_line(line: &str) -> Option<Value> {
    let payload: Value = match serde_json::from_str(line) {
        Ok(v) => v,
        Err(_) => {
            return Some(json!({
                "jsonrpc": "2.0",
                "id": Value::Null,
                "error": {"code": -32700, "message": "Invalid JSON-RPC payload"}
            }));
        }
    };

    let method = match payload["method"].as_str() {
        Some(m) => m,
        None => return None,
    };
    let id = payload.get("id").cloned().unwrap_or(Value::Null);
    let params = payload.get("params").cloned().unwrap_or_else(|| json!({}));

    match method {
        "initialize" => Some(json!({
            "jsonrpc": "2.0",
            "id": id,
            "result": {
                "protocolVersion": "2025-03-26",
                "serverInfo": {
                    "name": "ultraterm-computer-use",
                    "version": update::version()
                },
                "capabilities": {
                    "tools": {"listChanged": false}
                },
                "instructions": SERVER_INSTRUCTIONS
            }
        })),
        "notifications/initialized" => None,
        "notifications/turn-ended" => {
            native::post_turn_ended();
            None
        }
        "ping" => Some(json!({
            "jsonrpc": "2.0",
            "id": id,
            "result": {}
        })),
        "tools/list" => Some(json!({
            "jsonrpc": "2.0",
            "id": id,
            "result": {
                "tools": tools::tool_definitions()
            }
        })),
        "tools/call" => {
            let name = params["name"].as_str().unwrap_or("");
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            let resp = proxy::dispatch_tool(name, &args);
            let result = tools::to_mcp_result(&resp);
            Some(json!({
                "jsonrpc": "2.0",
                "id": id,
                "result": result
            }))
        }
        other => Some(json!({
            "jsonrpc": "2.0",
            "id": id,
            "error": {"code": -32601, "message": format!("Method not found: {}", other)}
        })),
    }
}

#[test]
fn mcp_jsonrpc_protocol_contract() {
    let init = handle_line(r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#).unwrap();
    assert_eq!(init["result"]["protocolVersion"], json!("2025-03-26"));
    assert_eq!(init["result"]["serverInfo"]["name"], json!("ultraterm-computer-use"));
    let ping = handle_line(r#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#).unwrap();
    assert_eq!(ping["id"], json!(2));
    let list = handle_line(r#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#).unwrap();
    assert_eq!(list["result"]["tools"].as_array().unwrap().len(), 11);
    assert!(handle_line(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).is_none());
    let bad = handle_line("not json").unwrap();
    assert_eq!(bad["error"]["code"], json!(-32700));
    let unk = handle_line(r#"{"jsonrpc":"2.0","id":4,"method":"nope"}"#).unwrap();
    assert_eq!(unk["error"]["code"], json!(-32601));
}
