#ifndef UTCU_MACOS_H
#define UTCU_MACOS_H

#include "clack_rt.h"
#include <stdint.h>
#include <stdbool.h>

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ApplicationServices/ApplicationServices.h>

// Shared internal helpers across macOS platform .m files
typedef struct {
    bool loaded;
    uint32_t (*SLSMainConnectionID)(void);
    void (*SLEventPostToPid)(pid_t pid, CGEventRef event);
    void (*SLEventSetIntegerValueField)(CGEventRef event, uint32_t field, int64_t value);
    void (*CGEventSetWindowLocation)(CGEventRef event, double x, double y);
    int32_t (*SLPSPostEventRecordTo)(const void *psn, const uint8_t *record);
    int32_t (*GetProcessForPID)(pid_t pid, void *psn);
    AXError (*AXUIElementGetWindow)(AXUIElementRef element, CGWindowID *outWindowID);
    CFArrayRef (*SLSHWCaptureWindowList)(uint32_t cid, const CGWindowID *wids, int32_t count, uint32_t options);
    int32_t (*SLSPackagesEnableWindowOcclusionNotifications)(uint32_t cid, CGWindowID wid, uint8_t enable, uint8_t *outPrev);
} UTCUSkyLight;

const UTCUSkyLight *utcu_skylight(void);
CGImageRef utcu_hw_capture_window(CGWindowID wid);
bool utcu_ax_get_window_id(AXUIElementRef elem, CGWindowID *out_wid);
bool utcu_post_event_to_pid(pid_t pid, CGEventRef event);
bool utcu_allow_foreground(void);

// Internal app resolution & screenshot capture helpers
pid_t utcu_resolve_app_pid(NSString *query, NSString **outName, NSString **outBundleId, NSArray<NSString *> **outAmbiguous);
NSString *utcu_capture_window_image(CGWindowID wid, CGRect bounds, NSString *format, int maxWidth, double quality, NSString **outMime, int *outW, int *outH, NSString **outNote);
NSDictionary *utcu_snapshot_lookup_element(pid_t pid, NSString *stateId, NSInteger elementIndex, AXUIElementRef *outElement, NSString **outErrorCode, NSString **outErrorMsg);
void utcu_snapshot_invalidate_pid(pid_t pid);
NSString *utcu_json_encode(id obj);
NSDictionary *utcu_json_decode(ClackString s);
ClackString utcu_clack_from_ns(NSString *s);
#endif

// Public Clack FFI functions (called from src/native.cl)
ClackString utcu_macos_permissions_json(void);
ClackString utcu_macos_list_apps_json(int64_t running_only);
ClackString utcu_macos_get_app_state_json(ClackString req_json);
ClackString utcu_macos_query_json(ClackString req_json);
ClackString utcu_macos_click_json(ClackString req_json);
ClackString utcu_macos_drag_json(ClackString req_json);
ClackString utcu_macos_scroll_json(ClackString req_json);
ClackString utcu_macos_press_key_json(ClackString req_json);
ClackString utcu_macos_type_text_json(ClackString req_json);
ClackString utcu_macos_set_value_json(ClackString req_json);
ClackString utcu_macos_select_text_json(ClackString req_json);
ClackString utcu_macos_secondary_action_json(ClackString req_json);
ClackString utcu_macos_preview_json(ClackString req_json);
ClackString utcu_macos_record_json(ClackString req_json);
int64_t utcu_macos_launch_onboarding(void);
int64_t utcu_macos_post_turn_ended(void);
int64_t utcu_macos_launch_agent_bundle(ClackString app_path, ClackString socket_path);
int64_t utcu_macos_peer_uid(int64_t fd);
int64_t utcu_macos_own_uid(void);
int64_t utcu_macos_own_pid(void);
int64_t utcu_macos_is_in_app_bundle(void);
int64_t utcu_macos_is_launchservices_app(void);
int64_t utcu_macos_is_tty(void);
ClackString utcu_macos_bundle_path(void);
ClackString utcu_macos_exe_stamp(ClackString path);
int64_t utcu_macos_retire_pid(int64_t pid);
int64_t utcu_macos_monotonic_ms(void);
void utcu_macos_warm_caches(void);
void utcu_macos_boost_agent_qos(void);

#endif
