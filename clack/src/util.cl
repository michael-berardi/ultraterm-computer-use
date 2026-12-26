use std::env;
use std::fs;
use std::path::PathBuf;

pub fn env_var(name: &str) -> Option<String> {
    match env::var(name) {
        Ok(v) => if v.is_empty() {
            None
        } else {
            Some(v)
        },
        Err(_) => None,
    }
}

pub fn home() -> String {
    match env_var("HOME") {
        Some(h) => h,
        None => env_var("USERPROFILE").unwrap_or(".".to_string()),
    }
}

pub fn read_text(path: &str) -> Result<String, String> {
    if !PathBuf::from(path).exists() {
        return Ok(String::new());
    }
    fs::read_to_string(path).map_err(|e| format!("Cannot read {}: {}", path, e))
}

pub fn parent_dir(path: &str) -> String {
    match PathBuf::from(path).parent() {
        Some(p) => p.to_string_lossy().to_string(),
        None => String::new(),
    }
}

#[cfg(unix)]
pub fn set_mode(path: &str, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(mode));
}

#[cfg(not(unix))]
pub fn set_mode(_path: &str, _mode: u32) {}

/// Temp file plus rename in the same folder. `private` makes it owner-only.
pub fn write_atomic(path: &str, text: &str, private: bool) -> Result<(), String> {
    let dir = parent_dir(path);
    if !dir.is_empty() && !PathBuf::from(&dir).exists() {
        fs::create_dir_all(&dir).map_err(|e| format!("Cannot create {}: {}", dir, e))?;
        if private {
            set_mode(&dir, 0o700);
        }
    }
    let temporary = format!("{}.{}.tmp", path, std::process::id());
    fs::write(&temporary, text).map_err(|e| format!("Cannot write {}: {}", temporary, e))?;
    if private {
        set_mode(&temporary, 0o600);
    }
    match fs::rename(&temporary, path) {
        Ok(_) => Ok(()),
        Err(e) => {
            let _ = fs::remove_file(&temporary);
            Err(format!("Cannot replace {}: {}", path, e))
        }
    }
}

pub fn copy_tree(source: &str, target: &str) -> Result<(), String> {
    let from = PathBuf::from(source);
    if from.is_dir() {
        fs::create_dir_all(target).map_err(|e| format!("Cannot create {}: {}", target, e))?;
        let entries = fs::read_dir(source).map_err(|e| format!("Cannot list {}: {}", source, e))?;
        for entry in entries {
            let entry = entry.map_err(|e| e.to_string())?;
            let name = entry.file_name().to_string_lossy().to_string();
            copy_tree(&format!("{}/{}", source, name), &format!("{}/{}", target, name))?;
        }
    } else {
        fs::copy(source, target).map_err(|e| format!("Cannot copy {} to {}: {}", source, target, e))?;
    }
    Ok(())
}

pub fn is_executable(path: &str) -> bool {
    let p = PathBuf::from(path);
    p.is_file() && executable_bit(path)
}

#[cfg(unix)]
fn executable_bit(path: &str) -> bool {
    use std::os::unix::fs::PermissionsExt;
    match fs::metadata(path) {
        Ok(m) => m.permissions().mode() & 0o111 != 0,
        Err(_) => false,
    }
}

#[cfg(not(unix))]
fn executable_bit(_path: &str) -> bool {
    true
}

/// Folder of the running executable, symlinks resolved.
pub fn exe_path() -> String {
    match env::current_exe() {
        Ok(p) => match fs::canonicalize(&p) {
            Ok(c) => c.to_string_lossy().to_string(),
            Err(_) => p.to_string_lossy().to_string(),
        },
        Err(_) => String::new(),
    }
}
