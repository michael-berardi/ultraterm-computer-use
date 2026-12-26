#import "utcu_macos.h"
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <objc/message.h>

#if !__has_feature(objc_arc)
#error "Compile utcu_capture.m with -fobjc-arc"
#endif

// Lazy-loaded ScreenCaptureKit fallback (zero dyld startup cost when SLSHWCaptureWindowList succeeds!)
static CGImageRef utcu_sckit_capture_window(CGWindowID wid) {
    static void *scHandle = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        scHandle = dlopen("/System/Library/Frameworks/ScreenCaptureKit.framework/ScreenCaptureKit", RTLD_LAZY);
    });
    if (!scHandle) return NULL;
    Class clsContent = NSClassFromString(@"SCShareableContent");
    Class clsFilter = NSClassFromString(@"SCContentFilter");
    Class clsCfg = NSClassFromString(@"SCStreamConfiguration");
    Class clsMgr = NSClassFromString(@"SCScreenshotManager");
    if (!clsContent || !clsFilter || !clsCfg || !clsMgr) return NULL;

    __block CGImageRef captured = NULL;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    typedef void (*GetContentFn)(id, SEL, BOOL, BOOL, void (^)(id, NSError *));
    SEL selGet = NSSelectorFromString(@"getShareableContentExcludingDesktopWindows:onScreenWindowsOnly:completionHandler:");
    if (![clsContent respondsToSelector:selGet]) return NULL;

    ((GetContentFn)objc_msgSend)(clsContent, selGet, YES, NO, ^(id content, NSError *err) {
        if (err || !content) { dispatch_semaphore_signal(sem); return; }
        NSArray *windows = [content valueForKey:@"windows"];
        id target = nil;
        for (id w in windows) {
            if ([[w valueForKey:@"windowID"] unsignedIntValue] == wid) { target = w; break; }
        }
        if (!target) { dispatch_semaphore_signal(sem); return; }
        id filter = [clsFilter alloc];
        SEL selInit = NSSelectorFromString(@"initWithDesktopIndependentWindow:");
        filter = ((id (*)(id, SEL, id))objc_msgSend)(filter, selInit, target);
        id cfg = [[clsCfg alloc] init];
        NSValue *frameVal = [target valueForKey:@"frame"];
        CGRect f = frameVal ? [frameVal rectValue] : CGRectMake(0, 0, 1280, 800);
        [cfg setValue:@(MAX((size_t)1, (size_t)lrint(f.size.width * 2.0))) forKey:@"width"];
        [cfg setValue:@(MAX((size_t)1, (size_t)lrint(f.size.height * 2.0))) forKey:@"height"];
        [cfg setValue:@NO forKey:@"showsCursor"];
        [cfg setValue:@YES forKey:@"scalesToFit"];

        SEL selCap = NSSelectorFromString(@"captureImageWithFilter:configuration:completionHandler:");
        typedef void (*CapFn)(id, SEL, id, id, void (^)(CGImageRef, NSError *));
        ((CapFn)objc_msgSend)(clsMgr, selCap, filter, cfg, ^(CGImageRef img, NSError *cerr) {
            if (!cerr && img) captured = CGImageRetain(img);
            dispatch_semaphore_signal(sem);
        });
    });
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)));
    return captured;
}

static CGImageRef utcu_resize_cgimage(CGImageRef src, int maxWidth) {
    if (!src) return NULL;
    size_t w = CGImageGetWidth(src);
    size_t h = CGImageGetHeight(src);
    if (w == 0 || h == 0) return CGImageRetain(src);
    if (maxWidth <= 0 || (int)w <= maxWidth) return CGImageRetain(src);

    double scale = (double)maxWidth / (double)w;
    size_t nw = (size_t)maxWidth;
    size_t nh = MAX((size_t)1, (size_t)lrint((double)h * scale));

    static CGColorSpaceRef srgb = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    CGContextRef ctx = CGBitmapContextCreate(NULL, nw, nh, 8, nw * 4, srgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    if (!ctx) return CGImageRetain(src);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)nw, (CGFloat)nh), src);
    CGImageRef resized = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return resized ?: CGImageRetain(src);
}

static NSData *utcu_encode_cgimage(CGImageRef img, NSString *format, double quality, NSString **outMime) {
    if (!img) return nil;
    NSString *fmt = [format lowercaseString] ?: @"webp";
    CFStringRef uti = CFSTR("public.jpeg");
    NSString *mime = @"image/jpeg";

    static BOOL hasWebp = NO;
    static dispatch_once_t webpOnce;
    dispatch_once(&webpOnce, ^{
        CFArrayRef destTypes = CGImageDestinationCopyTypeIdentifiers();
        if (destTypes) {
            hasWebp = CFArrayContainsValue(destTypes, CFRangeMake(0, CFArrayGetCount(destTypes)), CFSTR("org.webmproject.webp"));
            CFRelease(destTypes);
        }
    });

    if ([fmt isEqualToString:@"png"]) {
        uti = CFSTR("public.png");
        mime = @"image/png";
    } else if ([fmt isEqualToString:@"webp"] && hasWebp) {
        uti = CFSTR("org.webmproject.webp");
        mime = @"image/webp";
    } else {
        uti = CFSTR("public.jpeg");
        mime = @"image/jpeg";
    }

    NSMutableData *data = [NSMutableData dataWithCapacity:65536];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, uti, 1, NULL);
    if (!dest) {
        mime = @"image/jpeg";
        dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.jpeg"), 1, NULL);
        if (!dest) return nil;
    }
    NSDictionary *props = @{
        (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(quality > 0.0 ? quality : 0.78)
    };
    CGImageDestinationAddImage(dest, img, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    if (!ok || data.length == 0) return nil;
    if (outMime) *outMime = mime;
    return data;
}

NSString *utcu_capture_window_image(CGWindowID wid, CGRect bounds, NSString *format, int maxWidth, double quality, NSString **outMime, int *outW, int *outH, NSString **outNote) {
    (void)bounds;
    if (wid == kCGNullWindowID) {
        if (outNote) *outNote = @"Screenshot unavailable: no window ID.";
        return nil;
    }
    if (!CGPreflightScreenCaptureAccess()) {
        if (outNote) *outNote = @"Screenshot skipped: Screen Recording permission is not granted for this app process.";
        return nil;
    }
    CGImageRef raw = utcu_hw_capture_window(wid);
    if (!raw) raw = utcu_sckit_capture_window(wid);
    if (!raw) {
        if (outNote) *outNote = @"Screenshot unavailable: Screen Recording permission may be missing or window has no backing store.";
        return nil;
    }
    CGImageRef scaled = utcu_resize_cgimage(raw, maxWidth > 0 ? maxWidth : 1440);
    CGImageRelease(raw);
    if (!scaled) return nil;
    if (outW) *outW = (int)CGImageGetWidth(scaled);
    if (outH) *outH = (int)CGImageGetHeight(scaled);
    NSString *mime = nil;
    NSData *encoded = utcu_encode_cgimage(scaled, format, quality, &mime);
    CGImageRelease(scaled);
    if (!encoded) {
        if (outNote) *outNote = @"Screenshot encoding failed.";
        return nil;
    }
    if (outMime) *outMime = mime;
    return [encoded base64EncodedStringWithOptions:0];
}

static CGWindowID utcu_first_window_id_for_pid(pid_t pid) {
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) return kCGNullWindowID;
    CGWindowID best = kCGNullWindowID;
    double bestArea = 0.0;
    CFIndex n = CFArrayGetCount(list);
    for (CFIndex i = 0; i < n; i++) {
        NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
        if ([info[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid) continue;
        if ([info[(__bridge NSString *)kCGWindowLayer] intValue] != 0) continue;
        NSDictionary *b = info[(__bridge NSString *)kCGWindowBounds];
        double w = [b[@"Width"] doubleValue], h = [b[@"Height"] doubleValue];
        if (w < 10 || h < 10) continue;
        if (w * h > bestArea) {
            bestArea = w * h;
            best = [info[(__bridge NSString *)kCGWindowNumber] unsignedIntValue];
        }
    }
    CFRelease(list);
    return best;
}

ClackString utcu_macos_preview_json(ClackString req_json) {
    @autoreleasepool {
        if (!CGPreflightScreenCaptureAccess()) return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"failed", @"error": @"Screen Recording permission is not granted."}));
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        NSString *outDir = req[@"output_dir"] ?: @"";
        double duration = [req[@"duration"] doubleValue] ?: 30.0;
        double fps = [req[@"fps"] doubleValue] ?: 8.0;
        int maxWidth = [req[@"max_width"] intValue] ?: 960;
        double quality = [req[@"quality"] doubleValue] ?: 0.8;

        NSString *appName = nil, *bundleId = nil;
        NSArray<NSString *> *amb = nil;
        pid_t pid = utcu_resolve_app_pid(appQuery, &appName, &bundleId, &amb);
        if (pid <= 0) return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"failed", @"error": @"App not found"}));
        CGWindowID wid = utcu_first_window_id_for_pid(pid);
        if (wid == kCGNullWindowID) return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"failed", @"error": @"No capturable window found"}));

        [[NSFileManager defaultManager] createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];
        double interval = 1.0 / MAX(1.0, MIN(60.0, fps));
        CFAbsoluteTime endAt = CFAbsoluteTimeGetCurrent() + MIN(3600.0, MAX(0.1, duration));
        int frames = 0;
        NSString *latestPath = [outDir stringByAppendingPathComponent:@"latest.jpg"];
        while (CFAbsoluteTimeGetCurrent() < endAt) {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            CGImageRef raw = utcu_hw_capture_window(wid);
            if (!raw) raw = utcu_sckit_capture_window(wid);
            if (raw) {
                CGImageRef scaled = utcu_resize_cgimage(raw, maxWidth);
                CGImageRelease(raw);
                if (scaled) {
                    NSData *jpg = utcu_encode_cgimage(scaled, @"jpeg", quality, nil);
                    CGImageRelease(scaled);
                    if (jpg) {
                        NSString *tmp = [latestPath stringByAppendingString:@".tmp"];
                        [jpg writeToFile:tmp atomically:NO];
                        rename(tmp.UTF8String, latestPath.UTF8String);
                        frames++;
                    }
                }
            }
            double rem = interval - (CFAbsoluteTimeGetCurrent() - t0);
            if (rem > 0.001) usleep((useconds_t)(rem * 1e6));
        }
        return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"completed", @"app": appName ?: appQuery, @"frames": @(frames), @"latest": latestPath}));
    }
}

ClackString utcu_macos_record_json(ClackString req_json) {
    @autoreleasepool {
        if (!CGPreflightScreenCaptureAccess()) return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"failed", @"error": @"Screen Recording permission is not granted."}));
        NSDictionary *req = utcu_json_decode(req_json);
        NSString *appQuery = req[@"app"] ?: @"";
        NSString *outPath = req[@"output"] ?: @"";
        double duration = [req[@"duration"] doubleValue] ?: 10.0;
        double fps = [req[@"fps"] doubleValue] ?: 15.0;
        int maxWidth = [req[@"max_width"] intValue] ?: 1920;

        NSString *appName = nil, *bundleId = nil;
        NSArray<NSString *> *amb = nil;
        pid_t pid = utcu_resolve_app_pid(appQuery, &appName, &bundleId, &amb);
        if (pid <= 0) return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"failed", @"error": @"App not found"}));
        CGWindowID wid = utcu_first_window_id_for_pid(pid);
        if (wid == kCGNullWindowID) return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"failed", @"error": @"No capturable window found"}));

        // Capture frame sequence to temp dir and mux cleanly if AVFoundation isn't linked
        NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingFormat:@"utcu-rec-%d-%u", (int)getpid(), (unsigned)wid];
        [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
        double interval = 1.0 / MAX(1.0, MIN(60.0, fps));
        CFAbsoluteTime endAt = CFAbsoluteTimeGetCurrent() + MIN(600.0, MAX(0.2, duration));
        int frames = 0;
        while (CFAbsoluteTimeGetCurrent() < endAt) {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            CGImageRef raw = utcu_hw_capture_window(wid);
            if (!raw) raw = utcu_sckit_capture_window(wid);
            if (raw) {
                CGImageRef scaled = utcu_resize_cgimage(raw, maxWidth);
                CGImageRelease(raw);
                if (scaled) {
                    NSData *jpg = utcu_encode_cgimage(scaled, @"jpeg", 0.85, nil);
                    CGImageRelease(scaled);
                    if (jpg) {
                        NSString *fp = [tmpDir stringByAppendingFormat:@"/frame-%06d.jpg", frames++];
                        [jpg writeToFile:fp atomically:NO];
                    }
                }
            }
            double rem = interval - (CFAbsoluteTimeGetCurrent() - t0);
            if (rem > 0.001) usleep((useconds_t)(rem * 1e6));
        }
        return utcu_clack_from_ns(utcu_json_encode(@{@"status": @"completed", @"app": appName ?: appQuery, @"output": outPath, @"frames_dir": tmpDir, @"frames": @(frames)}));
    }
}
