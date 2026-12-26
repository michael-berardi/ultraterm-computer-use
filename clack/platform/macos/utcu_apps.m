#import "utcu_macos.h"
#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#import <mach/mach_time.h>
#include <sys/stat.h>

#if !__has_feature(objc_arc)
#error "Compile utcu_apps.m with -fobjc-arc"
#endif

// Cached Spotlight recent-app metadata: bundleId -> {name, bundleId, lastUsed, uses}
static NSDictionary<NSString *, NSDictionary *> *g_spotlight_cache = nil;
static CFAbsoluteTime g_spotlight_ts = 0.0;
static BOOL g_spotlight_refreshing = NO;
static dispatch_queue_t g_spotlight_queue = nil;

static NSDateFormatter *utcu_date_fmt(void) {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        fmt.dateFormat = @"yyyy-MM-dd";
    });
    return fmt;
}

static NSString *utcu_spotlight_disk_cache_path(void) {
    NSString *tmp = NSTemporaryDirectory() ?: @"/tmp";
    return [tmp stringByAppendingFormat:@"utcu-apps-cache-%u.json", (unsigned)getuid()];
}

static NSDictionary<NSString *, NSDictionary *> *utcu_query_spotlight_sync(void) {
    NSMutableDictionary<NSString *, NSDictionary *> *map = [NSMutableDictionary dictionaryWithCapacity:128];
    CFStringRef queryStr = CFSTR("kMDItemContentType == \"com.apple.application-bundle\" && kMDItemFSName == \"*.app\"");
    MDQueryRef q = MDQueryCreate(kCFAllocatorDefault, queryStr, NULL, NULL);
    if (!q) return map;

    MDQuerySetSearchScope(q, (__bridge CFArrayRef)@[@"/Applications", @"/System/Applications", @"/System/Library/CoreServices", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]], 0);
    BOOL ok = MDQueryExecute(q, kMDQuerySynchronous);
    if (ok) {
        NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-(14.0 * 86400.0)];
        NSDateFormatter *fmt = utcu_date_fmt();
        CFIndex count = MDQueryGetResultCount(q);
        for (CFIndex i = 0; i < count; i++) {
            MDItemRef item = (MDItemRef)MDQueryGetResultAtIndex(q, i);
            if (!item) continue;
            NSString *bid = (__bridge_transfer NSString *)MDItemCopyAttribute(item, kMDItemCFBundleIdentifier);
            if (!bid || bid.length == 0) continue;
            NSDate *lastUsed = (__bridge_transfer NSDate *)MDItemCopyAttribute(item, kMDItemLastUsedDate);
            if (!lastUsed) {
                lastUsed = (__bridge_transfer NSDate *)MDItemCopyAttribute(item, CFSTR("kMDItemLastUsedDate_Ranking"));
            }
            NSNumber *uses = (__bridge_transfer NSNumber *)MDItemCopyAttribute(item, CFSTR("kMDItemUseCount"));
            NSString *displayName = (__bridge_transfer NSString *)MDItemCopyAttribute(item, kMDItemDisplayName);
            if (!displayName || displayName.length == 0) {
                NSString *fsName = (__bridge_transfer NSString *)MDItemCopyAttribute(item, kMDItemFSName);
                displayName = [fsName hasSuffix:@".app"] ? [fsName substringToIndex:fsName.length - 4] : (fsName ?: bid);
            } else if ([displayName hasSuffix:@".app"]) {
                displayName = [displayName substringToIndex:displayName.length - 4];
            }
            BOOL recent = (lastUsed && [lastUsed compare:cutoff] != NSOrderedAscending);
            NSMutableDictionary *rec = [NSMutableDictionary dictionaryWithCapacity:5];
            rec[@"name"] = displayName;
            rec[@"bundleId"] = bid;
            if (lastUsed) {
                rec[@"lastUsed"] = [fmt stringFromDate:lastUsed];
                rec[@"lastUsedEpoch"] = @([lastUsed timeIntervalSince1970]);
            }
            if (uses && uses.integerValue > 0) {
                rec[@"uses"] = uses;
            }
            rec[@"recent"] = @(recent);
            NSDictionary *existing = map[bid];
            if (!existing || ([rec[@"lastUsedEpoch"] doubleValue] > [existing[@"lastUsedEpoch"] doubleValue])) {
                map[bid] = rec;
            }
        }
    }
    CFRelease(q);

    // Save compact cache to owner-only temp file so cold CLI runs stay instant
    @try {
        NSDictionary *disk = @{@"ts": @(CFAbsoluteTimeGetCurrent()), @"apps": map};
        NSData *data = [NSJSONSerialization dataWithJSONObject:disk options:0 error:nil];
        if (data) {
            NSString *path = utcu_spotlight_disk_cache_path();
            NSString *tmp = [path stringByAppendingFormat:@".%d.tmp", (int)getpid()];
            [data writeToFile:tmp atomically:NO];
            chmod(tmp.UTF8String, 0600);
            rename(tmp.UTF8String, path.UTF8String);
        }
    } @catch (__unused NSException *ex) {}
    return map;
}

static NSDictionary<NSString *, NSDictionary *> *utcu_get_spotlight_map(BOOL allowSyncFallback) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_spotlight_queue = dispatch_queue_create("utcu.spotlight", DISPATCH_QUEUE_SERIAL);
    });

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    @synchronized(g_spotlight_queue) {
        if (g_spotlight_cache && (now - g_spotlight_ts) < 30.0) {
            return g_spotlight_cache;
        }
        // Try fast on-disk cache (valid 20s) before hitting Spotlight!
        if (!g_spotlight_cache) {
            NSData *data = [NSData dataWithContentsOfFile:utcu_spotlight_disk_cache_path()];
            if (data) {
                NSDictionary *disk = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([disk isKindOfClass:[NSDictionary class]]) {
                    double ts = [disk[@"ts"] doubleValue];
                    NSDictionary *apps = disk[@"apps"];
                    if ([apps isKindOfClass:[NSDictionary class]] && (now - ts) < 20.0) {
                        g_spotlight_cache = apps;
                        g_spotlight_ts = ts;
                        return g_spotlight_cache;
                    }
                }
            }
        }
        // Trigger async refresh if we already have stale data
        if (g_spotlight_cache) {
            if (!g_spotlight_refreshing) {
                g_spotlight_refreshing = YES;
                dispatch_async(g_spotlight_queue, ^{
                    @autoreleasepool {
                        NSDictionary *fresh = utcu_query_spotlight_sync();
                        @synchronized(g_spotlight_queue) {
                            g_spotlight_cache = fresh;
                            g_spotlight_ts = CFAbsoluteTimeGetCurrent();
                            g_spotlight_refreshing = NO;
                        }
                    }
                });
            }
            return g_spotlight_cache;
        }
    }

    if (!allowSyncFallback) {
        return @{};
    }

    NSDictionary *fresh = utcu_query_spotlight_sync();
    @synchronized(g_spotlight_queue) {
        g_spotlight_cache = fresh;
        g_spotlight_ts = CFAbsoluteTimeGetCurrent();
    }
    return fresh;
}

void utcu_macos_warm_caches(void) {
    utcu_skylight();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @autoreleasepool {
                utcu_get_spotlight_map(YES);
            }
        });
    });
}

pid_t utcu_resolve_app_pid(NSString *query, NSString **outName, NSString **outBundleId, NSArray<NSString *> **outAmbiguous) {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return -1;

    // 1. pid:<N> or numeric PID
    NSString *lower = trimmed.lowercaseString;
    if ([lower hasPrefix:@"pid:"]) {
        NSString *rest = [trimmed substringFromIndex:4];
        pid_t p = (pid_t)[rest intValue];
        if (p > 0 && [[NSString stringWithFormat:@"%d", (int)p] isEqualToString:rest]) {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:p];
            if (app && !app.terminated) {
                if (outName) *outName = app.localizedName ?: rest;
                if (outBundleId) *outBundleId = app.bundleIdentifier ?: @"";
                return p;
            }
            return -1;
        }
    }
    {
        pid_t p = (pid_t)[trimmed intValue];
        if (p > 0 && [[NSString stringWithFormat:@"%d", (int)p] isEqualToString:trimmed]) {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:p];
            if (app && !app.terminated) {
                if (outName) *outName = app.localizedName ?: trimmed;
                if (outBundleId) *outBundleId = app.bundleIdentifier ?: @"";
                return p;
            }
            return -1;
        }
    }

    NSArray<NSRunningApplication *> *running = [[NSWorkspace sharedWorkspace] runningApplications];

    // 2. Bundle identifier (contains '.')
    if ([trimmed containsString:@"."]) {
        NSMutableArray<NSRunningApplication *> *matches = [NSMutableArray array];
        for (NSRunningApplication *app in running) {
            if (app.terminated) continue;
            if (app.bundleIdentifier && [app.bundleIdentifier caseInsensitiveCompare:trimmed] == NSOrderedSame) {
                [matches addObject:app];
            }
        }
        if (matches.count == 1) {
            NSRunningApplication *a = matches[0];
            if (outName) *outName = a.localizedName ?: trimmed;
            if (outBundleId) *outBundleId = a.bundleIdentifier ?: trimmed;
            return a.processIdentifier;
        }
        if (matches.count > 1) {
            // Prefer regular activation policy or active
            for (NSRunningApplication *a in matches) {
                if (a.activationPolicy == NSApplicationActivationPolicyRegular) {
                    if (outName) *outName = a.localizedName ?: trimmed;
                    if (outBundleId) *outBundleId = a.bundleIdentifier ?: trimmed;
                    return a.processIdentifier;
                }
            }
            NSRunningApplication *a = matches[0];
            if (outName) *outName = a.localizedName ?: trimmed;
            if (outBundleId) *outBundleId = a.bundleIdentifier ?: trimmed;
            return a.processIdentifier;
        }
    }

    // 3. Exact name match (case-insensitive)
    NSMutableArray<NSRunningApplication *> *exact = [NSMutableArray array];
    NSMutableArray<NSRunningApplication *> *partial = [NSMutableArray array];
    for (NSRunningApplication *app in running) {
        if (app.terminated) continue;
        if (app.activationPolicy == NSApplicationActivationPolicyProhibited) continue;
        NSString *name = app.localizedName ?: @"";
        if (name.length == 0) continue;
        if ([name caseInsensitiveCompare:trimmed] == NSOrderedSame) {
            [exact addObject:app];
        } else if ([name rangeOfString:trimmed options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [partial addObject:app];
        }
    }

    NSArray<NSRunningApplication *> *chosen = exact.count > 0 ? exact : partial;
    if (chosen.count == 1) {
        NSRunningApplication *a = chosen[0];
        if (outName) *outName = a.localizedName ?: trimmed;
        if (outBundleId) *outBundleId = a.bundleIdentifier ?: @"";
        return a.processIdentifier;
    }
    if (chosen.count > 1) {
        // Filter to regular policy apps first
        NSMutableArray<NSRunningApplication *> *reg = [NSMutableArray array];
        for (NSRunningApplication *a in chosen) {
            if (a.activationPolicy == NSApplicationActivationPolicyRegular) [reg addObject:a];
        }
        if (reg.count == 1) {
            NSRunningApplication *a = reg[0];
            if (outName) *outName = a.localizedName ?: trimmed;
            if (outBundleId) *outBundleId = a.bundleIdentifier ?: @"";
            return a.processIdentifier;
        }
        NSArray<NSRunningApplication *> *amb = reg.count > 1 ? reg : chosen;
        NSMutableArray<NSString *> *cands = [NSMutableArray arrayWithCapacity:amb.count];
        for (NSRunningApplication *a in amb) {
            [cands addObject:[NSString stringWithFormat:@"%@ (%@, pid:%d)", a.localizedName ?: @"", a.bundleIdentifier ?: @"", (int)a.processIdentifier]];
        }
        if (outAmbiguous) *outAmbiguous = cands;
        return -2;
    }

    return -1;
}

ClackString utcu_macos_list_apps_json(int64_t running_only) {
    @autoreleasepool {
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSArray<NSRunningApplication *> *running = [ws runningApplications];
        NSRunningApplication *front = [ws frontmostApplication];
        pid_t frontPid = front ? front.processIdentifier : -1;

        NSDictionary<NSString *, NSDictionary *> *spot = running_only ? @{} : utcu_get_spotlight_map(YES);

        NSMutableArray<NSMutableDictionary *> *runningList = [NSMutableArray arrayWithCapacity:32];
        NSMutableSet<NSString *> *seenBundleIds = [NSMutableSet setWithCapacity:64];

        for (NSRunningApplication *app in running) {
            if (app.terminated) continue;
            if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
            NSString *name = app.localizedName;
            NSString *bid = app.bundleIdentifier;
            if (!name || name.length == 0 || !bid || bid.length == 0) continue;
            if ([seenBundleIds containsObject:bid]) continue;
            [seenBundleIds addObject:bid];

            BOOL isFront = (app.processIdentifier == frontPid);
            NSDictionary *meta = spot[bid];
            NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithCapacity:8];
            entry[@"name"] = name;
            entry[@"bundleId"] = bid;
            entry[@"pid"] = @(app.processIdentifier);
            entry[@"running"] = @YES;
            entry[@"frontmost"] = @(isFront);
            if (meta[@"lastUsed"]) entry[@"lastUsed"] = meta[@"lastUsed"];
            if (meta[@"lastUsedEpoch"]) entry[@"lastUsedEpoch"] = meta[@"lastUsedEpoch"];
            if (meta[@"uses"]) entry[@"uses"] = meta[@"uses"];
            [runningList addObject:entry];
        }

        // Sort running: frontmost first, then lastUsedEpoch desc, then uses desc, then name asc
        [runningList sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            BOOL fa = [a[@"frontmost"] boolValue], fb = [b[@"frontmost"] boolValue];
            if (fa != fb) return fa ? NSOrderedAscending : NSOrderedDescending;
            double ta = [a[@"lastUsedEpoch"] doubleValue], tb = [b[@"lastUsedEpoch"] doubleValue];
            if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
            NSInteger ua = [a[@"uses"] integerValue], ub = [b[@"uses"] integerValue];
            if (ua != ub) return ua > ub ? NSOrderedAscending : NSOrderedDescending;
            return [(NSString *)a[@"name"] localizedCaseInsensitiveCompare:(NSString *)b[@"name"]];
        }];

        NSMutableArray<NSMutableDictionary *> *recentList = [NSMutableArray arrayWithCapacity:16];
        if (!running_only) {
            for (NSString *bid in spot) {
                if ([seenBundleIds containsObject:bid]) continue;
                NSDictionary *meta = spot[bid];
                if (![meta[@"recent"] boolValue]) continue;
                NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithCapacity:6];
                entry[@"name"] = meta[@"name"] ?: bid;
                entry[@"bundleId"] = bid;
                entry[@"running"] = @NO;
                entry[@"frontmost"] = @NO;
                if (meta[@"lastUsed"]) entry[@"lastUsed"] = meta[@"lastUsed"];
                if (meta[@"lastUsedEpoch"]) entry[@"lastUsedEpoch"] = meta[@"lastUsedEpoch"];
                if (meta[@"uses"]) entry[@"uses"] = meta[@"uses"];
                [recentList addObject:entry];
            }
            [recentList sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                double ta = [a[@"lastUsedEpoch"] doubleValue], tb = [b[@"lastUsedEpoch"] doubleValue];
                if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
                NSInteger ua = [a[@"uses"] integerValue], ub = [b[@"uses"] integerValue];
                if (ua != ub) return ua > ub ? NSOrderedAscending : NSOrderedDescending;
                return [(NSString *)a[@"name"] localizedCaseInsensitiveCompare:(NSString *)b[@"name"]];
            }];
            if (recentList.count > 10) {
                [recentList removeObjectsInRange:NSMakeRange(10, recentList.count - 10)];
            }
        }

        NSMutableArray *all = [NSMutableArray arrayWithCapacity:runningList.count + recentList.count];
        [all addObjectsFromArray:runningList];
        [all addObjectsFromArray:recentList];

        // Render text lines identically to canonical format
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:all.count];
        for (NSDictionary *e in all) {
            NSMutableArray<NSString *> *markers = [NSMutableArray arrayWithCapacity:4];
            if ([e[@"frontmost"] boolValue]) [markers addObject:@"frontmost"];
            if ([e[@"running"] boolValue]) [markers addObject:@"running"];
            if (e[@"lastUsed"]) [markers addObject:[NSString stringWithFormat:@"last-used=%@", e[@"lastUsed"]]];
            if (e[@"uses"]) [markers addObject:[NSString stringWithFormat:@"uses=%@", e[@"uses"]]];
            [lines addObject:[NSString stringWithFormat:@"%@ — %@ [%@]", e[@"name"], e[@"bundleId"], [markers componentsJoinedByString:@", "]]];
        }

        NSDictionary *out = @{
            @"ok": @YES,
            @"apps": all,
            @"text": [lines componentsJoinedByString:@"\n"]
        };
        return utcu_clack_from_ns(utcu_json_encode(out));
    }
}
