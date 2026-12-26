//! Native platform bridge for UltraTerm Computer Use.
//! On macOS, calls directly into the compiled Objective-C/C platform layer (zero Swift runtime).
//! On Linux/Windows, returns unsupported markers so main.cl delegates to the platform runtime.

#[cfg(target_os = "macos")]
extern "C" {
    #[axiom]
    fn utcu_macos_permissions_json() -> String;
    #[axiom]
    fn utcu_macos_list_apps_json(running_only: i64) -> String;
    #[axiom]
    fn utcu_macos_get_app_state_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_query_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_click_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_drag_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_scroll_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_press_key_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_type_text_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_set_value_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_select_text_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_secondary_action_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_preview_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_record_json(req_json: String) -> String;
    #[axiom]
    fn utcu_macos_launch_onboarding() -> i64;
    #[axiom]
    fn utcu_macos_post_turn_ended() -> i64;
    #[axiom]
    fn utcu_macos_launch_agent_bundle(app_path: String, socket_path: String) -> i64;
    #[axiom]
    fn utcu_macos_peer_uid(fd: i64) -> i64;
    #[axiom]
    fn utcu_macos_own_uid() -> i64;
    #[axiom]
    fn utcu_macos_own_pid() -> i64;
    #[axiom]
    fn utcu_macos_is_in_app_bundle() -> i64;
    #[axiom]
    fn utcu_macos_is_launchservices_app() -> i64;
    #[axiom]
    fn utcu_macos_is_tty() -> i64;
    #[axiom]
    fn utcu_macos_bundle_path() -> String;
    #[axiom]
    fn utcu_macos_exe_stamp(path: String) -> String;
    #[axiom]
    fn utcu_macos_retire_pid(pid: i64) -> i64;
    #[axiom]
    fn utcu_macos_monotonic_ms() -> i64;
    #[axiom]
    fn utcu_macos_warm_caches();
    #[axiom]
    fn utcu_macos_boost_agent_qos();
}

#[cfg(target_os = "macos")]
pub fn is_native_macos() -> bool { true }
#[cfg(not(target_os = "macos"))]
pub fn is_native_macos() -> bool { false }

#[cfg(target_os = "macos")]
pub fn permissions_json() -> String { unsafe { utcu_macos_permissions_json() } }
#[cfg(not(target_os = "macos"))]
pub fn permissions_json() -> String { "{\"platform\":\"unsupported\",\"accessibility\":false,\"accessibilityTrusted\":false,\"screenRecording\":false,\"screenCaptureGranted\":false,\"allGranted\":false,\"missing\":[],\"missingPermissions\":[],\"summary\":\"Unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn list_apps_json(running_only: bool) -> String { unsafe { utcu_macos_list_apps_json(if running_only { 1 } else { 0 }) } }
#[cfg(not(target_os = "macos"))]
pub fn list_apps_json(_running_only: bool) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn get_app_state_json(req: String) -> String { unsafe { utcu_macos_get_app_state_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn get_app_state_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn query_json(req: String) -> String { unsafe { utcu_macos_query_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn query_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn click_json(req: String) -> String { unsafe { utcu_macos_click_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn click_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn drag_json(req: String) -> String { unsafe { utcu_macos_drag_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn drag_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn scroll_json(req: String) -> String { unsafe { utcu_macos_scroll_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn scroll_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn press_key_json(req: String) -> String { unsafe { utcu_macos_press_key_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn press_key_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn type_text_json(req: String) -> String { unsafe { utcu_macos_type_text_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn type_text_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn set_value_json(req: String) -> String { unsafe { utcu_macos_set_value_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn set_value_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn select_text_json(req: String) -> String { unsafe { utcu_macos_select_text_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn select_text_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn secondary_action_json(req: String) -> String { unsafe { utcu_macos_secondary_action_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn secondary_action_json(_req: String) -> String { "{\"ok\":false,\"code\":\"error\",\"message\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn preview_json(req: String) -> String { unsafe { utcu_macos_preview_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn preview_json(_req: String) -> String { "{\"status\":\"failed\",\"error\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn record_json(req: String) -> String { unsafe { utcu_macos_record_json(req) } }
#[cfg(not(target_os = "macos"))]
pub fn record_json(_req: String) -> String { "{\"status\":\"failed\",\"error\":\"unsupported platform\"}".to_string() }

#[cfg(target_os = "macos")]
pub fn launch_onboarding() -> i64 { unsafe { utcu_macos_launch_onboarding() } }
#[cfg(not(target_os = "macos"))]
pub fn launch_onboarding() -> i64 { 0 }

#[cfg(target_os = "macos")]
pub fn post_turn_ended() -> i64 { unsafe { utcu_macos_post_turn_ended() } }
#[cfg(not(target_os = "macos"))]
pub fn post_turn_ended() -> i64 { 0 }

#[cfg(target_os = "macos")]
pub fn launch_agent_bundle(app_path: String, socket_path: String) -> i64 { unsafe { utcu_macos_launch_agent_bundle(app_path, socket_path) } }
#[cfg(not(target_os = "macos"))]
pub fn launch_agent_bundle(_app_path: String, _socket_path: String) -> i64 { -1 }

#[cfg(target_os = "macos")]
pub fn peer_uid(fd: i64) -> i64 { unsafe { utcu_macos_peer_uid(fd) } }
#[cfg(not(target_os = "macos"))]
pub fn peer_uid(_fd: i64) -> i64 { -1 }

#[cfg(target_os = "macos")]
pub fn own_uid() -> i64 { unsafe { utcu_macos_own_uid() } }
#[cfg(not(target_os = "macos"))]
pub fn own_uid() -> i64 { -1 }

#[cfg(target_os = "macos")]
pub fn own_pid() -> i64 { unsafe { utcu_macos_own_pid() } }
#[cfg(not(target_os = "macos"))]
pub fn own_pid() -> i64 { 0 }

#[cfg(target_os = "macos")]
pub fn is_in_app_bundle() -> bool { unsafe { utcu_macos_is_in_app_bundle() != 0 } }
#[cfg(not(target_os = "macos"))]
pub fn is_in_app_bundle() -> bool { false }

#[cfg(target_os = "macos")]
pub fn is_launchservices_app() -> bool { unsafe { utcu_macos_is_launchservices_app() != 0 } }
#[cfg(not(target_os = "macos"))]
pub fn is_launchservices_app() -> bool { false }

#[cfg(target_os = "macos")]
pub fn is_tty() -> bool { unsafe { utcu_macos_is_tty() != 0 } }
#[cfg(not(target_os = "macos"))]
pub fn is_tty() -> bool { false }

#[cfg(target_os = "macos")]
pub fn bundle_path() -> String { unsafe { utcu_macos_bundle_path() } }
#[cfg(not(target_os = "macos"))]
pub fn bundle_path() -> String { String::new() }

#[cfg(target_os = "macos")]
pub fn exe_stamp(path: String) -> String { unsafe { utcu_macos_exe_stamp(path) } }
#[cfg(not(target_os = "macos"))]
pub fn exe_stamp(_path: String) -> String { String::new() }

#[cfg(target_os = "macos")]
pub fn retire_pid(pid: i64) -> bool { unsafe { utcu_macos_retire_pid(pid) != 0 } }
#[cfg(not(target_os = "macos"))]
pub fn retire_pid(_pid: i64) -> bool { false }

#[cfg(target_os = "macos")]
pub fn monotonic_ms() -> i64 { unsafe { utcu_macos_monotonic_ms() } }
#[cfg(not(target_os = "macos"))]
pub fn monotonic_ms() -> i64 { 0 }

#[cfg(target_os = "macos")]
pub fn warm_caches() { unsafe { utcu_macos_warm_caches(); } }
#[cfg(not(target_os = "macos"))]
pub fn warm_caches() {}

#[cfg(target_os = "macos")]
pub fn boost_agent_qos() { unsafe { utcu_macos_boost_agent_qos(); } }
#[cfg(not(target_os = "macos"))]
pub fn boost_agent_qos() {}
