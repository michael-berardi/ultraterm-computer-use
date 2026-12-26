#import "utcu_macos.h"
#import <AppKit/AppKit.h>
#import <mach/mach_time.h>
#import <mach-o/dyld.h>
#import <signal.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <unistd.h>
#import <pthread/qos.h>

#if !__has_feature(objc_arc)
#error "Compile utcu_ui.m with -fobjc-arc"
#endif

static BOOL utcu_is_launchservices_app_bundle(void) {
    if (getppid() != 1) return NO;
    NSString *path = [[NSBundle mainBundle] bundlePath];
    return (path && [path hasSuffix:@".app"]) ? YES : NO;
}

ClackString utcu_macos_permissions_json(void) {
    @autoreleasepool {
        BOOL ax = AXIsProcessTrusted() ? YES : NO;
        BOOL sr = CGPreflightScreenCaptureAccess() ? YES : NO;
        NSMutableArray<NSString *> *missing = [NSMutableArray array];
        if (!ax) [missing addObject:@"accessibility"];
        if (!sr) [missing addObject:@"screenRecording"];
        NSString *summary = [NSString stringWithFormat:@"Permissions: accessibility=%@, screenRecording=%@",
                             ax ? @"granted" : @"missing", sr ? @"granted" : @"missing"];
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        return utcu_clack_from_ns(utcu_json_encode(@{
            @"platform": @"macos",
            @"accessibility": @(ax),
            @"accessibilityTrusted": @(ax),
            @"screenRecording": @(sr),
            @"screenCaptureGranted": @(sr),
            @"allGranted": ((ax && sr) ? @YES : @NO),
            @"missing": missing,
            @"missingPermissions": missing,
            @"bundleId": bid,
            @"inLaunchServicesApp": @(utcu_is_launchservices_app_bundle()),
            @"summary": summary
        }));
    }
}

int64_t utcu_macos_post_turn_ended(void) {
    @autoreleasepool {
        [[NSDistributedNotificationCenter defaultCenter]
            postNotificationName:@"com.ultraterm.computer-use.turn-ended"
                          object:nil
                        userInfo:nil
              deliverImmediately:YES];
        return 0;
    }
}

int64_t utcu_macos_peer_uid(int64_t fd) {
    uid_t euid = (uid_t)-1;
    gid_t egid = (gid_t)-1;
    if (getpeereid((int)fd, &euid, &egid) != 0) return -1;
    return (int64_t)euid;
}

int64_t utcu_macos_own_uid(void) {
    return (int64_t)getuid();
}

int64_t utcu_macos_own_pid(void) {
    return (int64_t)getpid();
}

static id g_utcu_qos_activity = nil;
void utcu_macos_boost_agent_qos(void) {
    @autoreleasepool {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        if (!g_utcu_qos_activity) {
            g_utcu_qos_activity = [[NSProcessInfo processInfo]
                beginActivityWithOptions:(NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical)
                                  reason:@"UltraTerm Computer Use low-latency background agent"];
        }
    }
}

int64_t utcu_macos_is_in_app_bundle(void) {
    @autoreleasepool {
        NSString *path = [[NSBundle mainBundle] bundlePath];
        return (path && [path hasSuffix:@".app"]) ? 1 : 0;
    }
}

int64_t utcu_macos_is_launchservices_app(void) {
    @autoreleasepool {
        return utcu_is_launchservices_app_bundle() ? 1 : 0;
    }
}

int64_t utcu_macos_is_tty(void) {
    return (isatty(STDIN_FILENO) || isatty(STDOUT_FILENO)) ? 1 : 0;
}

ClackString utcu_macos_bundle_path(void) {
    @autoreleasepool {
        NSString *path = [[NSBundle mainBundle] bundlePath] ?: @"";
        return utcu_clack_from_ns(path);
    }
}

ClackString utcu_macos_exe_stamp(ClackString path) {
    @autoreleasepool {
        char buf[4096];
        const char *target = NULL;
        NSString *pathStr = nil;
        if (path.data && path.len > 0) {
            pathStr = [[NSString alloc] initWithBytes:path.data length:path.len encoding:NSUTF8StringEncoding];
            target = pathStr.UTF8String;
        } else {
            uint32_t sz = sizeof(buf);
            if (_NSGetExecutablePath(buf, &sz) == 0) {
                target = buf;
            }
        }
        if (!target) return utcu_clack_from_ns(@"");
        struct stat st;
        if (stat(target, &st) != 0) return utcu_clack_from_ns(@"");
        NSString *stamp = [NSString stringWithFormat:@"%llu:%ld:%lld",
                           (unsigned long long)st.st_ino,
                           (long)st.st_mtimespec.tv_sec,
                           (long long)st.st_size];
        return utcu_clack_from_ns(stamp);
    }
}

int64_t utcu_macos_retire_pid(int64_t pid) {
    if (pid <= 1 || pid == (int64_t)getpid()) return 0;
    if (kill((pid_t)pid, SIGTERM) != 0) return 0;
    for (int i = 0; i < 30; i++) {
        if (kill((pid_t)pid, 0) != 0) return 1;
        usleep(20000);
    }
    return (kill((pid_t)pid, 0) != 0) ? 1 : 0;
}

int64_t utcu_macos_monotonic_ms(void) {
    static mach_timebase_info_data_t tb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&tb); });
    uint64_t ns = (mach_absolute_time() * tb.numer) / tb.denom;
    return (int64_t)(ns / 1000000ULL);
}

int64_t utcu_macos_launch_agent_bundle(ClackString app_path, ClackString socket_path) {
    @autoreleasepool {
        NSString *appStr = [[NSString alloc] initWithBytes:app_path.data length:app_path.len encoding:NSUTF8StringEncoding];
        NSString *sockStr = [[NSString alloc] initWithBytes:socket_path.data length:socket_path.len encoding:NSUTF8StringEncoding];
        if (!appStr || !sockStr) return -1;
        NSURL *url = [NSURL fileURLWithPath:appStr];
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
        cfg.activates = NO;
        cfg.hides = YES;
        cfg.createsNewApplicationInstance = YES;
        cfg.arguments = @[@"__ultraterm-computer-use-app-agent", sockStr];

        __block int64_t rc = 0;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:url configuration:cfg completionHandler:^(NSRunningApplication *app, NSError *err) {
            if (err || !app) rc = -1;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)));
        return rc;
    }
}

// =========================================================================
// Native Dark Obsidian + Red-Phosphor Onboarding Window
// Only presented when a permission is genuinely missing inside the signed .app.
// =========================================================================
@interface UTCUOnboardingController : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) NSTextField *axBadge;
@property (nonatomic, strong) NSTextField *srBadge;
@property (nonatomic, strong) NSButton *axBtn;
@property (nonatomic, strong) NSButton *srBtn;
@property (nonatomic, strong) NSTimer *pollTimer;
@end

@implementation UTCUOnboardingController

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    NSImage *icon = [[NSBundle mainBundle] imageForResource:@"UltraTermComputerUse"];
    if (icon) {
        [NSApp setApplicationIconImage:icon];
    }

    NSRect frame = NSMakeRect(0, 0, 480, 268);
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    w.title = @"UltraTerm Computer Use";
    w.titlebarAppearsTransparent = YES;
    w.titleVisibility = NSWindowTitleHidden;
    w.backgroundColor = [NSColor colorWithSRGBRed:0.043 green:0.039 blue:0.047 alpha:1.0];
    w.delegate = self;
    [w center];

    NSView *root = w.contentView;
    root.wantsLayer = YES;

    if (icon) {
        NSImageView *iv = [[NSImageView alloc] initWithFrame:NSMakeRect(28, 198, 42, 42)];
        iv.image = icon;
        iv.imageScaling = NSImageScaleProportionallyUpOrDown;
        [root addSubview:iv];
    }

    NSTextField *title = [NSTextField labelWithString:@"UltraTerm Computer Use"];
    title.frame = NSMakeRect(icon ? 82 : 28, 214, 370, 26);
    title.font = [NSFont systemFontOfSize:20 weight:NSFontWeightBold];
    title.textColor = [NSColor colorWithSRGBRed:0.96 green:0.95 blue:0.96 alpha:1.0];
    [root addSubview:title];

    NSTextField *sub = [NSTextField labelWithString:@"Grant missing macOS permissions for background automation."];
    sub.frame = NSMakeRect(icon ? 82 : 28, 194, 370, 18);
    sub.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
    sub.textColor = [NSColor colorWithSRGBRed:0.65 green:0.63 blue:0.67 alpha:1.0];
    [root addSubview:sub];

    NSButton *ab = nil;
    NSButton *sb = nil;
    self.axBadge = [self addRowTo:root y:122 title:@"Accessibility" action:@selector(openAccessibility) outButton:&ab];
    self.srBadge = [self addRowTo:root y:66 title:@"Screen Recording" action:@selector(openScreenRecording) outButton:&sb];
    self.axBtn = ab;
    self.srBtn = sb;

    NSTextField *foot = [NSTextField labelWithString:@"Background by default — zero focus stealing, zero cursor hijacking."];
    foot.frame = NSMakeRect(28, 22, 424, 16);
    foot.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    foot.textColor = [NSColor colorWithSRGBRed:0.50 green:0.48 blue:0.52 alpha:1.0];
    [root addSubview:foot];

    self.window = w;
    [self refreshPermissions];
    [w makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.8 target:self selector:@selector(refreshPermissions) userInfo:nil repeats:YES];
}

- (NSTextField *)addRowTo:(NSView *)root y:(CGFloat)y title:(NSString *)title action:(SEL)sel outButton:(NSButton **)outBtn {
    NSView *card = [[NSView alloc] initWithFrame:NSMakeRect(28, y, 424, 44)];
    card.wantsLayer = YES;
    card.layer.cornerRadius = 10;
    card.layer.backgroundColor = [NSColor colorWithSRGBRed:0.086 green:0.078 blue:0.094 alpha:1.0].CGColor;
    card.layer.borderColor = [NSColor colorWithSRGBRed:1.0 green:0.157 blue:0.102 alpha:0.25].CGColor;
    card.layer.borderWidth = 1.0;

    NSTextField *lbl = [NSTextField labelWithString:title];
    lbl.frame = NSMakeRect(14, 12, 160, 20);
    lbl.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    lbl.textColor = [NSColor colorWithSRGBRed:0.94 green:0.93 blue:0.95 alpha:1.0];
    [card addSubview:lbl];

    NSTextField *badge = [NSTextField labelWithString:@"Checking..."];
    badge.frame = NSMakeRect(180, 12, 110, 20);
    badge.alignment = NSTextAlignmentRight;
    badge.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightMedium];
    [card addSubview:badge];

    NSButton *btn = [NSButton buttonWithTitle:@"Open Settings" target:self action:sel];
    btn.frame = NSMakeRect(302, 8, 110, 28);
    btn.bezelStyle = NSBezelStyleRounded;
    [card addSubview:btn];
    if (outBtn) *outBtn = btn;

    [root addSubview:card];
    return badge;
}

- (void)refreshPermissions {
    BOOL ax = AXIsProcessTrusted() ? YES : NO;
    BOOL sr = CGPreflightScreenCaptureAccess() ? YES : NO;
    NSColor *okCol = [NSColor colorWithSRGBRed:0.30 green:0.88 blue:0.55 alpha:1.0];
    NSColor *redCol = [NSColor colorWithSRGBRed:1.0 green:0.22 blue:0.15 alpha:1.0];
    self.axBadge.stringValue = ax ? @"GRANTED" : @"REQUIRED";
    self.axBadge.textColor = ax ? okCol : redCol;
    self.axBtn.enabled = !ax;
    self.axBtn.title = ax ? @"Enabled" : @"Open Settings";

    self.srBadge.stringValue = sr ? @"GRANTED" : @"REQUIRED";
    self.srBadge.textColor = sr ? okCol : redCol;
    self.srBtn.enabled = !sr;
    self.srBtn.title = sr ? @"Enabled" : @"Open Settings";

    const char *forceShow = getenv("ULTRATERM_COMPUTER_USE_SHOW_ONBOARDING");
    BOOL forced = (forceShow && strcmp(forceShow, "1") == 0);
    if (ax && sr && !forced) {
        [self.pollTimer invalidate];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [NSApp terminate:nil];
        });
    }
}

- (void)openAccessibility {
    if (!AXIsProcessTrusted()) {
        NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
    }
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

- (void)openScreenRecording {
    if (!CGPreflightScreenCaptureAccess()) {
        CGRequestScreenCaptureAccess();
    }
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
}

- (void)windowWillClose:(NSNotification *)note {
    (void)note;
    [self.pollTimer invalidate];
    [NSApp terminate:nil];
}
@end

int64_t utcu_macos_launch_onboarding(void) {
    @autoreleasepool {
        const char *forceShow = getenv("ULTRATERM_COMPUTER_USE_SHOW_ONBOARDING");
        BOOL forced = (forceShow && strcmp(forceShow, "1") == 0);
        if (!forced && AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()) {
            return 0;
        }
        [NSApplication sharedApplication];
        UTCUOnboardingController *ctrl = [[UTCUOnboardingController alloc] init];
        [NSApp setDelegate:ctrl];
        [NSApp run];
        return 0;
    }
}
