#import "utcu_macos.h"
#import <AppKit/AppKit.h>
// Pure hardware virtual keycodes (avoids eager Carbon.framework dyld overhead)

#if !__has_feature(objc_arc)
#error "Compile utcu_input.m with -fobjc-arc"
#endif

static ClackString utcu_err(NSString *code, NSString *msg, BOOL retryable, NSString *hint) {
    NSMutableDictionary *d = [@{@"ok": @NO, @"code": code, @"retryable": @(retryable), @"message": msg} mutableCopy];
    if (hint) d[@"hint"] = hint;
    return utcu_clack_from_ns(utcu_json_encode(d));
}

static ClackString utcu_resolve_or_err(NSString *appQuery, pid_t *outPid, NSString **outName, NSString **outBundleId) {
    if (!AXIsProcessTrusted()) {
        return utcu_err(@"permission_denied", @"Accessibility permission is not granted.", NO, @"run `ultraterm-computer-use doctor`");
    }
    NSArray<NSString *> *amb = nil;
    pid_t pid = utcu_resolve_app_pid(appQuery, outName, outBundleId, &amb);
    if (pid == -2) {
        NSDictionary *d = @{
            @"ok": @NO,
            @"code": @"ambiguous_target",
            @"retryable": @NO,
            @"candidates": amb ?: @[],
            @"message": [NSString stringWithFormat:@"ambiguousApp(\"%@\", candidates: %@)", appQuery, [amb componentsJoinedByString:@", "]]
        };
        return utcu_clack_from_ns(utcu_json_encode(d));
    }
    if (pid <= 0) {
        return utcu_err(@"app_not_found", [NSString stringWithFormat:@"appNotFound(\"%@\")", appQuery], NO, nil);
    }
    *outPid = pid;
    return CLACK_STR("", 0);
}

static void utcu_post_mouse_click_to_pid(pid_t pid, CGWindowID wid, CGPoint screenPt, CGRect winBounds, NSString *button, int clickCount, BOOL globalPost) {
    CGEventType downType = kCGEventLeftMouseDown;
    CGEventType upType = kCGEventLeftMouseUp;
    CGMouseButton btn = kCGMouseButtonLeft;
    if ([button isEqualToString:@"right"]) {
        downType = kCGEventRightMouseDown; upType = kCGEventRightMouseUp; btn = kCGMouseButtonRight;
    } else if ([button isEqualToString:@"middle"]) {
        downType = kCGEventOtherMouseDown; upType = kCGEventOtherMouseUp; btn = kCGMouseButtonCenter;
    }

    const UTCUSkyLight *sl = utcu_skylight();
    double localX = screenPt.x - winBounds.origin.x;
    double localY = screenPt.y - winBounds.origin.y;

    for (int i = 1; i <= MAX(1, clickCount); i++) {
        CGEventRef down = CGEventCreateMouseEvent(NULL, downType, screenPt, btn);
        CGEventRef up = CGEventCreateMouseEvent(NULL, upType, screenPt, btn);
        if (down && up) {
            CGEventSetIntegerValueField(down, kCGMouseEventClickState, i);
            CGEventSetIntegerValueField(up, kCGMouseEventClickState, i);
            if (!globalPost && wid != kCGNullWindowID && sl->SLEventSetIntegerValueField) {
                // Field 91 = kCGWindowNumber / target window ID in SkyLight
                sl->SLEventSetIntegerValueField(down, 91, (int64_t)wid);
                sl->SLEventSetIntegerValueField(up, 91, (int64_t)wid);
                if (sl->CGEventSetWindowLocation && winBounds.size.width > 0) {
                    sl->CGEventSetWindowLocation(down, localX, localY);
                    sl->CGEventSetWindowLocation(up, localX, localY);
                }
            }
            if (globalPost && utcu_allow_foreground()) {
                CGEventPost(kCGHIDEventTap, down);
                usleep(8000);
                CGEventPost(kCGHIDEventTap, up);
            } else {
                utcu_post_event_to_pid(pid, down);
                usleep(8000);
                utcu_post_event_to_pid(pid, up);
            }
        }
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        if (i < clickCount) usleep(15000);
    }
}

ClackString utcu_macos_click_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        NSNumber *elemIdxNum = req[@"element_index"];
        NSNumber *xNum = req[@"x"], *yNum = req[@"y"];
        int clickCount = req[@"click_count"] ? MAX(1, [req[@"click_count"] intValue]) : 1;
        NSString *button = [req[@"mouse_button"] lowercaseString] ?: @"left";
        NSString *method = [req[@"click_method"] lowercaseString] ?: @"auto";

        if ([method isEqualToString:@"global"] && !utcu_allow_foreground()) {
            return utcu_err(@"permission_denied", @"Global pointer clicks require ULTRATERM_COMPUTER_USE_ALLOW_FOREGROUND=1 (background by default).", NO, nil);
        }

        AXUIElementRef elem = NULL;
        CGPoint clickPt = CGPointZero;
        CGWindowID wid = kCGNullWindowID;
        CGRect winBounds = CGRectZero;
        NSString *usedMethod = method;

        if (elemIdxNum != nil) {
            NSString *ec = nil, *em = nil;
            NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, elemIdxNum.integerValue, &elem, &ec, &em);
            if (!info) {
                return utcu_err(ec ?: @"state_unavailable", em ?: @"Element lookup failed", [ec isEqualToString:@"stale_state"], @"call get_app_state first");
            }
            wid = [info[@"windowId"] unsignedIntValue];
            NSDictionary *wb = info[@"windowBounds"];
            winBounds = CGRectMake([wb[@"x"] doubleValue], [wb[@"y"] doubleValue], [wb[@"w"] doubleValue], [wb[@"h"] doubleValue]);
            clickPt = CGPointMake([info[@"x"] doubleValue] + [info[@"w"] doubleValue] * 0.5,
                                  [info[@"y"] doubleValue] + [info[@"h"] doubleValue] * 0.5);

            // Fast background-first AXPress for left single click when auto or accessibility
            if (([method isEqualToString:@"auto"] || [method isEqualToString:@"accessibility"]) &&
                [button isEqualToString:@"left"] && clickCount == 1) {
                AXError axErr = AXUIElementPerformAction(elem, kAXPressAction);
                if (axErr == kAXErrorSuccess) {
                    CFRelease(elem);
                    return utcu_clack_from_ns(utcu_json_encode(@{
                        @"ok": @YES,
                        @"method": @"accessibility",
                        @"text": [NSString stringWithFormat:@"Clicked element %@ in %@ via accessibility.", elemIdxNum, appName ?: appQuery]
                    }));
                }
                if ([method isEqualToString:@"accessibility"]) {
                    CFRelease(elem);
                    return utcu_err(@"error", [NSString stringWithFormat:@"AXPress failed with code %d", (int)axErr], YES, nil);
                }
            }
            CFRelease(elem);
            usedMethod = [method isEqualToString:@"global"] ? @"global" : @"sky_click";
        } else if (xNum != nil && yNum != nil) {
            if (stateId && stateId.length > 0) {
                NSString *ec = nil, *em = nil;
                NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, -1, NULL, &ec, &em);
                if (!info) return utcu_err(ec ?: @"stale_state", em ?: @"Stale state", YES, @"call get_app_state first");
                wid = [info[@"windowId"] unsignedIntValue];
                NSDictionary *wb = info[@"windowBounds"];
                winBounds = CGRectMake([wb[@"x"] doubleValue], [wb[@"y"] doubleValue], [wb[@"w"] doubleValue], [wb[@"h"] doubleValue]);
            }
            clickPt = CGPointMake(xNum.doubleValue, yNum.doubleValue);
            usedMethod = [method isEqualToString:@"global"] ? @"global" : @"sky_click";
        } else {
            return utcu_err(@"invalid_arguments", @"click requires element_index or both x and y", NO, nil);
        }

        utcu_post_mouse_click_to_pid(pid, wid, clickPt, winBounds, button, clickCount, [usedMethod isEqualToString:@"global"]);
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"method": usedMethod,
            @"x": @(lrint(clickPt.x)),
            @"y": @(lrint(clickPt.y)),
            @"text": [NSString stringWithFormat:@"Clicked (%ld, %ld) in %@ via %@.", (long)lrint(clickPt.x), (long)lrint(clickPt.y), appName ?: appQuery, usedMethod]
        }));
    }
}

ClackString utcu_macos_drag_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        CGWindowID wid = kCGNullWindowID;
        CGRect winBounds = CGRectZero;
        if (stateId && stateId.length > 0) {
            NSString *ec = nil, *em = nil;
            NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, -1, NULL, &ec, &em);
            if (!info) return utcu_err(ec ?: @"stale_state", em ?: @"Stale state", YES, @"call get_app_state first");
            wid = [info[@"windowId"] unsignedIntValue];
            NSDictionary *wb = info[@"windowBounds"];
            winBounds = CGRectMake([wb[@"x"] doubleValue], [wb[@"y"] doubleValue], [wb[@"w"] doubleValue], [wb[@"h"] doubleValue]);
        }

        double fx = [req[@"from_x"] doubleValue], fy = [req[@"from_y"] doubleValue];
        double tx = [req[@"to_x"] doubleValue], ty = [req[@"to_y"] doubleValue];
        const UTCUSkyLight *sl = utcu_skylight();

        CGEventRef down = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, CGPointMake(fx, fy), kCGMouseButtonLeft);
        if (down) {
            if (wid && sl->SLEventSetIntegerValueField) sl->SLEventSetIntegerValueField(down, 91, (int64_t)wid);
            utcu_post_event_to_pid(pid, down);
            CFRelease(down);
        }
        int steps = 8;
        for (int i = 1; i <= steps; i++) {
            double t = (double)i / (double)steps;
            CGPoint p = CGPointMake(fx + (tx - fx) * t, fy + (ty - fy) * t);
            CGEventRef mv = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDragged, p, kCGMouseButtonLeft);
            if (mv) {
                if (wid && sl->SLEventSetIntegerValueField) sl->SLEventSetIntegerValueField(mv, 91, (int64_t)wid);
                utcu_post_event_to_pid(pid, mv);
                CFRelease(mv);
            }
            usleep(6000);
        }
        CGEventRef up = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, CGPointMake(tx, ty), kCGMouseButtonLeft);
        if (up) {
            if (wid && sl->SLEventSetIntegerValueField) sl->SLEventSetIntegerValueField(up, 91, (int64_t)wid);
            utcu_post_event_to_pid(pid, up);
            CFRelease(up);
        }
        (void)winBounds;
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"text": [NSString stringWithFormat:@"Dragged from (%.0f, %.0f) to (%.0f, %.0f) in %@.", fx, fy, tx, ty, appName ?: appQuery]
        }));
    }
}

ClackString utcu_macos_scroll_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        NSInteger elemIdx = [req[@"element_index"] integerValue];
        NSString *dir = [req[@"direction"] lowercaseString] ?: @"down";
        double pages = req[@"pages"] ? [req[@"pages"] doubleValue] : 1.0;

        AXUIElementRef elem = NULL;
        NSString *ec = nil, *em = nil;
        NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, elemIdx, &elem, &ec, &em);
        if (!info) return utcu_err(ec ?: @"state_unavailable", em ?: @"Element lookup failed", [ec isEqualToString:@"stale_state"], @"call get_app_state first");

        // Try native AX page scroll action first when pages is whole-ish
        CFStringRef axAct = NULL;
        if ([dir isEqualToString:@"down"]) axAct = CFSTR("AXScrollDownByPage");
        else if ([dir isEqualToString:@"up"]) axAct = CFSTR("AXScrollUpByPage");
        else if ([dir isEqualToString:@"left"]) axAct = CFSTR("AXScrollLeftByPage");
        else if ([dir isEqualToString:@"right"]) axAct = CFSTR("AXScrollRightByPage");

        int wholePages = MAX(1, (int)llround(fabs(pages)));
        if (axAct && fabs(pages - (double)wholePages) < 0.05) {
            BOOL allOk = YES;
            for (int i = 0; i < wholePages; i++) {
                if (AXUIElementPerformAction(elem, axAct) != kAXErrorSuccess) { allOk = NO; break; }
            }
            if (allOk) {
                CFRelease(elem);
                return utcu_clack_from_ns(utcu_json_encode(@{
                    @"ok": @YES,
                    @"text": [NSString stringWithFormat:@"Scrolled %@ %.2g page(s) on element %ld in %@.", dir, pages, (long)elemIdx, appName ?: appQuery]
                }));
            }
        }
        CFRelease(elem);

        // Fallback: background scroll wheel event posted directly to PID
        int32_t dy = 0, dx = 0;
        int32_t amount = (int32_t)llround(pages * 10.0);
        if (amount == 0) amount = 3;
        if ([dir isEqualToString:@"down"]) dy = -amount;
        else if ([dir isEqualToString:@"up"]) dy = amount;
        else if ([dir isEqualToString:@"left"]) dx = amount;
        else if ([dir isEqualToString:@"right"]) dx = -amount;

        CGEventRef ev = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 2, dy, dx);
        if (ev) {
            CGPoint pt = CGPointMake([info[@"x"] doubleValue] + [info[@"w"] doubleValue] * 0.5,
                                     [info[@"y"] doubleValue] + [info[@"h"] doubleValue] * 0.5);
            CGEventSetLocation(ev, pt);
            utcu_post_event_to_pid(pid, ev);
            CFRelease(ev);
        }
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"text": [NSString stringWithFormat:@"Scrolled %@ %.2g page(s) on element %ld in %@.", dir, pages, (long)elemIdx, appName ?: appQuery]
        }));
    }
}

static BOOL utcu_lookup_keycode(NSString *keyName, CGKeyCode *outCode) {
    NSString *k = [keyName lowercaseString];
    static NSDictionary<NSString *, NSNumber *> *map = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
@"a": @(0x00), @"s": @(0x01), @"d": @(0x02), @"f": @(0x03), @"h": @(0x04), @"g": @(0x05),
@"z": @(0x06), @"x": @(0x07), @"c": @(0x08), @"v": @(0x09), @"b": @(0x0B), @"q": @(0x0C),
@"w": @(0x0D), @"e": @(0x0E), @"r": @(0x0F), @"y": @(0x10), @"t": @(0x11), @"1": @(0x12),
@"2": @(0x13), @"3": @(0x14), @"4": @(0x15), @"6": @(0x16), @"5": @(0x17), @"=": @(0x18),
@"9": @(0x19), @"7": @(0x1A), @"-": @(0x1B), @"8": @(0x1C), @"0": @(0x1D), @"]": @(0x1E),
@"o": @(0x1F), @"u": @(0x20), @"[": @(0x21), @"i": @(0x22), @"p": @(0x23), @"l": @(0x25),
@"j": @(0x26), @"'": @(0x27), @"k": @(0x28), @";": @(0x29), @"\\": @(0x2A), @",": @(0x2B),
@"/": @(0x2C), @"n": @(0x2D), @"m": @(0x2E), @".": @(0x2F), @"`": @(0x32),
@"return": @(0x24), @"enter": @(0x24), @"tab": @(0x30), @"space": @(0x31), @" ": @(0x31),
@"delete": @(0x33), @"backspace": @(0x33), @"escape": @(0x35), @"esc": @(0x35),
@"forwarddelete": @(0x75), @"home": @(0x73), @"end": @(0x77),
@"pageup": @(0x74), @"pagedown": @(0x79),
@"left": @(0x7B), @"arrowleft": @(0x7B), @"right": @(0x7C), @"arrowright": @(0x7C),
@"down": @(0x7D), @"arrowdown": @(0x7D), @"up": @(0x7E), @"arrowup": @(0x7E),
@"f1": @(0x7A), @"f2": @(0x78), @"f3": @(0x63), @"f4": @(0x76),
@"f5": @(0x60), @"f6": @(0x61), @"f7": @(0x62), @"f8": @(0x64),
@"f9": @(0x65), @"f10": @(0x6D), @"f11": @(0x67), @"f12": @(0x6F),
};
    });
    NSNumber *n = map[k];
    if (!n) return NO;
    *outCode = (CGKeyCode)n.unsignedShortValue;
    return YES;
}

ClackString utcu_macos_press_key_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        if (stateId && stateId.length > 0) {
            NSString *ec = nil, *em = nil;
            if (!utcu_snapshot_lookup_element(pid, stateId, -1, NULL, &ec, &em)) {
                return utcu_err(ec ?: @"stale_state", em ?: @"Stale state", YES, @"call get_app_state first");
            }
        }

        NSString *keyCombo = req[@"key"] ?: @"";
        if (keyCombo.length == 0) return utcu_err(@"invalid_arguments", @"Missing required argument: key", NO, nil);

        NSArray<NSString *> *parts = [keyCombo componentsSeparatedByString:@"+"];
        CGEventFlags flags = 0;
        NSString *mainKey = parts.lastObject;
        for (NSUInteger i = 0; i + 1 < parts.count; i++) {
            NSString *m = [[parts[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
            if ([m isEqualToString:@"cmd"] || [m isEqualToString:@"command"] || [m isEqualToString:@"meta"] || [m isEqualToString:@"super"]) flags |= kCGEventFlagMaskCommand;
            else if ([m isEqualToString:@"ctrl"] || [m isEqualToString:@"control"]) flags |= kCGEventFlagMaskControl;
            else if ([m isEqualToString:@"opt"] || [m isEqualToString:@"option"] || [m isEqualToString:@"alt"]) flags |= kCGEventFlagMaskAlternate;
            else if ([m isEqualToString:@"shift"]) flags |= kCGEventFlagMaskShift;
            else if ([m isEqualToString:@"fn"]) flags |= kCGEventFlagMaskSecondaryFn;
        }
        CGKeyCode code = 0;
        if (!utcu_lookup_keycode([mainKey stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]], &code)) {
            return utcu_err(@"invalid_arguments", [NSString stringWithFormat:@"Unknown key: %@", keyCombo], NO, nil);
        }

        CGEventRef down = CGEventCreateKeyboardEvent(NULL, code, true);
        CGEventRef up = CGEventCreateKeyboardEvent(NULL, code, false);
        if (down && up) {
            if (flags) { CGEventSetFlags(down, flags); CGEventSetFlags(up, flags); }
            utcu_post_event_to_pid(pid, down);
            usleep(6000);
            utcu_post_event_to_pid(pid, up);
        }
        if (down) CFRelease(down);
        if (up) CFRelease(up);

        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"text": [NSString stringWithFormat:@"Pressed %@ in %@.", keyCombo, appName ?: appQuery]
        }));
    }
}

ClackString utcu_macos_type_text_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        if (stateId && stateId.length > 0) {
            NSString *ec = nil, *em = nil;
            if (!utcu_snapshot_lookup_element(pid, stateId, -1, NULL, &ec, &em)) {
                return utcu_err(ec ?: @"stale_state", em ?: @"Stale state", YES, @"call get_app_state first");
            }
        }

        NSString *text = req[@"text"] ?: @"";
        NSUInteger len = text.length;
        // Post in fast 16-UTF16-unit chunks via CGEventKeyboardSetUnicodeString (zero 150ms sleep!)
        NSUInteger offset = 0;
        while (offset < len) {
            NSUInteger chunk = MIN((NSUInteger)16, len - offset);
            UniChar buf[16];
            [text getCharacters:buf range:NSMakeRange(offset, chunk)];
            CGEventRef down = CGEventCreateKeyboardEvent(NULL, 0, true);
            CGEventRef up = CGEventCreateKeyboardEvent(NULL, 0, false);
            if (down && up) {
                CGEventKeyboardSetUnicodeString(down, (UniCharCount)chunk, buf);
                CGEventKeyboardSetUnicodeString(up, (UniCharCount)chunk, buf);
                utcu_post_event_to_pid(pid, down);
                utcu_post_event_to_pid(pid, up);
            }
            if (down) CFRelease(down);
            if (up) CFRelease(up);
            offset += chunk;
            if (offset < len) usleep(2000);
        }
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"text": [NSString stringWithFormat:@"Typed %lu characters in %@.", (unsigned long)len, appName ?: appQuery]
        }));
    }
}

ClackString utcu_macos_set_value_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        NSInteger elemIdx = [req[@"element_index"] integerValue];
        NSString *value = req[@"value"] ?: @"";

        AXUIElementRef elem = NULL;
        NSString *ec = nil, *em = nil;
        NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, elemIdx, &elem, &ec, &em);
        if (!info) return utcu_err(ec ?: @"state_unavailable", em ?: @"Element lookup failed", [ec isEqualToString:@"stale_state"], @"call get_app_state first");

        BOOL isSecure = [info[@"secure"] boolValue];
        AXError err = AXUIElementSetAttributeValue(elem, kAXValueAttribute, (__bridge CFTypeRef)value);
        if (err != kAXErrorSuccess) {
            CFRelease(elem);
            return utcu_err(@"error", [NSString stringWithFormat:@"AXUIElementSetAttributeValue failed (%d)", (int)err], YES, nil);
        }

        // Security invariant: NEVER read back password fields!
        if (isSecure) {
            CFRelease(elem);
            return utcu_clack_from_ns(utcu_json_encode(@{
                @"ok": @YES,
                @"verified": @NO,
                @"redacted": @YES,
                @"text": [NSString stringWithFormat:@"Set value on secure text field %ld in %@ (read-back skipped for password field).", (long)elemIdx, appName ?: appQuery]
            }));
        }

        // Fast adaptive read-back (polls 2ms steps up to 24ms max instead of blind 150ms sleep!)
        NSString *readBack = nil;
        for (int attempt = 0; attempt < 12; attempt++) {
            CFTypeRef v = NULL;
            if (AXUIElementCopyAttributeValue(elem, kAXValueAttribute, &v) == kAXErrorSuccess && v) {
                if (CFGetTypeID(v) == CFStringGetTypeID()) readBack = [(__bridge NSString *)v copy];
                CFRelease(v);
                if ([readBack isEqualToString:value]) break;
            }
            usleep(2000);
        }
        CFRelease(elem);

        BOOL matched = (readBack != nil && [readBack isEqualToString:value]);
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"verified": @(matched),
            @"read_back": readBack ?: @"",
            @"text": matched
                ? [NSString stringWithFormat:@"Set and verified value on element %ld in %@.", (long)elemIdx, appName ?: appQuery]
                : [NSString stringWithFormat:@"Set value on element %ld in %@ (read-back: \"%@\").", (long)elemIdx, appName ?: appQuery, readBack ?: @""]
        }));
    }
}

ClackString utcu_macos_select_text_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        NSInteger elemIdx = [req[@"element_index"] integerValue];
        NSString *needle = req[@"text"] ?: @"";
        NSString *prefix = req[@"prefix"];
        NSString *suffix = req[@"suffix"];
        NSString *mode = [req[@"selection"] lowercaseString] ?: @"replace";

        AXUIElementRef elem = NULL;
        NSString *ec = nil, *em = nil;
        NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, elemIdx, &elem, &ec, &em);
        if (!info) return utcu_err(ec ?: @"state_unavailable", em ?: @"Element lookup failed", [ec isEqualToString:@"stale_state"], @"call get_app_state first");

        if ([info[@"secure"] boolValue]) {
            CFRelease(elem);
            return utcu_err(@"permission_denied", @"Cannot read or select text inside a password field.", NO, nil);
        }

        CFTypeRef v = NULL;
        NSString *fullText = nil;
        if (AXUIElementCopyAttributeValue(elem, kAXValueAttribute, &v) == kAXErrorSuccess && v) {
            if (CFGetTypeID(v) == CFStringGetTypeID()) fullText = [(__bridge NSString *)v copy];
            CFRelease(v);
        }
        if (!fullText) {
            CFRelease(elem);
            return utcu_err(@"state_unavailable", @"Target element has no readable text value.", NO, nil);
        }

        CFRange targetRange = CFRangeMake(0, 0);
        if ([mode isEqualToString:@"all"]) {
            targetRange = CFRangeMake(0, (CFIndex)fullText.length);
        } else {
            NSString *pattern = [NSString stringWithFormat:@"%@%@%@", prefix ?: @"", needle, suffix ?: @""];
            NSRange found = [fullText rangeOfString:pattern];
            if (found.location == NSNotFound) {
                CFRelease(elem);
                return utcu_err(@"state_unavailable", [NSString stringWithFormat:@"Text \"%@\" not found in element %ld.", needle, (long)elemIdx], NO, nil);
            }
            NSUInteger innerLoc = found.location + (prefix ? prefix.length : 0);
            NSUInteger innerLen = needle.length;
            if ([mode isEqualToString:@"before"]) targetRange = CFRangeMake((CFIndex)innerLoc, 0);
            else if ([mode isEqualToString:@"after"]) targetRange = CFRangeMake((CFIndex)(innerLoc + innerLen), 0);
            else targetRange = CFRangeMake((CFIndex)innerLoc, (CFIndex)innerLen);
        }

        AXValueRef axRange = AXValueCreate(kAXValueTypeCFRange, &targetRange);
        AXError err = AXUIElementSetAttributeValue(elem, kAXSelectedTextRangeAttribute, axRange);
        if (axRange) CFRelease(axRange);
        CFRelease(elem);

        if (err != kAXErrorSuccess) {
            return utcu_err(@"error", [NSString stringWithFormat:@"Failed to set AXSelectedTextRange (%d)", (int)err], YES, nil);
        }
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"location": @(targetRange.location),
            @"length": @(targetRange.length),
            @"text": [NSString stringWithFormat:@"Selected range (%ld, %ld) in element %ld of %@.", (long)targetRange.location, (long)targetRange.length, (long)elemIdx, appName ?: appQuery]
        }));
    }
}

ClackString utcu_macos_secondary_action_json(ClackString req_json) {
    @autoreleasepool {
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        pid_t pid = -1;
        NSString *appName = nil, *bundleId = nil;
        ClackString e = utcu_resolve_or_err(appQuery, &pid, &appName, &bundleId);
        if (e.len > 0) return e;

        NSString *stateId = req[@"state_id"];
        NSInteger elemIdx = [req[@"element_index"] integerValue];
        NSString *actionName = req[@"action"] ?: @"";

        AXUIElementRef elem = NULL;
        NSString *ec = nil, *em = nil;
        NSDictionary *info = utcu_snapshot_lookup_element(pid, stateId, elemIdx, &elem, &ec, &em);
        if (!info) return utcu_err(ec ?: @"state_unavailable", em ?: @"Element lookup failed", [ec isEqualToString:@"stale_state"], @"call get_app_state first");

        // Resolve human-friendly action name ("Raise", "Show Menu", "Scroll Down") to AX action name
        NSString *axAction = actionName;
        if (![axAction hasPrefix:@"AX"]) {
            NSString *compact = [[actionName stringByReplacingOccurrencesOfString:@" " withString:@""] lowercaseString];
            CFArrayRef avail = NULL;
            if (AXUIElementCopyActionNames(elem, &avail) == kAXErrorSuccess && avail) {
                CFIndex n = CFArrayGetCount(avail);
                for (CFIndex i = 0; i < n; i++) {
                    NSString *cand = (__bridge NSString *)CFArrayGetValueAtIndex(avail, i);
                    NSString *stripped = [[cand hasPrefix:@"AX"] ? [cand substringFromIndex:2] : cand lowercaseString];
                    if ([stripped isEqualToString:compact] || [stripped hasPrefix:compact]) {
                        axAction = cand;
                        break;
                    }
                }
                CFRelease(avail);
            }
            if (![axAction hasPrefix:@"AX"]) {
                axAction = [@"AX" stringByAppendingString:[actionName stringByReplacingOccurrencesOfString:@" " withString:@""]];
            }
        }

        AXError err = AXUIElementPerformAction(elem, (__bridge CFStringRef)axAction);
        CFRelease(elem);
        if (err != kAXErrorSuccess) {
            return utcu_err(@"error", [NSString stringWithFormat:@"Action %@ failed (%d)", axAction, (int)err], YES, nil);
        }
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"ok": @YES,
            @"action": axAction,
            @"text": [NSString stringWithFormat:@"Performed %@ on element %ld in %@.", axAction, (long)elemIdx, appName ?: appQuery]
        }));
    }
}
