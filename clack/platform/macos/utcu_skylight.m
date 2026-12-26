#import "utcu_macos.h"
#import <dlfcn.h>
#import <stdlib.h>
#import <string.h>

#if !__has_feature(objc_arc)
#error "Compile utcu_skylight.m with -fobjc-arc"
#endif

static UTCUSkyLight g_sl;
static dispatch_once_t g_sl_once;

const UTCUSkyLight *utcu_skylight(void) {
    dispatch_once(&g_sl_once, ^{
        memset(&g_sl, 0, sizeof(g_sl));
        void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (sl) {
            g_sl.SLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
            g_sl.SLEventPostToPid = dlsym(sl, "SLEventPostToPid");
            g_sl.SLEventSetIntegerValueField = dlsym(sl, "SLEventSetIntegerValueField");
            g_sl.CGEventSetWindowLocation = dlsym(sl, "CGEventSetWindowLocation");
            g_sl.SLPSPostEventRecordTo = dlsym(sl, "SLPSPostEventRecordTo");
            g_sl.SLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");
            g_sl.SLSPackagesEnableWindowOcclusionNotifications = dlsym(sl, "SLSPackagesEnableWindowOcclusionNotifications");
        }
        void *as = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY);
        if (as) {
            g_sl.GetProcessForPID = dlsym(as, "GetProcessForPID");
            g_sl.AXUIElementGetWindow = dlsym(as, "_AXUIElementGetWindow");
        }
        g_sl.loaded = true;
    });
    return &g_sl;
}

CGImageRef utcu_hw_capture_window(CGWindowID wid) {
    const UTCUSkyLight *sl = utcu_skylight();
    if (!sl->SLSMainConnectionID || !sl->SLSHWCaptureWindowList || wid == kCGNullWindowID) {
        return NULL;
    }
    uint32_t cid = sl->SLSMainConnectionID();
    if (cid == 0) return NULL;
    // 0x800 = kCGSWindowCaptureNominalResolution | ignore global clip shape
    CFArrayRef arr = sl->SLSHWCaptureWindowList(cid, &wid, 1, 0x800);
    if (!arr) return NULL;
    CGImageRef result = NULL;
    if (CFArrayGetCount(arr) > 0) {
        CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(arr, 0);
        if (img && CFGetTypeID(img) == CGImageGetTypeID()) {
            result = CGImageRetain(img);
        }
    }
    CFRelease(arr);
    return result;
}

bool utcu_ax_get_window_id(AXUIElementRef elem, CGWindowID *out_wid) {
    if (!elem || !out_wid) return false;
    const UTCUSkyLight *sl = utcu_skylight();
    if (!sl->AXUIElementGetWindow) return false;
    CGWindowID wid = kCGNullWindowID;
    AXError err = sl->AXUIElementGetWindow(elem, &wid);
    if (err == kAXErrorSuccess && wid != kCGNullWindowID) {
        *out_wid = wid;
        return true;
    }
    return false;
}

bool utcu_post_event_to_pid(pid_t pid, CGEventRef event) {
    if (!event || pid <= 0) return false;
    const UTCUSkyLight *sl = utcu_skylight();
    if (sl->SLEventPostToPid) {
        sl->SLEventPostToPid(pid, event);
        return true;
    }
    CGEventPostToPid(pid, event);
    return true;
}

bool utcu_allow_foreground(void) {
    const char *v = getenv("ULTRATERM_COMPUTER_USE_ALLOW_FOREGROUND");
    if (!v || !v[0]) return false;
    return (strcmp(v, "1") == 0 || strcasecmp(v, "true") == 0 || strcasecmp(v, "yes") == 0);
}

NSString *utcu_json_encode(id obj) {
    if (!obj) return @"{}";
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:&err];
    if (!data) return @"{\"ok\":false,\"code\":\"error\",\"message\":\"json encode failed\"}";
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
}

NSDictionary *utcu_json_decode(ClackString s) {
    if (!s.data || s.len == 0) return @{};
    NSData *data = [NSData dataWithBytes:s.data length:s.len];
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if ([obj isKindOfClass:[NSDictionary class]]) {
        return (NSDictionary *)obj;
    }
    return @{};
}

ClackString utcu_clack_from_ns(NSString *s) {
    if (!s) return clack_str_new();
    const char *utf8 = s.UTF8String;
    if (!utf8) return clack_str_new();
    return clack_str_from_len(utf8, strlen(utf8));
}
