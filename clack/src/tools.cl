//! All 11 UltraTerm Computer Use tools: schemas, argument parsing, native dispatch,
//! structured error codes, and CLI formatting.

use crate::config;
use crate::native;
use serde_json::{json, Map, Value};
use std::fs;
use std::path::PathBuf;

pub const TOOL_NAMES: [&str; 11] = [
    "click",
    "drag",
    "query",
    "get_app_state",
    "list_apps",
    "perform_secondary_action",
    "press_key",
    "scroll",
    "set_value",
    "select_text",
    "type_text",
];

pub fn is_known_tool(name: &str) -> bool {
    TOOL_NAMES.iter().any(|t| *t == name)
}

pub fn exit_code_for(code: &str) -> i32 {
    match code {
        "usage" | "invalid_arguments" | "unsupported_tool" => 2,
        "permission_denied" => 3,
        "app_not_found" => 4,
        "ambiguous_target" => 5,
        "state_unavailable" => 6,
        "stale_state" => 7,
        _ => 1,
    }
}

pub fn tool_definitions() -> Value {
    json!([
        {
            "name": "click",
            "description": "Click an element by index from get_app_state or at (x, y) in the target app (background by default).",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "element_index": {"type": "integer"},
                    "x": {"type": "number"},
                    "y": {"type": "number"},
                    "click_count": {"type": "integer", "minimum": 1},
                    "mouse_button": {"type": "string", "enum": ["left", "right", "middle"]},
                    "click_method": {"type": "string", "enum": ["auto", "accessibility", "app_post", "sky_click", "global"]}
                }
            }
        },
        {
            "name": "drag",
            "description": "Drag from (from_x, from_y) to (to_x, to_y) in the target app in the background.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "from_x", "from_y", "to_x", "to_y"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "from_x": {"type": "number"},
                    "from_y": {"type": "number"},
                    "to_x": {"type": "number"},
                    "to_y": {"type": "number"}
                }
            }
        },
        {
            "name": "query",
            "description": "Search an app's accessibility tree for elements matching text and/or role without returning the full tree.",
            "annotations": {"readOnlyHint": true},
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app"],
                "properties": {
                    "app": {"type": "string"},
                    "text": {"type": "string"},
                    "role": {"type": "string"},
                    "exact": {"type": "boolean"},
                    "limit": {"type": "integer", "minimum": 1, "maximum": 100},
                    "max_nodes": {"type": "integer", "minimum": 1, "maximum": 5000},
                    "window_id": {"type": "integer"}
                }
            }
        },
        {
            "name": "get_app_state",
            "description": "Capture the target app's current accessibility tree (with indexed elements and state_id) and optional screenshot.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app"],
                "properties": {
                    "app": {"type": "string"},
                    "include_ax": {"type": "boolean"},
                    "include_screenshot": {"type": "boolean"},
                    "text_limit": {"type": "integer"},
                    "max_tree_nodes": {"type": "integer"},
                    "max_tree_depth": {"type": "integer"},
                    "window_title": {"type": "string"},
                    "window_placement": {"type": "string", "enum": ["keep", "agent_display", "restore"]}
                }
            }
        },
        {
            "name": "list_apps",
            "description": "List running and recently used desktop applications.",
            "annotations": {"readOnlyHint": true},
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "properties": {}
            }
        },
        {
            "name": "perform_secondary_action",
            "description": "Execute a named accessibility secondary action (e.g. Raise, Show Menu, Scroll Down) on an element.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "element_index", "action"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "element_index": {"type": "integer"},
                    "action": {"type": "string"}
                }
            }
        },
        {
            "name": "press_key",
            "description": "Send a key or key combination (e.g. return, tab, cmd+c, shift+tab) to the target app in the background.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "key"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "key": {"type": "string"},
                    "key_method": {"type": "string"}
                }
            }
        },
        {
            "name": "scroll",
            "description": "Scroll an element up, down, left, or right by pages in the background.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "element_index", "direction"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "element_index": {"type": "integer"},
                    "direction": {"type": "string", "enum": ["up", "down", "left", "right"]},
                    "pages": {"type": "number"}
                }
            }
        },
        {
            "name": "set_value",
            "description": "Set a text field or control's value directly and verify read-back (password fields are never read back).",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "element_index", "value"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "element_index": {"type": "integer"},
                    "value": {"type": "string"}
                }
            }
        },
        {
            "name": "select_text",
            "description": "Select a substring (with optional prefix/suffix context) inside a text element.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "element_index", "text"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "element_index": {"type": "integer"},
                    "text": {"type": "string"},
                    "prefix": {"type": "string"},
                    "suffix": {"type": "string"},
                    "selection": {"type": "string", "enum": ["replace", "before", "after", "all"]}
                }
            }
        },
        {
            "name": "type_text",
            "description": "Type Unicode text into the target app in the background.",
            "inputSchema": {
                "type": "object",
                "additionalProperties": false,
                "required": ["app", "text"],
                "properties": {
                    "app": {"type": "string"},
                    "state_id": {"type": "string"},
                    "text": {"type": "string"},
                    "key_method": {"type": "string"}
                }
            }
        }
    ])
}

pub fn tools_text(filter_name: Option<&str>) -> Result<String, String> {
    let defs = tool_definitions();
    let arr = defs.as_array().ok_or_else(|| "internal tools error".to_string())?;
    let mut lines: Vec<String> = Vec::new();
    let mut found = false;
    for t in arr {
        let name = t["name"].as_str().unwrap_or("");
        if let Some(f) = filter_name {
            if name != f {
                continue;
            }
            found = true;
        }
        let desc = t["description"].as_str().unwrap_or("");
        lines.push(format!("{} — {}", name, desc));
        if let Some(props) = t["inputSchema"]["properties"].as_object() {
            let reqs: Vec<String> = t["inputSchema"]["required"]
                .as_array()
                .map(|r| r.iter().filter_map(|v| v.as_str().map(|s| s.to_string())).collect())
                .unwrap_or_default();
            for (k, v) in props {
                let typ = v["type"].as_str().unwrap_or("any");
                let req = if reqs.iter().any(|r| r == k) { " (required)" } else { "" };
                lines.push(format!("  --{}: {}{}", k.replace('_', "-"), typ, req));
            }
        }
    }
    if let Some(f) = filter_name {
        if !found {
            return Err(format!("Unknown tool: {}", f));
        }
    }
    Ok(lines.join("\n"))
}

pub fn tools_json(filter_name: Option<&str>) -> Result<String, String> {
    let defs = tool_definitions();
    if let Some(f) = filter_name {
        if let Some(arr) = defs.as_array() {
            for t in arr {
                if t["name"].as_str() == Some(f) {
                    return serde_json::to_string_pretty(t).map_err(|e| e.to_string());
                }
            }
        }
        return Err(format!("Unknown tool: {}", f));
    }
    serde_json::to_string_pretty(&json!({"tools": defs})).map_err(|e| e.to_string())
}

/// Enrich get_app_state arguments with persisted screenshot settings (format/maxWidth/quality).
fn enrich_screenshot_config(args: &Value) -> Value {
    let mut obj = args.as_object().cloned().unwrap_or_else(Map::new);
    if !obj.contains_key("screenshot_format") {
        let fmt = config::effective_string("image.format").unwrap_or_else(|| "webp".to_string());
        let mapped = if fmt == "jpg" { "jpeg".to_string() } else { fmt };
        obj.insert("screenshot_format".to_string(), json!(mapped));
    }
    if !obj.contains_key("screenshot_max_width") {
        if let Some(n) = config::effective_i64("image.maxLongEdgePixels") {
            obj.insert("screenshot_max_width".to_string(), json!(n));
        }
    }
    if !obj.contains_key("screenshot_quality") {
        if let Some(q) = config::effective_i64("image.quality") {
            obj.insert("screenshot_quality".to_string(), json!((q as f64) / 100.0));
        }
    }
    Value::Object(obj)
}

/// Execute one tool directly via the native macOS FFI layer. Returns raw response JSON Value.
pub fn execute_local_tool(name: &str, args: &Value) -> Value {
    let raw = match name {
        "list_apps" => native::list_apps_json(false),
        "get_app_state" => {
            let enriched = enrich_screenshot_config(args);
            let req = serde_json::to_string(&enriched).unwrap_or_else(|_| "{}".to_string());
            native::get_app_state_json(req)
        }
        "query" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::query_json(req)
        }
        "click" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::click_json(req)
        }
        "drag" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::drag_json(req)
        }
        "scroll" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::scroll_json(req)
        }
        "press_key" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::press_key_json(req)
        }
        "type_text" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::type_text_json(req)
        }
        "set_value" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::set_value_json(req)
        }
        "select_text" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::select_text_json(req)
        }
        "perform_secondary_action" => {
            let req = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
            native::secondary_action_json(req)
        }
        _ => return json!({"ok": false, "code": "unsupported_tool", "message": format!("unsupportedTool(\"{}\")", name)}),
    };
    serde_json::from_str::<Value>(&raw).unwrap_or_else(|_| json!({"ok": false, "code": "error", "message": raw}))
}

/// Convert a native tool response JSON into an MCP tools/call result envelope.
pub fn to_mcp_result(resp: &Value) -> Value {
    let ok = resp["ok"].as_bool().unwrap_or(false);
    if !ok {
        let msg = resp["message"].as_str().unwrap_or("Tool call failed");
        return json!({
            "content": [{"type": "text", "text": msg}],
            "isError": true
        });
    }
    let mut content: Vec<Value> = Vec::new();
    if let Some(txt) = resp["text"].as_str() {
        content.push(json!({"type": "text", "text": txt}));
    }
    if let Some(b64) = resp["image_base64"].as_str() {
        if !b64.is_empty() {
            let mime = resp["image_mime"].as_str().unwrap_or("image/jpeg");
            content.push(json!({
                "type": "image",
                "data": b64,
                "mimeType": mime
            }));
        }
    }
    json!({
        "content": content,
        "isError": false
    })
}

/// Parse CLI `--flag value` arguments into a typed JSON object for a tool.
pub fn parse_tool_flags(tool_name: &str, args: &[String]) -> Result<(Value, bool, Option<String>), String> {
    let mut obj = Map::new();
    let mut as_json = false;
    let mut media_dir: Option<String> = None;

    let mut i = 0;
    while i < args.len() {
        let a = args[i].as_str();
        match a {
            "--json" => {
                as_json = true;
                i += 1;
            }
            "--media-dir" | "--media_dir" => {
                if i + 1 >= args.len() {
                    return Err("--media-dir requires a path".to_string());
                }
                media_dir = Some(args[i + 1].clone());
                i += 2;
            }
            "--args" => {
                if i + 1 >= args.len() {
                    return Err("--args requires a JSON object".to_string());
                }
                let parsed: Value = serde_json::from_str(&args[i + 1]).map_err(|e| format!("Invalid --args JSON: {}", e))?;
                if let Some(m) = parsed.as_object() {
                    for (k, v) in m {
                        obj.insert(k.clone(), v.clone());
                    }
                } else {
                    return Err("--args must be a JSON object".to_string());
                }
                i += 2;
            }
            "--args-file" => {
                if i + 1 >= args.len() {
                    return Err("--args-file requires a path".to_string());
                }
                let raw = fs::read_to_string(&args[i + 1]).map_err(|e| format!("Cannot read {}: {}", args[i + 1], e))?;
                let parsed: Value = serde_json::from_str(&raw).map_err(|e| format!("Invalid JSON in {}: {}", args[i + 1], e))?;
                if let Some(m) = parsed.as_object() {
                    for (k, v) in m {
                        obj.insert(k.clone(), v.clone());
                    }
                } else {
                    return Err("--args-file must contain a JSON object".to_string());
                }
                i += 2;
            }
            _ if a.starts_with("--") => {
                let raw_key = &a[2..];
                let (key_part, eq_val) = if let Some(pos) = raw_key.find('=') {
                    (&raw_key[..pos], Some(raw_key[pos + 1..].to_string()))
                } else {
                    (raw_key, None)
                };
                let key = key_part.replace('-', "_");
                let val_str = if let Some(v) = eq_val {
                    i += 1;
                    v
                } else if i + 1 < args.len() && !args[i + 1].starts_with("--") {
                    let v = args[i + 1].clone();
                    i += 2;
                    v
                } else {
                    // Boolean flag shorthand (`--exact`, `--include-screenshot`)
                    i += 1;
                    "true".to_string()
                };
                obj.insert(key.clone(), coerce_param(tool_name, &key, &val_str)?);
            }
            other => {
                return Err(format!("Unexpected argument for {}: {}", tool_name, other));
            }
        }
    }
    Ok((Value::Object(obj), as_json, media_dir))
}

fn coerce_param(_tool: &str, key: &str, raw: &str) -> Result<Value, String> {
    match key {
        "include_ax" | "include_screenshot" | "exact" => match raw.to_lowercase().as_str() {
            "true" | "1" | "yes" => Ok(json!(true)),
            "false" | "0" | "no" => Ok(json!(false)),
            _ => Err(format!("--{} must be true or false", key)),
        },
        "element_index" | "click_count" | "limit" | "max_nodes" | "window_id" | "max_tree_nodes" | "max_tree_depth" => {
            let n: i64 = raw.parse().map_err(|_| format!("--{} must be an integer", key))?;
            Ok(json!(n))
        }
        "text_limit" => {
            if raw == "max" {
                Ok(json!(0))
            } else {
                let n: i64 = raw.parse().map_err(|_| "--text-limit must be an integer or 'max'".to_string())?;
                Ok(json!(n))
            }
        }
        "x" | "y" | "from_x" | "from_y" | "to_x" | "to_y" | "pages" => {
            let n: f64 = raw.parse().map_err(|_| format!("--{} must be a number", key))?;
            Ok(json!(n))
        }
        _ => Ok(json!(raw)),
    }
}

/// Write base64 image out to media_dir if requested and return its file path.
pub fn write_media_image(resp: &Value, media_dir: &str, stem: &str) -> Result<Option<String>, String> {
    let b64 = match resp["image_base64"].as_str() {
        Some(s) if !s.is_empty() => s,
        _ => return Ok(None),
    };
    let mime = resp["image_mime"].as_str().unwrap_or("image/jpeg");
    let ext = if mime.contains("webp") {
        "webp"
    } else if mime.contains("png") {
        "png"
    } else {
        "jpg"
    };
    let bytes = std::encoding::base64::decode(b64).map_err(|e| format!("base64 decode failed: {}", e))?;
    fs::create_dir_all(media_dir).map_err(|e| format!("cannot create {}: {}", media_dir, e))?;
    let safe_stem: String = stem.chars().map(|c| if c.is_alphanumeric() || c == '-' || c == '_' { c } else { '_' }).collect();
    let out = PathBuf::from(media_dir).join(format!("{}.{}", safe_stem, ext));
    fs::write(&out, &bytes).map_err(|e| format!("cannot write {}: {}", out.display(), e))?;
    Ok(Some(out.to_string_lossy().to_string()))
}

#[test]
fn tool_schemas_and_flag_parsing() {
    assert_eq!(TOOL_NAMES.len(), 11);
    assert!(is_known_tool("get_app_state"));
    assert!(is_known_tool("click"));
    assert!(!is_known_tool("not_a_tool"));
    assert_eq!(exit_code_for("stale_state"), 7);
    assert_eq!(exit_code_for("permission_denied"), 3);
    assert_eq!(exit_code_for("app_not_found"), 4);
    let args = vec!["--app".to_string(), "Finder".to_string(), "--include-screenshot".to_string(), "false".to_string(), "--max-tree-nodes".to_string(), "200".to_string(), "--json".to_string()];
    let (v, is_json, _) = parse_tool_flags("get_app_state", &args).unwrap();
    assert!(is_json);
    assert_eq!(v["app"], json!("Finder"));
    assert_eq!(v["include_screenshot"], json!(false));
    assert_eq!(v["max_tree_nodes"], json!(200));
    assert!(tools_text(Some("click")).unwrap().contains("click"));
    assert!(tools_text(Some("nope")).is_err());
}
