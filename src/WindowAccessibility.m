#import "WindowAccessibility.h"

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
