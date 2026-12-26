use crate::util;
use serde_json:: {
    json, Value
};

const KEYS: [&str; 8] = [
"virtualDisplay.enabled",
"image.maxLongEdgePixels",
"image.scaleDownAfterMaxSize",
"image.discardBelowPixelCount",
"image.format",
"image.lossless",
"image.quality",
"updates.check",
];

pub const HELP: &str = "Usage: ultraterm-computer-use config [list [--json] | path | get KEY | set KEY VALUE | reset KEY]
Settings: virtualDisplay.enabled, image.maxLongEdgePixels, image.scaleDownAfterMaxSize, image.discardBelowPixelCount, image.format, image.lossless, image.quality, updates.check
image.* and virtualDisplay.* apply to macOS. updates.check false turns off the daily update check.
image.maxLongEdgePixels: maximum long edge in pixels (null disables).
image.scaleDownAfterMaxSize: true resizes oversized images; false omits them.
image.discardBelowPixelCount: omit when width * height is below this total pixel count (0 disables).
Formats: png (default), jpg, webp (lossless); jpeg is a jpg alias.
Precedence: environment > config file > defaults. Changes apply on the next capture or tools/list; reconnect MCP clients to refresh cached schemas.
virtualDisplay.enabled: false by default; true exposes window_placement and permits virtual display creation.
Examples:
  ultraterm-computer-use config set virtualDisplay.enabled true
  ultraterm-computer-use config set image.format jpg
  ultraterm-computer-use config set image.maxLongEdgePixels 1024
  ultraterm-computer-use config reset image.format";

fn default_of(key: &str) -> Value {
    match key {
        "virtualDisplay.enabled" => json!(false),
        "image.scaleDownAfterMaxSize" => json!(true),
        "image.discardBelowPixelCount" => json!(0),
        "image.format" => json!("png"),
        "image.lossless" => json!(true),
        "image.quality" => json!(80),
        "updates.check" => json!(true),
        _ => Value::Null,
    }
}

fn env_of(key: &str) -> &'static str {
    match key {
        "virtualDisplay.enabled" => "ULTRATERM_COMPUTER_USE_VIRTUAL_DISPLAY_ENABLED",
        "image.maxLongEdgePixels" => "ULTRATERM_COMPUTER_USE_IMAGE_MAX_DIMENSION",
        "image.scaleDownAfterMaxSize" => "ULTRATERM_COMPUTER_USE_IMAGE_SCALE_DOWN_AFTER_MAX_SIZE",
        "image.discardBelowPixelCount" => "ULTRATERM_COMPUTER_USE_IMAGE_DISCARD_BELOW_PIXEL_COUNT",
        "image.format" => "ULTRATERM_COMPUTER_USE_IMAGE_FORMAT",
        "image.lossless" => "ULTRATERM_COMPUTER_USE_IMAGE_LOSSLESS",
        "image.quality" => "ULTRATERM_COMPUTER_USE_IMAGE_QUALITY",
        _ => "",
    }
}

fn check_key(key: &str) -> Result<(), String> {
    if KEYS.iter().any(|k| *k == key) {
        Ok(())
    } else {
        Err(format!("Unknown setting: {}", key))
    }
}

fn integer_in(key: &str, value: f64, min: f64, max: f64) -> Result<Value, String> {
    if value.is_finite() && value >= min && value <= max && value.fract() == 0.0 {
        Ok(json!(value as i64))
    } else {
        Err(format!("{} must be an integer between {} and {}", key, min as i64, max as i64))
    }
}

/// Text from the command line or the environment to a typed setting.
pub fn parse_setting(key: &str, raw: &str) -> Result<Value, String> {
    check_key(key)?;
    match key {
        "virtualDisplay.enabled" | "image.scaleDownAfterMaxSize" | "image.lossless" | "updates.check" => match raw {
            "true" => Ok(json!(true)),
            "false" => Ok(json!(false)),
            _ => Err(format!("{} must be true or false", key)),
        },
        "image.format" => match raw {
            "png" => Ok(json!("png")),
            "jpg" | "jpeg" => Ok(json!("jpg")),
            "webp" => Ok(json!("webp")),
            _ => Err(format!("{} must be png or jpg or webp", key)),
        },
        _ => {
            if key == "image.maxLongEdgePixels" && raw == "null" {
                return Ok(Value::Null);
            }
            let number = raw.trim().parse::<f64>().unwrap_or(f64::NAN);
            match key {
                "image.maxLongEdgePixels" => integer_in(key, number, 1.0, 16384.0),
                "image.discardBelowPixelCount" => integer_in(key, number, 0.0, 9007199254740991.0),
                _ => if number.is_finite() && number >= 0.0 && number <= 100.0 {
                    if number.fract() == 0.0 {
                        Ok(json!(number as i64))
                    } else {
                        Ok(json!(number))
                    }
                } else {
                    Err(format!("{} must be a number between 0 and 100", key))
                },
            }
        }
    }
}

/// A value stored in the file must already have the right JSON type.
fn check_stored(key: &str, value: &Value) -> Result<Value, String> {
    if value.is_null() {
        if key == "image.maxLongEdgePixels" {
            return Ok(Value::Null);
        }
        return Err(format!("{} has an invalid value", key));
    }
    let boolean = default_of(key).is_boolean();
    if key == "image.format" {
        return match value.as_str() {
            Some(s) => parse_setting(key, s),
            None => Err(format!("{} must be png or jpg or webp", key)),
        };
    }
    if boolean {
        return if value.is_boolean() {
            Ok(value.clone())
        } else {
            Err(format!("{} must be true or false", key))
        };
    }
    if value.is_number() {
        parse_setting(key, &value.to_string())
    } else {
        Err(format!("{} must be a number", key))
    }
}

pub fn config_path() -> String {
    if let Some(p) = util::env_var("ULTRATERM_COMPUTER_USE_CONFIG_FILE") {
        return p;
    }
    let base = util::env_var("XDG_CONFIG_HOME").unwrap_or_else(|| format!("{}/.config", util::home()));
    format!("{}/ultraterm-computer-use/config.json", base)
}

fn read_config(path: &str) -> Result<Value, String> {
    let text = util::read_text(path)?;
    if !std::path::PathBuf::from(path).exists() {
        return Ok(json!( {}));
    }
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("Cannot read config {}: {}", path, e))?;
    if !value.is_object() {
        return Err("Config must be a JSON object".to_string());
    }
    for section in ["image", "virtualDisplay", "updates"] {
        if let Some(s) = value.get(section) {
            if !s.is_object() {
                return Err(format!("Config {} must be an object", section));
            }
        }
    }
    Ok(value)
}

fn split_key(key: &str) -> (String, String) {
    let parts: Vec<String> = key.split('.').map(|s| s.to_string()).collect();
    (parts[0].clone(), parts[1].clone())
}

pub struct Setting {
    pub key: String,
    pub value: Value,
    pub source: String,
}

pub struct Report {
    pub path: String,
    pub settings: Vec<Setting>,
    pub warnings: Vec<String>,
}

pub fn inspect() -> Result<Report, String> {
    let path = config_path();
    let persisted = read_config(&path)?;
    let mut settings = Vec::new();
    let mut warnings = Vec::new();
    for key in KEYS {
        let (section, name) = split_key(key);
        let mut value = default_of(key);
        let mut source = "default".to_string();
        let mut stored = persisted.get(&section).and_then(|s| s.get(&name));
        if stored.is_none() && key == "image.maxLongEdgePixels" {
            stored = persisted.get("image").and_then(|s| s.get("maxDimension"));
        }
        if let Some(found) = stored {
            match check_stored(key, found) {
                Ok(v) => {
                    value = v;
                    source = "file".to_string();
                }
                Err(e) => warnings.push(e),
            }
        }
        let variable = env_of(key);
        if !variable.is_empty() {
            if let Ok(raw) = std::env::var(variable) {
                match parse_setting(key, &raw) {
                    Ok(v) => {
                        value = v;
                        source = "env".to_string();
                    }
                    Err(e) => {
                        if key == "virtualDisplay.enabled" {
                            value = json!(false);
                            source = "default".to_string();
                        }
                        warnings.push(format!("{}: {}", variable, e));
                    }
                }
            }
        }
        settings.push(Setting {
            key: key.to_string(), value, source
        });
    }
    Ok(Report {
        path, settings, warnings
    })
}

pub fn value_of(report: &Report, key: &str) -> Value {
    for s in &report.settings {
        if s.key == key {
            return s.value.clone();
        }
    }
    Value::Null
}

fn show(value: &Value) -> String {
    match value.as_str() {
        Some(s) => s.to_string(),
        None => value.to_string(),
    }
}

fn save(path: &str, config: &Value) -> Result<(), String> {
    let text = serde_json::to_string_pretty(config).map_err(|e| e.to_string())?;
    util::write_atomic(path, &format!("{}\n", text), true)
}

pub fn command(args: &[String]) -> Result<String, String> {
    let count = args.len();
    if count == 1 && (args[0] == "--help" || args[0] == "-h") {
        return Ok(HELP.to_string());
    }
    let action = if count == 0 {
        "list".to_string()
    } else {
        args[0].clone()
    };
    if action == "path" && count == 1 {
        return Ok(config_path());
    }
    if action == "list" && (count <= 1 || (count == 2 && args[1] == "--json")) {
        let report = inspect()?;
        if count == 2 {
            let mut values = json!( {});
            let mut sources = json!( {});
            for s in &report.settings {
                values[s.key.as_str()] = s.value.clone();
                sources[s.key.as_str()] = json!(s.source.clone());
            }
            let out = json!( {
                "path": report.path.clone(), "values": values, "sources": sources, "warnings": report.warnings.clone()
            });
            return serde_json::to_string_pretty(&out).map_err(|e| e.to_string());
        }
        let mut lines = vec![format!("Config: {}", report.path), "Screenshot and virtual display settings apply to macOS.".to_string()];
        for s in &report.settings {
            lines.push(format!("{} = {} ({})", s.key, show(&s.value), s.source));
        }
        for w in &report.warnings {
            lines.push(format!("Warning: {}", w));
        }
        return Ok(lines.join("\n"));
    }
    if action == "get" && count == 2 {
        check_key(&args[1])?;
        let report = inspect()?;
        return Ok(show(&value_of(&report, &args[1])));
    }
    if action == "set" && count == 3 {
        let key = args[1].clone();
        let value = parse_setting(&key, &args[2])?;
        let path = config_path();
        let mut config = read_config(&path)?;
        let (section, name) = split_key(&key);
        if config.get(&section).is_none() {
            config[section.as_str()] = json!( {});
        }
        config[section.as_str()][name.as_str()] = value.clone();
        save(&path, &config)?;
        let mut message = format!("{} = {} saved to {}", key, show(&value), path);
        let variable = env_of(&key);
        if !variable.is_empty() && std::env::var(variable).is_ok() {
            message.push_str(&format!("\nWarning: {} overrides this saved setting.", variable));
        }
        return Ok(message);
    }
    if action == "reset" && count == 2 {
        let key = args[1].clone();
        check_key(&key)?;
        let path = config_path();
        let mut config = read_config(&path)?;
        let (section, name) = split_key(&key);
        if let Some(entry) = config.get_mut(&section) {
            if let Some(object) = entry.as_object_mut() {
                object.remove(&name);
                if key == "image.maxLongEdgePixels" {
                    object.remove("maxDimension");
                }
            }
        }
        if std::path::PathBuf::from(&path).exists() {
            save(&path, &config)?;
        }
        return Ok(format!("{} reset (environment overrides still apply)", key));
    }
    Err("Usage: ultraterm-computer-use config [list [--json] | path | get KEY | set KEY VALUE | reset KEY]".to_string())
}


pub fn effective_string(key: &str) -> Option<String> {
    let report = inspect().ok()?;
    value_of(&report, key).as_str().map(|s| s.to_string())
}

pub fn effective_i64(key: &str) -> Option<i64> {
    let report = inspect().ok()?;
    value_of(&report, key).as_i64()
}
#[test]
fn parses_settings() {
    assert_eq!(parse_setting("image.format", "jpeg").unwrap(), json!("jpg"));
    assert_eq!(parse_setting("image.maxLongEdgePixels", "null").unwrap(), Value::Null);
    assert_eq!(parse_setting("image.quality", "55").unwrap(), json!(55));
    assert!(parse_setting("image.quality", "101").is_err());
    assert!(parse_setting("image.maxLongEdgePixels", "1.5").is_err());
    assert!(parse_setting("image.lossless", "yes").is_err());
    assert!(parse_setting("nope", "1").is_err());
    assert!(check_stored("image.quality", &json!("80")).is_err());
}
