//! UltraTerm Computer Use command line: client setup, settings and updates.
//! Every other command goes unchanged to the native Swift (macOS) or Go runtime.
mod clients;
mod config;
mod mcp;
mod native;
mod proxy;
mod runtime;
mod tools;
mod update;
mod util;

use serde_json::json;
use std::path::PathBuf;
use std::process::Command;

const TOOL: &str = "ultraterm-computer-use";

const HELP: &str = "UltraTerm Computer Use

Usage:
  ultraterm-computer-use [command] [options]

Commands:
  mcp                  Optional: start the stdio MCP server for hosts that only speak MCP.
  update               Install a newer release after verification (help update for options).
  config               View or persist settings (macOS screenshots, update check).
  capabilities         Report the command line and native runtime.
  doctor               Print permission status and launch onboarding if needed on macOS.
  locked-use           macOS status, settings, enable, disable, or recovery.
  list-apps            Print running or recently used apps.
  snapshot <app>       Print the current accessibility snapshot for an app.
  call <tool> [flags]  Call one tool, or run a JSON array of tool calls in one session (--calls, --calls-file).
                       A tool name also works directly (macOS: click --app X); 'help <tool>' lists its flags.
  batch                Same as 'call' with a JSON array: batch --calls '[...]' or batch --calls-file <path>.
  turn-ended           Notify the running MCP process that the host turn ended.
  install-claude-mcp   Install the MCP server into ~/.claude.json for this project.
  install-gemini-mcp   Install the MCP server into Gemini CLI config.
  install-codex-mcp    Install the MCP server into ~/.codex/config.toml.
  install-opencode-mcp Install the MCP server into ~/.config/opencode.
  install-dsh-mcp      Install the MCP server into a DeepSeek Harness profile.
  install-codex-plugin Install the plugin into the local Codex plugin cache.
  help [command]       Show general or command-specific help.
  version              Print the CLI version.

Global options:
  -h, --help           Show help.
  -v, --version        Show version.

'ultraterm-computer-use mcp' is optional: the skill and the CLI cover the same tools without it.";

const DSH_HELP: &str = "Usage: ultraterm-computer-use install-dsh-mcp [options]

Install the ultraterm-computer-use stdio MCP server into a DeepSeek Harness (DSH)
profile, and register the turn-boundary hook that keeps the software cursor from
sticking on screen. This uses DSH's generic MCP client. The managed block in the
profile patch is replaced in place on every run.

Options:
  --profile <name>   DSH profile to patch (default: web)
  --dsh-home <dir>   Harness home (default: $DSH_HOME or ~/.dsh)
  --command <path>   Executable DSH spawns for the MCP server (default: auto-detect)
  --no-hook          Do not write the turn-boundary hook config or its patch row
  --no-skill         Do not copy the skill into <dsh-home>/skills
  --force-skill      Replace a differing skill folder (a timestamped backup is kept)
  -h, --help         Show this help.

Environment:
  DSH_HOME                         Harness home; same meaning as --dsh-home
  ULTRATERM_COMPUTER_USE_COMMAND   Same meaning as --command";

fn exe_name(base: &str) -> String {
    if cfg!(windows) {
        format!("{}.exe", base)
    } else {
        base.to_string()
    }
}

/// The native runtime next to this command line: release layout, app bundle, source build, installed app.
fn native_path() -> Result<String, String> {
    if let Some(p) = util::env_var("ULTRATERM_COMPUTER_USE_NATIVE") {
        return Ok(p);
    }
    let exe = util::exe_path();
    let dir = util::parent_dir(&exe);
    let mut candidates = vec![format!("{}/{}", dir, exe_name("ultraterm-computer-use-native"))];
    candidates.push(format!("{}/../MacOS/UltraTermComputerUse", dir));
    if let Some(root) = resource_root() {
        if cfg!(target_os = "macos") {
            candidates.push(format!("{}/dist/UltraTerm Computer Use (Dev).app/Contents/MacOS/UltraTermComputerUse", root));
            candidates.push(format!("{}/dist/UltraTerm Computer Use.app/Contents/MacOS/UltraTermComputerUse", root));
        } else {
            let os = if cfg!(windows) {
                "windows"
            } else {
                "linux"
            };
            let arch = if cfg!(target_arch = "aarch64") {
                "arm64"
            } else {
                "amd64"
            };
            candidates.push(format!("{}/dist/{}/{}/{}", root, os, arch, exe_name(TOOL)));
        }
    }
    if cfg!(target_os = "macos") {
        for base in [util::home(), String::new()] {
            candidates.push(format!("{}/Applications/UltraTerm Computer Use.app/Contents/MacOS/UltraTermComputerUse", base));
        }
    }
    if native::is_native_macos() {
        let self_exe = util::exe_path();
        if !self_exe.is_empty() {
            return Ok(self_exe);
        }
    }
    for c in &candidates {
        if util::is_executable(c) {
            return Ok(c.clone());
        }
    }
    Err(format!("native runtime is missing; looked for: {}", candidates.join(", ")))
}

/// The folder holding skills/ and plugins/: release folder, app Resources or a source checkout.
fn resource_root() -> Option<String> {
    if let Some(p) = util::env_var("ULTRATERM_COMPUTER_USE_ROOT") {
        return Some(p);
    }
    let mut dir = PathBuf::from(util::exe_path());
    while dir.pop() {
        for base in [dir.clone(), dir.join("Resources/share")] {
            if base.join("plugins/ultraterm-computer-use").is_dir() {
                return Some(base.to_string_lossy().to_string());
            }
        }
    }
    None
}

#[cfg(unix)]
fn delegate(native: &str, args: &[String]) -> Result<i32, String> {
    use std::os::unix::process::CommandExt;
    // Replacing the process keeps signals, stdio and the exit code exactly the runtime's own.
    let error = Command::new(native).args(args).exec();
    Err(format!("cannot start {}: {}", native, error))
}

#[cfg(not(unix))]
fn delegate(native: &str, args: &[String]) -> Result<i32, String> {
    let status = Command::new(native).args(args).status().map_err(|e| format!("cannot start {}: {}", native, e))?;
    Ok(status.code().unwrap_or(1))
}

fn capabilities(args: &[String]) -> Result<i32, String> {
    if args.iter().any(|a| a != "--json") {
        return Err(format!("Unknown capabilities option: {}", args.join(" ")));
    }
    let found = native_path();
    let available = found.is_ok();
    let path = found.clone().unwrap_or_default();
    if args.is_empty() {
        println!("cli: available ({})", util::exe_path());
        match found {
            Ok(p) => println!("native: available ({})", p),
            Err(e) => println!("native: unavailable ({})", e),
        }
    } else {
        let report = json!( {
            "schemaVersion": 2,
            "runtime": {
                "cli": {
                    "available": true, "path": util::exe_path(), "version": update::version()
                },
                "native": {
                    "available": available, "path": path
                }
            },
            "capabilities": {
                "nativeMcp": {
                    "available": available, "lifecycle": "stdio-session"
                }
            }
        });
        println!("{}", serde_json::to_string_pretty(&report).map_err(|e| e.to_string())?);
    }
    Ok(0)
}

/// Splits `--flag value` options; anything not listed is an error.
fn option_value(args: &[String], index: usize) -> Result<String, String> {
    if index + 1 >= args.len() || args[index + 1].is_empty() {
        return Err(format!("{} requires a value", args[index]));
    }
    Ok(args[index + 1].clone())
}

fn install_help(command: &str) -> String {
    let extra = if command == "install-gemini-mcp" {
        " [--scope project|user]"
    } else {
        ""
    };
    format!("Usage:\n  ultraterm-computer-use {}{}\n\nThis helper updates a local MCP or plugin config to run:\n  ultraterm-computer-use mcp", command, extra)
}

fn no_args(command: &str, args: &[String]) -> Result<(), String> {
    if args.is_empty() {
        Ok(())
    } else {
        Err(format!("Unknown argument: {}\n{}", args[0], install_help(command)))
    }
}

fn current_dir() -> Result<String, String> {
    let dir = std::env::current_dir().map_err(|e| e.to_string())?;
    let real = std::fs::canonicalize(&dir).map_err(|e| e.to_string())?;
    Ok(real.to_string_lossy().to_string())
}

fn codex_home() -> String {
    util::env_var("CODEX_HOME").unwrap_or_else(|| format!("{}/.codex", util::home()))
}

fn install_opencode() -> Result<String, String> {
    if let Some(path) = util::env_var("OPENCODE_CONFIG_PATH") {
        return clients::opencode(&path, "");
    }
    let base = util::env_var("XDG_CONFIG_HOME").unwrap_or_else(|| format!("{}/.config", util::home()));
    let main = format!("{}/opencode/opencode.json", base);
    let other = format!("{}/opencode/config.json", base);
    if !PathBuf::from(&main).is_file() && PathBuf::from(&other).is_file() {
        clients::opencode(&other, &main)
    } else {
        clients::opencode(&main, &other)
    }
}

fn install_gemini(args: &[String]) -> Result<String, String> {
    let mut scope = "project".to_string();
    let mut i = 0;
    while i < args.len() {
        if args[i] != "--scope" {
            return Err(format!("Unknown argument: {}", args[i]));
        }
        scope = option_value(args, i)?;
        i += 2;
    }
    let default_path = match scope.as_str() {
        "project" => format!("{}/.gemini/settings.json", current_dir()?),
        "user" => format!("{}/.gemini/settings.json", util::home()),
        _ => return Err(format!("Unsupported Gemini scope: {}", scope)),
    };
    clients::gemini(&util::env_var("GEMINI_CONFIG_PATH").unwrap_or(default_path))
}

fn command_on_path(name: &str) -> Option<String> {
    let path = util::env_var("PATH")?;
    for dir in std::env::split_paths(&path) {
        let candidate = dir.join(exe_name(name)).to_string_lossy().to_string();
        if util::is_executable(&candidate) {
            return Some(candidate);
        }
    }
    None
}

/// DSH spawns the executable directly, so it must be an absolute path that exists.
fn dsh_command(explicit: &str) -> Result<String, String> {
    let mut given = explicit.to_string();
    let mut source = "--command";
    if given.is_empty() {
        given = util::env_var("ULTRATERM_COMPUTER_USE_COMMAND").unwrap_or_default();
        source = "ULTRATERM_COMPUTER_USE_COMMAND";
    }
    if !given.is_empty() {
        if !PathBuf::from(&given).is_absolute() {
            return Err(format!("{} must be an absolute executable path: {}", source, given));
        }
        if !util::is_executable(&given) {
            return Err(format!("{} is not an executable file: {}", source, given));
        }
        return Ok(given);
    }
    let mut candidates = Vec::new();
    for base in [util::home(), String::new()] {
        for app in ["UltraTerm Computer Use (Dev).app", "UltraTerm Computer Use.app"] {
            candidates.push(format!("{}/Applications/{}/Contents/MacOS/UltraTermComputerUse", base, app));
        }
    }
    if let Some(found) = command_on_path(TOOL) {
        candidates.push(found);
    }
    for c in candidates {
        if PathBuf::from(&c).is_absolute() && util::is_executable(&c) {
            return Ok(c);
        }
    }
    Err("Could not find an UltraTerm Computer Use executable to register.\nPass one with --command \"/path/to/UltraTerm Computer Use.app/Contents/MacOS/UltraTermComputerUse\",\nor install a release first.".to_string())
}

fn same_tree(left: &str, right: &str) -> bool {
    let a = PathBuf::from(left);
    let b = PathBuf::from(right);
    if a.is_dir() != b.is_dir() {
        return false;
    }
    if !a.is_dir() {
        return std::fs::read(left).ok() == std::fs::read(right).ok();
    }
    let names = |p: &str| -> Vec<String> {
        let mut out = Vec::new();
        if let Ok(entries) = std::fs::read_dir(p) {
            for e in entries {
                if let Ok(e) = e {
                    out.push(e.file_name().to_string_lossy().to_string());
                }
            }
        }
        out.sort();
        out
    };
    let listed = names(left);
    listed == names(right) && listed.iter().all(|n| same_tree(&format!("{}/{}", left, n), &format!("{}/{}", right, n)))
}

fn install_dsh(args: &[String]) -> Result<i32, String> {
    let mut dsh_home = util::env_var("DSH_HOME").unwrap_or_else(|| format!("{}/.dsh", util::home()));
    let mut profile = "web".to_string();
    let mut explicit = String::new();
    let mut with_hook = true;
    let mut with_skill = true;
    let mut force = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--profile" => {
                profile = option_value(args, i)?;
                i += 1;
            }
            "--dsh-home" => {
                dsh_home = option_value(args, i)?;
                i += 1;
            }
            "--command" => {
                explicit = option_value(args, i)?;
                i += 1;
            }
            "--no-hook" => with_hook = false,
            "--no-skill" => with_skill = false,
            "--force-skill" => force = true,
            "-h" | "--help" => {
                println!("{}", DSH_HELP);
                return Ok(0);
            }
            other => return Err(format!("Unknown argument: {}\n{}", other, DSH_HELP)),
        }
        i += 1;
    }
    let command = dsh_command(&explicit)?;
    // Fail before changing profile files if the executable is not this MCP server.
    println!("{}", clients::probe(&command)?);
    let patch = format!("{}/profiles/{}/cordis.patch.yml", dsh_home, profile);
    let hooks = format!("{}/ocu-hooks.json", dsh_home);
    println!("{}", clients::dsh(&patch, &hooks, &command, with_hook)?);
    if !with_hook {
        eprintln!("Turn-boundary hook skipped (--no-hook); the software cursor can stay on screen between turns.");
    }
    let target = format!("{}/skills/{}", dsh_home, TOOL);
    let mut skill = "not installed (--no-skill)".to_string();
    if with_skill {
        let source = resource_root().map(|r| format!("{}/skills/{}", r, TOOL)).unwrap_or_default();
        if source.is_empty() || !PathBuf::from(&source).is_dir() {
            eprintln!("Skill source not found; skipping the skill copy.");
            skill = "not installed (source missing)".to_string();
        } else if !PathBuf::from(&target).exists() {
            util::copy_tree(&source, &target)?;
            skill = format!("installed at {}", target);
        } else if same_tree(&source, &target) {
            println!("Skill already current at {}", target);
            skill = format!("already current at {}", target);
        } else if force {
            let stamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
            let backup = format!("{}.bak-{}", target, stamp);
            std::fs::rename(&target, &backup).map_err(|e| format!("cannot move {}: {}", target, e))?;
            eprintln!("Existing skill moved to {}", backup);
            util::copy_tree(&source, &target)?;
            skill = format!("replaced at {} (backup: {})", target, backup);
        } else {
            eprintln!("Skill at {} differs from this release; leaving it untouched so a\nlocal copy is never overwritten silently. Re-run with --force-skill to replace it\n(a timestamped backup is kept).", target);
            skill = format!("left existing copy untouched at {}", target);
        }
    }
    let cursor = if with_hook {
        format!("hidden automatically at each turn boundary via {}", hooks)
    } else {
        "not installed (--no-hook)".to_string()
    };
    println!("\nInstalled into DSH profile \"{}\".\n\n  tools      mcp__ocu__* (discovered from the installed UltraTerm Computer Use server)\n  cursor     {}\n  skill      {}\n", profile, cursor, skill);
    println!("This installs UltraTerm Computer Use through DSH's generic MCP compatibility path; it\ndoes not reserve DSH's first-class computer-use provider slot. DSH reloads the\nweb profile when the patch changes. Other profiles may require a restart. On\nmacOS, grant Accessibility and Screen Recording to the app bundle once; verify\nwith:\n\n  \"{}\" doctor", command);
    Ok(0)
}

fn install_codex_plugin(args: &[String]) -> Result<String, String> {
    no_args("install-codex-plugin", args)?;
    let root = resource_root().ok_or_else(|| "cannot find the plugin files next to this command".to_string())?;
    let native = native_path()?;
    // On macOS the plugin carries the whole app bundle.
    let mut payload = util::env_var("ULTRATERM_COMPUTER_USE_PAYLOAD").unwrap_or(native.clone());
    let real = std::fs::canonicalize(&payload).map(|p| p.to_string_lossy().to_string()).unwrap_or(payload.clone());
    if let Some(at) = real.rfind(".app/Contents/MacOS/") {
        payload = real[..at + 4].to_string();
    }
    clients::codex_plugin(&root, &payload, &codex_home())
}

fn help_for(command: &str) -> Option<String> {
    if tools::is_known_tool(command) {
        return tools::tools_text(Some(command)).ok();
    }
    match command {
        "update" => Some(update::HELP.to_string()),
        "config" => Some(config::HELP.to_string()),
        "capabilities" => Some("Usage:\n  ultraterm-computer-use capabilities [--json]".to_string()),
        "install-dsh-mcp" => Some(DSH_HELP.to_string()),
        "install-claude-mcp" | "install-codex-mcp" | "install-gemini-mcp" | "install-opencode-mcp" | "install-codex-plugin" => Some(install_help(command)),
        _ => None,
    }
}

fn printed(result: Result<String, String>) -> Result<i32, String> {
    let text = result?;
    println!("{}", text);
    Ok(0)
}

/// The signed app updates itself; release-archive installs update here.
fn native_updates() -> bool {
    false
}

fn use_external_native() -> bool {
    !native::is_native_macos() || util::env_var("ULTRATERM_COMPUTER_USE_NATIVE").is_some()
}

fn run(args: &[String]) -> Result<i32, String> {
    let command = if args.is_empty() {
        String::new()
    } else {
        args[0].clone()
    };
    let rest: Vec<String> = if args.is_empty() {
        Vec::new()
    } else {
        args[1..].to_vec()
    };
    let wants_help = rest.len() == 1 && (rest[0] == "--help" || rest[0] == "-h");
    if command == "-h" || command == "--help" || (command == "help" && rest.is_empty()) {
        println!("{}", HELP);
        return Ok(0);
    }
    if command == "-v" || command == "--version" || command == "version" {
        println!("{}", update::version());
        return Ok(0);
    }
    if command == "help" {
        if let Some(text) = help_for(&rest[0]) {
            if !(rest[0] == "update" && native_updates()) {
                println!("{}", text);
                return Ok(0);
            }
        }
        if !use_external_native() {
            println!("{}", HELP);
            return Ok(0);
        }
        return delegate(&native_path()?, args);
    }
    if wants_help && !(command == "update" && native_updates()) {
        if let Some(text) = help_for(&command) {
            println!("{}", text);
            return Ok(0);
        }
    }
    match command.as_str() {
        "__refresh" => {
            update::refresh();
            Ok(0)
        }
        "config" => printed(config::command(&rest)),
        "capabilities" => capabilities(&rest),
        "update" => if use_external_native() && util::env_var("ULTRATERM_COMPUTER_USE_RELEASE_UPDATER").is_none() {
            delegate(&native_path()?, args)
        } else {
            update::command(&rest)
        },
        "js" | "repl" => Err(format!("'{}' was removed with the Node launcher. Run a JSON array of tool calls in one session instead: {} call --calls '[...]' (or --calls-file <path>).", command, TOOL)),
        "install-claude-mcp" => {
            no_args(&command, &rest)?;
            let path = util::env_var("CLAUDE_CONFIG_PATH").unwrap_or_else(|| format!("{}/.claude.json", util::home()));
            printed(clients::claude(&path, &current_dir()?))
        }
        "install-gemini-mcp" => printed(install_gemini(&rest)),
        "install-codex-mcp" => {
            no_args(&command, &rest)?;
            printed(clients::codex(&format!("{}/config.toml", codex_home())))
        }
        "install-opencode-mcp" => {
            no_args(&command, &rest)?;
            printed(install_opencode())
        }
        "install-dsh-mcp" => install_dsh(&rest),
        "install-codex-plugin" => printed(install_codex_plugin(&rest)),
        _ => {
            if !use_external_native() {
                if command != "mcp" && command != "turn-ended" && command != "__ultraterm-computer-use-app-agent" && !command.is_empty() && !rest.iter().any(|a| a == "--json") {
                    update::notice();
                }
                return runtime::dispatch_native_macos(&command, &rest);
            }
            let native = native_path()?;
            let mut forwarded = args.to_vec();
            if command == "batch" {
                forwarded[0] = "call".to_string();
            }
            if command != "mcp" && command != "turn-ended" && !rest.iter().any(|a| a == "--json") {
                update::notice();
            }
            delegate(&native, &forwarded)
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).filter(|a| !a.starts_with("-psn_")).collect();
    match run(&args) {
        Ok(code) => std::process::exit(code),
        Err(message) => {
            eprintln!("{}: {}", TOOL, message);
            std::process::exit(1);
        }
    }
}
