#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>

@class CascadeWindow;
@class CascadeWindowSnapshot;
@class CascadeAccessibilityCollector;

// Per-application task budget and collector join bound, in seconds.
FOUNDATION_EXPORT const CFTimeInterval CascadeAccessibilityApplicationReadBudget;
FOUNDATION_EXPORT const CFTimeInterval CascadeAccessibilityCollectorJoinTimeout;

// True only while the caller's read deadline has not passed and the collector has
// not been abandoned (or finished). The deadline is exclusive.
FOUNDATION_EXPORT BOOL CascadeAccessibilityReadAllowed(CFTimeInterval now,
                                                       CFTimeInterval deadline,
                                                       BOOL abandoned);

// A size read-back only observes the result of a size write.
FOUNDATION_EXPORT BOOL CascadeShouldReadBackSizeAfterSizeWrite(BOOL sizeChanged);

// One write lane per distinct PID, in first-appearance order, with each lane's
// windows in original index order.
FOUNDATION_EXPORT NSArray<NSArray<CascadeWindow *> *> *CascadeGroupWindowsByPID(
    NSArray<CascadeWindow *> *windows);

// Whether a window or lane will issue at least one frame write, using the same
// position/size/final-clamp decisions as applyLayoutToWindows:restackZ:.
FOUNDATION_EXPORT BOOL CascadeWindowNeedsFrameWrite(CascadeWindow *window,
                                                    CGRect fallbackUsableFrame);
FOUNDATION_EXPORT BOOL CascadeLaneNeedsFrameWrite(NSArray<CascadeWindow *> *windows,
                                                  CGRect fallbackUsableFrame);
FOUNDATION_EXPORT CGRect CascadeClampedFrameForTargetFrame(CGRect targetFrame,
                                                           CGSize actualSize,
                                                           CGRect usableFrame);

// Only a true CFBoolean permits the temporary AXEnhancedUserInterface disable.
FOUNDATION_EXPORT BOOL CascadeShouldDisableEnhancedUserInterface(CFTypeRef value);

// A non-empty list whose every role is AXMenu describes a menu-host surface.
FOUNDATION_EXPORT BOOL CascadeChildRolesAreMenuOnly(NSArray *childRoles);

// Fixed, ordered attribute arrays used by the batch requests. Window snapshots use
// [subrole, minimized, title, position, size]; focused-window snapshots use
// [title, position, size].
FOUNDATION_EXPORT NSArray<NSString *> *CascadeWindowSnapshotAttributeNames(void);
FOUNDATION_EXPORT NSArray<NSString *> *CascadeFocusedWindowSnapshotAttributeNames(void);

// Immutable, validated view of one window's snapshot. A missing, CFNull, AXError,
// malformed, or truncated field takes the same default as a failed individual read.
@interface CascadeWindowSnapshot : NSObject
@property (nonatomic, copy, readonly) NSString *subrole;
@property (nonatomic, assign, readonly, getter=isMinimized) BOOL minimized;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, assign, readonly) CGPoint position;
@property (nonatomic, assign, readonly) CGSize size;

+ (instancetype)snapshotWithBatchValues:(NSArray *)values
                           forAttributes:(NSArray<NSString *> *)attributes;
@end

// The standard-window qualification plus the menu-host exclusion decision.
FOUNDATION_EXPORT BOOL CascadeWindowSnapshotQualifiesForCascade(CascadeWindowSnapshot *snapshot,
                                                                BOOL isMenuHost);

// Reads a window's direct children and returns YES only when the window has at
// least one child and every child is AXMenu. Untitled standard windows use this
// to reject menu-host surfaces such as Telegram's contextual-menu window.
FOUNDATION_EXPORT BOOL CascadeWindowHasOnlyMenuChildren(AXUIElementRef window,
                                                        CascadeAccessibilityCollector *collector,
                                                        CFTimeInterval deadline);

// Direct classification used by watcher notifications, where no window snapshot
// has been taken. A menu host is an untitled AXStandardWindow with only AXMenu children.
FOUNDATION_EXPORT BOOL CascadeElementIsMenuHostWindow(AXUIElementRef window);

// Scans an application's current accessibility windows for a menu host.
FOUNDATION_EXPORT BOOL CascadeApplicationHasMenuHostWindow(pid_t pid);

// Performs AXUIElementCopyMultipleAttributeValues with options = 0 and parses a
// successful positional response. A batch error is returned for the caller to handle.
FOUNDATION_EXPORT AXError CascadeCopyWindowSnapshot(AXUIElementRef element,
                                                    NSArray<NSString *> *attributes,
                                                    CascadeWindowSnapshot **outSnapshot);

// Repeats the requested attribute reads one at a time, checking the shared collector
// before every call. Sets *completed to NO if the budget or abandonment denies a read.
FOUNDATION_EXPORT CascadeWindowSnapshot *CascadeReadWindowSnapshotIndividually(
    AXUIElementRef element,
    NSArray<NSString *> *attributes,
    CascadeAccessibilityCollector *collector,
    CFTimeInterval deadline,
    BOOL *completed);

// Lock-protected slot collector shared by production application tasks and by tests
// that simulate finishers. Slots are combined in application (slot) order.
@interface CascadeAccessibilityCollector : NSObject
- (instancetype)initWithSlotCount:(NSUInteger)slotCount;
- (BOOL)mayStartReadAtTime:(CFTimeInterval)now deadline:(CFTimeInterval)deadline;
- (BOOL)publishWindows:(NSArray<CascadeWindow *> *)windows inSlot:(NSUInteger)slot;
- (NSArray<CascadeWindow *> *)finish;
- (NSArray<CascadeWindow *> *)abandonAndSnapshot;
- (BOOL)isAbandoned;
@end
