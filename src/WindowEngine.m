#import "WindowEngine.h"
#import "ScreenManager.h"
#import "WindowLayoutGeometry.h"
#import "WindowAccessibility.h"
#import <stdatomic.h>

@interface CascadeEngine (AccessibilityReadBudget)
+ (NSArray<CascadeWindow *> *)windowsForProcess:(pid_t)pid
                                         appName:(NSString *)appName
                                          zRanks:(NSDictionary<NSNumber *, NSNumber *> *)pidToZRank
                                       collector:(CascadeAccessibilityCollector *)collector
                                        deadline:(CFTimeInterval)readDeadline;
@end

@implementation CascadeWindow
- (void)dealloc {
    if (_axRef) CFRelease(_axRef);
}

- (BOOL)matchesWindow:(CascadeWindow *)other {
    if (!other) return NO;
    if (self.axRef && other.axRef && CFEqual(self.axRef, other.axRef)) return YES;
    if (self.pid == other.pid && self.pid != 0) {
        if (self.title.length > 0 && other.title.length > 0) return [self.title isEqualToString:other.title];
        if ([self.appName isEqualToString:other.appName]) return YES;
    }
    if (self.appName.length > 0 && [self.appName isEqualToString:other.appName]) {
        return (self.title.length > 0 && other.title.length > 0) ? [self.title isEqualToString:other.title] : YES;
    }
    return NO;
}
@end

@implementation CascadeWindowOwner
@end

@interface CascadeAppGroup : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, strong) NSMutableArray<CascadeWindow *> *windows;
@property (nonatomic, assign) NSInteger minZRank;
@property (nonatomic, assign) CGFloat minOriginX;
@property (nonatomic, assign) NSInteger preferredRank;
@property (nonatomic, assign) NSUInteger firstAppearanceIndex;
@end

@implementation CascadeAppGroup
- (instancetype)initWithAppName:(NSString *)name firstIndex:(NSUInteger)idx {
    self = [super init];
    if (self) {
        _appName = name ?: @"";
        _windows = [NSMutableArray array];
        _minZRank = NSIntegerMax;
        _minOriginX = CGFLOAT_MAX;
        _preferredRank = 999999;
        _firstAppearanceIndex = idx;
    }
    return self;
}
@end

@implementation CascadeEngine

+ (CGRect)usableScreenFrameWithTopInset:(CGFloat *)outTopInset {
    CascadeScreen *primary = [ScreenManager primaryScreen];
    if (primary) {
        if (outTopInset) *outTopInset = primary.quartzVisibleFrame.origin.y;
        return primary.quartzVisibleFrame;
    }
    NSScreen *screen = [NSScreen mainScreen];
    NSRect sf = [screen frame], vf = [screen visibleFrame];
    CGFloat topInset = sf.size.height - (vf.origin.y + vf.size.height);
    if (outTopInset) *outTopInset = topInset;
    return CGRectMake(vf.origin.x, topInset, vf.size.width, vf.size.height);
}

+ (NSDictionary<NSString *, id> *)accessibilityDiagnostics {
    BOOL apiTrusted = AXIsProcessTrusted(), functional = YES;
    NSInteger errorCode = 0;
    AXUIElementRef sysWide = AXUIElementCreateSystemWide();
    if (sysWide) {
        CFTypeRef focusedApp = NULL;
        AXError err = AXUIElementCopyAttributeValue(sysWide, kAXFocusedApplicationAttribute, &focusedApp);
        CFRelease(sysWide);
        if (focusedApp) CFRelease(focusedApp);
        errorCode = (NSInteger)err;
        if (err == kAXErrorAPIDisabled) functional = NO;
    } else { functional = NO; }
    NSString *parentApp = [[NSWorkspace sharedWorkspace] frontmostApplication].localizedName ?: @"Unknown";
    return @{ @"apiTrusted": @(apiTrusted), @"functional": @(functional),
              @"errorCode": @(errorCode), @"trusted": @(apiTrusted && functional), @"hostApp": parentApp };
}

+ (BOOL)isAccessibilityTrustedWithPrompt:(BOOL)prompt {
    if (prompt) {
        NSDictionary *options = @{(__bridge id)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    }
    return [[self accessibilityDiagnostics][@"trusted"] boolValue];
}

+ (void)openAccessibilitySettings {
    NSArray *urls = @[@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                      @"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"];
    for (NSString *str in urls) {
        if ([[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:str]]) return;
    }
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:@"/System/Applications/System Settings.app"]];
}

static BOOL listMatchesApp(NSArray<NSString *> *list, NSString *appName) {
    if (!list || list.count == 0 || appName.length == 0) return NO;
    for (NSString *item in list) {
        NSString *trimmed = [item stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0) continue;
        if ([appName localizedCaseInsensitiveCompare:trimmed] == NSOrderedSame ||
            [appName localizedCaseInsensitiveContainsString:trimmed]) return YES;
    }
    return NO;
}

static NSArray<CascadeWindowOwner *> *windowOwnersFromCGWindows(NSArray *cgWindows) {
    NSMutableArray<CascadeWindowOwner *> *owners = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seenPIDs = [NSMutableSet set];
    for (NSDictionary *info in cgWindows) {
        if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
        NSNumber *pidNumber = info[(id)kCGWindowOwnerPID];
        if (!pidNumber || [seenPIDs containsObject:pidNumber]) continue;
        [seenPIDs addObject:pidNumber];

        pid_t pid = pidNumber.intValue;
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        id ownerName = info[(id)kCGWindowOwnerName];

        CascadeWindowOwner *owner = [[CascadeWindowOwner alloc] init];
        owner.pid = pid;
        owner.name = app.localizedName ?: ([ownerName isKindOfClass:[NSString class]] ? ownerName : @"");
        owner.bundleIdentifier = app.bundleIdentifier;
        owner.bundlePath = app.bundleURL.path;
        owner.activationPolicy = app ? app.activationPolicy : NSApplicationActivationPolicyProhibited;
        [owners addObject:owner];
    }
    return owners;
}

+ (NSArray<CascadeWindowOwner *> *)onScreenWindowOwners {
    CFArrayRef windowList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!windowList) return @[];
    return windowOwnersFromCGWindows((NSArray *)CFBridgingRelease(windowList));
}

+ (pid_t)resolveProcessIdentifierForApplicationName:(NSString *)appName
                                   bundleIdentifier:(NSString *)bundleIdentifier
                                         bundlePath:(NSString *)bundlePath
                                       announcedPID:(pid_t)announcedPID
                                amongWindowOwners:(NSArray<CascadeWindowOwner *> *)windowOwners {
    if (announcedPID > 0) return announcedPID;

    BOOL hasAppBundle = bundleIdentifier.length > 0;
    BOOL hasAppPath = bundlePath.length > 0;
    for (CascadeWindowOwner *owner in windowOwners) {
        if (owner.activationPolicy != NSApplicationActivationPolicyRegular) continue;

        BOOL hasOwnerBundle = owner.bundleIdentifier.length > 0;
        BOOL hasOwnerPath = owner.bundlePath.length > 0;
        if (hasAppBundle && hasOwnerBundle) {
            if (![bundleIdentifier isEqualToString:owner.bundleIdentifier]) continue;
            if (hasAppPath && hasOwnerPath && ![bundlePath isEqualToString:owner.bundlePath]) continue;
            return owner.pid;
        }
        if (hasAppPath && hasOwnerPath) {
            if ([bundlePath isEqualToString:owner.bundlePath]) return owner.pid;
            continue;
        }
        if (appName.length > 0 && owner.name.length > 0 &&
            [appName localizedCaseInsensitiveCompare:owner.name] == NSOrderedSame) {
            return owner.pid;
        }
    }
    return 0;
}

+ (NSArray<CascadeWindow *> *)collectStandardWindowsWithOnly:(NSArray<NSString *> *)onlyApps
                                                      exclude:(NSArray<NSString *> *)excludeApps {
    return [self collectStandardWindowsWithOnly:onlyApps exclude:excludeApps skipOwnProcess:NO];
}

+ (NSArray<CascadeWindow *> *)collectStandardWindowsWithOnly:(NSArray<NSString *> *)onlyApps
                                                      exclude:(NSArray<NSString *> *)excludeApps
                                              skipOwnProcess:(BOOL)skipOwnProcess {
    CFArrayRef windowList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!windowList) return @[];

    NSArray *cgWindows = (NSArray *)CFBridgingRelease(windowList);
    NSMutableDictionary<NSNumber *, NSNumber *> *pidToZRank = [NSMutableDictionary dictionary];
    int zRank = 1;
    for (NSDictionary *info in cgWindows) {
        NSNumber *layer = info[(id)kCGWindowLayer];
        if ([layer intValue] != 0) continue;
        NSNumber *pid = info[(id)kCGWindowOwnerPID];
        if (!pidToZRank[pid]) pidToZRank[pid] = @(zRank++);
    }
    NSArray<CascadeWindowOwner *> *windowOwners = windowOwnersFromCGWindows(cgWindows);

    NSMutableArray<NSRunningApplication *> *apps = [NSMutableArray array];
    NSMutableArray<NSNumber *> *resolvedPIDs = [NSMutableArray array];
    NSMutableSet<NSNumber *> *scheduledPIDs = [NSMutableSet set];
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
        NSString *appName = app.localizedName ?: @"";
        if (onlyApps && !listMatchesApp(onlyApps, appName)) continue;
        if (excludeApps && listMatchesApp(excludeApps, appName)) continue;
        pid_t pid = app.processIdentifier;
        if (pid <= 0) {
            pid = [self resolveProcessIdentifierForApplicationName:appName
                                                 bundleIdentifier:app.bundleIdentifier
                                                       bundlePath:app.bundleURL.path
                                                     announcedPID:pid
                                              amongWindowOwners:windowOwners];
        }
        if (pid <= 0) continue;
        NSNumber *pidNumber = @(pid);
        if ([scheduledPIDs containsObject:pidNumber]) continue;
        [scheduledPIDs addObject:pidNumber];
        [apps addObject:app];
        [resolvedPIDs addObject:pidNumber];
    }
    if (apps.count == 0) return @[];

    // Each app is a separate process, so its accessibility handshake and attribute
    // traffic can proceed independently. Fanning out per app collapses the serial
    // ~25 ms per-process handshake into one round; fanning out per window does not
    // help, because an app serialises its own accessibility requests.
    CascadeAccessibilityCollector *collector =
        [[CascadeAccessibilityCollector alloc] initWithSlotCount:apps.count];
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    pid_t ownPid = getpid();
    dispatch_time_t joinDeadline = dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(CascadeAccessibilityCollectorJoinTimeout * (CFTimeInterval)NSEC_PER_SEC));

    for (NSUInteger i = 0; i < apps.count; i++) {
        NSRunningApplication *app = apps[i];
        pid_t pid = resolvedPIDs[i].intValue;
        if (pid == ownPid) {
            if (skipOwnProcess) continue;
            // Accessibility reads on our own windows run inline through AppKit, which
            // is main-thread only, so they must not be dispatched to a worker queue.
            NSArray<CascadeWindow *> *found = [self windowsForProcess:pid
                                                               appName:app.localizedName ?: @""
                                                                zRanks:pidToZRank];
            [collector publishWindows:found inSlot:i];
            continue;
        }
        dispatch_group_async(group, queue, ^{
            CFTimeInterval readDeadline =
                CFAbsoluteTimeGetCurrent() + CascadeAccessibilityApplicationReadBudget;
            NSArray<CascadeWindow *> *found =
                [CascadeEngine windowsForProcess:pid
                                          appName:app.localizedName ?: @""
                                           zRanks:pidToZRank
                                        collector:collector
                                         deadline:readDeadline];
            [collector publishWindows:found inSlot:i];
        });
    }
    BOOL timedOut = dispatch_group_wait(group, joinDeadline) != 0;
    return timedOut ? [collector abandonAndSnapshot] : [collector finish];
}

// Bounds how long a single wedged application can stall a cascade. The timeout is a
// process-wide setting, so it must be installed on the system-wide element: a value set
// on an application element covers calls on that element only, not on its windows.
+ (void)configureAccessibilityTimeout {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        AXUIElementRef systemWide = AXUIElementCreateSystemWide();
        if (systemWide) {
            AXUIElementSetMessagingTimeout(systemWide, 1.0f);
            CFRelease(systemWide);
        }
    });
}

// The first accessibility call into a process pays a ~25 ms handshake; every later call
// costs well under a millisecond. Paying it ahead of the shortcut turns the first cascade
// after launch from ~160 ms into single-digit milliseconds. Never warms our own process: accessibility reads
// on our own windows run inline through AppKit, which is main-thread only.
+ (void)prewarmAccessibilityConnections {
    // Runs the real enumeration off the shortcut, skipping our own process. Warming a
    // hand-rolled subset underperformed measurably, so prewarm reuses the exact code path
    // the shortcut takes: the first press then costs a warm enumeration instead of a cold one.
    static atomic_bool running;
    if (atomic_exchange(&running, true)) return; // launching several apps must not stack warm-ups
    [self collectStandardWindowsWithOnly:nil exclude:[self ignoredApps] skipOwnProcess:YES];
    atomic_store(&running, false);
}

+ (NSArray<CascadeWindow *> *)windowsForProcess:(pid_t)pid
                                        appName:(NSString *)appName
                                         zRanks:(NSDictionary<NSNumber *, NSNumber *> *)pidToZRank {
    return [self windowsForProcess:pid appName:appName zRanks:pidToZRank collector:nil deadline:0.0];
}

+ (NSArray<CascadeWindow *> *)windowsForProcess:(pid_t)pid
                                         appName:(NSString *)appName
                                          zRanks:(NSDictionary<NSNumber *, NSNumber *> *)pidToZRank
                                       collector:(CascadeAccessibilityCollector *)collector
                                        deadline:(CFTimeInterval)readDeadline {
    if (collector &&
        ![collector mayStartReadAtTime:CFAbsoluteTimeGetCurrent() deadline:readDeadline]) {
        return @[];
    }

    [self configureAccessibilityTimeout];

    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) return @[];
    if (collector &&
        ![collector mayStartReadAtTime:CFAbsoluteTimeGetCurrent() deadline:readDeadline]) {
        CFRelease(appRef);
        return @[];
    }

    NSMutableArray<CascadeWindow *> *found = [NSMutableArray array];
    CFTypeRef winsRef = NULL;
    if (AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, &winsRef) == kAXErrorSuccess && winsRef) {
        NSArray *appWins = (__bridge_transfer NSArray *)winsRef;
        winsRef = NULL;
        NSArray<NSString *> *attributes = CascadeWindowSnapshotAttributeNames();
        NSUInteger winIdx = 0;
        for (id winObj in appWins) {
            if (collector &&
                ![collector mayStartReadAtTime:CFAbsoluteTimeGetCurrent() deadline:readDeadline]) break;
            AXUIElementRef win = (__bridge AXUIElementRef)winObj;

            CascadeWindowSnapshot *snapshot = nil;
            AXError batchError = CascadeCopyWindowSnapshot(win, attributes, &snapshot);
            if (batchError == kAXErrorInvalidUIElement) continue;
            if (batchError != kAXErrorSuccess) {
                BOOL completed = NO;
                snapshot = CascadeReadWindowSnapshotIndividually(win, attributes, collector,
                                                                 readDeadline, &completed);
                if (!completed) break;
            }
            if (!snapshot) continue;

            BOOL candidate = CascadeWindowSnapshotQualifiesForCascade(snapshot, NO);
            BOOL isMenuHost = candidate && snapshot.title.length == 0 &&
                              CascadeWindowHasOnlyMenuChildren(win, collector, readDeadline);
            if (CascadeWindowSnapshotQualifiesForCascade(snapshot, isMenuHost)) {
                CascadeWindow *cw = [[CascadeWindow alloc] init];
                cw.appName = appName;
                cw.title = snapshot.title;
                cw.pid = pid;
                cw.axRef = (AXUIElementRef)CFRetain(win);
                cw.currentFrame = CGRectMake(snapshot.position.x, snapshot.position.y,
                                             snapshot.size.width, snapshot.size.height);
                NSInteger baseRank = [pidToZRank[@(pid)] integerValue] ?: 999;
                cw.zRank = baseRank * 1000 + (winIdx++);
                [found addObject:cw];
            }
        }
    }
    if (winsRef) CFRelease(winsRef);
    CFRelease(appRef);
    return found;
}

+ (NSUserDefaults *)userDefaults {
    static NSUserDefaults *d = nil; static dispatch_once_t t;
    dispatch_once(&t, ^{ d = [[NSUserDefaults alloc] initWithSuiteName:@"com.brunobrise.cascade"] ?: [NSUserDefaults standardUserDefaults]; });
    return d;
}

static id getPref(NSString *k, id def) {
    id v = [[CascadeEngine userDefaults] objectForKey:k] ?: [[NSUserDefaults standardUserDefaults] objectForKey:k];
    return v ?: def;
}

static void setPref(NSString *k, id v) {
    NSUserDefaults *u = [CascadeEngine userDefaults], *s = [NSUserDefaults standardUserDefaults];
    if (v) { [u setObject:v forKey:k]; [s setObject:v forKey:k]; }
    else { [u removeObjectForKey:k]; [s removeObjectForKey:k]; }
    [u synchronize]; [s synchronize];
}

+ (CascadeOrderMode)savedOrderMode { NSNumber *n = getPref(@"orderMode", nil); return n ? (CascadeOrderMode)[n integerValue] : CascadeOrderModeMRU; }
+ (void)saveOrderMode:(CascadeOrderMode)m { setPref(@"orderMode", @(m)); }
+ (CascadeLayoutStyle)savedLayoutStyle { NSNumber *n = getPref(@"layoutStyle", nil); return n ? (CascadeLayoutStyle)[n integerValue] : CascadeLayoutStyleDiagonal; }
+ (void)saveLayoutStyle:(CascadeLayoutStyle)s { setPref(@"layoutStyle", @(s)); }
+ (CGFloat)savedDelta { NSNumber *n = getPref(@"delta", nil); return n ? (CGFloat)[n doubleValue] : 40.0; }
+ (void)saveDelta:(CGFloat)d { setPref(@"delta", @(d)); }
+ (BOOL)savedRestackZOrder { NSNumber *n = getPref(@"restackZOrder", nil); return n ? [n boolValue] : YES; }
+ (void)saveRestackZOrder:(BOOL)r { setPref(@"restackZOrder", @(r)); }
+ (BOOL)savedAutoRearrange { NSNumber *n = getPref(@"autoRearrange", nil); return n ? [n boolValue] : NO; }
+ (void)saveAutoRearrange:(BOOL)a { setPref(@"autoRearrange", @(a)); }
+ (NSArray<NSString *> *)preferredAppOrder { return getPref(@"preferredAppOrder", @[]); }
+ (void)setPreferredAppOrder:(NSArray<NSString *> *)o { setPref(@"preferredAppOrder", o ?: @[]); }
+ (NSArray<NSString *> *)ignoredApps { return getPref(@"ignoredApps", @[]); }
+ (void)setIgnoredApps:(NSArray<NSString *> *)a { setPref(@"ignoredApps", a ?: @[]); }
+ (void)addIgnoredApp:(NSString *)a {
    NSString *t = [a stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return;
    NSMutableArray *m = [[self ignoredApps] mutableCopy];
    for (NSString *s in m) { if ([s localizedCaseInsensitiveCompare:t] == NSOrderedSame) return; }
    [m addObject:t]; [self setIgnoredApps:m];
}
+ (void)removeIgnoredApp:(NSString *)a {
    NSString *t = [a stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return;
    NSMutableArray *m = [NSMutableArray array];
    for (NSString *s in [self ignoredApps]) { if ([s localizedCaseInsensitiveCompare:t] != NSOrderedSame) [m addObject:s]; }
    [self setIgnoredApps:m];
}
+ (void)clearIgnoredApps { [self setIgnoredApps:@[]]; }

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)serializeWindows:(NSArray<CascadeWindow *> *)windows {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:windows.count];
    for (CascadeWindow *w in windows) [arr addObject:@{@"appName": w.appName ?: @"", @"title": w.title ?: @""}];
    return arr;
}

+ (NSArray<CascadeWindow *> *)matchWindows:(NSArray<CascadeWindow *> *)currentWindows
                      withSavedDescriptors:(NSArray<NSDictionary<NSString *, NSString *> *> *)saved {
    if (saved.count == 0 || currentWindows.count == 0) return currentWindows;
    NSMutableArray<CascadeWindow *> *remaining = [currentWindows mutableCopy];
    NSMutableArray<CascadeWindow *> *ordered = [NSMutableArray array];
    for (NSDictionary *desc in saved) {
        NSString *sApp = desc[@"appName"] ?: @"", *sTitle = desc[@"title"] ?: @"";
        CascadeWindow *matched = nil;
        for (CascadeWindow *cur in remaining) {
            if ([cur.appName isEqualToString:sApp] && [cur.title isEqualToString:sTitle]) {
                matched = cur; break;
            }
        }
        if (!matched && sApp.length > 0) {
            for (CascadeWindow *cur in remaining) {
                if ([cur.appName isEqualToString:sApp]) { matched = cur; break; }
            }
        }
        if (matched) { [ordered addObject:matched]; [remaining removeObject:matched]; }
    }
    if (remaining.count > 0) [ordered addObjectsFromArray:remaining];
    return ordered;
}

+ (NSArray<NSDictionary<NSString *, NSString *> *> *)savedEstablishedWindowOrder { return getPref(@"establishedWindowOrder", @[]); }
+ (void)saveEstablishedWindowOrder:(NSArray<CascadeWindow *> *)windows { setPref(@"establishedWindowOrder", [self serializeWindows:windows]); }

+ (NSArray<NSString *> *)parseAppOrderString:(NSString *)string {
    if (!string || string.length == 0) return @[];
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *p in [string componentsSeparatedByString:@","]) {
        NSString *trimmed = [p stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length > 0) [result addObject:trimmed];
    }
    return result;
}

static NSInteger rankForApp(NSString *appName, NSArray<NSString *> *preferred) {
    if (!appName || preferred.count == 0) return 999999;
    for (NSUInteger i = 0; i < preferred.count; i++) {
        if ([appName localizedCaseInsensitiveCompare:preferred[i]] == NSOrderedSame) return (NSInteger)i;
    }
    for (NSUInteger i = 0; i < preferred.count; i++) {
        if ([appName localizedCaseInsensitiveContainsString:preferred[i]] || [preferred[i] localizedCaseInsensitiveContainsString:appName]) return (NSInteger)i;
    }
    return 999999;
}

static NSArray<CascadeWindow *> *groupAndSortWindows(NSArray<CascadeWindow *> *windows,
                                                     CascadeOrderMode orderMode,
                                                     NSArray<NSString *> *preferredOrder,
                                                     CascadeLayoutStyle layoutStyle) {
    if (windows.count <= 1) return windows;

    NSMutableArray<CascadeAppGroup *> *groups = [NSMutableArray array];
    NSMutableDictionary<NSString *, CascadeAppGroup *> *groupMap = [NSMutableDictionary dictionary];

    for (NSUInteger i = 0; i < windows.count; i++) {
        CascadeWindow *w = windows[i];
        NSString *key = [w.appName lowercaseString] ?: @"";
        CascadeAppGroup *g = groupMap[key];
        if (!g) {
            g = [[CascadeAppGroup alloc] initWithAppName:w.appName firstIndex:i];
            g.preferredRank = rankForApp(w.appName, preferredOrder);
            groupMap[key] = g;
            [groups addObject:g];
        }
        [g.windows addObject:w];
        if (w.zRank < g.minZRank) g.minZRank = w.zRank;
        if (w.currentFrame.origin.x < g.minOriginX) g.minOriginX = w.currentFrame.origin.x;
    }

    // Sort windows internally within each app group
    for (CascadeAppGroup *g in groups) {
        if (orderMode == CascadeOrderModeSpatial && layoutStyle != CascadeLayoutStyleFractal) {
            [g.windows sortUsingComparator:^NSComparisonResult(CascadeWindow *a, CascadeWindow *b) {
                if (a.currentFrame.origin.x != b.currentFrame.origin.x) {
                    return a.currentFrame.origin.x < b.currentFrame.origin.x ? NSOrderedAscending : NSOrderedDescending;
                }
                if (a.zRank != b.zRank) return a.zRank < b.zRank ? NSOrderedAscending : NSOrderedDescending;
                return [a.title ?: @"" localizedCaseInsensitiveCompare:b.title ?: @""];
            }];
        } else if (orderMode == CascadeOrderModeAlphabetical && layoutStyle != CascadeLayoutStyleFractal) {
            [g.windows sortUsingComparator:^NSComparisonResult(CascadeWindow *a, CascadeWindow *b) {
                NSComparisonResult r = [a.title ?: @"" localizedCaseInsensitiveCompare:b.title ?: @""];
                if (r != NSOrderedSame) return r;
                return a.zRank < b.zRank ? NSOrderedAscending : NSOrderedDescending;
            }];
        } else {
            // MRU, Custom, and Fractal: order within app by zRank ascending (frontmost first)
            [g.windows sortUsingComparator:^NSComparisonResult(CascadeWindow *a, CascadeWindow *b) {
                if (a.zRank != b.zRank) return a.zRank < b.zRank ? NSOrderedAscending : NSOrderedDescending;
                return [a.title ?: @"" localizedCaseInsensitiveCompare:b.title ?: @""];
            }];
        }
    }

    // Sort the app groups by representative key
    if (layoutStyle == CascadeLayoutStyleFractal) {
        if (preferredOrder.count > 0) {
            [groups sortUsingComparator:^NSComparisonResult(CascadeAppGroup *a, CascadeAppGroup *b) {
                if (a.preferredRank != b.preferredRank) return a.preferredRank < b.preferredRank ? NSOrderedAscending : NSOrderedDescending;
                if (a.firstAppearanceIndex != b.firstAppearanceIndex) return a.firstAppearanceIndex < b.firstAppearanceIndex ? NSOrderedAscending : NSOrderedDescending;
                return [a.appName localizedCaseInsensitiveCompare:b.appName];
            }];
        } else {
            [groups sortUsingComparator:^NSComparisonResult(CascadeAppGroup *a, CascadeAppGroup *b) {
                if (a.firstAppearanceIndex != b.firstAppearanceIndex) return a.firstAppearanceIndex < b.firstAppearanceIndex ? NSOrderedAscending : NSOrderedDescending;
                return [a.appName localizedCaseInsensitiveCompare:b.appName];
            }];
        }
    } else if (orderMode == CascadeOrderModeMRU) {
        [groups sortUsingComparator:^NSComparisonResult(CascadeAppGroup *a, CascadeAppGroup *b) {
            if (a.minZRank != b.minZRank) return a.minZRank < b.minZRank ? NSOrderedAscending : NSOrderedDescending;
            return [a.appName localizedCaseInsensitiveCompare:b.appName];
        }];
    } else if (orderMode == CascadeOrderModeSpatial) {
        [groups sortUsingComparator:^NSComparisonResult(CascadeAppGroup *a, CascadeAppGroup *b) {
            if (a.minOriginX != b.minOriginX) return a.minOriginX < b.minOriginX ? NSOrderedAscending : NSOrderedDescending;
            if (a.minZRank != b.minZRank) return a.minZRank < b.minZRank ? NSOrderedAscending : NSOrderedDescending;
            return [a.appName localizedCaseInsensitiveCompare:b.appName];
        }];
    } else if (orderMode == CascadeOrderModeAlphabetical) {
        [groups sortUsingComparator:^NSComparisonResult(CascadeAppGroup *a, CascadeAppGroup *b) {
            return [a.appName localizedCaseInsensitiveCompare:b.appName];
        }];
    } else if (orderMode == CascadeOrderModeCustom) {
        [groups sortUsingComparator:^NSComparisonResult(CascadeAppGroup *a, CascadeAppGroup *b) {
            if (a.preferredRank != b.preferredRank) return a.preferredRank < b.preferredRank ? NSOrderedAscending : NSOrderedDescending;
            if (a.minZRank != b.minZRank) return a.minZRank < b.minZRank ? NSOrderedAscending : NSOrderedDescending;
            return [a.appName localizedCaseInsensitiveCompare:b.appName];
        }];
    }

    NSMutableArray<CascadeWindow *> *sorted = [NSMutableArray arrayWithCapacity:windows.count];
    for (CascadeAppGroup *g in groups) {
        [sorted addObjectsFromArray:g.windows];
    }
    return sorted;
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows orderMode:(CascadeOrderMode)orderMode delta:(CGFloat)delta {
    return [self calculateLayoutForWindows:windows orderMode:orderMode preferredOrder:[self preferredAppOrder] delta:delta];
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows
                                              orderMode:(CascadeOrderMode)orderMode
                                         preferredOrder:(NSArray<NSString *> *)preferredOrder
                                                  delta:(CGFloat)delta
                                            layoutStyle:(CascadeLayoutStyle)layoutStyle
                                          onUsableFrame:(CGRect)usableFrame {
    if (windows.count == 0) return @[];
    NSArray<CascadeWindow *> *sorted = groupAndSortWindows(windows, orderMode, preferredOrder, layoutStyle);

    if (layoutStyle == CascadeLayoutStyleFractal) {
        NSArray *participating = sorted.count > 4 ? [sorted subarrayWithRange:NSMakeRange(0, 4)] : sorted;
        [WindowLayoutGeometry assignFramesToOrderedWindows:participating onUsableFrame:usableFrame delta:delta layoutStyle:layoutStyle];
        for (CascadeWindow *w in participating) {
            NSValue *savedPos = [self savedFractalPositionForWindow:w onUsableFrame:usableFrame];
            if (savedPos) {
                w.targetFrame = [savedPos rectValue];
            }
        }
        for (NSUInteger i = 4; i < sorted.count; i++) {
            sorted[i].targetFrame = sorted[i].currentFrame;
        }
        return sorted;
    }

    [WindowLayoutGeometry assignFramesToOrderedWindows:sorted onUsableFrame:usableFrame delta:delta layoutStyle:layoutStyle];
    return sorted;
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows
                                              orderMode:(CascadeOrderMode)orderMode
                                         preferredOrder:(NSArray<NSString *> *)preferredOrder
                                                  delta:(CGFloat)delta
                                           onUsableFrame:(CGRect)usableFrame {
    return [self calculateLayoutForWindows:windows orderMode:orderMode preferredOrder:preferredOrder delta:delta layoutStyle:[self savedLayoutStyle] onUsableFrame:usableFrame];
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows orderMode:(CascadeOrderMode)orderMode preferredOrder:(NSArray<NSString *> *)preferredOrder delta:(CGFloat)delta {
    return [self calculateLayoutForWindows:windows orderMode:orderMode preferredOrder:preferredOrder delta:delta onUsableFrame:[self usableScreenFrameWithTopInset:nil]];
}

+ (void)assignFramesToOrderedWindows:(NSArray<CascadeWindow *> *)ordered onUsableFrame:(CGRect)usable delta:(CGFloat)delta {
    [WindowLayoutGeometry assignFramesToOrderedWindows:ordered onUsableFrame:usable delta:delta layoutStyle:[self savedLayoutStyle]];
}

+ (void)assignFramesToOrderedWindows:(NSArray<CascadeWindow *> *)ordered delta:(CGFloat)delta {
    [self assignFramesToOrderedWindows:ordered onUsableFrame:[self usableScreenFrameWithTopInset:nil] delta:delta];
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows
                                    preservingOrderFrom:(NSArray<CascadeWindow *> *)previousOrder
                                                  delta:(CGFloat)delta
                                            layoutStyle:(CascadeLayoutStyle)layoutStyle
                                          onUsableFrame:(CGRect)usableFrame {
    if (windows.count == 0) return @[];
    if (previousOrder.count == 0) {
        return [self calculateLayoutForWindows:windows orderMode:[self savedOrderMode] preferredOrder:[self preferredAppOrder] delta:delta layoutStyle:layoutStyle onUsableFrame:usableFrame];
    }
    NSMutableArray<CascadeWindow *> *remaining = [windows mutableCopy], *ordered = [NSMutableArray array];
    for (CascadeWindow *prev in previousOrder) {
        CascadeWindow *matched = nil;
        for (CascadeWindow *cur in remaining) {
            if ([cur matchesWindow:prev]) { matched = cur; break; }
        }
        if (matched) { [ordered addObject:matched]; [remaining removeObject:matched]; }
    }
    if (remaining.count > 0) {
        for (CascadeWindow *newWin in remaining) {
            NSString *appKey = [newWin.appName lowercaseString] ?: @"";
            NSInteger insertIdx = -1;
            for (NSInteger i = (NSInteger)ordered.count - 1; i >= 0; i--) {
                if ([[ordered[i].appName lowercaseString] isEqualToString:appKey]) {
                    insertIdx = i + 1;
                    break;
                }
            }
            if (insertIdx >= 0) {
                [ordered insertObject:newWin atIndex:(NSUInteger)insertIdx];
            } else {
                [ordered addObject:newWin];
            }
        }
    }

    // Ensure strict contiguous app grouping across preserved windows
    NSMutableArray<CascadeWindow *> *stabilized = [NSMutableArray arrayWithCapacity:ordered.count];
    NSMutableSet *handledApps = [NSMutableSet set];
    for (NSUInteger i = 0; i < ordered.count; i++) {
        NSString *appKey = [ordered[i].appName lowercaseString] ?: @"";
        if ([handledApps containsObject:appKey]) continue;
        [handledApps addObject:appKey];
        for (NSUInteger j = i; j < ordered.count; j++) {
            if ([[ordered[j].appName lowercaseString] isEqualToString:appKey]) {
                [stabilized addObject:ordered[j]];
            }
        }
    }
    ordered = stabilized;

    if (layoutStyle == CascadeLayoutStyleFractal) {
        NSArray *participating = ordered.count > 4 ? [ordered subarrayWithRange:NSMakeRange(0, 4)] : ordered;
        [WindowLayoutGeometry assignFramesToOrderedWindows:participating onUsableFrame:usableFrame delta:delta layoutStyle:layoutStyle];
        for (CascadeWindow *w in participating) {
            NSValue *savedPos = [self savedFractalPositionForWindow:w onUsableFrame:usableFrame];
            if (savedPos) {
                w.targetFrame = [savedPos rectValue];
            }
        }
        for (NSUInteger i = 4; i < ordered.count; i++) {
            ordered[i].targetFrame = ordered[i].currentFrame;
        }
    } else {
        [WindowLayoutGeometry assignFramesToOrderedWindows:ordered onUsableFrame:usableFrame delta:delta layoutStyle:layoutStyle];
    }
    return ordered;
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows preservingOrderFrom:(NSArray<CascadeWindow *> *)previousOrder delta:(CGFloat)delta onUsableFrame:(CGRect)usableFrame {
    return [self calculateLayoutForWindows:windows preservingOrderFrom:previousOrder delta:delta layoutStyle:[self savedLayoutStyle] onUsableFrame:usableFrame];
}

+ (NSArray<CascadeWindow *> *)calculateLayoutForWindows:(NSArray<CascadeWindow *> *)windows preservingOrderFrom:(NSArray<CascadeWindow *> *)previousOrder delta:(CGFloat)delta {
    return [self calculateLayoutForWindows:windows preservingOrderFrom:previousOrder delta:delta onUsableFrame:[self usableScreenFrameWithTopInset:nil]];
}

+ (CGRect)clampedFrameForTargetFrame:(CGRect)targetFrame
                          actualSize:(CGSize)actualSize
                         usableFrame:(CGRect)usableFrame {
    if (CGRectIsEmpty(usableFrame)) usableFrame = [self usableScreenFrameWithTopInset:nil];
    return CascadeClampedFrameForTargetFrame(targetFrame, actualSize, usableFrame);
}

// A move-only window is already at the origin the clamp asks for, so writing it again is a
// wasted round trip. A resize can still move the window, so it re-asserts unconditionally.
+ (BOOL)shouldWritePositionFromEffectiveOrigin:(CGPoint)effectiveOrigin
                                 clampedOrigin:(CGPoint)clampedOrigin
                                  sizeChanged:(BOOL)sizeChanged {
    if (sizeChanged) return YES;
    return fabs(effectiveOrigin.x - clampedOrigin.x) > 1.0 ||
           fabs(effectiveOrigin.y - clampedOrigin.y) > 1.0;
}

// Returns a retained application element only when the guard accepted a true
// AXEnhancedUserInterface value. The caller must restore and release it after the lane.
static AXUIElementRef BeginEnhancedUserInterfaceGuard(pid_t pid) {
    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) return NULL;

    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue(appRef, CFSTR("AXEnhancedUserInterface"), &value);
    BOOL disable = error == kAXErrorSuccess &&
                   CascadeShouldDisableEnhancedUserInterface(value);
    if (value) CFRelease(value);
    if (!disable) {
        CFRelease(appRef);
        return NULL;
    }

    // yabai/AeroSpace/Rectangle-style workaround for slow Chromium/Electron writes:
    // temporarily clear enhanced UI only when the application already has it enabled.
    AXUIElementSetAttributeValue(appRef, CFSTR("AXEnhancedUserInterface"), kCFBooleanFalse);
    return appRef;
}

static void EndEnhancedUserInterfaceGuard(AXUIElementRef appRef) {
    if (!appRef) return;
    AXUIElementSetAttributeValue(appRef, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
    CFRelease(appRef);
}

static void ApplyLayoutToWindowLane(NSArray<CascadeWindow *> *windows,
                                    CGRect fallbackUsableFrame,
                                    BOOL useEnhancedUserInterfaceGuard) {
    AXUIElementRef guardApp = NULL;
    if (useEnhancedUserInterfaceGuard && windows.count > 0) {
        guardApp = BeginEnhancedUserInterfaceGuard(windows.firstObject.pid);
    }

    for (CascadeWindow *cw in windows) {
        if (!cw.axRef) continue;
        CGRect t = cw.targetFrame, cur = cw.currentFrame;
        CGRect usable = !CGRectIsEmpty(cw.usableFrame) ? cw.usableFrame : fallbackUsableFrame;

        BOOL posDiff = fabs(cur.origin.x - t.origin.x) > 1.0 || fabs(cur.origin.y - t.origin.y) > 1.0;
        if (posDiff) {
            CGPoint p = t.origin; AXValueRef pv = AXValueCreate(kAXValueTypeCGPoint, &p);
            if (pv) { AXUIElementSetAttributeValue(cw.axRef, kAXPositionAttribute, pv); CFRelease(pv); }
        }

        BOOL szDiff = fabs(cur.size.width - t.size.width) > 1.0 || fabs(cur.size.height - t.size.height) > 1.0;
        if (szDiff) {
            CGSize s = t.size; AXValueRef sv = AXValueCreate(kAXValueTypeCGSize, &s);
            if (sv) { AXUIElementSetAttributeValue(cw.axRef, kAXSizeAttribute, sv); CFRelease(sv); }
        }

        CGSize actSize = t.size;
        if (CascadeShouldReadBackSizeAfterSizeWrite(szDiff)) {
            CFTypeRef actRef = NULL;
            if (AXUIElementCopyAttributeValue(cw.axRef, kAXSizeAttribute, &actRef) == kAXErrorSuccess && actRef) {
                if (CFGetTypeID(actRef) == AXValueGetTypeID()) {
                    CGSize readSz = CGSizeZero; AXValueGetValue((AXValueRef)actRef, kAXValueTypeCGSize, &readSz);
                    if ((readSz.width > t.size.width + 1.0 || readSz.height > t.size.height + 1.0) &&
                        (readSz.width < usable.size.width || readSz.height < usable.size.height)) {
                        actSize = readSz;
                    }
                }
                CFRelease(actRef);
            }
        }

        CGRect finalFrame = CascadeClampedFrameForTargetFrame(t, actSize, usable);
        CGPoint fp = finalFrame.origin;
        // Compare against the origin now in effect, not the pre-write snapshot: when a window
        // only moved, its origin is already exactly what the clamp asks for. Writing it again
        // costs a real round trip, which Chromium-based windows bill at 2-25 ms per write.
        CGPoint effectiveOrigin = posDiff ? t.origin : cur.origin;
        if ([CascadeEngine shouldWritePositionFromEffectiveOrigin:effectiveOrigin
                                                    clampedOrigin:fp
                                                      sizeChanged:szDiff]) {
            AXValueRef fpv = AXValueCreate(kAXValueTypeCGPoint, &fp);
            if (fpv) { AXUIElementSetAttributeValue(cw.axRef, kAXPositionAttribute, fpv); CFRelease(fpv); }
        }
        cw.targetFrame = finalFrame;
        cw.currentFrame = finalFrame;
    }

    EndEnhancedUserInterfaceGuard(guardApp);
}

+ (void)applyLayoutToWindows:(NSArray<CascadeWindow *> *)windows restackZ:(BOOL)restackZ {
    if (windows.count == 0) return;

    // Screens are an AppKit/main-thread concern, so resolve the fallback frame once
    // before any lane block can run on a worker queue.
    CGRect fallbackUsableFrame = [self usableScreenFrameWithTopInset:nil];
    NSArray<NSArray<CascadeWindow *> *> *lanes = CascadeGroupWindowsByPID(windows);
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    pid_t ownPid = getpid();

    for (NSArray<CascadeWindow *> *lane in lanes) {
        pid_t lanePID = lane.firstObject.pid;
        if (lanePID == ownPid) {
            // Own-process accessibility writes go through AppKit and stay on this thread.
            ApplyLayoutToWindowLane(lane, fallbackUsableFrame, NO);
            continue;
        }

        BOOL guardEnhancedUI = CascadeLaneNeedsFrameWrite(lane, fallbackUsableFrame);
        NSArray<CascadeWindow *> *laneWindows = lane;
        dispatch_group_async(group, queue, ^{
            ApplyLayoutToWindowLane(laneWindows, fallbackUsableFrame, guardEnhancedUI);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);

    if (restackZ) {
        for (NSInteger i = (NSInteger)windows.count - 1; i >= 0; i--) {
            if (windows[i].axRef) AXUIElementPerformAction(windows[i].axRef, kAXRaiseAction);
        }
    }
}

+ (CascadeDockEdge)parseDockEdgeString:(NSString *)string {
    NSString *s = [string lowercaseString];
    if ([s containsString:@"right"]) return CascadeDockEdgeRight;
    if ([s containsString:@"top"]) return CascadeDockEdgeTop;
    if ([s containsString:@"bottom"]) return CascadeDockEdgeBottom;
    return CascadeDockEdgeLeft;
}

+ (CascadeLayoutStyle)parseLayoutStyleString:(NSString *)string {
    NSString *l = [string lowercaseString];
    if ([l containsString:@"fractal"] || [l containsString:@"golden"] || [l containsString:@"spiral"]) return CascadeLayoutStyleFractal;
    if ([l containsString:@"quad"] || [l containsString:@"edge"] || [l containsString:@"perimeter"]) return CascadeLayoutStyleQuadEdge;
    return CascadeLayoutStyleDiagonal;
}

+ (NSString *)nameForLayoutStyle:(CascadeLayoutStyle)style {
    switch (style) {
        case CascadeLayoutStyleFractal: return @"Fractal (Golden Ratio)";
        case CascadeLayoutStyleQuadEdge: return @"Quad-Edge (Clockwise Perimeter)";
        case CascadeLayoutStyleDiagonal:
        default: return @"Diagonal Cascade";
    }
}

+ (CascadeWindow *)frontmostStandardWindow {
    NSRunningApplication *frontApp = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (!frontApp) return nil;
    pid_t pid = frontApp.processIdentifier;
    if (pid <= 0) {
        pid = [self resolveProcessIdentifierForApplicationName:frontApp.localizedName ?: @""
                                             bundleIdentifier:frontApp.bundleIdentifier
                                                   bundlePath:frontApp.bundleURL.path
                                                 announcedPID:pid
                                          amongWindowOwners:[self onScreenWindowOwners]];
    }
    if (pid <= 0) {
        NSArray<CascadeWindow *> *all = [self collectStandardWindowsWithOnly:nil exclude:[self ignoredApps]];
        return all.firstObject;
    }
    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) return nil;

    CascadeWindow *cw = nil;
    CFTypeRef winRef = NULL;
    if (AXUIElementCopyAttributeValue(appRef, kAXFocusedWindowAttribute, &winRef) == kAXErrorSuccess && winRef) {
        NSArray<NSString *> *attributes = CascadeFocusedWindowSnapshotAttributeNames();
        CascadeWindowSnapshot *snapshot = nil;
        AXError batchError = CascadeCopyWindowSnapshot((AXUIElementRef)winRef, attributes, &snapshot);
        if (batchError == kAXErrorInvalidUIElement) {
            // The focused element was already returned, so keep its old failed-read defaults.
            snapshot = [CascadeWindowSnapshot snapshotWithBatchValues:@[] forAttributes:attributes];
        } else if (batchError != kAXErrorSuccess) {
            snapshot = CascadeReadWindowSnapshotIndividually((AXUIElementRef)winRef, attributes,
                                                             nil, 0.0, NULL);
        }
        if (snapshot) {
            cw = [[CascadeWindow alloc] init];
            cw.appName = frontApp.localizedName ?: @"";
            cw.title = snapshot.title;
            cw.pid = pid;
            cw.axRef = (AXUIElementRef)winRef;
            winRef = NULL;
            cw.currentFrame = CGRectMake(snapshot.position.x, snapshot.position.y,
                                         snapshot.size.width, snapshot.size.height);
            cw.zRank = 0;
        }
    }
    if (winRef) CFRelease(winRef);
    CFRelease(appRef);

    if (!cw) {
        NSArray<CascadeWindow *> *all = [self collectStandardWindowsWithOnly:nil exclude:[self ignoredApps]];
        return all.firstObject;
    }
    return cw;
}

+ (BOOL)toggleZoomActiveWindow {
    if (![self isAccessibilityTrustedWithPrompt:YES]) return NO;

    CascadeWindow *cw = [self frontmostStandardWindow];
    if (!cw || !cw.axRef) return NO;

    NSDictionary *saved = [[self userDefaults] dictionaryForKey:@"activeZoomState"];
    CGRect currentFrame = cw.currentFrame;

    if (saved) {
        pid_t savedPid = [saved[@"pid"] intValue];
        NSString *savedTitle = saved[@"title"] ?: @"";
        CGFloat origX = [saved[@"x"] doubleValue];
        CGFloat origY = [saved[@"y"] doubleValue];
        CGFloat origW = [saved[@"w"] doubleValue];
        CGFloat origH = [saved[@"h"] doubleValue];

        if (savedPid == cw.pid && (savedTitle.length == 0 || [savedTitle isEqualToString:cw.title])) {
            CGRect origFrame = CGRectMake(origX, origY, origW, origH);
            cw.targetFrame = origFrame;
            cw.usableFrame = [self usableScreenFrameWithTopInset:nil];
            [self applyLayoutToWindows:@[cw] restackZ:NO];
            [[self userDefaults] removeObjectForKey:@"activeZoomState"];
            [[self userDefaults] synchronize];
            return YES;
        }
    }

    CascadeScreen *screen = [ScreenManager screenForFrame:currentFrame];
    CGRect screenFrame = screen ? screen.quartzVisibleFrame : [self usableScreenFrameWithTopInset:nil];

    NSDictionary *state = @{
        @"pid": @(cw.pid),
        @"title": cw.title ?: @"",
        @"x": @(currentFrame.origin.x),
        @"y": @(currentFrame.origin.y),
        @"w": @(currentFrame.size.width),
        @"h": @(currentFrame.size.height)
    };
    [[self userDefaults] setObject:state forKey:@"activeZoomState"];
    [[self userDefaults] synchronize];

    cw.targetFrame = screenFrame;
    cw.usableFrame = screenFrame;
    [self applyLayoutToWindows:@[cw] restackZ:YES];
    return YES;
}

+ (BOOL)dockActiveWindowWithEdge:(CascadeDockEdge)edge layoutStyle:(CascadeLayoutStyle)style delta:(CGFloat)delta {
    (void)style;
    (void)delta;
    if (![self isAccessibilityTrustedWithPrompt:YES]) return NO;

    CascadeWindow *activeWin = [self frontmostStandardWindow];
    if (!activeWin || !activeWin.axRef) return NO;

    CascadeScreen *screen = [ScreenManager screenForFrame:activeWin.currentFrame];
    CGRect usable = screen ? screen.quartzVisibleFrame : [self usableScreenFrameWithTopInset:nil];

    CGRect docked = [WindowLayoutGeometry dockedFrameForEdge:edge onUsableFrame:usable];
    activeWin.targetFrame = docked;
    activeWin.usableFrame = usable;

    [self applyLayoutToWindows:@[activeWin] restackZ:YES];
    return YES;
}

#pragma mark - Fractal Manual Window Positions

+ (void)saveFractalPositionForWindow:(CascadeWindow *)window onUsableFrame:(CGRect)usableFrame {
    if (!window || usableFrame.size.width <= 0 || usableFrame.size.height <= 0) return;
    CGFloat rx = (window.currentFrame.origin.x - usableFrame.origin.x) / usableFrame.size.width;
    CGFloat ry = (window.currentFrame.origin.y - usableFrame.origin.y) / usableFrame.size.height;
    CGFloat rw = window.currentFrame.size.width / usableFrame.size.width;
    CGFloat rh = window.currentFrame.size.height / usableFrame.size.height;

    NSMutableDictionary *all = [([self.userDefaults dictionaryForKey:@"fractalManualPositions"] ?: @{}) mutableCopy];
    NSDictionary *frameDict = @{ @"rx": @(rx), @"ry": @(ry), @"rw": @(rw), @"rh": @(rh) };
    if (window.title.length > 0) {
        NSString *key = [NSString stringWithFormat:@"%@::%@", window.appName ?: @"", window.title];
        all[key] = frameDict;
    }
    if (window.appName.length > 0) {
        all[window.appName] = frameDict;
    }
    [self.userDefaults setObject:all forKey:@"fractalManualPositions"];
    [self.userDefaults synchronize];
}

+ (void)saveFractalPositionsForWindows:(NSArray<CascadeWindow *> *)windows onUsableFrame:(CGRect)usableFrame {
    if (windows.count == 0 || usableFrame.size.width <= 0 || usableFrame.size.height <= 0) return;
    for (CascadeWindow *w in windows) {
        [self saveFractalPositionForWindow:w onUsableFrame:usableFrame];
    }
}

+ (nullable NSValue *)savedFractalPositionForWindow:(CascadeWindow *)window onUsableFrame:(CGRect)usableFrame {
    if (!window || usableFrame.size.width <= 0 || usableFrame.size.height <= 0) return nil;
    NSDictionary *all = [self.userDefaults dictionaryForKey:@"fractalManualPositions"];
    if (!all || all.count == 0) return nil;

    NSDictionary *frameDict = nil;
    if (window.title.length > 0) {
        NSString *key = [NSString stringWithFormat:@"%@::%@", window.appName ?: @"", window.title];
        frameDict = all[key];
    }
    if (!frameDict && window.appName.length > 0) {
        frameDict = all[window.appName];
    }
    if (!frameDict) return nil;

    CGFloat rx = [frameDict[@"rx"] doubleValue];
    CGFloat ry = [frameDict[@"ry"] doubleValue];
    CGFloat rw = [frameDict[@"rw"] doubleValue];
    CGFloat rh = [frameDict[@"rh"] doubleValue];

    CGRect denorm = CGRectMake(usableFrame.origin.x + rx * usableFrame.size.width,
                               usableFrame.origin.y + ry * usableFrame.size.height,
                               rw * usableFrame.size.width,
                               rh * usableFrame.size.height);
    return [NSValue valueWithRect:denorm];
}

+ (NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *)allSavedFractalPositions {
    return [self.userDefaults dictionaryForKey:@"fractalManualPositions"] ?: @{};
}

+ (void)clearSavedFractalPositions {
    [self.userDefaults removeObjectForKey:@"fractalManualPositions"];
    [self.userDefaults synchronize];
}

#pragma mark - Fractal Area Selection & Zoom

+ (NSArray<CascadeWindow *> *)windowsIntersectingQuartzRect:(CGRect)rect inWindows:(NSArray<CascadeWindow *> *)windows {
    if (windows.count == 0 || rect.size.width <= 0 || rect.size.height <= 0) return @[];
    NSMutableArray<CascadeWindow *> *matches = [NSMutableArray array];
    for (CascadeWindow *w in windows) {
        CGRect wFrame = w.currentFrame;
        if (CGRectIntersectsRect(rect, wFrame)) {
            CGRect inter = CGRectIntersection(rect, wFrame);
            if (!CGRectIsNull(inter) && (inter.size.width * inter.size.height >= 100.0)) {
                [matches addObject:w];
            }
        }
    }
    return matches;
}

+ (BOOL)isFractalZoomed {
    NSArray *saved = [self.userDefaults arrayForKey:@"fractalZoomState"];
    return saved != nil && saved.count > 0;
}

+ (BOOL)zoomFractalWindows:(NSArray<CascadeWindow *> *)selectedWindows onUsableFrame:(CGRect)usableFrame {
    if (selectedWindows.count == 0 || usableFrame.size.width <= 0 || usableFrame.size.height <= 0) return NO;

    // Snapshot all standard open windows before zoom
    NSArray<CascadeWindow *> *allOpen = [self collectStandardWindowsWithOnly:nil exclude:[self ignoredApps]];
    if (allOpen.count == 0) allOpen = selectedWindows;

    NSMutableArray *savedState = [NSMutableArray arrayWithCapacity:allOpen.count];
    for (CascadeWindow *w in allOpen) {
        [savedState addObject:@{
            @"appName": w.appName ?: @"",
            @"title": w.title ?: @"",
            @"pid": @(w.pid),
            @"x": @(w.currentFrame.origin.x),
            @"y": @(w.currentFrame.origin.y),
            @"w": @(w.currentFrame.size.width),
            @"h": @(w.currentFrame.size.height)
        }];
    }
    [self.userDefaults setObject:savedState forKey:@"fractalZoomState"];
    [self.userDefaults synchronize];

    if (selectedWindows.count == 1) {
        CascadeWindow *w = selectedWindows[0];
        w.targetFrame = usableFrame;
        w.usableFrame = usableFrame;
        [self applyLayoutToWindows:@[w] restackZ:YES];
        return YES;
    }

    // Compute bounding union of selected windows
    CGRect uBox = selectedWindows[0].currentFrame;
    for (NSUInteger i = 1; i < selectedWindows.count; i++) {
        uBox = CGRectUnion(uBox, selectedWindows[i].currentFrame);
    }
    if (uBox.size.width <= 0) uBox.size.width = 1.0;
    if (uBox.size.height <= 0) uBox.size.height = 1.0;

    CGFloat scaleX = usableFrame.size.width / uBox.size.width;
    CGFloat scaleY = usableFrame.size.height / uBox.size.height;

    for (CascadeWindow *w in selectedWindows) {
        CGFloat nx = usableFrame.origin.x + (w.currentFrame.origin.x - uBox.origin.x) * scaleX;
        CGFloat ny = usableFrame.origin.y + (w.currentFrame.origin.y - uBox.origin.y) * scaleY;
        CGFloat nw = w.currentFrame.size.width * scaleX;
        CGFloat nh = w.currentFrame.size.height * scaleY;
        w.targetFrame = CGRectMake(nx, ny, nw, nh);
        w.usableFrame = usableFrame;
    }

    [self applyLayoutToWindows:selectedWindows restackZ:YES];
    return YES;
}

+ (BOOL)zoomFractalWindowsInQuartzRect:(CGRect)selectionRect onUsableFrame:(CGRect)usableFrame {
    NSArray<CascadeWindow *> *allOpen = [self collectStandardWindowsWithOnly:nil exclude:[self ignoredApps]];
    NSArray<CascadeWindow *> *selected = [self windowsIntersectingQuartzRect:selectionRect inWindows:allOpen];
    if (selected.count == 0) return NO;
    return [self zoomFractalWindows:selected onUsableFrame:usableFrame];
}

+ (BOOL)resetFractalZoom {
    NSArray *saved = [self.userDefaults arrayForKey:@"fractalZoomState"];
    if (!saved || saved.count == 0) return NO;

    NSArray<CascadeWindow *> *allOpen = [self collectStandardWindowsWithOnly:nil exclude:[self ignoredApps]];
    NSMutableArray<CascadeWindow *> *toRestore = [NSMutableArray array];

    for (NSDictionary *desc in saved) {
        pid_t pid = [desc[@"pid"] intValue];
        NSString *appName = desc[@"appName"] ?: @"";
        NSString *title = desc[@"title"] ?: @"";
        CGRect origFrame = CGRectMake([desc[@"x"] doubleValue],
                                      [desc[@"y"] doubleValue],
                                      [desc[@"w"] doubleValue],
                                      [desc[@"h"] doubleValue]);

        for (CascadeWindow *w in allOpen) {
            if (w.pid == pid || ([w.appName isEqualToString:appName] && (title.length == 0 || [w.title isEqualToString:title]))) {
                w.targetFrame = origFrame;
                w.usableFrame = [self usableScreenFrameWithTopInset:nil];
                [toRestore addObject:w];
                break;
            }
        }
    }

    if (toRestore.count > 0) {
        [self applyLayoutToWindows:toRestore restackZ:NO];
    }
    [self.userDefaults removeObjectForKey:@"fractalZoomState"];
    [self.userDefaults synchronize];
    return YES;
}

@end
