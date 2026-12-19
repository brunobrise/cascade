#import <Foundation/Foundation.h>
#import <assert.h>
#import "../src/WindowWatcher.h"

@interface WindowWatcher (MenuHostTesting)
- (BOOL)shouldIgnoreAccessibilityNotification:(NSString *)notification
                                          element:(AXUIElementRef)element
                                              pid:(pid_t)pid;
@end

@interface TestWatcherDelegate : NSObject <WindowWatcherDelegate>
@property (nonatomic, assign) BOOL changeDetected;
@end

@implementation TestWatcherDelegate
- (void)windowWatcherDidDetectChange:(WindowWatcher *)watcher {
    (void)watcher;
    self.changeDetected = YES;
}
@end

static void testMenuHostDestroyedCooldown(void) {
    printf("Running testMenuHostDestroyedCooldown...\n");

    TestWatcherDelegate *delegate = [[TestWatcherDelegate alloc] init];
    WindowWatcher *watcher = [[WindowWatcher alloc] initWithDelegate:delegate];
    pid_t fakePID = 999999;
    NSString *destroyed = (__bridge NSString *)kAXUIElementDestroyedNotification;

    // With no active menu host, an ordinary destroyed event still schedules.
    assert(![watcher shouldIgnoreAccessibilityNotification:destroyed element:NULL pid:fakePID]);

    // A known menu-host pid drops its closing notification, clears the active
    // entry, and starts the short cooldown that absorbs the remaining burst.
    NSMutableSet *active = [watcher valueForKey:@"menuHostPIDs"];
    [active addObject:@(fakePID)];
    assert([watcher shouldIgnoreAccessibilityNotification:destroyed element:NULL pid:fakePID]);
    assert(![[watcher valueForKey:@"menuHostPIDs"] containsObject:@(fakePID)]);
    assert([watcher shouldIgnoreAccessibilityNotification:destroyed element:NULL pid:fakePID]);

    NSMutableDictionary *ignoreUntil = [watcher valueForKey:@"menuHostDestroyedIgnoreUntil"];
    ignoreUntil[@(fakePID)] = @(CFAbsoluteTimeGetCurrent() - 1.0);
    assert(![watcher shouldIgnoreAccessibilityNotification:destroyed element:NULL pid:fakePID]);

    // A normal creation notification without a menu-host element is not filtered.
    NSString *created = (__bridge NSString *)kAXWindowCreatedNotification;
    assert(![watcher shouldIgnoreAccessibilityNotification:created element:NULL pid:fakePID]);

    printf("  [PASS] Menu-host destroyed bursts are dropped and normal notifications still schedule.\n");
}

int main(int argc, const char * argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        printf("Running WindowWatcher tests...\n");

        TestWatcherDelegate *delegate = [[TestWatcherDelegate alloc] init];
        WindowWatcher *watcher = [[WindowWatcher alloc] initWithDelegate:delegate];
        watcher.debounceInterval = 0.05; // 50ms for fast testing

        assert(!watcher.isWatching);

        // 1. Test startWatching
        [watcher startWatching];
        assert(watcher.isWatching);
        printf("  [PASS] startWatching initialized successfully.\n");

        // 2. Test debounced callback
        [watcher scheduleDebouncedChange];
        assert(!delegate.changeDetected); // Not called synchronously

        // Run runloop until debounce timer fires (up to 0.5s timeout)
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.5];
        while (!delegate.changeDetected && [deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
        assert(delegate.changeDetected);
        printf("  [PASS] Debounced lifecycle change callback fired.\n");

        // 3. Test suppression (Cascade apply layout without triggering watcher)
        delegate.changeDetected = NO;
        [watcher performWithoutTriggering:^{
            [watcher scheduleDebouncedChange];
        }];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        assert(!delegate.changeDetected);
        printf("  [PASS] performWithoutTriggering successfully suppressed notification.\n");

        // 4. Test stopWatching
        [watcher stopWatching];
        assert(!watcher.isWatching);
        printf("  [PASS] stopWatching cleaned up observers.\n");

        testMenuHostDestroyedCooldown();

        printf("=== WindowWatcher Tests Passed! ===\n");
    }
    return 0;
}
