//! `update` for release-archive installs (update contract v1, docs/updates.md).
//! macOS app bundles update through the signed native updater instead.
use crate::config;
use crate::util;
use serde_json:: {
    json, Value
};
use std::fs;
use std::io:: {
    IsTerminal, Write
};
use std::path::PathBuf;
use std::process:: {
    Command, Stdio
};
use std::time:: {
    SystemTime, UNIX_EPOCH
};

const SLUG: &str = "your-org/ultraterm-computer-use";
const TOOL: &str = "ultraterm-computer-use";
const DAY: i64 = 86400;
const MAX_LOG_BYTES: usize = 262144;

pub const HELP: &str = "Usage:
  ultraterm-computer-use update                 Show the newer release and install it after verification.
  ultraterm-computer-use update --check         Report only: exit 0 current, 10 update available, 1 check failed.
  ultraterm-computer-use update --skip          Hide this version's notice until a newer one appears.
  ultraterm-computer-use update --auto on|off|status
                                                Install future updates automatically (off by default).
  ultraterm-computer-use update --rollback      Go back to the previous release (install.sh and install.ps1 installs).

Checks are anonymous and at most daily. ULTRATERM_COMPUTER_USE_NO_UPDATE_CHECK=1 or
`ultraterm-computer-use config set updates.check false` turns them off. See docs/updates.md.";

pub fn version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// Only stable x.y.z (optional leading v).
pub fn parse_version(value: &str) -> Option<(i64, i64, i64)> {
    let text = value.trim();
    let text = text.strip_prefix("v").unwrap_or(text);
    let parts: Vec<String> = text.split('.').map(|s| s.to_string()).collect();
    if parts.len() != 3 || parts.iter().any(|p| p.is_empty() || p.chars().any(|c| !c.is_ascii_digit())) {
        return None;
    }
    let a = parts[0].parse::<i64>().ok()?;
    let b = parts[1].parse::<i64>().ok()?;
    let c = parts[2].parse::<i64>().ok()?;
    Some((a, b, c))
}

pub fn is_newer(latest: &str, current: &str) -> bool {
    match (parse_version(latest), parse_version(current)) {
        (Some(a), Some(b)) => a > b,
        _ => false,
    }
}

fn cache_dir() -> String {
    if cfg!(target_os = "macos") {
        format!("{}/Library/Caches/{}", util::home(), TOOL)
    } else if cfg!(windows) {
        let base = util::env_var("LOCALAPPDATA").unwrap_or_else(|| format!("{}/AppData/Local", util::home()));
        format!("{}/{}/Cache", base, TOOL)
    } else {
        let base = util::env_var("XDG_CACHE_HOME").unwrap_or_else(|| format!("{}/.cache", util::home()));
        format!("{}/{}", base, TOOL)
    }
}

fn state_path() -> String {
    format!("{}/update-state.json", cache_dir())
}

fn read_state() -> Value {
    let text = util::read_text(&state_path()).unwrap_or_default();
    match serde_json::from_str::<Value>(&text) {
        Ok(v) => if v.is_object() {
            v
        } else {
            json!( {})
        },
        Err(_) => json!( {}),
    }
}

fn set_state(key: &str, value: Value) -> Result<(), String> {
    let mut state = read_state();
    state[key] = value;
    util::write_atomic(&state_path(), &format!("{}\n", state), true)
}

fn state_text(state: &Value, key: &str) -> String {
    state.get(key).and_then(|v| v.as_str()).unwrap_or("").to_string()
}

fn state_number(state: &Value, key: &str) -> i64 {
    state.get(key).and_then(|v| v.as_i64()).unwrap_or(0)
}

fn state_flag(state: &Value, key: &str) -> bool {
    state.get(key).and_then(|v| v.as_bool()).unwrap_or(false)
}

fn release_slug() -> Option<String> {
    if SLUG.starts_with("your-org/") {
        None
    } else {
        Some(SLUG.to_string())
    }
}

/// One anonymous GET through the system curl, so no TLS library is linked in.
fn download(url: &str, seconds: &str, target: &str) -> Result<String, String> {
    let mut command = Command::new(if cfg!(windows) {
        "curl.exe"
    } else {
        "curl"
    });
    command.args(["-fsSL", "--max-time", seconds, "-A", "ultraterm-computer-use-update-check"]);
    if !target.is_empty() {
        command.args(["-o", target]);
    }
    let output = command.arg(url).output().map_err(|e| format!("cannot run curl: {}", e))?;
    if !output.status.success() {
        return Err(format!("download failed: {} ({})", url, String::from_utf8_lossy(&output.stderr).trim()));
    }
    Ok(String::from_utf8_lossy(&output.stdout).to_string())
}

/// Latest stable version and the first lines of its notes; records the result either way.
fn check_now() -> Result<(String, String), String> {
    let result = fetch_latest();
    set_state("lastCheckAt", json!(now()))?;
    match result {
        Ok((found, notes)) => {
            set_state("latestVersion", json!(found.clone()))?;
            set_state("lastError", Value::Null)?;
            Ok((found, notes))
        }
        Err(e) => {
            set_state("lastError", json!(format!("check failed: {}", e)))?;
            Err(e)
        }
    }
}

fn fetch_latest() -> Result<(String, String), String> {
    let url = match util::env_var("ULTRATERM_COMPUTER_USE_UPDATE_API") {
        Some(u) => u,
        None => match release_slug() {
            Some(slug) => format!("https://api.github.com/repos/{}/releases/latest", slug),
            None => return Err("this build names no GitHub repository".to_string()),
        },
    };
    let body = download(&url, "4", "")?;
    let release: Value = serde_json::from_str(&body).map_err(|e| format!("bad release record: {}", e))?;
    let draft = release.get("draft").and_then(|v| v.as_bool()).unwrap_or(false);
    let pre = release.get("prerelease").and_then(|v| v.as_bool()).unwrap_or(false);
    let tag = release.get("tag_name").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if draft || pre || parse_version(&tag).is_none() {
        return Ok((String::new(), String::new()));
    }
    let notes: Vec<String> = release.get("body").and_then(|v| v.as_str()).unwrap_or("")
    .lines().map(|l| l.to_string()).filter(|l| !l.trim().is_empty()).take(6).collect();
    Ok((tag.trim_start_matches('v').to_string(), notes.join("\n")))
}

/// The release folder of an install.sh / install.ps1 copy: <home>/app/release-*/bin/<exe>.
fn release_dir() -> Option<PathBuf> {
    let exe = PathBuf::from(util::exe_path());
    let release = exe.parent()?.parent()?;
    let name = release.file_name()?.to_string_lossy().to_string();
    let app = release.parent()?.file_name()?.to_string_lossy().to_string();
    if name.starts_with("release-") && app == "app" {
        Some(release.to_path_buf())
    } else {
        None
    }
}

fn other_releases(release: &PathBuf) -> Vec<String> {
    let mut found = Vec::new();
    let Some(app) = release.parent() else {
        return found;
    };
    let current = release.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let Ok(entries) = fs::read_dir(app) else {
        return found;
    };
    for entry in entries {
        let Ok(entry) = entry else {
            continue;
        };
        let name = entry.file_name().to_string_lossy().to_string();
        if name != current && name.starts_with("release-") && entry.path().is_dir() {
            found.push(entry.path().to_string_lossy().to_string());
        }
    }
    found
}

fn release_version(release: &str) -> String {
    util::read_text(&format!("{}/VERSION", release)).unwrap_or_default().trim().to_string()
}

fn rollback() -> Result<String, String> {
    let Some(release) = release_dir() else {
        return Err("rollback is only available for install.sh and install.ps1 installs".to_string());
    };
    let others = other_releases(&release);
    let Some(previous) = others.first() else {
        return Err("no previous release is kept; it is removed 7 days after an update".to_string());
    };
    // The command shim points at this folder, so the previous release moves into its place.
    let current = release.to_string_lossy().to_string();
    let parked = format!("{}.rollback", current);
    let version = release_version(previous);
    fs::rename(&current, &parked).map_err(|e| format!("cannot move {}: {}", current, e))?;
    if let Err(e) = fs::rename(previous, &current) {
        let _ = fs::rename(&parked, &current);
        return Err(format!("cannot restore {}: {}", previous, e));
    }
    let _ = fs::remove_dir_all(&parked);
    Ok(version)
}

/// The rollback copy goes 7 days after the update.
fn prune_rollback() {
    let Some(release) = release_dir() else {
        return;
    };
    if util::env_var("UTCU_INSTALL_CHECK").is_some() {
        return;
    }
    let others = other_releases(&release);
    if others.is_empty() {
        return;
    }
    let stamp = util::read_text(&format!("{}/INSTALLED_AT", release.to_string_lossy())).unwrap_or_default();
    let installed = stamp.trim().parse::<i64>().unwrap_or(0);
    if installed > 0 && now() - installed > 7 * DAY {
        for other in others {
            let _ = fs::remove_dir_all(&other);
        }
    }
}

pub fn checksum_of(sums: &str, name: &str) -> Option<String> {
    for line in sums.lines() {
        let fields: Vec<String> = line.split_whitespace().map(|s| s.to_string()).collect();
        if fields.len() == 2 && fields[0].len() == 64 && fields[1].trim_start_matches('*') == name {
            return Some(fields[0].to_lowercase());
        }
    }
    None
}

/// Downloads the release installer, checks it against SHA256SUMS and runs it pinned to that version.
/// The installer checks the archive against the same file before it replaces anything.
fn install(version: &str, quiet_log: &str) -> Result<(), String> {
    let Some(release) = release_dir() else {
        return Err("this copy was not installed by install.sh or install.ps1; install the new release by hand".to_string());
    };
    let base = match util::env_var("UTCU_RELEASE_BASE") {
        Some(b) => b.trim_end_matches('/').to_string(),
        None => match release_slug() {
            Some(slug) => format!("https://github.com/{}/releases/download/v{}", slug, version),
            None => return Err("this build names no GitHub repository".to_string()),
        },
    };
    let dir = std::env::temp_dir().join(format!("{}-update-{}", TOOL, std::process::id()));
    fs::create_dir_all(&dir).map_err(|e| format!("cannot create {}: {}", dir.to_string_lossy(), e))?;
    let dir_text = dir.to_string_lossy().to_string();
    util::set_mode(&dir_text, 0o700);
    let result = run_installer(&base, version, &dir_text, &release, quiet_log);
    let _ = fs::remove_dir_all(&dir);
    result
}

fn run_installer(base: &str, version: &str, dir: &str, release: &PathBuf, quiet_log: &str) -> Result<(), String> {
    let sums = download(&format!("{}/SHA256SUMS", base), "300", "")?;
    let name = if cfg!(windows) {
        "install.ps1"
    } else {
        "install.sh"
    };
    let script = format!("{}/{}", dir, name);
    download(&format!("{}/{}", base, name), "300", &script)?;
    let Some(expected) = checksum_of(&sums, name) else {
        return Err(format!("SHA256SUMS has no entry for {}; nothing was installed", name));
    };
    let text = fs::read_to_string(&script).map_err(|e| format!("cannot read {}: {}", script, e))?;
    if std::crypto::sha256::str(text) != expected {
        return Err(format!("checksum mismatch for {}; nothing was installed", name));
    }
    let mut command = if cfg!(windows) {
        let mut c = Command::new("powershell");
        c.args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script.as_str()]);
        c
    } else {
        let mut c = Command::new("/bin/sh");
        c.arg(&script);
        c
    };
    let home = release.parent().and_then(|p| p.parent()).map(|p| p.to_string_lossy().to_string()).unwrap_or_default();
    command.env("UTCU_HOME", home).env("UTCU_VERSION", version).env("UTCU_RELEASE_BASE", base);
    if !quiet_log.is_empty() {
        let file = fs::OpenOptions::new().append(true).create(true).open(quiet_log).map_err(|e| e.to_string())?;
        command.stdin(Stdio::null()).stdout(Stdio::from(file)).stderr(Stdio::null());
    }
    let status = command.status().map_err(|e| format!("cannot run {}: {}", name, e))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("{} exited with {}", name, status.code().unwrap_or(-1)))
    }
}

fn ask(question: &str) -> String {
    print!("{}", question);
    let _ = std::io::stdout().flush();
    let mut line = String::new();
    let _ = std::io::stdin().read_line(&mut line);
    line.trim().to_lowercase()
}

pub fn command(args: &[String]) -> Result<i32, String> {
    let first = if args.is_empty() {
        String::new()
    } else {
        args[0].clone()
    };
    if args.len() == 1 && (first == "-h" || first == "--help") {
        println!("{}", HELP);
        return Ok(0);
    }
    let current = version();
    if first == "--auto" && args.len() == 2 && ["on", "off", "status"].iter().any(|v| *v == args[1]) {
        if args[1] != "status" {
            set_state("autoInstall", json!(args[1] == "on"))?;
            set_state("autoFailedVersion", Value::Null)?;
        }
        println!("automatic updates: {}", if state_flag(&read_state(), "autoInstall") {
            "on"
        } else {
            "off"
        });
        return Ok(0);
    }
    if args.len() > 1 || !["", "--check", "--skip", "--rollback"].iter().any(|v| *v == first) {
        eprintln!("unknown update option: {} (see: {} help update)", args.join(" "), TOOL);
        return Ok(2);
    }
    if first == "--rollback" {
        let restored = rollback()?;
        println!("Rolled back to {} {}.", TOOL, restored);
        return Ok(0);
    }
    let (latest, notes) = match check_now() {
        Ok(found) => found,
        Err(e) => {
            eprintln!("{} update: check failed: {}", TOOL, e);
            return Ok(1);
        }
    };
    if !is_newer(&latest, &current) {
        println!("{} {} is current", TOOL, current);
        return Ok(0);
    }
    if first == "--check" {
        println!("{} {} available (you have {})", TOOL, latest, current);
        return Ok(10);
    }
    if first == "--skip" {
        set_state("skippedVersion", json!(latest.clone()))?;
        println!("Skipped {}. A newer release will notify again.", latest);
        return Ok(0);
    }
    println!("{} {} -> {}", TOOL, current, latest);
    if !notes.is_empty() {
        println!("{}", notes);
    }
    let interactive = std::io::stdin().is_terminal() && std::io::stdout().is_terminal();
    if interactive {
        let answer = ask(&format!("Install {} now? [Y/n] ", latest));
        if !(answer.is_empty() || answer == "y" || answer == "yes") {
            return Ok(0);
        }
    }
    if let Err(e) = install(&latest, "") {
        set_state("lastError", json!(format!("install of {} failed: {}", latest, e)))?;
        return Err(e);
    }
    println!("Installed {}. It applies the next time {} starts.", latest, TOOL);
    let state = read_state();
    if interactive && !state_flag(&state, "autoInstall") && !state_flag(&state, "autoAsked") {
        let answer = ask("Install future updates automatically? [y/N] ");
        set_state("autoInstall", json!(answer == "y" || answer == "yes"))?;
        set_state("autoAsked", json!(true))?;
    }
    Ok(0)
}

fn checks_allowed() -> bool {
    if !std::io::stderr().is_terminal() || !std::io::stdout().is_terminal() || util::env_var("CI").is_some() {
        return false;
    }
    if util::env_var("ULTRATERM_COMPUTER_USE_NO_UPDATE_CHECK").map(|v| v != "0").unwrap_or(false) {
        return false;
    }
    // Agent hosts that run shell commands; their output goes to a model, not a person.
    if ["CLAUDECODE", "CODEX_SANDBOX", "GEMINI_CLI"].iter().any(|n| util::env_var(n).is_some()) {
        return false;
    }
    match config::inspect() {
        Ok(report) => config::value_of(&report, "updates.check") != json!(false),
        Err(_) => true,
    }
}

/// Runs before a native command and never waits on the network: a due check starts a detached
/// `__refresh` process, and the notice shows what the last check recorded.
pub fn notice() {
    prune_rollback();
    if release_dir().is_none() || !checks_allowed() {
        return;
    }
    let state = read_state();
    let time = now();
    let age = time - state_number(&state, "lastCheckAt");
    if !(age >= 0 && age < DAY) {
        // Claim today's check first, so concurrent commands do not start more than one.
        let _ = set_state("lastCheckAt", json!(time));
        let spawned = Command::new(util::exe_path()).arg("__refresh")
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
        if let Err(e) = spawned {
            let _ = set_state("lastError", json!(format!("check failed: {}", e)));
        }
    }
    let latest = state_text(&state, "latestVersion");
    let current = version();
    if !is_newer(&latest, &current) {
        return;
    }
    let skipped = state_text(&state, "skippedVersion");
    if !skipped.is_empty() && !is_newer(&latest, &skipped) {
        return;
    }
    // With automatic installs on, the background install handles it unless it already failed.
    if state_flag(&state, "autoInstall") && state_text(&state, "autoFailedVersion") != latest {
        return;
    }
    if state_text(&state, "lastShownVersion") == latest && time - state_number(&state, "lastShownAt") < DAY {
        return;
    }
    eprintln!("{} {} available (you have {}) · run: {} update", TOOL, latest, current, TOOL);
    eprintln!("turn on automatic updates: {} update --auto on · skip: {} update --skip", TOOL, TOOL);
    let _ = set_state("lastShownVersion", json!(latest));
    let _ = set_state("lastShownAt", json!(time));
}

/// Keeps one log file; the older half goes when it is full.
fn append_log(path: &str, line: &str) {
    let mut text = util::read_text(path).unwrap_or_default();
    text.push_str(&format!("{} {}\n", now(), line));
    if text.len() > MAX_LOG_BYTES {
        let lines: Vec<String> = text.lines().map(|l| l.to_string()).collect();
        text = format!("{}\n", lines[lines.len() / 2..].join("\n"));
    }
    let _ = util::write_atomic(path, &text, true);
}

/// The detached background process: check, and install when automatic updates are on.
pub fn refresh() {
    let Ok((latest, _)) = check_now() else {
        return;
    };
    let state = read_state();
    if !is_newer(&latest, &version()) || !state_flag(&state, "autoInstall") || state_text(&state, "autoFailedVersion") == latest {
        return;
    }
    let skipped = state_text(&state, "skippedVersion");
    if !skipped.is_empty() && !is_newer(&latest, &skipped) {
        return;
    }
    if release_dir().is_none() {
        return;
    }
    let log = format!("{}/auto-update.log", cache_dir());
    append_log(&log, &format!("installing {} (you have {})", latest, version()));
    match install(&latest, &log) {
        Ok(_) => {
            append_log(&log, &format!("installed {}; it applies the next time {} starts", latest, TOOL));
            let _ = set_state("autoFailedVersion", Value::Null);
        }
        Err(e) => {
            append_log(&log, &format!("install of {} failed: {}", latest, e));
            let _ = set_state("autoFailedVersion", json!(latest.clone()));
            let _ = set_state("lastError", json!(format!("automatic install of {} failed: {}", latest, e)));
        }
    }
}

#[test]
fn compares_versions_and_reads_checksums() {
    assert!(is_newer("v0.12.0", "0.11.9"));
    assert!(!is_newer("0.12.0-rc1", "0.11.0"));
    assert!(!is_newer("0.11.0", "0.11.0"));
    let sums = format!("{}  install.sh\n", "A".repeat(64));
    assert_eq!(checksum_of(&sums, "install.sh"), Some("a".repeat(64)));
    assert_eq!(checksum_of(&sums, "install.ps1"), None);
}
