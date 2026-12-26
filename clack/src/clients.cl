//! Registers the MCP server with agent clients and installs the Codex plugin.
use crate::util;
use serde_json:: {
    json, Value
};
use std::json::Json;
use std::fs;
use std::io:: {
    BufRead, BufReader, Write
};
use std::path::PathBuf;
use std::process:: {
    Command, Stdio
};
use std::sync::mpsc;
use std::time::Duration;

const SERVER: &str = "ultraterm-computer-use";
const COMMAND: &str = "ultraterm-computer-use";
const LEGACY: &str = "open-codex-computer-use";
const DSH_BEGIN: &str = "# >>> ultraterm-computer-use (managed by install-dsh-mcp.sh)";
const DSH_END: &str = "# <<< ultraterm-computer-use";

// Client configs go through `std::json::Json`, which keeps the user's key order.
fn parsed(text: &str) -> Json {
    std::json::parse(text).unwrap_or(Json::object())
}

fn read_object(path: &str, label: &str) -> Result<Json, String> {
    let raw = util::read_text(path)?;
    if raw.trim().is_empty() {
        return Ok(Json::object());
    }
    let data = std::json::parse(&raw).map_err(|e| format!("Existing {} is not valid JSON: {}", label, e))?;
    if !data.is_object() {
        return Err(format!("Existing {} root is not a JSON object; refusing to modify it.", label));
    }
    Ok(data)
}

fn write_json(path: &str, data: &Json) -> Result<(), String> {
    write_file(path, &format!("{}\n", data.stringify_pretty()))
}

/// Writes through the existing file, so its mode and any symlink stay as they are.
fn write_file(path: &str, text: &str) -> Result<(), String> {
    let dir = util::parent_dir(path);
    if !dir.is_empty() {
        fs::create_dir_all(&dir).map_err(|e| format!("Cannot create {}: {}", dir, e))?;
    }
    fs::write(path, text).map_err(|e| format!("Cannot write {}: {}", path, e))
}

/// A copy of the object at `key`, empty when absent or null; anything else is refused.
fn object_at(parent: &Json, key: &str, message: &str) -> Result<Json, String> {
    if !parent.has(key) || parent.get(key).is_null() {
        return Ok(Json::object());
    }
    let value = parent.get(key);
    if value.is_object() {
        Ok(value)
    } else {
        Err(message.to_string())
    }
}

fn same(parent: &Json, key: &str, desired: &Json) -> bool {
    parent.has(key) && parent.get(key) == *desired
}

/// Sets `servers[SERVER]` and drops an identical legacy alias. Returns (was already there, removed alias).
fn upsert_server(servers: &mut Json, desired: &Json) -> (bool, bool) {
    let target = same(servers, SERVER, desired);
    let legacy = same(servers, LEGACY, desired);
    if target && !legacy {
        return (true, false);
    }
    servers.set(SERVER, desired.clone());
    if legacy {
        servers.remove(LEGACY);
    }
    (target, legacy)
}

pub fn claude(path: &str, project: &str) -> Result<String, String> {
    let desired = parsed("{\"type\":\"stdio\",\"command\":\"ultraterm-computer-use\",\"args\":[\"mcp\"]}");
    let mut data = read_object(path, &format!("Claude config {}", path))?;
    let mut projects = object_at(&data, "projects", "Existing Claude config has non-object \"projects\"; refusing to modify it.")?;
    let mut entry = object_at(&projects, project, &format!("Existing Claude project entry for {} is not an object; refusing to modify it.", project))?;
    let mut servers = object_at(&entry, "mcpServers", &format!("Existing Claude project MCP config for {} is not an object; refusing to modify it.", project))?;
    let (present, removed) = upsert_server(&mut servers, &desired);
    if present && !removed {
        return Ok(format!("Claude MCP server \"{}\" is already installed for {} in {}.", SERVER, project, path));
    }
    entry.set("mcpServers", servers);
    projects.set(project, entry);
    data.set("projects", projects);
    write_json(path, &data)?;
    if present && removed {
        return Ok(format!("Claude MCP server \"{}\" was already installed for {}; removed legacy alias \"{}\" from {}.", SERVER, project, LEGACY, path));
    }
    Ok(format!("Installed Claude MCP server \"{}\" for {} into {}.", SERVER, project, path))
}

pub fn gemini(path: &str) -> Result<String, String> {
    let desired = parsed("{\"command\":\"ultraterm-computer-use\",\"args\":[\"mcp\"]}");
    let mut data = read_object(path, &format!("Gemini config {}", path))?;
    let mut servers = object_at(&data, "mcpServers", "Existing Gemini config has non-object \"mcpServers\"; refusing to modify it.")?;
    let (present, removed) = upsert_server(&mut servers, &desired);
    if present && !removed {
        return Ok(format!("Gemini MCP server \"{}\" is already installed in {}.", SERVER, path));
    }
    data.set("mcpServers", servers);
    write_json(path, &data)?;
    if present && removed {
        return Ok(format!("Gemini MCP server \"{}\" was already installed; removed legacy alias \"{}\" from {}.", SERVER, LEGACY, path));
    }
    Ok(format!("Installed Gemini MCP server \"{}\" into {}.", SERVER, path))
}

pub fn opencode(primary: &str, secondary: &str) -> Result<String, String> {
    let desired = parsed("{\"type\":\"local\",\"command\":[\"ultraterm-computer-use\",\"mcp\"]}");
    let mut paths = vec![primary.to_string()];
    if !secondary.is_empty() && secondary != primary {
        paths.push(secondary.to_string());
    }
    let mut records: Vec<Json> = Vec::new();
    let mut matching = Vec::new();
    let mut aliases = Vec::new();
    for path in &paths {
        let data = read_object(path, &format!("opencode config {}", path))?;
        if data.has("mcp") {
            let mcp = data.get("mcp");
            if !mcp.is_object() {
                return Err(format!("Existing opencode config has non-object \"mcp\" in {}; refusing to modify it.", path));
            }
            if same(&mcp, SERVER, &desired) {
                matching.push(path.clone());
            }
            if mcp.has(SERVER) || mcp.has(LEGACY) {
                aliases.push(path.clone());
            }
        }
        records.push(data);
    }
    if matching.len() == 1 && aliases.len() == 1 && matching[0] == aliases[0] {
        return Ok(format!("opencode MCP server \"{}\" is already installed in {}.", SERVER, matching[0]));
    }
    for (index, path) in paths.iter().enumerate() {
        let mut data = records[index].clone();
        let mut mcp = object_at(&data, "mcp", &format!("Existing opencode config has non-object \"mcp\" in {}; refusing to modify it.", path))?;
        let mut dirty = false;
        if index == 0 {
            if !same(&mcp, SERVER, &desired) {
                mcp.set(SERVER, desired.clone());
                dirty = true;
            }
        } else if mcp.has(SERVER) {
            mcp.remove(SERVER);
            dirty = true;
        }
        if mcp.has(LEGACY) {
            mcp.remove(LEGACY);
            dirty = true;
        }
        if dirty {
            if mcp.keys().is_empty() {
                data.remove("mcp");
            } else {
                data.set("mcp", mcp);
            }
            write_json(path, &data)?;
        }
    }
    Ok(format!("Installed opencode MCP server \"{}\" into {}.", SERVER, primary))
}

#[derive(Clone)]
struct Section {
    header: String,
    body: Vec<String>,
}

struct Toml {
    preamble: Vec<String>,
    sections: Vec<Section>,
}

fn header_of(line: &str) -> Option<String> {
    let t = line.trim_end();
    if t.starts_with('[') && t.ends_with(']') && t.len() > 2 {
        let inner = t[1..t.len() - 1].to_string();
        if !inner.contains(']') {
            return Some(inner);
        }
    }
    None
}

fn split_lines(text: &str) -> Vec<String> {
    text.replace("\r\n", "\n").split('\n').map(|s| s.to_string()).collect()
}

fn split_toml(text: &str) -> Toml {
    let mut preamble = Vec::new();
    let mut sections: Vec<Section> = Vec::new();
    if text.is_empty() {
        return Toml {
            preamble, sections
        };
    }
    for line in split_lines(text) {
        match header_of(&line) {
            Some(header) => sections.push(Section {
                header, body: Vec::new()
            }),
            None => {
                let n = sections.len();
                if n == 0 {
                    preamble.push(line);
                } else {
                    sections[n - 1].body.push(line);
                }
            }
        }
    }
    Toml {
        preamble, sections
    }
}

fn trim_trailing(lines: &[String]) -> Vec<String> {
    let mut end = lines.len();
    while end > 0 && lines[end - 1].trim().is_empty() {
        end -= 1;
    }
    lines[..end].to_vec()
}

fn canonical(lines: &[String]) -> String {
    lines.join("\n").trim().to_string()
}

fn render_toml(preamble: &[String], sections: &[Section]) -> String {
    let mut chunks = Vec::new();
    let head = trim_trailing(preamble);
    if !head.is_empty() {
        chunks.push(head.join("\n"));
    }
    for s in sections {
        let body = trim_trailing(&s.body);
        if body.is_empty() {
            chunks.push(format!("[{}]", s.header));
        } else {
            chunks.push(format!("[{}]\n{}", s.header, body.join("\n")));
        }
    }
    if chunks.is_empty() {
        String::new()
    } else {
        format!("{}\n", chunks.join("\n\n"))
    }
}

fn update_toml(text: &str, remove: &[String], upserts: &[Section], path: &str) -> Result<String, String> {
    let document = split_toml(text);
    let mut managed = remove.to_vec();
    for u in upserts {
        managed.push(u.header.clone());
    }
    for header in &managed {
        if document.sections.iter().filter(|s| s.header == *header).count() > 1 {
            return Err(format!("Existing Codex config has duplicate section [{}] in {}; refusing to modify it.", header, path));
        }
    }
    let mut next = Vec::new();
    let mut inserted = Vec::new();
    for section in &document.sections {
        if remove.contains(&section.header) {
            continue;
        }
        let mut replaced = false;
        for u in upserts {
            if u.header == section.header {
                next.push(u.clone());
                inserted.push(u.header.clone());
                replaced = true;
                break;
            }
        }
        if !replaced {
            next.push(section.clone());
        }
    }
    for u in upserts {
        if !inserted.contains(&u.header) {
            next.push(u.clone());
        }
    }
    Ok(render_toml(&document.preamble, &next))
}

fn quoted(text: &str) -> String {
    serde_json::to_string(&json!(text)).unwrap_or_default()
}

fn mcp_header(name: &str) -> String {
    format!("mcp_servers.\"{}\"", name)
}

pub fn codex(path: &str) -> Result<String, String> {
    let desired = vec![format!("command = {}", quoted(COMMAND)), "args = [\"mcp\"]".to_string()];
    let text = util::read_text(path)?;
    let document = split_toml(&text);
    let mut present = false;
    let mut legacy = false;
    for s in &document.sections {
        if s.header == mcp_header(SERVER) && canonical(&s.body) == canonical(&desired) {
            present = true;
        }
        if s.header == mcp_header(LEGACY) && canonical(&s.body) == canonical(&desired) {
            legacy = true;
        }
    }
    let remove = vec![mcp_header(LEGACY)];
    let upserts = vec![Section {
        header: mcp_header(SERVER), body: desired
    }];
    let next = update_toml(&text, &remove, &upserts, path)?;
    if present && !legacy {
        return Ok(format!("Codex MCP server \"{}\" is already installed in {}.", SERVER, path));
    }
    write_file(path, &next)?;
    if present && legacy {
        return Ok(format!("Codex MCP server \"{}\" was already installed; removed legacy alias \"{}\" from {}.", SERVER, LEGACY, path));
    }
    Ok(format!("Installed Codex MCP server \"{}\" into {}.", SERVER, path))
}

/// Copies the plugin and the native runtime into the Codex plugin cache and enables it.
pub fn codex_plugin(root: &str, payload: &str, codex_home: &str) -> Result<String, String> {
    let marketplace = "ultraterm-computer-use-local";
    let source = format!("{}/plugins/{}", root, SERVER);
    let manifest_path = format!("{}/.codex-plugin/plugin.json", source);
    if !PathBuf::from(&manifest_path).is_file() {
        return Err(format!("Missing {}", manifest_path));
    }
    if !PathBuf::from(&format!("{}/.agents/plugins/marketplace.json", root)).is_file() {
        return Err(format!("Missing {}/.agents/plugins/marketplace.json", root));
    }
    if !PathBuf::from(payload).exists() {
        return Err(format!("Missing native runtime payload at {}", payload));
    }
    let manifest = read_object(&manifest_path, "plugin manifest")?;
    let version = manifest.get("version").as_str().unwrap_or("").to_string();
    if version.is_empty() {
        return Err(format!("Failed to read plugin version from {}", manifest_path));
    }
    let cache = format!("{}/plugins/cache/{}/{}", codex_home, marketplace, SERVER);
    let target = format!("{}/{}", cache, version);
    let _ = fs::remove_dir_all(&target);
    util::copy_tree(&source, &target)?;
    let mut name = PathBuf::from(payload).file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    // The release layout names the native binary `*-native`; the plugin launcher expects the plain name.
    name = name.replace("ultraterm-computer-use-native", "ultraterm-computer-use");
    let staged = format!("{}/{}", target, name);
    util::copy_tree(payload, &staged)?;
    restore_modes(&staged);
    restore_modes(&format!("{}/scripts", target));
    let config = format!("{}/config.toml", codex_home);
    let text = util::read_text(&config)?;
    let root_path = fs::canonicalize(root).map(|p| p.to_string_lossy().to_string()).unwrap_or(root.to_string());
    let remove = vec![mcp_header(LEGACY), mcp_header(SERVER)];
    let upserts = vec![
    Section {
        header: format!("marketplaces.{}", marketplace),
        body: vec!["source_type = \"local\"".to_string(), format!("source = {}", quoted(&root_path))],
    },
    Section {
        header: format!("plugins.\"{}@{}\"", SERVER, marketplace), body: vec!["enabled = true".to_string()]
    },
    ];
    let next = update_toml(&text, &remove, &upserts, &config)?;
    write_file(&config, &next)?;
    Ok(format!(
    "Installed {}@{}\nMarketplace source: {}\nPlugin cache: {}\nUpdated Codex config: {}\nRestart Codex to load the plugin marketplace.",
    SERVER, marketplace, root_path, target, config
    ))
}

/// fs::copy keeps modes on Unix; this covers payloads unpacked without them.
fn restore_modes(path: &str) {
    if PathBuf::from(path).is_dir() {
        for inner in ["Contents/MacOS/UltraTermComputerUse", "Contents/Helpers/ultraterm-computer-use-cli", "launch-ultraterm-computer-use.sh"] {
            let file = format!("{}/{}", path, inner);
            if PathBuf::from(&file).is_file() {
                util::set_mode(&file, 0o755);
            }
        }
    } else {
        util::set_mode(path, 0o755);
    }
}

fn request(id: i64, method: &str, params: Value) -> String {
    json!( {
        "jsonrpc": "2.0", "id": id, "method": method, "params": params
    }).to_string()
}

fn reply(lines: &mpsc::Receiver<String>, id: i64) -> Result<Value, String> {
    loop {
        let line = lines.recv_timeout(Duration::from_secs(10)).map_err(|_| "MCP server exited or timed out before discovery".to_string())?;
        if line.trim().is_empty() {
            continue;
        }
        let message: Value = serde_json::from_str(&line).map_err(|_| format!("MCP server wrote non-JSON stdout: {}", line))?;
        if message.get("id").and_then(|v| v.as_i64()) == Some(id) {
            return Ok(message);
        }
    }
}

fn discover(command: &str) -> Result<usize, String> {
    let mut child = Command::new(command)
    .arg("mcp")
    .stdin(Stdio::piped())
    .stdout(Stdio::piped())
    .stderr(Stdio::null())
    .spawn()
    .map_err(|e| e.to_string())?;
    let mut input = child.stdin.take().ok_or_else(|| "no stdin".to_string())?;
    let output = child.stdout.take().ok_or_else(|| "no stdout".to_string())?;
    let (sender, lines) = mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines() {
            match line {
                Ok(text) => if sender.send(text).is_err() {
                    break;
                },
                Err(_) => break,
            }
        }
    });
    let result = handshake(&mut input, &lines);
    let _ = child.kill();
    let _ = child.wait();
    result
}

fn handshake(input: &mut std::process::ChildStdin, lines: &mpsc::Receiver<String>) -> Result<usize, String> {
    let init = json!( {
        "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {
            "name": "ultraterm-computer-use-installer", "version": "1"
        }
    });
    writeln!(input, "{}", request(1, "initialize", init)).map_err(|e| e.to_string())?;
    let initialized = reply(lines, 1)?;
    if let Some(e) = initialized.get("error") {
        return Err(format!("MCP initialize failed: {}", e));
    }
    let name = initialized.pointer("/result/serverInfo/name").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if name != SERVER {
        return Err(format!("unexpected MCP server identity: \"{}\"", name));
    }
    writeln!(input, "{}", json!( {
        "jsonrpc": "2.0", "method": "notifications/initialized", "params": {}
    })).map_err(|e| e.to_string())?;
    writeln!(input, "{}", request(2, "tools/list", json!( {}))).map_err(|e| e.to_string())?;
    let listed = reply(lines, 2)?;
    if let Some(e) = listed.get("error") {
        return Err(format!("MCP tools/list failed: {}", e));
    }
    let tools = listed.pointer("/result/tools").and_then(|v| v.as_array()).ok_or_else(|| "MCP tools/list did not return a tools array".to_string())?;
    if tools.is_empty() {
        return Err("MCP tools/list returned an empty tool catalog".to_string());
    }
    let mut names: Vec<String> = Vec::new();
    for tool in tools {
        let n = tool.get("name").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
        if n.is_empty() {
            return Err("MCP tools/list returned a tool without a valid name".to_string());
        }
        if names.contains(&n) {
            return Err("MCP tools/list returned duplicate tool names".to_string());
        }
        names.push(n);
    }
    Ok(names.len())
}

pub fn probe(command: &str) -> Result<String, String> {
    match discover(command) {
        Ok(count) => Ok(format!("Verified UltraTerm Computer Use MCP server ({} tools): {}", count, command)),
        Err(e) => Err(format!("Could not verify UltraTerm Computer Use MCP server at {}: {}", command, e)),
    }
}

fn shell_word(value: &str) -> String {
    let escaped = value.replace("\\", "\\\\").replace("\"", "\\\"").replace("$", "\\$").replace("`", "\\`");
    format!("\"{}\"", escaped)
}

fn yaml_string(value: &str) -> String {
    format!("'{}'", value.replace("'", "''"))
}

fn dsh_block(command: &str, hooks: &str, with_hook: bool) -> Vec<String> {
    let mut lines: Vec<String> = vec![
    DSH_BEGIN.to_string(),
    "# Replaced in place on every run; edits inside the block are overwritten.".to_string(),
    "# For the hook rationale see skills/ultraterm-computer-use/references/installation.md.".to_string(),
    "- insert:".to_string(),
    "    - id: mcp-ultraterm-computer-use".to_string(),
    "      name: '@deepseek-ai/dsh-mcp-client'".to_string(),
    "      config:".to_string(),
    "        serverName: ocu".to_string(),
    "        transport: stdio".to_string(),
    format!("        command: {}", yaml_string(command)),
    "        args:".to_string(),
    "          - mcp".to_string(),
    "        toolCallTimeoutMs: 300000".to_string(),
    "        failOnStartupError: true".to_string(),
    ];
    if with_hook {
        lines.push("    # OCU hides its software cursor only at a turn boundary, and dsh-mcp-client".to_string());
        lines.push("    # never sends that notification; this row maps Stop onto the UltraTerm Computer Use CLI.".to_string());
        lines.push("    - id: ocu-turn-ended-hook".to_string());
        lines.push("      name: '@deepseek-ai/dsh-hooks-codex'".to_string());
        lines.push("      config:".to_string());
        lines.push(format!("        configPath: {}", yaml_string(hooks)));
        lines.push("        defaultTimeoutMs: 5000".to_string());
    }
    lines.push(DSH_END.to_string());
    lines
}

/// Index of the managed block's first and last line, or -1 each.
fn markers(lines: &[String]) -> (i64, i64) {
    let mut begin = -1i64;
    let mut end = -1i64;
    for (i, line) in lines.iter().enumerate() {
        if begin < 0 && line.trim() == DSH_BEGIN {
            begin = i as i64;
        }
        if end < 0 && line.trim() == DSH_END {
            end = i as i64;
        }
    }
    (begin, end)
}

fn is_ocu_server_name(line: &str) -> bool {
    let Some(rest) = line.strip_prefix("serverName:") else {
        return false;
    };
    let value = rest.split('#').next().unwrap_or("").trim().to_string();
    value == "ocu" || value == "\"ocu\"" || value == "'ocu'"
}

fn unmanaged_rows(text: &str, with_hook: bool) -> Vec<String> {
    let lines = split_lines(text);
    let (begin, end) = markers(&lines);
    let mut found = Vec::new();
    let mut outside = 0;
    for (i, line) in lines.iter().enumerate() {
        if begin >= 0 && end > begin && (i as i64) >= begin && (i as i64) <= end {
            continue;
        }
        outside += 1;
        let t = line.trim();
        if t == "- id: mcp-ultraterm-computer-use" || (with_hook && t == "- id: ocu-turn-ended-hook") {
            found.push(format!("\"{}\" (line {})", t.replace("- id: ", ""), outside));
        }
        if is_ocu_server_name(t) {
            found.push(format!("\"serverName: ocu\" (line {})", outside));
        }
    }
    found
}

fn apply_block(existing: &str, block: &[String], path: &str) -> Result<String, String> {
    let lines = if existing.is_empty() {
        Vec::new()
    } else {
        split_lines(existing)
    };
    let (begin, end) = markers(&lines);
    if (begin < 0) != (end < 0) || (begin >= 0 && end < begin) {
        return Err(format!("Refusing to edit {}: found only one of the two managed markers. Delete the stale marker line and re-run.", path));
    }
    let mut next: Vec<String> = Vec::new();
    if begin < 0 {
        next = trim_trailing(&lines);
        if !next.is_empty() {
            next.push(String::new());
        }
        for l in block {
            next.push(l.clone());
        }
    } else {
        for (i, line) in lines.iter().enumerate() {
            if (i as i64) == begin {
                for l in block {
                    next.push(l.clone());
                }
            }
            if (i as i64) < begin || (i as i64) > end {
                next.push(line.clone());
            }
        }
    }
    let text = trim_trailing(&next).join("\n");
    Ok(if text.is_empty() {
        text
    } else {
        format!("{}\n", text)
    })
}

pub fn dsh(patch: &str, hooks: &str, command: &str, with_hook: bool) -> Result<String, String> {
    if !PathBuf::from(command).exists() {
        return Err(format!("MCP command does not exist: {}", command));
    }
    let existing = util::read_text(patch)?;
    let conflicts = unmanaged_rows(&existing, with_hook);
    if !conflicts.is_empty() {
        return Err(format!(
        "Refusing to edit {}: it already declares {} outside the managed block.\nRemove the hand-written row(s) and re-run: two rows for the same id register the MCP server twice, and dsh-mcp-client rejects a duplicate serverName.",
        patch, conflicts.join(", ")
        ));
    }
    let next = apply_block(&existing, &dsh_block(command, hooks, with_hook), patch)?;
    if with_hook {
        let stop = format!("{} turn-ended", shell_word(command));
        let hook = json!( {
            "hooks": {
                "Stop": [ {
                    "hooks": [ {
                        "type": "command", "command": stop, "timeout": 5
                    }]
                }]
            }
        });
        let text = serde_json::to_string_pretty(&hook).map_err(|e| e.to_string())?;
        write_file(hooks, &format!("{}\n", text))?;
    }
    if next != existing {
        write_file(patch, &next)?;
    }
    let state = if next == existing {
        "already current"
    } else {
        "updated"
    };
    let mut report = format!("MCP server \"ocu\" -> {}\nDSH profile patch: {} ({})", command, patch, state);
    if with_hook {
        report.push_str(&format!("\nTurn-boundary hook config: {}", hooks));
    }
    Ok(report)
}

#[test]
fn toml_keeps_foreign_sections() {
    let text = "model = \"x\"\n\n[mcp_servers.\"open-codex-computer-use\"]\ncommand = \"a\"\n\n[other]\nk = 1\n";
    let out = update_toml(text, &[mcp_header(LEGACY)], &[Section {
        header: mcp_header(SERVER), body: vec!["command = \"b\"".to_string()]
    }], "c").unwrap();
    assert_eq!(out, "model = \"x\"\n\n[other]\nk = 1\n\n[mcp_servers.\"ultraterm-computer-use\"]\ncommand = \"b\"\n");
}

#[test]
fn dsh_block_is_replaced_in_place() {
    let first = apply_block("- id: web\n", &dsh_block("/a", "/h", true), "p").unwrap();
    assert!(first.starts_with("- id: web\n\n# >>>"));
    assert_eq!(apply_block(&first, &dsh_block("/a", "/h", true), "p").unwrap(), first);
    assert!(unmanaged_rows(&first, true).is_empty());
    assert_eq!(unmanaged_rows("serverName: 'ocu' # x\n", false).len(), 1);
}
