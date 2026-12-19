#import "WindowAccessibility.h"
#import "WindowEngine.h"
#import <math.h>

const CFTimeInterval CascadeAccessibilityApplicationReadBudget = 0.5;
const CFTimeInterval CascadeAccessibilityCollectorJoinTimeout = 2.0;

BOOL CascadeAccessibilityReadAllowed(CFTimeInterval now,
                                     CFTimeInterval deadline,
                                     BOOL abandoned) {
    return !abandoned && now < deadline;
}

BOOL CascadeShouldReadBackSizeAfterSizeWrite(BOOL sizeChanged) {
    return sizeChanged;
}

CGRect CascadeClampedFrameForTargetFrame(CGRect targetFrame,
                                         CGSize actualSize,
                                         CGRect usableFrame) {
    CGFloat minX = usableFrame.origin.x, maxX = usableFrame.origin.x + usableFrame.size.width;
    CGFloat minY = usableFrame.origin.y, maxY = usableFrame.origin.y + usableFrame.size.height;
    CGFloat w = actualSize.width > 0 ? actualSize.width : targetFrame.size.width;
    CGFloat h = actualSize.height > 0 ? actualSize.height : targetFrame.size.height;
    CGFloat x = targetFrame.origin.x, y = targetFrame.origin.y;

    if (w >= usableFrame.size.width) { x = minX; }
    else { if (x + w > maxX) x = maxX - w; if (x < minX) x = minX; }

    if (h >= usableFrame.size.height) { y = minY; }
    else { if (y + h > maxY) y = maxY - h; if (y < minY) y = minY; }

    return CGRectMake(x, y, w, h);
}

NSArray<NSArray<CascadeWindow *> *> *CascadeGroupWindowsByPID(NSArray<CascadeWindow *> *windows) {
    NSMutableArray<NSMutableArray<CascadeWindow *> *> *groups = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<CascadeWindow *> *> *groupsByPID =
        [NSMutableDictionary dictionary];
    for (CascadeWindow *window in windows) {
        NSNumber *key = @(window.pid);
        NSMutableArray<CascadeWindow *> *group = groupsByPID[key];
        if (!group) {
            group = [NSMutableArray array];
            groupsByPID[key] = group;
            [groups addObject:group];
        }
        [group addObject:window];
    }

    NSMutableArray<NSArray<CascadeWindow *> *> *result =
        [NSMutableArray arrayWithCapacity:groups.count];
    for (NSArray<CascadeWindow *> *group in groups) [result addObject:[group copy]];
    return [result copy];
}

BOOL CascadeWindowNeedsFrameWrite(CascadeWindow *window, CGRect fallbackUsableFrame) {
    if (!window || !window.axRef) return NO;

    CGRect target = window.targetFrame;
    CGRect current = window.currentFrame;
    BOOL posDiff = fabs(current.origin.x - target.origin.x) > 1.0 ||
                   fabs(current.origin.y - target.origin.y) > 1.0;
    BOOL szDiff = fabs(current.size.width - target.size.width) > 1.0 ||
                  fabs(current.size.height - target.size.height) > 1.0;
    if (posDiff || szDiff) return YES;

    CGRect usable = !CGRectIsEmpty(window.usableFrame) ? window.usableFrame : fallbackUsableFrame;
    CGRect finalFrame = CascadeClampedFrameForTargetFrame(target, target.size, usable);
    return [CascadeEngine shouldWritePositionFromEffectiveOrigin:current.origin
                                                   clampedOrigin:finalFrame.origin
                                                     sizeChanged:NO];
}

BOOL CascadeLaneNeedsFrameWrite(NSArray<CascadeWindow *> *windows, CGRect fallbackUsableFrame) {
    for (CascadeWindow *window in windows) {
        if (CascadeWindowNeedsFrameWrite(window, fallbackUsableFrame)) return YES;
    }
    return NO;
}

BOOL CascadeShouldDisableEnhancedUserInterface(CFTypeRef value) {
    if (!value || CFGetTypeID(value) != CFBooleanGetTypeID()) return NO;
    return CFBooleanGetValue((CFBooleanRef)value);
}

BOOL CascadeChildRolesAreMenuOnly(NSArray *childRoles) {
    if (![childRoles isKindOfClass:[NSArray class]] || childRoles.count == 0) return NO;
    for (id role in childRoles) {
        if (![role isKindOfClass:[NSString class]]) return NO;
        if (![(NSString *)role isEqualToString:@"AXMenu"]) return NO;
    }
    return YES;
}

NSArray<NSString *> *CascadeWindowSnapshotAttributeNames(void) {
    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[
            (__bridge NSString *)kAXSubroleAttribute,
            (__bridge NSString *)kAXMinimizedAttribute,
            (__bridge NSString *)kAXTitleAttribute,
            (__bridge NSString *)kAXPositionAttribute,
            (__bridge NSString *)kAXSizeAttribute
        ];
    });
    return names;
}

NSArray<NSString *> *CascadeFocusedWindowSnapshotAttributeNames(void) {
    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[
            (__bridge NSString *)kAXTitleAttribute,
            (__bridge NSString *)kAXPositionAttribute,
            (__bridge NSString *)kAXSizeAttribute
        ];
    });
    return names;
}

@interface CascadeWindowSnapshot ()
@property (nonatomic, copy, readwrite) NSString *subrole;
@property (nonatomic, assign, readwrite, getter=isMinimized) BOOL minimized;
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, assign, readwrite) CGPoint position;
@property (nonatomic, assign, readwrite) CGSize size;
@end

@implementation CascadeWindowSnapshot

- (instancetype)initWithSubrole:(NSString *)subrole
                      minimized:(BOOL)minimized
                          title:(NSString *)title
                       position:(CGPoint)position
                           size:(CGSize)size {
    self = [super init];
    if (self) {
        _subrole = [subrole copy];
        _minimized = minimized;
        _title = [title copy];
        _position = position;
        _size = size;
    }
    return self;
}

+ (instancetype)snapshotWithBatchValues:(NSArray *)values
                           forAttributes:(NSArray<NSString *> *)attributes {
    NSString *subrole = @"";
    BOOL minimized = NO;
    NSString *title = @"";
    CGPoint position = CGPointZero;
    CGSize size = CGSizeZero;

    NSUInteger count = MIN(values.count, attributes.count);
    for (NSUInteger i = 0; i < count; i++) {
        id entry = values[i];
        if (!entry) continue;

        CFTypeRef value = (__bridge CFTypeRef)entry;
        CFTypeID type = CFGetTypeID(value);
        if (type == CFNullGetTypeID()) continue;

        NSString *attribute = attributes[i];
        if ([attribute isEqualToString:(__bridge NSString *)kAXSubroleAttribute]) {
            if (type == CFStringGetTypeID()) subrole = (__bridge NSString *)value;
        } else if ([attribute isEqualToString:(__bridge NSString *)kAXMinimizedAttribute]) {
            if (type == CFBooleanGetTypeID()) minimized = CFBooleanGetValue((CFBooleanRef)value);
        } else if ([attribute isEqualToString:(__bridge NSString *)kAXTitleAttribute]) {
            if (type == CFStringGetTypeID()) title = (__bridge NSString *)value;
        } else if ([attribute isEqualToString:(__bridge NSString *)kAXPositionAttribute]) {
            if (type == AXValueGetTypeID() &&
                AXValueGetType((AXValueRef)value) == kAXValueTypeCGPoint) {
                CGPoint parsed = CGPointZero;
                if (AXValueGetValue((AXValueRef)value, kAXValueTypeCGPoint, &parsed)) position = parsed;
            }
        } else if ([attribute isEqualToString:(__bridge NSString *)kAXSizeAttribute]) {
            if (type == AXValueGetTypeID() &&
                AXValueGetType((AXValueRef)value) == kAXValueTypeCGSize) {
                CGSize parsed = CGSizeZero;
                if (AXValueGetValue((AXValueRef)value, kAXValueTypeCGSize, &parsed)) size = parsed;
            }
        }
    }

    return [[self alloc] initWithSubrole:subrole
                              minimized:minimized
                                  title:title
                               position:position
                                   size:size];
}
@end

BOOL CascadeWindowSnapshotQualifiesForCascade(CascadeWindowSnapshot *snapshot, BOOL isMenuHost) {
    if (!snapshot || isMenuHost) return NO;
    return [snapshot.subrole isEqualToString:@"AXStandardWindow"] && !snapshot.minimized &&
           snapshot.size.width > 100 && snapshot.size.height > 100;
}

BOOL CascadeWindowHasOnlyMenuChildren(AXUIElementRef window,
                                      CascadeAccessibilityCollector *collector,
                                      CFTimeInterval deadline) {
    if (!window) return NO;
    if (collector &&
        ![collector mayStartReadAtTime:CFAbsoluteTimeGetCurrent() deadline:deadline]) return NO;

    CFTypeRef childrenValue = NULL;
    AXError childrenError = AXUIElementCopyAttributeValue(window, kAXChildrenAttribute, &childrenValue);
    if (childrenError != kAXErrorSuccess || !childrenValue ||
        CFGetTypeID(childrenValue) != CFArrayGetTypeID()) {
        if (childrenValue) CFRelease(childrenValue);
        return NO;
    }

    NSArray *children = (__bridge_transfer NSArray *)childrenValue;
    NSMutableArray *childRoles = [NSMutableArray arrayWithCapacity:children.count];
    for (id child in children) {
        if (CFGetTypeID((__bridge CFTypeRef)child) != AXUIElementGetTypeID()) return NO;
        if (collector &&
            ![collector mayStartReadAtTime:CFAbsoluteTimeGetCurrent() deadline:deadline]) return NO;

        CFTypeRef roleValue = NULL;
        AXError roleError = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)child,
                                                           kAXRoleAttribute,
                                                           &roleValue);
        if (roleError != kAXErrorSuccess || !roleValue ||
            CFGetTypeID(roleValue) != CFStringGetTypeID()) {
            if (roleValue) CFRelease(roleValue);
            return NO;
        }
        [childRoles addObject:(__bridge_transfer NSString *)roleValue];
    }
    return CascadeChildRolesAreMenuOnly(childRoles);
}

static NSString *copyStringAttribute(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue(element, attribute, &value);
    if (error != kAXErrorSuccess || !value) return nil;
    if (CFGetTypeID(value) != CFStringGetTypeID()) {
        CFRelease(value);
        return nil;
    }
    return (__bridge_transfer NSString *)value;
}

BOOL CascadeElementIsMenuHostWindow(AXUIElementRef window) {
    if (!window) return NO;
    NSString *role = copyStringAttribute(window, kAXRoleAttribute);
    if (![role isEqualToString:@"AXWindow"]) return NO;
    NSString *subrole = copyStringAttribute(window, kAXSubroleAttribute);
    if (![subrole isEqualToString:@"AXStandardWindow"]) return NO;
    NSString *title = copyStringAttribute(window, kAXTitleAttribute);
    if (!title || title.length > 0) return NO;
    return CascadeWindowHasOnlyMenuChildren(window, nil, 0);
}

BOOL CascadeApplicationHasMenuHostWindow(pid_t pid) {
    if (pid <= 0) return NO;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return NO;
    CFTypeRef windowsValue = NULL;
    BOOL found = NO;
    AXError error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &windowsValue);
    if (error == kAXErrorSuccess && windowsValue &&
        CFGetTypeID(windowsValue) == CFArrayGetTypeID()) {
        NSArray *windows = (__bridge_transfer NSArray *)windowsValue;
        for (id window in windows) {
            if (CFGetTypeID((__bridge CFTypeRef)window) != AXUIElementGetTypeID()) continue;
            if (CascadeElementIsMenuHostWindow((__bridge AXUIElementRef)window)) {
                found = YES;
                break;
            }
        }
    } else if (windowsValue) {
        CFRelease(windowsValue);
    }
    CFRelease(app);
    return found;
}

AXError CascadeCopyWindowSnapshot(AXUIElementRef element,
                                  NSArray<NSString *> *attributes,
                                  CascadeWindowSnapshot **outSnapshot) {
    CFArrayRef batchValues = NULL;
    AXError error = AXUIElementCopyMultipleAttributeValues(element,
                                                            (__bridge CFArrayRef)attributes,
                                                            0,
                                                            &batchValues);
    if (error != kAXErrorSuccess) {
        if (batchValues) CFRelease(batchValues);
        return error;
    }

    NSArray *values = @[];
    if (batchValues) values = (__bridge_transfer NSArray *)batchValues;
    if (outSnapshot) {
        *outSnapshot = [CascadeWindowSnapshot snapshotWithBatchValues:values
                                                         forAttributes:attributes];
    }
    return kAXErrorSuccess;
}

CascadeWindowSnapshot *CascadeReadWindowSnapshotIndividually(
    AXUIElementRef element,
    NSArray<NSString *> *attributes,
    CascadeAccessibilityCollector *collector,
    CFTimeInterval deadline,
    BOOL *completed) {
    if (completed) *completed = NO;
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:attributes.count];
    for (NSUInteger i = 0; i < attributes.count; i++) [values addObject:[NSNull null]];

    for (NSUInteger i = 0; i < attributes.count; i++) {
        if (collector &&
            ![collector mayStartReadAtTime:CFAbsoluteTimeGetCurrent() deadline:deadline]) {
            return nil;
        }

        CFTypeRef value = NULL;
        AXError error = AXUIElementCopyAttributeValue(element,
                                                        (__bridge CFStringRef)attributes[i],
                                                        &value);
        if (error == kAXErrorSuccess && value) {
            values[i] = (__bridge_transfer id)value;
        } else if (value) {
            CFRelease(value);
        }
    }

    if (completed) *completed = YES;
    return [CascadeWindowSnapshot snapshotWithBatchValues:values forAttributes:attributes];
}

@interface CascadeAccessibilityCollector ()
@property (nonatomic, strong) NSMutableArray *slots;
@property (nonatomic, assign) BOOL abandoned;
@property (nonatomic, assign) BOOL finished;
- (NSArray<CascadeWindow *> *)snapshotLocked;
@end

@implementation CascadeAccessibilityCollector

- (instancetype)initWithSlotCount:(NSUInteger)slotCount {
    self = [super init];
    if (self) {
        _slots = [NSMutableArray arrayWithCapacity:slotCount];
        for (NSUInteger i = 0; i < slotCount; i++) [_slots addObject:[NSNull null]];
    }
    return self;
}

- (BOOL)mayStartReadAtTime:(CFTimeInterval)now deadline:(CFTimeInterval)deadline {
    @synchronized (self) {
        return CascadeAccessibilityReadAllowed(now, deadline, self.abandoned || self.finished);
    }
}

- (BOOL)publishWindows:(NSArray<CascadeWindow *> *)windows inSlot:(NSUInteger)slot {
    @synchronized (self) {
        if (self.abandoned || self.finished || slot >= self.slots.count) return NO;
        NSArray *stored = [windows copy] ?: @[];
        self.slots[slot] = stored;
        return YES;
    }
}

- (NSArray<CascadeWindow *> *)snapshotLocked {
    NSMutableArray<CascadeWindow *> *result = [NSMutableArray array];
    for (id slot in self.slots) {
        if (slot == [NSNull null]) continue;
        [result addObjectsFromArray:(NSArray<CascadeWindow *> *)slot];
    }
    return [result copy];
}

- (NSArray<CascadeWindow *> *)finish {
    @synchronized (self) {
        self.finished = YES;
        return [self snapshotLocked];
    }
}

- (NSArray<CascadeWindow *> *)abandonAndSnapshot {
    @synchronized (self) {
        self.abandoned = YES;
        self.finished = YES;
        return [self snapshotLocked];
    }
}

- (BOOL)isAbandoned {
    @synchronized (self) {
        return self.abandoned;
    }
}

@end
