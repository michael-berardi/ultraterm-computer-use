#import "utcu_macos.h"
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>

#if !__has_feature(objc_arc)
#error "Compile utcu_ax.m with -fobjc-arc"
#endif

// Ultra-slim 12-attribute core batch fetched in ONE Mach IPC roundtrip per element.
// Skips expensive/rare attributes (AXVisibleChildren, AXHelp, AXURL, AXOrientation, AXExpanded) on leaf nodes!
enum {
    ATTR_ROLE = 0,
    ATTR_SUBROLE,
    ATTR_TITLE,
    ATTR_DESC,
    ATTR_VALUE,
    ATTR_IDENTIFIER,
    ATTR_ENABLED,
    ATTR_FOCUSED,
    ATTR_SELECTED,
    ATTR_POSITION,
    ATTR_SIZE,
    ATTR_CHILDREN,
    ATTR_COUNT
};

static CFArrayRef utcu_batch_attr_names(void) {
    static CFArrayRef attrs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFStringRef keys[ATTR_COUNT] = {
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXValueAttribute,
            kAXIdentifierAttribute,
            kAXEnabledAttribute,
            kAXFocusedAttribute,
            kAXSelectedAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXChildrenAttribute,
        };
        attrs = CFArrayCreate(kCFAllocatorDefault, (const void **)keys, ATTR_COUNT, &kCFTypeArrayCallBacks);
    });
    return attrs;
}

// Ultra-slim 9-attribute batch for BFS targeted query
enum {
    QATTR_ROLE = 0,
    QATTR_SUBROLE,
    QATTR_TITLE,
    QATTR_DESC,
    QATTR_VALUE,
    QATTR_IDENTIFIER,
    QATTR_POSITION,
    QATTR_SIZE,
    QATTR_CHILDREN,
    QATTR_COUNT
};

static CFArrayRef utcu_query_attr_names(void) {
    static CFArrayRef attrs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFStringRef keys[QATTR_COUNT] = {
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXValueAttribute,
            kAXIdentifierAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXChildrenAttribute,
        };
        attrs = CFArrayCreate(kCFAllocatorDefault, (const void **)keys, QATTR_COUNT, &kCFTypeArrayCallBacks);
    });
    return attrs;
}

static inline CFTypeRef utcu_valid_cf(CFArrayRef arr, CFIndex idx) {
    if (!arr || idx >= CFArrayGetCount(arr)) return NULL;
    CFTypeRef v = CFArrayGetValueAtIndex(arr, idx);
    if (!v) return NULL;
    if (CFGetTypeID(v) == CFNullGetTypeID()) return NULL;
    return v;
}

static inline BOOL utcu_is_ax_error_val(CFTypeRef v) {
    if (!v) return YES;
    if (CFGetTypeID(v) == AXValueGetTypeID()) {
        return AXValueGetType((AXValueRef)v) == kAXValueAXErrorType;
    }
    return NO;
}

static inline NSString *utcu_cf_str(CFArrayRef arr, CFIndex idx) {
    CFTypeRef v = utcu_valid_cf(arr, idx);
    if (!v || utcu_is_ax_error_val(v)) return nil;
    if (CFGetTypeID(v) == CFStringGetTypeID()) return (__bridge NSString *)v;
    if (CFGetTypeID(v) == CFNumberGetTypeID()) return [(__bridge NSNumber *)v stringValue];
    if (CFGetTypeID(v) == CFURLGetTypeID()) return [(__bridge NSURL *)v absoluteString];
    return nil;
}

static inline BOOL utcu_cf_bool(CFArrayRef arr, CFIndex idx, BOOL defVal) {
    CFTypeRef v = utcu_valid_cf(arr, idx);
    if (!v || utcu_is_ax_error_val(v)) return defVal;
    if (CFGetTypeID(v) == CFBooleanGetTypeID()) return CFBooleanGetValue((CFBooleanRef)v) ? YES : NO;
    if (CFGetTypeID(v) == CFNumberGetTypeID()) return [(__bridge NSNumber *)v boolValue];
    return defVal;
}

static inline BOOL utcu_cf_point(CFArrayRef arr, CFIndex idx, CGPoint *outPt) {
    CFTypeRef v = utcu_valid_cf(arr, idx);
    if (!v || CFGetTypeID(v) != AXValueGetTypeID()) return NO;
    if (AXValueGetType((AXValueRef)v) != kAXValueCGPointType) return NO;
    return AXValueGetValue((AXValueRef)v, kAXValueCGPointType, outPt) ? YES : NO;
}

static inline BOOL utcu_cf_size(CFArrayRef arr, CFIndex idx, CGSize *outSz) {
    CFTypeRef v = utcu_valid_cf(arr, idx);
    if (!v || CFGetTypeID(v) != AXValueGetTypeID()) return NO;
    if (AXValueGetType((AXValueRef)v) != kAXValueCGSizeType) return NO;
    return AXValueGetValue((AXValueRef)v, kAXValueCGSizeType, outSz) ? YES : NO;
}

static inline CFArrayRef utcu_cf_array(CFArrayRef arr, CFIndex idx) {
    CFTypeRef v = utcu_valid_cf(arr, idx);
    if (!v || utcu_is_ax_error_val(v)) return NULL;
    if (CFGetTypeID(v) == CFArrayGetTypeID()) return (CFArrayRef)v;
    return NULL;
}

static NSString *utcu_human_role(NSString *role, NSString *subrole) {
    if (subrole && [subrole isEqualToString:@"AXSecureTextField"]) return @"secure text field";
    if (!role || role.length == 0) return @"element";
    if ([role isEqualToString:@"AXWindow"]) {
        if ([subrole isEqualToString:@"AXStandardWindow"]) return @"standard window";
        if ([subrole isEqualToString:@"AXDialog"]) return @"dialog";
        if ([subrole isEqualToString:@"AXSheet"]) return @"sheet";
        return @"window";
    }
    if ([role isEqualToString:@"AXButton"]) return @"button";
    if ([role isEqualToString:@"AXTextField"]) return @"text field";
    if ([role isEqualToString:@"AXTextArea"]) return @"text area";
    if ([role isEqualToString:@"AXStaticText"]) return @"text";
    if ([role isEqualToString:@"AXCheckBox"]) return @"checkbox";
    if ([role isEqualToString:@"AXRadioButton"]) return @"radio button";
    if ([role isEqualToString:@"AXPopUpButton"]) return @"popup button";
    if ([role isEqualToString:@"AXComboBox"]) return @"combo box";
    if ([role isEqualToString:@"AXMenuButton"]) return @"menu button";
    if ([role isEqualToString:@"AXMenuItem"]) return @"menu item";
    if ([role isEqualToString:@"AXLink"]) return @"link";
    if ([role isEqualToString:@"AXScrollArea"]) return @"scroll area";
    if ([role isEqualToString:@"AXOutline"]) return @"outline";
    if ([role isEqualToString:@"AXTable"]) return @"table";
    if ([role isEqualToString:@"AXRow"]) return @"row";
    if ([role isEqualToString:@"AXCell"]) return @"cell";
    if ([role isEqualToString:@"AXGroup"]) return @"group";
    if ([role isEqualToString:@"AXToolbar"]) return @"toolbar";
    if ([role isEqualToString:@"AXTabGroup"]) return @"tab group";
    if ([role isEqualToString:@"AXRadioGroup"]) return @"radio group";
    if ([role isEqualToString:@"AXSplitGroup"]) return @"split group";
    if ([role isEqualToString:@"AXWebArea"]) return @"web area";
    if ([role isEqualToString:@"AXHeading"]) return @"heading";
    if ([role isEqualToString:@"AXImage"]) return @"image";
    if ([role isEqualToString:@"AXSlider"]) return @"slider";
    if ([role isEqualToString:@"AXDisclosureTriangle"]) return @"disclosure triangle";
    if ([role isEqualToString:@"AXList"]) return @"list";
    if ([role isEqualToString:@"AXSheet"]) return @"sheet";
    if ([role hasPrefix:@"AX"] && role.length > 2) return [[role substringFromIndex:2] lowercaseString];
    return role.lowercaseString;
}

static inline BOOL utcu_role_is_table_or_outline(NSString *role) {
    return ([role isEqualToString:@"AXOutline"] || [role isEqualToString:@"AXTable"]);
}

static inline BOOL utcu_role_is_leaf_no_children(NSString *role) {
    return ([role isEqualToString:@"AXStaticText"] || [role isEqualToString:@"AXImage"] || [role isEqualToString:@"AXSplitter"]);
}

static inline BOOL utcu_role_needs_secondary_actions(NSString *role) {
    return ([role isEqualToString:@"AXWindow"] ||
            [role isEqualToString:@"AXScrollArea"] ||
            [role isEqualToString:@"AXPopUpButton"] ||
            [role isEqualToString:@"AXMenuButton"] ||
            [role isEqualToString:@"AXComboBox"] ||
            [role isEqualToString:@"AXDisclosureTriangle"] ||
            [role isEqualToString:@"AXSlider"]);
}

static NSString *utcu_friendly_action(NSString *axAction) {
    if ([axAction isEqualToString:@"AXRaise"]) return @"Raise";
    if ([axAction isEqualToString:@"AXShowMenu"]) return @"Show Menu";
    if ([axAction isEqualToString:@"AXScrollUpByPage"]) return @"Scroll Up";
    if ([axAction isEqualToString:@"AXScrollDownByPage"]) return @"Scroll Down";
    if ([axAction isEqualToString:@"AXScrollLeftByPage"]) return @"Scroll Left";
    if ([axAction isEqualToString:@"AXScrollRightByPage"]) return @"Scroll Right";
    if ([axAction isEqualToString:@"AXIncrement"]) return @"Increment";
    if ([axAction isEqualToString:@"AXDecrement"]) return @"Decrement";
    if ([axAction isEqualToString:@"AXConfirm"]) return @"Confirm";
    if ([axAction isEqualToString:@"AXCancel"]) return @"Cancel";
    if ([axAction isEqualToString:@"AXPick"]) return @"Pick";
    if ([axAction hasPrefix:@"AX"] && axAction.length > 2) return [axAction substringFromIndex:2];
    return axAction;
}

static NSString *utcu_truncate_text(NSString *s, NSInteger limit) {
    if (!s || s.length == 0) return @"";
    if (limit > 0 && (NSInteger)s.length > limit) {
        return [[s substringToIndex:(NSUInteger)limit] stringByAppendingString:@"..."];
    }
    return s;
}

static NSString *utcu_sha256_short(NSString *input) {
    NSData *d = [input dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, digest);
    return [NSString stringWithFormat:@"%02x%02x%02x%02x%02x%02x%02x%02x",
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7]];
}

// Pick visible children efficiently: AXVisibleRows for Outline/Table (cuts 500 off-screen rows to ~25!),
// AXVisibleChildren for List/Browser, else AXChildren from batch.
static CFArrayRef utcu_copy_smart_children(AXUIElementRef elem, NSString *role, CFArrayRef batchChildren) {
    if (utcu_role_is_leaf_no_children(role)) return NULL;
    if (utcu_role_is_table_or_outline(role)) {
        CFTypeRef vis = NULL;
        if (AXUIElementCopyAttributeValue(elem, kAXVisibleRowsAttribute, &vis) == kAXErrorSuccess && vis) {
            if (CFGetTypeID(vis) == CFArrayGetTypeID() && CFArrayGetCount((CFArrayRef)vis) > 0) {
                return (CFArrayRef)vis; // caller releases
            }
            CFRelease(vis);
        }
    } else if ([role isEqualToString:@"AXList"] || [role isEqualToString:@"AXBrowser"]) {
        CFTypeRef vis = NULL;
        if (AXUIElementCopyAttributeValue(elem, kAXVisibleChildrenAttribute, &vis) == kAXErrorSuccess && vis) {
            if (CFGetTypeID(vis) == CFArrayGetTypeID() && CFArrayGetCount((CFArrayRef)vis) > 0) {
                return (CFArrayRef)vis; // caller releases
            }
            CFRelease(vis);
        }
    }
    if (batchChildren && CFArrayGetCount(batchChildren) > 0) {
        CFRetain(batchChildren);
        return batchChildren;
    }
    return NULL;
}

// =========================================================================
// In-memory Snapshot Session Cache: pid -> UTCUSnapshotSession
// =========================================================================
@interface UTCUSnapshotSession : NSObject
@property (nonatomic, assign) pid_t pid;
@property (nonatomic, copy) NSString *stateId;
@property (nonatomic, assign) CGWindowID windowId;
@property (nonatomic, assign) CGRect windowBounds;
@property (nonatomic, copy) NSString *windowTitle;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *bundleId;
@property (nonatomic, strong) NSMutableArray *elements;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *meta;
@end
@implementation UTCUSnapshotSession
@end

static NSMutableDictionary<NSNumber *, UTCUSnapshotSession *> *g_sessions = nil;
static dispatch_queue_t g_session_lock = nil;

static void utcu_sessions_init(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_sessions = [NSMutableDictionary dictionaryWithCapacity:16];
        g_session_lock = dispatch_queue_create("utcu.sessions", DISPATCH_QUEUE_SERIAL);
    });
}

void utcu_snapshot_invalidate_pid(pid_t pid) {
    utcu_sessions_init();
    dispatch_sync(g_session_lock, ^{ [g_sessions removeObjectForKey:@(pid)]; });
}

NSDictionary *utcu_snapshot_lookup_element(pid_t pid, NSString *stateId, NSInteger elementIndex, AXUIElementRef *outElement, NSString **outErrorCode, NSString **outErrorMsg) {
    utcu_sessions_init();
    __block UTCUSnapshotSession *sess = nil;
    dispatch_sync(g_session_lock, ^{ sess = g_sessions[@(pid)]; });
    if (!sess) {
        if (outErrorCode) *outErrorCode = @"state_unavailable";
        if (outErrorMsg) *outErrorMsg = @"No cached snapshot for this app. Call get_app_state first.";
        return nil;
    }
    if (stateId && stateId.length > 0 && ![sess.stateId isEqualToString:stateId]) {
        if (outErrorCode) *outErrorCode = @"stale_state";
        if (outErrorMsg) *outErrorMsg = [NSString stringWithFormat:@"stale_state: Expected state_id %@ but current state_id is %@; nothing was sent.", stateId, sess.stateId];
        return nil;
    }
    if (elementIndex < 0) {
        return @{
            @"windowId": @(sess.windowId),
            @"windowBounds": @{@"x": @(sess.windowBounds.origin.x), @"y": @(sess.windowBounds.origin.y), @"w": @(sess.windowBounds.size.width), @"h": @(sess.windowBounds.size.height)},
            @"stateId": sess.stateId
        };
    }
    if ((NSUInteger)elementIndex >= sess.elements.count) {
        if (outErrorCode) *outErrorCode = @"invalid_arguments";
        if (outErrorMsg) *outErrorMsg = [NSString stringWithFormat:@"element_index %ld out of bounds (0..<%lu)", (long)elementIndex, (unsigned long)sess.elements.count];
        return nil;
    }
    if (outElement) {
        *outElement = (__bridge AXUIElementRef)sess.elements[(NSUInteger)elementIndex];
        CFRetain(*outElement);
    }
    NSMutableDictionary *info = [sess.meta[(NSUInteger)elementIndex] mutableCopy];
    info[@"windowId"] = @(sess.windowId);
    info[@"windowBounds"] = @{@"x": @(sess.windowBounds.origin.x), @"y": @(sess.windowBounds.origin.y), @"w": @(sess.windowBounds.size.width), @"h": @(sess.windowBounds.size.height)};
    info[@"stateId"] = sess.stateId;
    return info;
}

static AXUIElementRef utcu_pick_window_for_app(AXUIElementRef appElem, pid_t pid, NSString *windowHint, CGWindowID *outWid, CGRect *outBounds, NSString **outTitle) {
    AXUIElementSetMessagingTimeout(appElem, 0.5f);

    // Fetch focusedWindow + mainWindow + windows in ONE single batched IPC!
    static CFArrayRef appWinAttrs = NULL;
    static CFArrayRef winMetaAttrs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFStringRef ak[3] = {kAXFocusedWindowAttribute, kAXMainWindowAttribute, kAXWindowsAttribute};
        appWinAttrs = CFArrayCreate(kCFAllocatorDefault, (const void **)ak, 3, &kCFTypeArrayCallBacks);
        CFStringRef wk[3] = {kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute};
        winMetaAttrs = CFArrayCreate(kCFAllocatorDefault, (const void **)wk, 3, &kCFTypeArrayCallBacks);
    });

    CFArrayRef appVals = NULL;
    AXUIElementRef win = NULL;
    if (AXUIElementCopyMultipleAttributeValues(appElem, appWinAttrs, 0, &appVals) == kAXErrorSuccess && appVals) {
        CFArrayRef wins = utcu_cf_array(appVals, 2);
        if (windowHint && windowHint.length > 0 && wins) {
            CFIndex n = CFArrayGetCount(wins);
            for (CFIndex i = 0; i < n; i++) {
                AXUIElementRef w = (AXUIElementRef)CFArrayGetValueAtIndex(wins, i);
                CFTypeRef t = NULL;
                if (AXUIElementCopyAttributeValue(w, kAXTitleAttribute, &t) == kAXErrorSuccess && t && CFGetTypeID(t) == CFStringGetTypeID()) {
                    NSString *ts = (__bridge NSString *)t;
                    if ([ts rangeOfString:windowHint options:NSCaseInsensitiveSearch].location != NSNotFound) {
                        win = (AXUIElementRef)CFRetain(w);
                        CFRelease(t);
                        break;
                    }
                    CFRelease(t);
                }
            }
        }
        if (!win) {
            CFTypeRef fw = utcu_valid_cf(appVals, 0);
            if (fw && !utcu_is_ax_error_val(fw)) win = (AXUIElementRef)CFRetain(fw);
        }
        if (!win) {
            CFTypeRef mw = utcu_valid_cf(appVals, 1);
            if (mw && !utcu_is_ax_error_val(mw)) win = (AXUIElementRef)CFRetain(mw);
        }
        if (!win && wins) {
            CFIndex n = CFArrayGetCount(wins);
            for (CFIndex i = 0; i < n; i++) {
                AXUIElementRef w = (AXUIElementRef)CFArrayGetValueAtIndex(wins, i);
                CFTypeRef minVal = NULL;
                BOOL minimized = NO;
                if (AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute, &minVal) == kAXErrorSuccess && minVal) {
                    if (CFGetTypeID(minVal) == CFBooleanGetTypeID()) minimized = CFBooleanGetValue((CFBooleanRef)minVal);
                    CFRelease(minVal);
                }
                if (!minimized) { win = (AXUIElementRef)CFRetain(w); break; }
            }
        }
        CFRelease(appVals);
    }

    if (!win) return NULL;

    CGWindowID wid = kCGNullWindowID;
    utcu_ax_get_window_id(win, &wid);

    // Fetch Position + Size + Title in ONE batched IPC!
    CGRect bounds = CGRectZero;
    NSString *title = @"";
    CFArrayRef wv = NULL;
    if (AXUIElementCopyMultipleAttributeValues(win, winMetaAttrs, 0, &wv) == kAXErrorSuccess && wv) {
        CGPoint pt = CGPointZero;
        CGSize sz = CGSizeZero;
        utcu_cf_point(wv, 0, &pt);
        utcu_cf_size(wv, 1, &sz);
        bounds = CGRectMake(pt.x, pt.y, sz.width, sz.height);
        NSString *t = utcu_cf_str(wv, 2);
        if (t) title = [t copy];
        CFRelease(wv);
    }

    if (wid == kCGNullWindowID) {
        CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListExcludeDesktopElements, kCGNullWindowID);
        if (list) {
            CFIndex n = CFArrayGetCount(list);
            for (CFIndex i = 0; i < n; i++) {
                NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
                if ([info[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid) continue;
                if ([info[(__bridge NSString *)kCGWindowLayer] intValue] != 0) continue;
                NSDictionary *b = info[(__bridge NSString *)kCGWindowBounds];
                double w = [b[@"Width"] doubleValue], h = [b[@"Height"] doubleValue];
                if (w > 10 && h > 10) {
                    wid = [info[(__bridge NSString *)kCGWindowNumber] unsignedIntValue];
                    if (bounds.size.width < 1 || bounds.size.height < 1) {
                        bounds = CGRectMake([b[@"X"] doubleValue], [b[@"Y"] doubleValue], w, h);
                    }
                    break;
                }
            }
            CFRelease(list);
        }
    }

    if (outWid) *outWid = wid;
    if (outBounds) *outBounds = bounds;
    if (outTitle) *outTitle = title;
    return win;
}

typedef struct {
    int maxNodes;
    int maxDepth;
    int textLimit;
    int nodeCount;
    bool truncated;
    CFAbsoluteTime deadline;
    CGRect windowBounds;
    BOOL hasWindowBounds;
    NSMutableArray *elements;
    NSMutableArray<NSDictionary *> *meta;
    NSMutableArray<NSString *> *lines;
} UTCUWalkCtx;


// Ultra-slim 8-attribute batch for table/outline row cells (skips AXChildren/Identifier/Focused/Selected!)
static CFArrayRef utcu_cell_attr_names(void) {
    static CFArrayRef attrs = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFStringRef keys[8] = {
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXValueAttribute,
            kAXEnabledAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
        };
        attrs = CFArrayCreate(kCFAllocatorDefault, (const void **)keys, 8, &kCFTypeArrayCallBacks);
    });
    return attrs;
}

typedef struct {
    NSMutableArray *elements;
    NSMutableArray<NSDictionary *> *meta;
    NSMutableArray<NSString *> *lines;
    int count;
} UTCURowChunk;

static void utcu_walk_row_fast(AXUIElementRef rowElem, int depth, int textLimit, CGRect winBounds, BOOL hasWinBounds, UTCURowChunk *out) {
    CFArrayRef vals = NULL;
    if (AXUIElementCopyMultipleAttributeValues(rowElem, utcu_batch_attr_names(), 0, &vals) != kAXErrorSuccess || !vals) return;

    NSString *role = utcu_cf_str(vals, ATTR_ROLE) ?: @"AXRow";
    NSString *subrole = utcu_cf_str(vals, ATTR_SUBROLE) ?: @"";
    CGPoint pt = CGPointZero; CGSize sz = CGSizeZero;
    BOOL hasPt = utcu_cf_point(vals, ATTR_POSITION, &pt);
    BOOL hasSz = utcu_cf_size(vals, ATTR_SIZE, &sz);

    if (hasWinBounds && hasPt && hasSz && sz.width > 0 && sz.height > 0) {
        if (!CGRectIntersectsRect(CGRectInset(winBounds, -8.0, -8.0), CGRectMake(pt.x, pt.y, sz.width, sz.height))) {
            CFRelease(vals);
            return;
        }
    }

    NSString *title = utcu_cf_str(vals, ATTR_TITLE);
    NSString *desc = utcu_cf_str(vals, ATTR_DESC);
    NSString *value = utcu_cf_str(vals, ATTR_VALUE);
    BOOL enabled = utcu_cf_bool(vals, ATTR_ENABLED, YES);
    BOOL selected = utcu_cf_bool(vals, ATTR_SELECTED, NO);

    [out->elements addObject:(__bridge id)rowElem];
    [out->meta addObject:@{
        @"role": role, @"subrole": subrole, @"title": title ?: @"", @"desc": desc ?: @"",
        @"x": @(hasPt ? pt.x : 0.0), @"y": @(hasPt ? pt.y : 0.0), @"w": @(hasSz ? sz.width : 0.0), @"h": @(hasSz ? sz.height : 0.0),
        @"secure": @NO, @"enabled": @(enabled), @"ident": @""
    }];
    NSMutableString *rline = [NSMutableString stringWithCapacity:48];
    for (int t = 0; t < depth; t++) [rline appendString:@"\t"];
    [rline appendFormat:@"%%IDX%% %@", utcu_human_role(role, subrole)];
    NSString *primary = title.length ? title : (desc.length ? desc : value);
    if (primary.length) [rline appendFormat:@" %@", utcu_truncate_text(primary, textLimit)];
    if (selected) [rline appendString:@" [selected]"];
    [out->lines addObject:rline];
    out->count++;

    CFArrayRef children = utcu_cf_array(vals, ATTR_CHILDREN);
    if (children) {
        CFIndex cn = CFArrayGetCount(children);
        for (CFIndex i = 0; i < cn; i++) {
            AXUIElementRef cell = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
            CFArrayRef cv = NULL;
            if (AXUIElementCopyMultipleAttributeValues(cell, utcu_cell_attr_names(), 0, &cv) != kAXErrorSuccess || !cv) continue;
            NSString *cr = utcu_cf_str(cv, 0) ?: @"";
            NSString *csr = utcu_cf_str(cv, 1) ?: @"";
            BOOL isSec = ([csr isEqualToString:@"AXSecureTextField"] || [cr isEqualToString:@"AXSecureTextField"]);
            NSString *ct = utcu_cf_str(cv, 2);
            NSString *cd = utcu_cf_str(cv, 3);
            NSString *cval = isSec ? nil : utcu_cf_str(cv, 4);
            BOOL cen = utcu_cf_bool(cv, 5, YES);
            CGPoint cpt = CGPointZero; CGSize csz = CGSizeZero;
            BOOL chp = utcu_cf_point(cv, 6, &cpt);
            BOOL chs = utcu_cf_size(cv, 7, &csz);
            NSString *cp = ct.length ? ct : (cd.length ? cd : cval);

            // If cell is a container AXCell wrapping a single AXTextField/AXStaticText, peek its value via AXChildren only when empty!
            if (!cp.length && [cr isEqualToString:@"AXCell"]) {
                CFTypeRef sub = NULL;
                if (AXUIElementCopyAttributeValue(cell, kAXChildrenAttribute, &sub) == kAXErrorSuccess && sub && CFGetTypeID(sub) == CFArrayGetTypeID()) {
                    CFArrayRef subArr = (CFArrayRef)sub;
                    if (CFArrayGetCount(subArr) > 0) {
                        AXUIElementRef inner = (AXUIElementRef)CFArrayGetValueAtIndex(subArr, 0);
                        CFArrayRef iv = NULL;
                        if (AXUIElementCopyMultipleAttributeValues(inner, utcu_cell_attr_names(), 0, &iv) == kAXErrorSuccess && iv) {
                            NSString *it = utcu_cf_str(iv, 2);
                            NSString *idsc = utcu_cf_str(iv, 3);
                            NSString *ival = utcu_cf_str(iv, 4);
                            cp = it.length ? it : (idsc.length ? idsc : ival);
                            CFRelease(iv);
                        }
                    }
                    CFRelease(sub);
                }
            }

            if (cp.length || isSec) {
                [out->elements addObject:(__bridge id)cell];
                [out->meta addObject:@{
                    @"role": cr, @"subrole": csr, @"title": ct ?: @"", @"desc": cd ?: @"",
                    @"x": @(chp ? cpt.x : 0.0), @"y": @(chp ? cpt.y : 0.0), @"w": @(chs ? csz.width : 0.0), @"h": @(chs ? csz.height : 0.0),
                    @"secure": @(isSec), @"enabled": @(cen), @"ident": @""
                }];
                NSMutableString *cl = [NSMutableString stringWithCapacity:48];
                for (int t = 0; t < depth + 1; t++) [cl appendString:@"\t"];
                [cl appendFormat:@"%%IDX%% %@", utcu_human_role(cr, csr)];
                if (cp.length) [cl appendFormat:@" %@", utcu_truncate_text(cp, textLimit)];
                if (isSec) [cl appendString:@" [password redacted]"];
                [out->lines addObject:cl];
                out->count++;
            }
            CFRelease(cv);
        }
    }
    CFRelease(vals);
}

static void utcu_walk_ax(AXUIElementRef elem, int depth, UTCUWalkCtx *ctx) {
    if (!elem || ctx->nodeCount >= ctx->maxNodes || depth > ctx->maxDepth) {
        if (ctx->nodeCount >= ctx->maxNodes || depth > ctx->maxDepth) ctx->truncated = true;
        return;
    }
    if ((ctx->nodeCount & 31) == 0 && CFAbsoluteTimeGetCurrent() > ctx->deadline) {
        ctx->truncated = true;
        return;
    }

    CFArrayRef vals = NULL;
    AXError err = AXUIElementCopyMultipleAttributeValues(elem, utcu_batch_attr_names(), 0, &vals);
    if (err != kAXErrorSuccess || !vals) return;

    NSString *role = utcu_cf_str(vals, ATTR_ROLE) ?: @"";
    NSString *subrole = utcu_cf_str(vals, ATTR_SUBROLE) ?: @"";
    BOOL isSecure = ([subrole isEqualToString:@"AXSecureTextField"] || [role isEqualToString:@"AXSecureTextField"]);

    CGPoint pt = CGPointZero;
    CGSize sz = CGSizeZero;
    BOOL hasPt = utcu_cf_point(vals, ATTR_POSITION, &pt);
    BOOL hasSz = utcu_cf_size(vals, ATTR_SIZE, &sz);

    // Viewport-bounds culling: skip completely off-screen subtrees (huge speedup in scrollable apps!)
    if (depth > 1 && ctx->hasWindowBounds && hasPt && hasSz && sz.width > 0 && sz.height > 0) {
        CGRect elemRect = CGRectMake(pt.x, pt.y, sz.width, sz.height);
        if (!CGRectIntersectsRect(CGRectInset(ctx->windowBounds, -8.0, -8.0), elemRect)) {
            CFRelease(vals);
            return;
        }
    }

    NSString *title = utcu_cf_str(vals, ATTR_TITLE);
    NSString *desc = utcu_cf_str(vals, ATTR_DESC);
    NSString *value = isSecure ? nil : utcu_cf_str(vals, ATTR_VALUE);
    NSString *ident = utcu_cf_str(vals, ATTR_IDENTIFIER);
    BOOL enabled = utcu_cf_bool(vals, ATTR_ENABLED, YES);
    BOOL focused = utcu_cf_bool(vals, ATTR_FOCUSED, NO);
    BOOL selected = utcu_cf_bool(vals, ATTR_SELECTED, NO);

    CFArrayRef batchChildren = utcu_cf_array(vals, ATTR_CHILDREN);
    CFArrayRef children = utcu_copy_smart_children(elem, role, batchChildren);

    BOOL hasLabel = (title.length > 0 || desc.length > 0 || value.length > 0);
    BOOL isContainerWrapper = ([role isEqualToString:@"AXGroup"] || [role isEqualToString:@"AXSplitGroup"] || [role isEqualToString:@"AXLayoutArea"]) && !hasLabel && !focused && !selected;
    BOOL isTinyZero = (hasSz && sz.width <= 0.0 && sz.height <= 0.0 && !hasLabel && depth > 0);

    int nextDepth = depth;
    if (!isContainerWrapper && !isTinyZero) {
        int idx = ctx->nodeCount++;
        [ctx->elements addObject:(__bridge id)elem];
        [ctx->meta addObject:@{
            @"index": @(idx),
            @"role": role,
            @"subrole": subrole,
            @"title": title ?: @"",
            @"desc": desc ?: @"",
            @"x": @(hasPt ? pt.x : 0.0),
            @"y": @(hasPt ? pt.y : 0.0),
            @"w": @(hasSz ? sz.width : 0.0),
            @"h": @(hasSz ? sz.height : 0.0),
            @"secure": @(isSecure),
            @"enabled": @(enabled),
            @"ident": ident ?: @""
        }];

        NSMutableArray<NSString *> *secActions = nil;
        if (utcu_role_needs_secondary_actions(role)) {
            CFArrayRef actNames = NULL;
            if (AXUIElementCopyActionNames(elem, &actNames) == kAXErrorSuccess && actNames) {
                CFIndex an = CFArrayGetCount(actNames);
                for (CFIndex i = 0; i < an; i++) {
                    NSString *a = (__bridge NSString *)CFArrayGetValueAtIndex(actNames, i);
                    if ([a isEqualToString:@"AXPress"] || [a isEqualToString:@"AXShowDefaultUI"]) continue;
                    if (!secActions) secActions = [NSMutableArray arrayWithCapacity:4];
                    [secActions addObject:utcu_friendly_action(a)];
                }
                CFRelease(actNames);
            }
        }

        NSMutableString *line = [NSMutableString stringWithCapacity:80];
        for (int t = 0; t < depth; t++) [line appendString:@"\t"];
        [line appendFormat:@"%d %@", idx, utcu_human_role(role, subrole)];

        NSString *primary = nil;
        if (title.length > 0) primary = title;
        else if (desc.length > 0) primary = desc;
        else if (value.length > 0) primary = value;

        if (primary.length > 0) [line appendFormat:@" %@", utcu_truncate_text(primary, ctx->textLimit)];
        if (value.length > 0 && primary != value && ![value isEqualToString:primary]) {
            [line appendFormat:@" value=\"%@\"", utcu_truncate_text(value, ctx->textLimit)];
        }
        if (isSecure) [line appendString:@" [password redacted]"];
        if (!enabled) [line appendString:@" [disabled]"];
        if (focused) [line appendString:@" [focused]"];
        if (selected) [line appendString:@" [selected]"];
        if (secActions.count > 0) [line appendFormat:@", Secondary Actions: %@", [secActions componentsJoinedByString:@", "]];
        [ctx->lines addObject:line];
        nextDepth = depth + 1;
    }

    if (children) {
        CFIndex n = CFArrayGetCount(children);
        CFIndex cap = n;
        if (utcu_role_is_table_or_outline(role) && cap > 60) {
            cap = 60;
            ctx->truncated = true;
        }
        if (utcu_role_is_table_or_outline(role) && cap >= 4) {
            // Parallel Mach-IPC pipelining across visible rows with 100% deterministic merge order!
            UTCURowChunk *chunks = (UTCURowChunk *)calloc((size_t)cap, sizeof(UTCURowChunk));
            for (CFIndex i = 0; i < cap; i++) {
                chunks[i].elements = [NSMutableArray arrayWithCapacity:8];
                chunks[i].meta = [NSMutableArray arrayWithCapacity:8];
                chunks[i].lines = [NSMutableArray arrayWithCapacity:8];
                chunks[i].count = 0;
            }
            dispatch_queue_t pq = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
            int tl = ctx->textLimit; CGRect wb = ctx->windowBounds; BOOL hwb = ctx->hasWindowBounds;
            dispatch_apply((size_t)cap, pq, ^(size_t i) {
                @autoreleasepool {
                    AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(children, (CFIndex)i);
                    utcu_walk_row_fast(child, nextDepth, tl, wb, hwb, &chunks[i]);
                }
            });
            for (CFIndex i = 0; i < cap; i++) {
                for (int j = 0; j < chunks[i].count; j++) {
                    if (ctx->nodeCount >= ctx->maxNodes) { ctx->truncated = true; break; }
                    int idx = ctx->nodeCount++;
                    [ctx->elements addObject:chunks[i].elements[(NSUInteger)j]];
                    NSMutableDictionary *m = [chunks[i].meta[(NSUInteger)j] mutableCopy];
                    m[@"index"] = @(idx);
                    [ctx->meta addObject:m];
                    NSString *ln = [chunks[i].lines[(NSUInteger)j] stringByReplacingOccurrencesOfString:@"%IDX%" withString:[NSString stringWithFormat:@"%d", idx]];
                    [ctx->lines addObject:ln];
                }
                chunks[i].elements = nil; chunks[i].meta = nil; chunks[i].lines = nil;
                if (ctx->nodeCount >= ctx->maxNodes) break;
            }
            free(chunks);
        } else {
            for (CFIndex i = 0; i < cap; i++) {
                if (ctx->nodeCount >= ctx->maxNodes) { ctx->truncated = true; break; }
                AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
                utcu_walk_ax(child, nextDepth, ctx);
            }
        }
        CFRelease(children);
    }
    CFRelease(vals);
}

ClackString utcu_macos_get_app_state_json(ClackString req_json) {
    @autoreleasepool {
        if (!AXIsProcessTrusted()) {
            return utcu_clack_from_ns(utcu_json_encode(@{
                @"ok": @NO,
                @"code": @"permission_denied",
                @"retryable": @NO,
                @"hint": @"run `ultraterm-computer-use doctor` to grant Accessibility permission",
                @"message": @"Accessibility permission is not granted."
            }));
        }

        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        BOOL includeAX = req[@"include_ax"] ? [req[@"include_ax"] boolValue] : YES;
        BOOL includeShot = req[@"include_screenshot"] ? [req[@"include_screenshot"] boolValue] : YES;
        NSString *windowHint = req[@"window_title"];
        int maxNodes = req[@"max_tree_nodes"] ? [req[@"max_tree_nodes"] intValue] : 1200;
        int maxDepth = req[@"max_tree_depth"] ? [req[@"max_tree_depth"] intValue] : 64;
        int textLimit = req[@"text_limit"] ? [req[@"text_limit"] intValue] : 500;
        NSString *shotFormat = req[@"screenshot_format"] ?: @"webp";
        int shotMaxWidth = req[@"screenshot_max_width"] ? [req[@"screenshot_max_width"] intValue] : 1440;
        double shotQuality = req[@"screenshot_quality"] ? [req[@"screenshot_quality"] doubleValue] : 0.78;
        if (maxNodes < 1) maxNodes = 1200;
        if (maxDepth < 1) maxDepth = 64;

        NSString *appName = nil, *bundleId = nil;
        NSArray<NSString *> *amb = nil;
        pid_t pid = utcu_resolve_app_pid(appQuery, &appName, &bundleId, &amb);
        if (pid == -2) {
            return utcu_clack_from_ns(utcu_json_encode(@{
                @"ok": @NO, @"code": @"ambiguous_target", @"retryable": @NO,
                @"candidates": amb ?: @[],
                @"message": [NSString stringWithFormat:@"ambiguousApp(\"%@\", candidates: %@)", appQuery, [amb componentsJoinedByString:@", "]]
            }));
        }
        if (pid <= 0) {
            return utcu_clack_from_ns(utcu_json_encode(@{
                @"ok": @NO, @"code": @"app_not_found", @"retryable": @NO,
                @"message": [NSString stringWithFormat:@"appNotFound(\"%@\")", appQuery]
            }));
        }

        AXUIElementRef appElem = AXUIElementCreateApplication(pid);
        CGWindowID wid = kCGNullWindowID;
        CGRect winBounds = CGRectZero;
        NSString *winTitle = @"";
        AXUIElementRef winElem = utcu_pick_window_for_app(appElem, pid, windowHint, &wid, &winBounds, &winTitle);

        if (!winElem && utcu_allow_foreground()) {
            NSRunningApplication *ra = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            [ra unhide];
            [ra activateWithOptions:NSApplicationActivateAllWindows];
            usleep(60000);
            winElem = utcu_pick_window_for_app(appElem, pid, windowHint, &wid, &winBounds, &winTitle);
        }

        if (!winElem) {
            CFRelease(appElem);
            return utcu_clack_from_ns(utcu_json_encode(@{
                @"ok": @NO, @"code": @"state_unavailable", @"retryable": @YES,
                @"hint": @"call get_app_state to capture fresh state, then retry",
                @"message": @"The app has no window that can be read in the background (it is hidden, minimized, has no open window, or did not answer in time). Nothing was changed. Call get_app_state again; if it keeps failing, set ULTRATERM_COMPUTER_USE_ALLOW_FOREGROUND=1 to let the runtime unhide, unminimize and raise it."
            }));
        }

        __block NSString *shotBase64 = nil;
        __block NSString *shotMime = nil;
        __block NSString *shotNote = nil;
        __block int shotW = 0, shotH = 0;

        dispatch_group_t grp = dispatch_group_create();
        if (includeShot && wid != kCGNullWindowID) {
            dispatch_group_async(grp, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                @autoreleasepool {
                    NSString *m = nil, *note = nil;
                    int w = 0, h = 0;
                    shotBase64 = utcu_capture_window_image(wid, winBounds, shotFormat, shotMaxWidth, shotQuality, &m, &w, &h, &note);
                    shotMime = m; shotNote = note; shotW = w; shotH = h;
                }
            });
        }

        UTCUWalkCtx ctx;
        ctx.maxNodes = maxNodes;
        ctx.maxDepth = maxDepth;
        ctx.textLimit = textLimit;
        ctx.nodeCount = 0;
        ctx.truncated = false;
        ctx.deadline = CFAbsoluteTimeGetCurrent() + 2.5;
        ctx.windowBounds = winBounds;
        ctx.hasWindowBounds = (winBounds.size.width > 10 && winBounds.size.height > 10);
        ctx.elements = [NSMutableArray arrayWithCapacity:256];
        ctx.meta = [NSMutableArray arrayWithCapacity:256];
        ctx.lines = [NSMutableArray arrayWithCapacity:256];

        if (includeAX) {
            utcu_walk_ax(winElem, 0, &ctx);
        }

        dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);

        NSString *appRef = (bundleId.length > 0) ? bundleId : (appName ?: appQuery);
        NSString *dispTitle = (winTitle.length > 0) ? winTitle : (appName ?: appQuery);
        NSMutableArray<NSString *> *outLines = [NSMutableArray arrayWithCapacity:ctx.lines.count + 5];
        [outLines addObject:[NSString stringWithFormat:@"App=%@ (pid %d)", appRef, (int)pid]];
        [outLines addObject:[NSString stringWithFormat:@"Window: \"%@\", App: %@.", dispTitle, appName ?: appQuery]];
        [outLines addObjectsFromArray:ctx.lines];
        if (!includeAX) [outLines addObject:@"(Accessibility tree omitted because include_ax is false.)"];
        if (ctx.truncated) [outLines addObject:[NSString stringWithFormat:@"(Tree truncated at %d nodes; use query to find elements outside the budget.)", ctx.nodeCount]];

        NSString *treeBody = [outLines componentsJoinedByString:@"\n"];
        NSString *stateId = utcu_sha256_short([NSString stringWithFormat:@"%d:%u:%@", (int)pid, (unsigned)wid, treeBody]);
        [outLines insertObject:[NSString stringWithFormat:@"State: %@", stateId] atIndex:2];
        if (shotNote && !shotBase64) [outLines addObject:shotNote];
        NSString *fullText = [outLines componentsJoinedByString:@"\n"];

        utcu_sessions_init();
        UTCUSnapshotSession *sess = [[UTCUSnapshotSession alloc] init];
        sess.pid = pid; sess.stateId = stateId; sess.windowId = wid;
        sess.windowBounds = winBounds; sess.windowTitle = dispTitle;
        sess.appName = appName ?: appQuery; sess.bundleId = bundleId ?: @"";
        sess.elements = ctx.elements; sess.meta = ctx.meta;
        dispatch_sync(g_session_lock, ^{ g_sessions[@(pid)] = sess; });

        CFRelease(winElem);
        CFRelease(appElem);

        NSMutableDictionary *res = [NSMutableDictionary dictionaryWithCapacity:12];
        res[@"ok"] = @YES;
        res[@"app"] = appName ?: appQuery;
        res[@"bundle_id"] = bundleId ?: @"";
        res[@"pid"] = @(pid);
        res[@"window_id"] = @(wid);
        res[@"window_title"] = dispTitle;
        res[@"state_id"] = stateId;
        res[@"node_count"] = @(ctx.nodeCount);
        res[@"truncated"] = @(ctx.truncated);
        res[@"text"] = fullText;
        if (shotBase64) {
            res[@"image_base64"] = shotBase64;
            res[@"image_mime"] = shotMime ?: @"image/jpeg";
            res[@"image_width"] = @(shotW);
            res[@"image_height"] = @(shotH);
        }
        return utcu_clack_from_ns(utcu_json_encode(res));
    }
}

// =========================================================================
// Ultra-fast Breadth-First Search (BFS) Targeted Query!
// Finds shallow UI controls (toolbar buttons, search fields, tabs) in ~10ms
// instead of getting trapped in deep table/outline subtrees!
// =========================================================================
static BOOL utcu_str_matches(NSString *haystack, NSString *needle, BOOL exact) {
    if (!haystack || haystack.length == 0) return NO;
    if (exact) return [haystack caseInsensitiveCompare:needle] == NSOrderedSame;
    return [haystack rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound;
}

ClackString utcu_macos_query_json(ClackString req_json) {
    @autoreleasepool {
        if (!AXIsProcessTrusted()) {
            return utcu_clack_from_ns(utcu_json_encode(@{@"ok": @NO, @"code": @"permission_denied", @"message": @"Accessibility permission is not granted."}));
        }
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        NSString *textNeedle = req[@"text"];
        NSString *roleNeedle = req[@"role"];
        BOOL exact = [req[@"exact"] boolValue];
        int limit = req[@"limit"] ? MIN(100, MAX(1, [req[@"limit"] intValue])) : 20;
        int maxNodes = req[@"max_nodes"] ? MIN(5000, MAX(1, [req[@"max_nodes"] intValue])) : 500;

        if ((!textNeedle || textNeedle.length == 0) && (!roleNeedle || roleNeedle.length == 0)) {
            return utcu_clack_from_ns(utcu_json_encode(@{@"ok": @NO, @"code": @"invalid_arguments", @"message": @"query requires at least one of text or role"}));
        }

        NSString *appName = nil, *bundleId = nil;
        NSArray<NSString *> *amb = nil;
        pid_t pid = utcu_resolve_app_pid(appQuery, &appName, &bundleId, &amb);
        if (pid == -2) {
            return utcu_clack_from_ns(utcu_json_encode(@{@"ok": @NO, @"code": @"ambiguous_target", @"candidates": amb ?: @[], @"message": @"Ambiguous app target"}));
        }
        if (pid <= 0) {
            return utcu_clack_from_ns(utcu_json_encode(@{@"ok": @NO, @"code": @"app_not_found", @"message": [NSString stringWithFormat:@"appNotFound(\"%@\")", appQuery]}));
        }

        AXUIElementRef appElem = AXUIElementCreateApplication(pid);
        CGWindowID wid = kCGNullWindowID;
        CGRect bounds = CGRectZero;
        NSString *winTitle = @"";
        AXUIElementRef winElem = utcu_pick_window_for_app(appElem, pid, nil, &wid, &bounds, &winTitle);
        if (!winElem) {
            CFRelease(appElem);
            return utcu_clack_from_ns(utcu_json_encode(@{@"ok": @NO, @"code": @"state_unavailable", @"retryable": @YES, @"message": @"No readable window found for app."}));
        }

        NSMutableArray<NSDictionary *> *matches = [NSMutableArray arrayWithCapacity:(NSUInteger)limit];
        NSMutableArray *frontier = [NSMutableArray arrayWithCapacity:64];
        [frontier addObject:(__bridge id)winElem];
        int visited = 0;
        CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 2.0;
        dispatch_queue_t pq = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);

        while (frontier.count > 0 && visited < maxNodes && (int)matches.count < limit) {
            if (CFAbsoluteTimeGetCurrent() > deadline) break;
            NSUInteger batchCount = frontier.count;
            int remainingBudget = maxNodes - visited;
            if ((int)batchCount > remainingBudget) batchCount = (NSUInteger)remainingBudget;
            if (batchCount > 32) batchCount = 32;

            NSArray *batch = [frontier subarrayWithRange:NSMakeRange(0, batchCount)];
            [frontier removeObjectsInRange:NSMakeRange(0, batchCount)];
            visited += (int)batchCount;

            __strong NSDictionary **batchMatches = (__strong NSDictionary **)calloc(batchCount, sizeof(NSDictionary *));
            __strong NSArray **batchKids = (__strong NSArray **)calloc(batchCount, sizeof(NSArray *));

            void (^visitNode)(size_t) = ^(size_t idx) {
                @autoreleasepool {
                    AXUIElementRef elem = (__bridge AXUIElementRef)batch[idx];
                    CFArrayRef vals = NULL;
                    if (AXUIElementCopyMultipleAttributeValues(elem, utcu_query_attr_names(), 0, &vals) != kAXErrorSuccess || !vals) return;
                    NSString *role = utcu_cf_str(vals, QATTR_ROLE) ?: @"";
                    NSString *subrole = utcu_cf_str(vals, QATTR_SUBROLE) ?: @"";
                    BOOL isSecure = ([subrole isEqualToString:@"AXSecureTextField"] || [role isEqualToString:@"AXSecureTextField"]);
                    NSString *humanRole = utcu_human_role(role, subrole);

                    BOOL roleOk = YES;
                    if (roleNeedle && roleNeedle.length > 0) {
                        roleOk = (utcu_str_matches(role, roleNeedle, exact) ||
                                  utcu_str_matches(humanRole, roleNeedle, exact) ||
                                  utcu_str_matches(subrole, roleNeedle, exact));
                    }
                    if (roleOk) {
                        NSString *title = utcu_cf_str(vals, QATTR_TITLE);
                        NSString *desc = utcu_cf_str(vals, QATTR_DESC);
                        NSString *value = isSecure ? nil : utcu_cf_str(vals, QATTR_VALUE);
                        NSString *ident = utcu_cf_str(vals, QATTR_IDENTIFIER);
                        BOOL textOk = YES;
                        if (textNeedle && textNeedle.length > 0) {
                            textOk = (utcu_str_matches(title, textNeedle, exact) ||
                                      utcu_str_matches(desc, textNeedle, exact) ||
                                      utcu_str_matches(value, textNeedle, exact) ||
                                      utcu_str_matches(ident, textNeedle, exact));
                        }
                        if (textOk) {
                            CGPoint pt = CGPointZero;
                            CGSize sz = CGSizeZero;
                            utcu_cf_point(vals, QATTR_POSITION, &pt);
                            utcu_cf_size(vals, QATTR_SIZE, &sz);
                            batchMatches[idx] = @{
                                @"role": humanRole,
                                @"ax_role": role,
                                @"title": title ?: @"",
                                @"description": desc ?: @"",
                                @"value": value ?: @"",
                                @"identifier": ident ?: @"",
                                @"x": @(lrint(pt.x + sz.width * 0.5)),
                                @"y": @(lrint(pt.y + sz.height * 0.5)),
                                @"bounds": @{@"x": @(pt.x), @"y": @(pt.y), @"w": @(sz.width), @"h": @(sz.height)}
                            };
                        }
                    }
                    CFArrayRef batchChildren = utcu_cf_array(vals, QATTR_CHILDREN);
                    CFArrayRef children = utcu_copy_smart_children(elem, role, batchChildren);
                    if (children) {
                        NSArray *arr = CFBridgingRelease(children);
                        if (arr.count > 0) batchKids[idx] = arr;
                    }
                    CFRelease(vals);
                }
            };

            if (batchCount >= 3) {
                dispatch_apply(batchCount, pq, visitNode);
            } else {
                for (size_t idx = 0; idx < (size_t)batchCount; idx++) visitNode(idx);
            }

            // Deterministic left-to-right merge & clean ARC release
            for (NSUInteger i = 0; i < batchCount; i++) {
                if (batchMatches[i] && (int)matches.count < limit) {
                    [matches addObject:batchMatches[i]];
                }
                if (batchKids[i] && (int)matches.count < limit && frontier.count < (NSUInteger)(maxNodes * 2)) {
                    [frontier addObjectsFromArray:batchKids[i]];
                }
                batchMatches[i] = nil;
                batchKids[i] = nil;
            }
            free(batchMatches);
            free(batchKids);
        }

        CFRelease(winElem);
        CFRelease(appElem);

        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:matches.count + 2];
        [lines addObject:[NSString stringWithFormat:@"Query matches=%lu visited=%d app=%@ (pid %d)", (unsigned long)matches.count, visited, bundleId.length ? bundleId : (appName ?: appQuery), (int)pid]];
        for (NSUInteger i = 0; i < matches.count; i++) {
            NSDictionary *m = matches[i];
            NSString *label = [m[@"title"] length] ? m[@"title"] : ([m[@"description"] length] ? m[@"description"] : m[@"value"]);
            [lines addObject:[NSString stringWithFormat:@"%lu. %@ %@ @(%@, %@)", (unsigned long)i, m[@"role"], label ?: @"", m[@"x"], m[@"y"]]];
        }

        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"matches": matches,
            @"visited": @(visited),
            @"text": [lines componentsJoinedByString:@"\n"]
        }));
    }
}
