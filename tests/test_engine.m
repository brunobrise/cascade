#import <Foundation/Foundation.h>
#import <assert.h>
#import "../src/WindowEngine.h"
#import "../src/WindowAccessibility.h"

// Helper to construct mock CascadeWindow
static CascadeWindow *makeMockWindow(NSString *name, CGFloat x, CGFloat y, CGFloat w, CGFloat h, NSInteger zRank) {
    CascadeWindow *win = [[CascadeWindow alloc] init];
    win.appName = name;
    win.title = [NSString stringWithFormat:@"%@ Window", name];
    win.pid = (pid_t)(abs((int)[name hash]) % 9000 + 1000);
    win.currentFrame = CGRectMake(x, y, w, h);
    win.zRank = zRank;
    return win;
}

static void testTwoWindowLayout() {
    printf("Running testTwoWindowLayout...\n");
    NSMutableArray *wins = [NSMutableArray array];
    [wins addObject:makeMockWindow(@"Slack", 100, 100, 800, 600, 1)];
    [wins addObject:makeMockWindow(@"Chrome", 200, 200, 800, 600, 2)];

    CGFloat delta = 40.0;
    NSArray<CascadeWindow *> *planned = [CascadeEngine calculateLayoutForWindows:wins orderMode:CascadeOrderModeMRU delta:delta];

    assert(planned.count == 2);
    CGFloat topInset = 0;
    CGRect usable = [CascadeEngine usableScreenFrameWithTopInset:&topInset];

    CascadeWindow *w1 = planned[0];
    CascadeWindow *w2 = planned[1];

    // Slack was zRank 1 (MRU), so it is first
    assert([w1.appName isEqualToString:@"Slack"]);
    assert([w2.appName isEqualToString:@"Chrome"]);

    // Opposed edge widths must be usableW - delta
    assert(fabs(w1.targetFrame.size.width - (usable.size.width - delta)) < 0.01);
    assert(fabs(w2.targetFrame.size.width - (usable.size.width - delta)) < 0.01);
    assert(fabs(w1.targetFrame.size.height - usable.size.height) < 0.01);
    assert(fabs(w2.targetFrame.size.height - usable.size.height) < 0.01);

    // Offsets
    assert(fabs(w1.targetFrame.origin.x - usable.origin.x) < 0.01);
    assert(fabs(w2.targetFrame.origin.x - (usable.origin.x + delta)) < 0.01);

    printf("  [PASS] testTwoWindowLayout passed.\n");
}

static void testCascadeTabDisjointness() {
    printf("Running testCascadeTabDisjointness (N=5)...\n");
    NSMutableArray *wins = [NSMutableArray array];
    [wins addObject:makeMockWindow(@"AppA", 0, 0, 500, 500, 1)];
    [wins addObject:makeMockWindow(@"AppB", 0, 0, 500, 500, 2)];
    [wins addObject:makeMockWindow(@"AppC", 0, 0, 500, 500, 3)];
    [wins addObject:makeMockWindow(@"AppD", 0, 0, 500, 500, 4)];
    [wins addObject:makeMockWindow(@"AppE", 0, 0, 500, 500, 5)];

    CGFloat delta = 45.0;
    NSArray<CascadeWindow *> *planned = [CascadeEngine calculateLayoutForWindows:wins orderMode:CascadeOrderModeMRU delta:delta];
    assert(planned.count == 5);

    // Verify mathematical theorem:
    // For every window i, its top-right tab P_i must NOT intersect any other window j != i
    for (NSUInteger i = 0; i < planned.count; i++) {
        CGRect tf_i = planned[i].targetFrame;
        // Top-right tab of size (delta - 1) to check open interior
        CGRect tab_i = CGRectMake(tf_i.origin.x + tf_i.size.width - delta + 1,
                                  tf_i.origin.y + 1,
                                  delta - 2,
                                  delta - 2);

        for (NSUInteger j = 0; j < planned.count; j++) {
            if (i == j) continue;
            CGRect tf_j = planned[j].targetFrame;
            BOOL intersects = CGRectIntersectsRect(tab_i, tf_j);
            if (intersects) {
                printf("  [FAIL] Window %lu tab intersects Window %lu!\n", i, j);
                printf("         Tab %lu: %.1f,%.1f %.1fx%.1f\n", i, tab_i.origin.x, tab_i.origin.y, tab_i.size.width, tab_i.size.height);
                printf("         Win %lu: %.1f,%.1f %.1fx%.1f\n", j, tf_j.origin.x, tf_j.origin.y, tf_j.size.width, tf_j.size.height);
                assert(!intersects);
            }
        }
    }
    printf("  [PASS] Mathematical invariant verified: All 5 tabs are mutually disjoint!\n");
}

static void testSortingModes() {
    printf("Running testSortingModes...\n");
    NSMutableArray *wins = [NSMutableArray array];
    [wins addObject:makeMockWindow(@"Slack", 500, 0, 400, 400, 3)];
    [wins addObject:makeMockWindow(@"Chrome", 100, 0, 400, 400, 1)];
    [wins addObject:makeMockWindow(@"Antigravity", 300, 0, 400, 400, 2)];

    // 1. Test MRU: Chrome (zRank 1) -> Antigravity (2) -> Slack (3)
    NSArray<CascadeWindow *> *mru = [CascadeEngine calculateLayoutForWindows:wins orderMode:CascadeOrderModeMRU delta:40];
    assert([mru[0].appName isEqualToString:@"Chrome"]);
    assert([mru[1].appName isEqualToString:@"Antigravity"]);
    assert([mru[2].appName isEqualToString:@"Slack"]);

    // 2. Test Spatial (X position): Chrome (x=100) -> Antigravity (x=300) -> Slack (x=500)
    NSArray<CascadeWindow *> *spatial = [CascadeEngine calculateLayoutForWindows:wins orderMode:CascadeOrderModeSpatial delta:40];
    assert([spatial[0].appName isEqualToString:@"Chrome"]);
    assert([spatial[1].appName isEqualToString:@"Antigravity"]);
    assert([spatial[2].appName isEqualToString:@"Slack"]);

    // 3. Test Alphabetical: Antigravity -> Chrome -> Slack
    NSArray<CascadeWindow *> *alpha = [CascadeEngine calculateLayoutForWindows:wins orderMode:CascadeOrderModeAlphabetical delta:40];
    assert([alpha[0].appName isEqualToString:@"Antigravity"]);
    assert([alpha[1].appName isEqualToString:@"Chrome"]);
    assert([alpha[2].appName isEqualToString:@"Slack"]);

    printf("  [PASS] All 3 sorting modes correctly ordered.\n");
}

static void testOrderPreservationOnWindowClose() {
    printf("Running testOrderPreservationOnWindowClose...\n");
    CascadeWindow *winA = makeMockWindow(@"Editor", 0, 0, 800, 600, 1);
    CascadeWindow *winB = makeMockWindow(@"Browser", 100, 100, 800, 600, 2);
    CascadeWindow *winC = makeMockWindow(@"Terminal", 200, 200, 800, 600, 3);

    // Initial established order: Editor -> Browser -> Terminal
    NSArray<CascadeWindow *> *initialOrder = @[winA, winB, winC];
    NSArray<CascadeWindow *> *baseline = [CascadeEngine calculateLayoutForWindows:initialOrder
                                                                        orderMode:CascadeOrderModeMRU
                                                                            delta:40.0];
    assert(baseline.count == 3);
    assert([baseline[0].appName isEqualToString:@"Editor"]);
    assert([baseline[1].appName isEqualToString:@"Browser"]);
    assert([baseline[2].appName isEqualToString:@"Terminal"]);

    // Event: Browser is closed/minimized. Terminal is now frontmost (zRank 1).
    CascadeWindow *winC_active = makeMockWindow(@"Terminal", 200, 200, 800, 600, 1);
    CascadeWindow *winA_back = makeMockWindow(@"Editor", 0, 0, 800, 600, 2);
    NSArray<CascadeWindow *> *currentWindows = @[winC_active, winA_back];

    // Preserving order must keep Editor at slot 0 and Terminal at slot 1
    NSArray<CascadeWindow *> *preserved = [CascadeEngine calculateLayoutForWindows:currentWindows
                                                              preservingOrderFrom:baseline
                                                                            delta:40.0];
    assert(preserved.count == 2);
    assert([preserved[0].appName isEqualToString:@"Editor"]);
    assert([preserved[1].appName isEqualToString:@"Terminal"]);

    // Windows must expand to 2-window dimensions (usableW - delta)
    CGFloat topInset = 0;
    CGRect usable = [CascadeEngine usableScreenFrameWithTopInset:&topInset];
    assert(fabs(preserved[0].targetFrame.size.width - (usable.size.width - 40.0)) < 0.01);
    assert(fabs(preserved[1].targetFrame.size.width - (usable.size.width - 40.0)) < 0.01);
    printf("  [PASS] Order preserved on window close and size recalculated.\n");
}

static void testOrderPreservationOnNewWindow() {
    printf("Running testOrderPreservationOnNewWindow...\n");
    CascadeWindow *winA = makeMockWindow(@"Editor", 0, 0, 800, 600, 1);
    CascadeWindow *winC = makeMockWindow(@"Terminal", 200, 200, 800, 600, 2);

    NSArray<CascadeWindow *> *baseline = [CascadeEngine calculateLayoutForWindows:@[winA, winC]
                                                                        orderMode:CascadeOrderModeMRU
                                                                            delta:40.0];

    // Event: New window (Slack) opens and becomes frontmost (zRank 1)
    CascadeWindow *winD_new = makeMockWindow(@"Slack", 50, 50, 400, 400, 1);
    CascadeWindow *winA_curr = makeMockWindow(@"Editor", 0, 0, 800, 600, 2);
    CascadeWindow *winC_curr = makeMockWindow(@"Terminal", 200, 200, 800, 600, 3);
    NSArray<CascadeWindow *> *currentWindows = @[winD_new, winA_curr, winC_curr];

    NSArray<CascadeWindow *> *preserved = [CascadeEngine calculateLayoutForWindows:currentWindows
                                                              preservingOrderFrom:baseline
                                                                            delta:40.0];
    assert(preserved.count == 3);
    // Existing windows retain relative order: Editor (0), Terminal (1), Slack (2 appended)
    assert([preserved[0].appName isEqualToString:@"Editor"]);
    assert([preserved[1].appName isEqualToString:@"Terminal"]);
    assert([preserved[2].appName isEqualToString:@"Slack"]);

    printf("  [PASS] Existing order preserved when new window opens.\n");
}

static void testOrderPreservationOnResize() {
    printf("Running testOrderPreservationOnResize...\n");
    CascadeWindow *winA = makeMockWindow(@"Editor", 0, 0, 800, 600, 1);
    CascadeWindow *winB = makeMockWindow(@"Browser", 100, 100, 800, 600, 2);
    CascadeWindow *winC = makeMockWindow(@"Terminal", 200, 200, 800, 600, 3);

    NSArray<CascadeWindow *> *baseline = [CascadeEngine calculateLayoutForWindows:@[winA, winB, winC]
                                                                        orderMode:CascadeOrderModeMRU
                                                                            delta:40.0];

    // Event: Browser resized manually by user, bringing it to front
    CascadeWindow *winB_resized = makeMockWindow(@"Browser", 50, 50, 1200, 900, 1);
    CascadeWindow *winA_curr = makeMockWindow(@"Editor", 0, 0, 800, 600, 2);
    CascadeWindow *winC_curr = makeMockWindow(@"Terminal", 200, 200, 800, 600, 3);
    NSArray<CascadeWindow *> *currentWindows = @[winB_resized, winA_curr, winC_curr];

    NSArray<CascadeWindow *> *preserved = [CascadeEngine calculateLayoutForWindows:currentWindows
                                                              preservingOrderFrom:baseline
                                                                            delta:40.0];
    assert(preserved.count == 3);
    assert([preserved[0].appName isEqualToString:@"Editor"]);
    assert([preserved[1].appName isEqualToString:@"Browser"]);
    assert([preserved[2].appName isEqualToString:@"Terminal"]);

    // All windows must have uniform cascade dimensions
    assert(fabs(preserved[0].targetFrame.size.width - preserved[1].targetFrame.size.width) < 0.01);
    assert(fabs(preserved[1].targetFrame.size.width - preserved[2].targetFrame.size.width) < 0.01);

    printf("  [PASS] Order preserved on resize event.\n");
}

static void testPreferredAppOrderSorting() {
    printf("Running testPreferredAppOrderSorting...\n");
    CascadeWindow *wSlack = makeMockWindow(@"Slack", 0, 0, 800, 600, 1);
    CascadeWindow *wChrome1 = makeMockWindow(@"Google Chrome", 0, 0, 800, 600, 2);
    CascadeWindow *wChrome2 = makeMockWindow(@"Google Chrome", 0, 0, 800, 600, 4);
    CascadeWindow *wCursor = makeMockWindow(@"Cursor", 0, 0, 800, 600, 3);
    CascadeWindow *wTerminal = makeMockWindow(@"Terminal", 0, 0, 800, 600, 5);

    NSArray<NSString *> *preferred = @[@"Cursor", @"Chrome", @"Terminal"];
    NSArray<CascadeWindow *> *windows = @[wSlack, wChrome1, wChrome2, wCursor, wTerminal];

    NSArray<CascadeWindow *> *planned = [CascadeEngine calculateLayoutForWindows:windows
                                                                       orderMode:CascadeOrderModeCustom
                                                                  preferredOrder:preferred
                                                                           delta:40.0];
    assert(planned.count == 5);
    // 1. Cursor is rank 0
    assert([planned[0].appName isEqualToString:@"Cursor"]);
    // 2. Chrome is rank 1 (Chrome 1 has zRank 2, Chrome 2 has zRank 4)
    assert([planned[1].appName isEqualToString:@"Google Chrome"] && planned[1].zRank == 2);
    assert([planned[2].appName isEqualToString:@"Google Chrome"] && planned[2].zRank == 4);
    // 3. Terminal is rank 2
    assert([planned[3].appName isEqualToString:@"Terminal"]);
    // 4. Slack is unlisted, so placed last
    assert([planned[4].appName isEqualToString:@"Slack"]);

    // 5. Bidirectional substring matching: preferred has "Visual Studio Code" and app is "Code"
    CascadeWindow *wCode = makeMockWindow(@"Code", 0, 0, 800, 600, 6);
    NSArray<CascadeWindow *> *plannedCode = [CascadeEngine calculateLayoutForWindows:@[wSlack, wCode]
                                                                           orderMode:CascadeOrderModeCustom
                                                                      preferredOrder:@[@"Visual Studio Code"]
                                                                               delta:40.0];
    assert([plannedCode[0].appName isEqualToString:@"Code"]);

    // 6. Preserving order with empty previousOrder falls back to savedOrderMode
    CascadeOrderMode savedMode = [CascadeEngine savedOrderMode];
    [CascadeEngine saveOrderMode:CascadeOrderModeAlphabetical];
    NSArray<CascadeWindow *> *fallbackAlpha = [CascadeEngine calculateLayoutForWindows:@[wTerminal, wCursor]
                                                                   preservingOrderFrom:@[]
                                                                                 delta:40.0];
    assert([fallbackAlpha[0].appName isEqualToString:@"Cursor"]);
    assert([fallbackAlpha[1].appName isEqualToString:@"Terminal"]);
    [CascadeEngine saveOrderMode:savedMode];

    printf("  [PASS] Preferred app order sorting verified with substring and tie-breakers.\n");
}

static void testPreferencesPersistence() {
    printf("Running testPreferencesPersistence...\n");

    // 0. Backup original user preferences to avoid clobbering during make test / install
    CascadeOrderMode origMode = [CascadeEngine savedOrderMode];
    CGFloat origDelta = [CascadeEngine savedDelta];
    BOOL origRestack = [CascadeEngine savedRestackZOrder];
    BOOL origAuto = [CascadeEngine savedAutoRearrange];
    NSArray<NSString *> *origApps = [CascadeEngine preferredAppOrder];
    NSArray<NSDictionary<NSString *, NSString *> *> *origOrder = [CascadeEngine savedEstablishedWindowOrder];

    // 1. Order mode
    [CascadeEngine saveOrderMode:CascadeOrderModeCustom];
    assert([CascadeEngine savedOrderMode] == CascadeOrderModeCustom);
    [CascadeEngine saveOrderMode:CascadeOrderModeSpatial];
    assert([CascadeEngine savedOrderMode] == CascadeOrderModeSpatial);

    // 2. Delta
    [CascadeEngine saveDelta:55.0];
    assert(fabs([CascadeEngine savedDelta] - 55.0) < 0.001);
    [CascadeEngine saveDelta:40.0];
    assert(fabs([CascadeEngine savedDelta] - 40.0) < 0.001);

    // 3. Restack Z-Order
    [CascadeEngine saveRestackZOrder:NO];
    assert([CascadeEngine savedRestackZOrder] == NO);
    [CascadeEngine saveRestackZOrder:YES];
    assert([CascadeEngine savedRestackZOrder] == YES);

    // 4. Auto-Rearrange
    [CascadeEngine saveAutoRearrange:YES];
    assert([CascadeEngine savedAutoRearrange] == YES);
    [CascadeEngine saveAutoRearrange:NO];
    assert([CascadeEngine savedAutoRearrange] == NO);

    // 5. Preferred App Order
    NSArray<NSString *> *order = @[@"Cursor", @"Terminal", @"Chrome"];
    [CascadeEngine setPreferredAppOrder:order];
    NSArray<NSString *> *retrieved = [CascadeEngine preferredAppOrder];
    assert(retrieved.count == 3);
    assert([retrieved[0] isEqualToString:@"Cursor"]);
    assert([retrieved[1] isEqualToString:@"Terminal"]);
    assert([retrieved[2] isEqualToString:@"Chrome"]);

    // 6. Established Window Order persistence and matching
    CascadeWindow *mw1 = makeMockWindow(@"Editor", 0, 0, 800, 600, 1);
    CascadeWindow *mw2 = makeMockWindow(@"Browser", 0, 0, 800, 600, 2);
    [CascadeEngine saveEstablishedWindowOrder:@[mw1, mw2]];
    NSArray *savedW = [CascadeEngine savedEstablishedWindowOrder];
    assert(savedW.count == 2);
    assert([savedW[0][@"appName"] isEqualToString:@"Editor"]);
    assert([savedW[1][@"appName"] isEqualToString:@"Browser"]);

    CascadeWindow *cur1 = makeMockWindow(@"Browser", 100, 100, 800, 600, 5);
    CascadeWindow *cur2 = makeMockWindow(@"Editor", 200, 200, 800, 600, 6);
    NSArray<CascadeWindow *> *matched = [CascadeEngine matchWindows:@[cur1, cur2] withSavedDescriptors:savedW];
    assert(matched.count == 2);
    assert([matched[0].appName isEqualToString:@"Editor"]);
    assert([matched[1].appName isEqualToString:@"Browser"]);

    // 7. Restore original user preferences cleanly
    [CascadeEngine saveOrderMode:origMode];
    [CascadeEngine saveDelta:origDelta];
    [CascadeEngine saveRestackZOrder:origRestack];
    [CascadeEngine saveAutoRearrange:origAuto];
    [CascadeEngine setPreferredAppOrder:origApps];
    NSUserDefaults *defs = [CascadeEngine userDefaults];
    if (origOrder && origOrder.count > 0) {
        [defs setObject:origOrder forKey:@"establishedWindowOrder"];
    } else {
        [defs removeObjectForKey:@"establishedWindowOrder"];
    }
    [defs synchronize];

    printf("  [PASS] All user preferences round-trip and persist without clobbering live settings.\n");
}

// A window that only moved is already at the origin the clamp asks for; re-writing it is a
// wasted accessibility round trip, which Chromium-based windows bill at 2-25 ms per write.
static void testPositionWriteDecision(void) {
    printf("Running testPositionWriteDecision...\n");

    // Move-only window that landed exactly on target: no second write needed.
    assert(![CascadeEngine shouldWritePositionFromEffectiveOrigin:CGPointMake(1706, 30)
                                                    clampedOrigin:CGPointMake(1706, 30)
                                                      sizeChanged:NO]);
    // Sub-point differences must be tolerated, matching the 1 pt tolerance used elsewhere.
    assert(![CascadeEngine shouldWritePositionFromEffectiveOrigin:CGPointMake(1706, 30)
                                                    clampedOrigin:CGPointMake(1706.4, 30.6)
                                                      sizeChanged:NO]);
    // Move-only window whose clamp shifted the origin (edge protection): must write.
    assert([CascadeEngine shouldWritePositionFromEffectiveOrigin:CGPointMake(1706, 30)
                                                   clampedOrigin:CGPointMake(1600, 30)
                                                     sizeChanged:NO]);
    // A resize always re-asserts, even when the origin is already correct.
    assert([CascadeEngine shouldWritePositionFromEffectiveOrigin:CGPointMake(1706, 30)
                                                   clampedOrigin:CGPointMake(1706, 30)
                                                     sizeChanged:YES]);

    printf("  [PASS] Position re-write is skipped for move-only windows and kept for resizes.\n");
}

static id makeAXPointValue(CGPoint point) {
    AXValueRef value = AXValueCreate(kAXValueTypeCGPoint, &point);
    assert(value != NULL);
    return CFBridgingRelease(value);
}

static id makeAXSizeValue(CGSize size) {
    AXValueRef value = AXValueCreate(kAXValueTypeCGSize, &size);
    assert(value != NULL);
    return CFBridgingRelease(value);
}

static id makeAXErrorValue(AXError error) {
    AXValueRef value = AXValueCreate(kAXValueTypeAXError, &error);
    assert(value != NULL);
    return CFBridgingRelease(value);
}

static void assertWindowSnapshotDefaults(CascadeWindowSnapshot *snapshot) {
    assert([snapshot.subrole isEqualToString:@""]);
    assert(!snapshot.minimized);
    assert([snapshot.title isEqualToString:@""]);
    assert(snapshot.position.x == 0 && snapshot.position.y == 0);
    assert(snapshot.size.width == 0 && snapshot.size.height == 0);
}

// Batch responses are positional, but the parser keys fields by the requested attribute
// name so the five-field enumeration and three-field focused-window requests both work.
static void testWindowSnapshotBatchParsing(void) {
    printf("Running testWindowSnapshotBatchParsing...\n");

    NSArray<NSString *> *attributes = CascadeWindowSnapshotAttributeNames();
    assert(attributes.count == 5);
    assert([attributes[0] isEqualToString:(__bridge NSString *)kAXSubroleAttribute]);
    assert([attributes[1] isEqualToString:(__bridge NSString *)kAXMinimizedAttribute]);
    assert([attributes[2] isEqualToString:(__bridge NSString *)kAXTitleAttribute]);
    assert([attributes[3] isEqualToString:(__bridge NSString *)kAXPositionAttribute]);
    assert([attributes[4] isEqualToString:(__bridge NSString *)kAXSizeAttribute]);

    NSArray *validValues = @[
        @"AXStandardWindow",
        (__bridge id)kCFBooleanTrue,
        @"Window Title",
        makeAXPointValue(CGPointMake(12, 34)),
        makeAXSizeValue(CGSizeMake(640, 480))
    ];
    CascadeWindowSnapshot *snapshot =
        [CascadeWindowSnapshot snapshotWithBatchValues:validValues forAttributes:attributes];
    assert([snapshot.subrole isEqualToString:@"AXStandardWindow"]);
    assert(snapshot.minimized);
    assert([snapshot.title isEqualToString:@"Window Title"]);
    assert(snapshot.position.x == 12 && snapshot.position.y == 34);
    assert(snapshot.size.width == 640 && snapshot.size.height == 480);

    NSArray<NSString *> *focusedAttributes = CascadeFocusedWindowSnapshotAttributeNames();
    assert(focusedAttributes.count == 3);
    assert([focusedAttributes[0] isEqualToString:(__bridge NSString *)kAXTitleAttribute]);
    assert([focusedAttributes[1] isEqualToString:(__bridge NSString *)kAXPositionAttribute]);
    assert([focusedAttributes[2] isEqualToString:(__bridge NSString *)kAXSizeAttribute]);

    NSArray *focusedValues = @[
        @"Focused Window",
        makeAXPointValue(CGPointMake(-20, 45)),
        makeAXSizeValue(CGSizeMake(800, 600))
    ];
    CascadeWindowSnapshot *focused =
        [CascadeWindowSnapshot snapshotWithBatchValues:focusedValues forAttributes:focusedAttributes];
    assert([focused.subrole isEqualToString:@""]);
    assert(!focused.minimized);
    assert([focused.title isEqualToString:@"Focused Window"]);
    assert(focused.position.x == -20 && focused.position.y == 45);
    assert(focused.size.width == 800 && focused.size.height == 600);

    for (NSUInteger index = 0; index < focusedValues.count; index++) {
        NSMutableArray *nullValues = [focusedValues mutableCopy];
        nullValues[index] = (__bridge id)kCFNull;
        CascadeWindowSnapshot *nullFocused =
            [CascadeWindowSnapshot snapshotWithBatchValues:nullValues forAttributes:focusedAttributes];
        if (index == 0) assert([nullFocused.title isEqualToString:@""]);
        if (index == 1) assert(nullFocused.position.x == 0 && nullFocused.position.y == 0);
        if (index == 2) assert(nullFocused.size.width == 0 && nullFocused.size.height == 0);

        NSMutableArray *errorValues = [focusedValues mutableCopy];
        errorValues[index] = makeAXErrorValue(kAXErrorNoValue);
        CascadeWindowSnapshot *errorFocused =
            [CascadeWindowSnapshot snapshotWithBatchValues:errorValues forAttributes:focusedAttributes];
        if (index == 0) assert([errorFocused.title isEqualToString:@""]);
        if (index == 1) assert(errorFocused.position.x == 0 && errorFocused.position.y == 0);
        if (index == 2) assert(errorFocused.size.width == 0 && errorFocused.size.height == 0);
    }

    // CFNull and an AXValue carrying AXError are failed/missing fields, not values.
    for (NSUInteger index = 0; index < validValues.count; index++) {
        NSMutableArray *nullValues = [validValues mutableCopy];
        nullValues[index] = (__bridge id)kCFNull;
        CascadeWindowSnapshot *nullSnapshot =
            [CascadeWindowSnapshot snapshotWithBatchValues:nullValues forAttributes:attributes];
        if (index == 0) assert([nullSnapshot.subrole isEqualToString:@""]);
        if (index == 0) assert([nullSnapshot.title isEqualToString:@"Window Title"]);
        if (index == 1) assert(!nullSnapshot.minimized);
        if (index == 2) assert([nullSnapshot.title isEqualToString:@""]);
        if (index == 3) assert(nullSnapshot.position.x == 0 && nullSnapshot.position.y == 0);
        if (index == 4) assert(nullSnapshot.size.width == 0 && nullSnapshot.size.height == 0);

        NSMutableArray *errorValues = [validValues mutableCopy];
        errorValues[index] = makeAXErrorValue(kAXErrorNoValue);
        CascadeWindowSnapshot *errorSnapshot =
            [CascadeWindowSnapshot snapshotWithBatchValues:errorValues forAttributes:attributes];
        if (index == 0) assert([errorSnapshot.subrole isEqualToString:@""]);
        if (index == 1) assert(!errorSnapshot.minimized);
        if (index == 2) assert([errorSnapshot.title isEqualToString:@""]);
        if (index == 3) assert(errorSnapshot.position.x == 0 && errorSnapshot.position.y == 0);
        if (index == 4) assert(errorSnapshot.size.width == 0 && errorSnapshot.size.height == 0);
    }

    // The individual fallback fills unread positions with [NSNull null], not kCFNull.
    NSMutableArray *nsNullValues = [validValues mutableCopy];
    nsNullValues[2] = [NSNull null];
    nsNullValues[4] = [NSNull null];
    CascadeWindowSnapshot *nsNullSnapshot =
        [CascadeWindowSnapshot snapshotWithBatchValues:nsNullValues forAttributes:attributes];
    assert([nsNullSnapshot.subrole isEqualToString:@"AXStandardWindow"]);
    assert([nsNullSnapshot.title isEqualToString:@""]);
    assert(nsNullSnapshot.position.x == 12 && nsNullSnapshot.position.y == 34);
    assert(nsNullSnapshot.size.width == 0 && nsNullSnapshot.size.height == 0);

    NSMutableArray *focusedNSNullValues = [focusedValues mutableCopy];
    focusedNSNullValues[0] = [NSNull null];
    focusedNSNullValues[1] = [NSNull null];
    CascadeWindowSnapshot *focusedNSNull =
        [CascadeWindowSnapshot snapshotWithBatchValues:focusedNSNullValues
                                         forAttributes:focusedAttributes];
    assert([focusedNSNull.title isEqualToString:@""]);
    assert(focusedNSNull.position.x == 0 && focusedNSNull.position.y == 0);
    assert(focusedNSNull.size.width == 800 && focusedNSNull.size.height == 600);

    // Wrong CF types for each field are rejected before casting.
    NSArray *wrongTypes = @[
        @42,
        @42,
        (__bridge id)kCFBooleanTrue,
        @"not a point",
        @42
    ];
    for (NSUInteger index = 0; index < validValues.count; index++) {
        NSMutableArray *badValues = [validValues mutableCopy];
        badValues[index] = wrongTypes[index];
        CascadeWindowSnapshot *badSnapshot =
            [CascadeWindowSnapshot snapshotWithBatchValues:badValues forAttributes:attributes];
        if (index == 0) assert([badSnapshot.subrole isEqualToString:@""]);
        if (index == 1) assert(!badSnapshot.minimized);
        if (index == 2) assert([badSnapshot.title isEqualToString:@""]);
        if (index == 3) assert(badSnapshot.position.x == 0 && badSnapshot.position.y == 0);
        if (index == 4) assert(badSnapshot.size.width == 0 && badSnapshot.size.height == 0);
    }

    NSArray *focusedWrongTypes = @[@42, @"not a point", @42];
    for (NSUInteger index = 0; index < focusedValues.count; index++) {
        NSMutableArray *badValues = [focusedValues mutableCopy];
        badValues[index] = focusedWrongTypes[index];
        CascadeWindowSnapshot *badFocused =
            [CascadeWindowSnapshot snapshotWithBatchValues:badValues forAttributes:focusedAttributes];
        if (index == 0) assert([badFocused.title isEqualToString:@""]);
        if (index == 1) assert(badFocused.position.x == 0 && badFocused.position.y == 0);
        if (index == 2) assert(badFocused.size.width == 0 && badFocused.size.height == 0);
    }

    // The opposite geometry AXValue subtype is malformed as well.
    NSMutableArray *wrongPositionSubtype = [validValues mutableCopy];
    wrongPositionSubtype[3] = makeAXSizeValue(CGSizeMake(10, 20));
    CascadeWindowSnapshot *badPosition =
        [CascadeWindowSnapshot snapshotWithBatchValues:wrongPositionSubtype forAttributes:attributes];
    assert(badPosition.position.x == 0 && badPosition.position.y == 0);
    assert(badPosition.size.width == 640 && badPosition.size.height == 480);

    NSMutableArray *wrongSizeSubtype = [validValues mutableCopy];
    wrongSizeSubtype[4] = makeAXPointValue(CGPointMake(10, 20));
    CascadeWindowSnapshot *badSize =
        [CascadeWindowSnapshot snapshotWithBatchValues:wrongSizeSubtype forAttributes:attributes];
    assert(badSize.position.x == 12 && badSize.position.y == 34);
    assert(badSize.size.width == 0 && badSize.size.height == 0);

    NSMutableArray *wrongFocusedPositionSubtype = [focusedValues mutableCopy];
    wrongFocusedPositionSubtype[1] = makeAXSizeValue(CGSizeMake(10, 20));
    CascadeWindowSnapshot *badFocusedPosition =
        [CascadeWindowSnapshot snapshotWithBatchValues:wrongFocusedPositionSubtype
                                        forAttributes:focusedAttributes];
    assert(badFocusedPosition.position.x == 0 && badFocusedPosition.position.y == 0);

    NSMutableArray *wrongFocusedSizeSubtype = [focusedValues mutableCopy];
    wrongFocusedSizeSubtype[2] = makeAXPointValue(CGPointMake(10, 20));
    CascadeWindowSnapshot *badFocusedSize =
        [CascadeWindowSnapshot snapshotWithBatchValues:wrongFocusedSizeSubtype
                                        forAttributes:focusedAttributes];
    assert(badFocusedSize.size.width == 0 && badFocusedSize.size.height == 0);

    // A short positional array leaves the remaining fields at failed-read defaults.
    CascadeWindowSnapshot *shortSnapshot =
        [CascadeWindowSnapshot snapshotWithBatchValues:@[@"AXStandardWindow", (__bridge id)kCFBooleanFalse]
                                         forAttributes:attributes];
    assert([shortSnapshot.subrole isEqualToString:@"AXStandardWindow"]);
    assert(!shortSnapshot.minimized);
    assert([shortSnapshot.title isEqualToString:@""]);
    assert(shortSnapshot.position.x == 0 && shortSnapshot.position.y == 0);
    assert(shortSnapshot.size.width == 0 && shortSnapshot.size.height == 0);
    assertWindowSnapshotDefaults([CascadeWindowSnapshot snapshotWithBatchValues:@[]
                                                                 forAttributes:attributes]);

    NSArray *shortFocusedValues = @[@"Only Title", makeAXPointValue(CGPointMake(7, 8))];
    CascadeWindowSnapshot *shortFocused =
        [CascadeWindowSnapshot snapshotWithBatchValues:shortFocusedValues forAttributes:focusedAttributes];
    assert([shortFocused.title isEqualToString:@"Only Title"]);
    assert(shortFocused.position.x == 7 && shortFocused.position.y == 8);
    assert(shortFocused.size.width == 0 && shortFocused.size.height == 0);

    printf("  [PASS] Batch snapshots validate positional fields and fall back to missing defaults.\n");
}

static void testSizeReadBackDecision(void) {
    printf("Running testSizeReadBackDecision...\n");

    assert(!CascadeShouldReadBackSizeAfterSizeWrite(NO));
    assert(CascadeShouldReadBackSizeAfterSizeWrite(YES));

    printf("  [PASS] Size read-back runs only after a size write is attempted.\n");
}

static void testMenuHostWindowExclusion(void) {
    printf("Running testMenuHostWindowExclusion...\n");

    NSArray<NSString *> *attributes = CascadeWindowSnapshotAttributeNames();
    NSArray *telegramMenuValues = @[
        @"AXStandardWindow",
        (__bridge id)kCFBooleanFalse,
        @"",
        makeAXPointValue(CGPointMake(1392, 1513)),
        makeAXSizeValue(CGSizeMake(1512, 982))
    ];
    CascadeWindowSnapshot *telegramMenu =
        [CascadeWindowSnapshot snapshotWithBatchValues:telegramMenuValues forAttributes:attributes];

    // The menu host is a standard-sized AXStandardWindow; only its AXMenu-only
    // children distinguish it from an ordinary untitled window.
    assert(CascadeWindowSnapshotQualifiesForCascade(telegramMenu, NO));
    assert(!CascadeWindowSnapshotQualifiesForCascade(telegramMenu, YES));
    assert(CascadeChildRolesAreMenuOnly(@[@"AXMenu"]));
    assert(CascadeChildRolesAreMenuOnly(@[@"AXMenu", @"AXMenu"]));
    assert(!CascadeChildRolesAreMenuOnly(@[]));
    assert(!CascadeChildRolesAreMenuOnly(@[@"AXMenu", @"AXGroup"]));
    assert(!CascadeChildRolesAreMenuOnly(@[@"AXButton"]));
    assert(!CascadeChildRolesAreMenuOnly(@[(id)kCFBooleanTrue]));

    NSArray *titledValues = @[
        @"AXStandardWindow",
        (__bridge id)kCFBooleanFalse,
        @"Telegram @ Soona",
        makeAXPointValue(CGPointMake(1392, 1513)),
        makeAXSizeValue(CGSizeMake(1472, 909))
    ];
    CascadeWindowSnapshot *titled =
        [CascadeWindowSnapshot snapshotWithBatchValues:titledValues forAttributes:attributes];
    assert(CascadeWindowSnapshotQualifiesForCascade(titled, NO));

    NSArray *minimizedValues = @[
        @"AXStandardWindow",
        (__bridge id)kCFBooleanTrue,
        @"Telegram @ Soona",
        makeAXPointValue(CGPointMake(0, 0)),
        makeAXSizeValue(CGSizeMake(800, 600))
    ];
    CascadeWindowSnapshot *minimized =
        [CascadeWindowSnapshot snapshotWithBatchValues:minimizedValues forAttributes:attributes];
    assert(!CascadeWindowSnapshotQualifiesForCascade(minimized, NO));

    NSArray *smallValues = @[
        @"AXStandardWindow",
        (__bridge id)kCFBooleanFalse,
        @"Small Window",
        makeAXPointValue(CGPointMake(0, 0)),
        makeAXSizeValue(CGSizeMake(100, 600))
    ];
    CascadeWindowSnapshot *small =
        [CascadeWindowSnapshot snapshotWithBatchValues:smallValues forAttributes:attributes];
    assert(!CascadeWindowSnapshotQualifiesForCascade(small, NO));

    NSArray *dialogValues = @[
        @"AXDialog",
        (__bridge id)kCFBooleanFalse,
        @"Dialog",
        makeAXPointValue(CGPointMake(0, 0)),
        makeAXSizeValue(CGSizeMake(800, 600))
    ];
    CascadeWindowSnapshot *dialog =
        [CascadeWindowSnapshot snapshotWithBatchValues:dialogValues forAttributes:attributes];
    assert(!CascadeWindowSnapshotQualifiesForCascade(dialog, NO));
    assert(!CascadeWindowSnapshotQualifiesForCascade(nil, NO));

    printf("  [PASS] Menu-only AXMenu host surfaces are excluded without dropping untitled windows.\n");
}

// The helper only needs a non-nil AXUIElementRef to decide whether a window can be
// written. Use a real CF object as an opaque non-nil token; it is never passed to AX.
static AXUIElementRef makeNonNilAXRefToken(void) {
    CFStringRef token = CFStringCreateWithCString(kCFAllocatorDefault, "cascade-test-window",
                                                   kCFStringEncodingUTF8);
    assert(token != NULL);
    return (AXUIElementRef)(void *)token;
}

static void attachNonNilAXRefToken(CascadeWindow *window) {
    window.axRef = makeNonNilAXRefToken();
}

// One lane per distinct PID, in first-appearance order. Repeated or non-contiguous
// windows for a PID stay in that PID's lane in their original relative order.
static void testWindowLaneGrouping(void) {
    printf("Running testWindowLaneGrouping...\n");

    CascadeWindow *a1 = makeMockWindow(@"AppA", 0, 0, 400, 400, 1);
    CascadeWindow *a2 = makeMockWindow(@"AppA", 0, 0, 400, 400, 2);
    CascadeWindow *b = makeMockWindow(@"AppB", 0, 0, 400, 400, 3);
    CascadeWindow *a3 = makeMockWindow(@"AppA", 0, 0, 400, 400, 4);
    CascadeWindow *c1 = makeMockWindow(@"AppC", 0, 0, 400, 400, 5);
    CascadeWindow *c2 = makeMockWindow(@"AppC", 0, 0, 400, 400, 6);
    a1.pid = a2.pid = a3.pid = 300;
    b.pid = 100;
    c1.pid = c2.pid = 200;

    NSArray<CascadeWindow *> *windows = @[a1, a2, b, a3, c1, c2];
    NSArray<NSArray<CascadeWindow *> *> *lanes = CascadeGroupWindowsByPID(windows);
    assert(lanes.count == 3);
    assert(lanes[0].count == 3 && lanes[0][0] == a1 && lanes[0][1] == a2 && lanes[0][2] == a3);
    assert(lanes[1].count == 1 && lanes[1][0] == b);
    assert(lanes[2].count == 2 && lanes[2][0] == c1 && lanes[2][1] == c2);

    // Every original index appears exactly once, in lane order plus within-lane order.
    NSArray<NSNumber *> *expectedLaneOrder = @[@0, @1, @3, @2, @4, @5];
    NSMutableArray<NSNumber *> *visited = [NSMutableArray array];
    for (NSArray<CascadeWindow *> *lane in lanes) {
        for (CascadeWindow *window in lane) {
            NSUInteger index = [windows indexOfObjectIdenticalTo:window];
            assert(index != NSNotFound);
            [visited addObject:@(index)];
        }
    }
    assert([visited isEqualToArray:expectedLaneOrder]);
    assert(CascadeGroupWindowsByPID(@[]).count == 0);

    printf("  [PASS] PID lanes preserve first-appearance order and original indices.\n");
}

static void testWindowLaneWriteDecision(void) {
    printf("Running testWindowLaneWriteDecision...\n");

    CGRect usable = CGRectMake(0, 0, 1000, 1000);

    CascadeWindow *positionOnly = makeMockWindow(@"PositionOnly", 100, 100, 400, 400, 1);
    positionOnly.currentFrame = CGRectMake(100, 100, 400, 400);
    positionOnly.targetFrame = CGRectMake(250, 100, 400, 400);
    attachNonNilAXRefToken(positionOnly);
    assert(CascadeWindowNeedsFrameWrite(positionOnly, usable));
    assert(CascadeLaneNeedsFrameWrite(@[positionOnly], usable));

    CascadeWindow *sizeOnly = makeMockWindow(@"SizeOnly", 100, 100, 400, 400, 2);
    sizeOnly.currentFrame = CGRectMake(100, 100, 400, 400);
    sizeOnly.targetFrame = CGRectMake(100, 100, 500, 400);
    attachNonNilAXRefToken(sizeOnly);
    assert(CascadeWindowNeedsFrameWrite(sizeOnly, usable));

    CascadeWindow *noOp = makeMockWindow(@"NoOp", 100, 100, 400, 400, 3);
    noOp.currentFrame = CGRectMake(100, 100, 400, 400);
    noOp.targetFrame = noOp.currentFrame;
    attachNonNilAXRefToken(noOp);
    assert(!CascadeWindowNeedsFrameWrite(noOp, usable));
    assert(!CascadeLaneNeedsFrameWrite(@[noOp], usable));

    // Both diffs are false, but the final clamp moves the origin by > 1 pt.
    CascadeWindow *clamped = makeMockWindow(@"Clamped", 800, 100, 400, 400, 4);
    clamped.currentFrame = CGRectMake(800, 100, 400, 400);
    clamped.targetFrame = clamped.currentFrame;
    attachNonNilAXRefToken(clamped);
    assert(CascadeWindowNeedsFrameWrite(clamped, usable));

    CascadeWindow *customUsable = makeMockWindow(@"CustomUsable", 800, 100, 400, 400, 5);
    customUsable.currentFrame = CGRectMake(800, 100, 400, 400);
    customUsable.targetFrame = customUsable.currentFrame;
    customUsable.usableFrame = CGRectMake(0, 0, 2000, 2000);
    attachNonNilAXRefToken(customUsable);
    assert(!CascadeWindowNeedsFrameWrite(customUsable, usable));

    CascadeWindow *nilWindow = makeMockWindow(@"NilRef", 100, 100, 400, 400, 6);
    nilWindow.currentFrame = CGRectMake(100, 100, 400, 400);
    nilWindow.targetFrame = CGRectMake(250, 250, 500, 500);
    assert(nilWindow.axRef == NULL);
    assert(!CascadeWindowNeedsFrameWrite(nilWindow, usable));
    assert(!CascadeLaneNeedsFrameWrite(@[nilWindow], usable));
    assert(CascadeLaneNeedsFrameWrite(@[nilWindow, positionOnly], usable));

    printf("  [PASS] Lane write decisions include initial writes and the final clamp.\n");
}

static void testEnhancedUserInterfaceGuardDecision(void) {
    printf("Running testEnhancedUserInterfaceGuardDecision...\n");

    assert(CascadeShouldDisableEnhancedUserInterface((CFTypeRef)kCFBooleanTrue));
    assert(!CascadeShouldDisableEnhancedUserInterface((CFTypeRef)kCFBooleanFalse));
    assert(!CascadeShouldDisableEnhancedUserInterface((CFTypeRef)kCFNull));
    assert(!CascadeShouldDisableEnhancedUserInterface((__bridge CFTypeRef)@"true"));
    assert(!CascadeShouldDisableEnhancedUserInterface((__bridge CFTypeRef)@1));
    assert(!CascadeShouldDisableEnhancedUserInterface(NULL));

    printf("  [PASS] Enhanced UI is disabled only for a true CFBoolean value.\n");
}

static void testAccessibilityReadBudgetPredicate(void) {
    printf("Running testAccessibilityReadBudgetPredicate...\n");

    assert(CascadeAccessibilityApplicationReadBudget == 0.5);
    assert(CascadeAccessibilityCollectorJoinTimeout == 2.0);
    assert(CascadeAccessibilityReadAllowed(100.0, 100.5, NO));
    assert(!CascadeAccessibilityReadAllowed(100.5, 100.5, NO));
    assert(!CascadeAccessibilityReadAllowed(100.5001, 100.5, NO));
    assert(!CascadeAccessibilityReadAllowed(100.0, 100.5, YES));

    CascadeAccessibilityCollector *collector =
        [[CascadeAccessibilityCollector alloc] initWithSlotCount:1];
    assert([collector mayStartReadAtTime:100.0 deadline:100.5]);
    assert(![collector mayStartReadAtTime:100.5 deadline:100.5]);
    [collector abandonAndSnapshot];
    assert([collector isAbandoned]);
    assert(![collector mayStartReadAtTime:100.0 deadline:100.5]);

    printf("  [PASS] Read budget and abandonment predicate gate new accessibility calls.\n");
}

static void testAccessibilityCollectorSlotSemantics(void) {
    printf("Running testAccessibilityCollectorSlotSemantics...\n");

    CascadeWindow *a = makeMockWindow(@"AppA", 0, 0, 400, 400, 1);
    CascadeWindow *b = makeMockWindow(@"AppB", 0, 0, 400, 400, 2);
    CascadeWindow *c = makeMockWindow(@"AppC", 0, 0, 400, 400, 3);
    CascadeWindow *late = makeMockWindow(@"AppLate", 0, 0, 400, 400, 4);

    // Publish out of order, leave a slot empty, and snapshot in application-slot order.
    CascadeAccessibilityCollector *collector =
        [[CascadeAccessibilityCollector alloc] initWithSlotCount:4];
    assert([collector publishWindows:@[c] inSlot:2]);
    assert([collector publishWindows:@[a] inSlot:0]);
    assert([collector publishWindows:@[b] inSlot:3]);
    NSArray<CascadeWindow *> *completed = [collector finish];
    assert(completed.count == 3);
    assert(completed[0] == a && completed[1] == c && completed[2] == b);
    assert(![completed isKindOfClass:[NSMutableArray class]]);
    assert(![collector publishWindows:@[late] inSlot:1]);
    assert(completed.count == 3);
    assert(completed[0] == a && completed[1] == c && completed[2] == b);

    // Timeout/abandon returns an immutable fresh snapshot and rejects later finishers.
    CascadeAccessibilityCollector *abandoned =
        [[CascadeAccessibilityCollector alloc] initWithSlotCount:3];
    assert([abandoned publishWindows:@[c] inSlot:2]);
    assert([abandoned publishWindows:@[a] inSlot:0]);
    NSArray<CascadeWindow *> *timedOut = [abandoned abandonAndSnapshot];
    assert(timedOut.count == 2 && timedOut[0] == a && timedOut[1] == c);
    assert(![timedOut isKindOfClass:[NSMutableArray class]]);
    assert([abandoned isAbandoned]);
    assert(![abandoned mayStartReadAtTime:0.0 deadline:10.0]);
    assert(![abandoned publishWindows:@[late] inSlot:1]);
    assert(![abandoned publishWindows:@[b] inSlot:2]);
    assert(timedOut.count == 2 && timedOut[0] == a && timedOut[1] == c);

    NSArray<CascadeWindow *> *freshSnapshot = [abandoned abandonAndSnapshot];
    assert(freshSnapshot != timedOut);
    assert(freshSnapshot.count == 2 && freshSnapshot[0] == a && freshSnapshot[1] == c);
    assert(![freshSnapshot isKindOfClass:[NSMutableArray class]]);

    printf("  [PASS] Collector publishes completed slots in app order and freezes them on finish/abandon.\n");
}

// Enumeration fans out across applications on concurrent queues. The window sequence it
// returns feeds ordering and layout, so concurrency must not make that sequence unstable.
static NSString *windowSequenceDescriptor(NSArray<CascadeWindow *> *windows) {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:windows.count];
    for (CascadeWindow *w in windows) [parts addObject:[NSString stringWithFormat:@"%d:%@", w.pid, w.appName]];
    return [parts componentsJoinedByString:@"|"];
}

static void testConcurrentEnumerationDeterminism() {
    printf("Running testConcurrentEnumerationDeterminism...\n");
    if (![CascadeEngine isAccessibilityTrustedWithPrompt:NO]) {
        printf("  [SKIP] Accessibility permission not granted (CI or fresh install).\n");
        return;
    }

    NSArray<CascadeWindow *> *first = [CascadeEngine collectStandardWindowsWithOnly:nil exclude:nil];
    NSString *expected = windowSequenceDescriptor(first);

    // Stability across repeated collection: a slot-assembly race would shuffle this.
    for (int i = 0; i < 3; i++) {
        NSArray<CascadeWindow *> *again = [CascadeEngine collectStandardWindowsWithOnly:nil exclude:nil];
        assert(again.count == first.count);
        assert([windowSequenceDescriptor(again) isEqualToString:expected]);
    }

    // Application contiguity invariant: an app's windows must occupy one consecutive run.
    NSMutableSet<NSString *> *closed = [NSMutableSet set];
    NSString *previous = nil;
    for (CascadeWindow *w in first) {
        if (previous && [previous isEqualToString:w.appName]) continue;
        assert(![closed containsObject:w.appName]);
        if (previous) [closed addObject:previous];
        previous = w.appName;
    }

    // Z-rank must ascend within each contiguous app run.
    for (NSUInteger i = 1; i < first.count; i++) {
        if (![first[i].appName isEqualToString:first[i - 1].appName]) continue;
        assert(first[i].zRank > first[i - 1].zRank);
    }

    // Only/exclude filters must still gate enumeration.
    if (first.count > 0) {
        NSArray<CascadeWindow *> *only = [CascadeEngine collectStandardWindowsWithOnly:@[first[0].appName] exclude:nil];
        for (CascadeWindow *w in only) assert([w.appName isEqualToString:first[0].appName]);
        assert(only.count <= first.count);
    }
    if (first.count > 1) {
        NSArray<CascadeWindow *> *excluded = [CascadeEngine collectStandardWindowsWithOnly:nil exclude:@[first[0].appName]];
        NSUInteger removed = 0;
        for (CascadeWindow *w in first) {
            if ([w.appName isEqualToString:first[0].appName]) removed++;
        }
        for (CascadeWindow *w in excluded) assert(![w.appName isEqualToString:first[0].appName]);
        assert(excluded.count == first.count - removed);
    }

    printf("  [PASS] Concurrent enumeration is deterministic, app-contiguous, and filter-correct.\n");
}

static void testAccessibilityDiagnostics() {
    printf("Running testAccessibilityDiagnostics...\n");
    NSDictionary *diag = [CascadeEngine accessibilityDiagnostics];
    assert(diag != nil);
    assert(diag[@"apiTrusted"] != nil);
    assert(diag[@"functional"] != nil);
    assert(diag[@"errorCode"] != nil);
    assert(diag[@"trusted"] != nil);
    assert([diag[@"hostApp"] isKindOfClass:[NSString class]]);

    BOOL trusted = [CascadeEngine isAccessibilityTrustedWithPrompt:NO];
    assert(trusted == [diag[@"trusted"] boolValue]);

    printf("  [PASS] Active accessibility probe and diagnostics verified.\n");
}

static void testActualWindowSizeAndSystemBarClamping(void) {
    printf("Running testActualWindowSizeAndSystemBarClamping...\n");
    CGRect usable = CGRectMake(0, 30, 2560, 1410); // Screen with 30px system bar

    // 1. Clamped to right edge when actual width exceeds target
    CGRect t1 = CGRectMake(2000, 100, 400, 800);
    CGRect c1 = [CascadeEngine clampedFrameForTargetFrame:t1 actualSize:CGSizeMake(800, 800) usableFrame:usable];
    assert(c1.origin.x == 2560 - 800 && c1.origin.x + c1.size.width == 2560 && c1.origin.y == 100);

    // 2. Clamped to bottom edge (Dock protection) when actual height exceeds target
    CGRect t2 = CGRectMake(100, 1000, 800, 400);
    CGRect c2 = [CascadeEngine clampedFrameForTargetFrame:t2 actualSize:CGSizeMake(800, 600) usableFrame:usable];
    assert(c2.origin.y == 1440 - 600 && c2.origin.y + c2.size.height == 1440 && c2.origin.x == 100);

    // 3. Clamped to minY (System bar protection: title bar visible below menu bar)
    CGRect t3 = CGRectMake(100, 10, 800, 600); // 10 < minY (30)
    CGRect c3 = [CascadeEngine clampedFrameForTargetFrame:t3 actualSize:CGSizeMake(800, 600) usableFrame:usable];
    assert(c3.origin.y == 30);

    // 4. Window exceeding usable height anchored at minY
    CGRect t4 = CGRectMake(100, 50, 800, 1500);
    CGRect c4 = [CascadeEngine clampedFrameForTargetFrame:t4 actualSize:CGSizeMake(800, 1500) usableFrame:usable];
    assert(c4.origin.y == 30);

    // 5. Window exceeding usable width anchored at minX
    CGRect t5 = CGRectMake(500, 100, 3000, 800);
    CGRect c5 = [CascadeEngine clampedFrameForTargetFrame:t5 actualSize:CGSizeMake(3000, 800) usableFrame:usable];
    assert(c5.origin.x == 0);

    printf("  [PASS] Actual window size and system bar height clamping verified.\n");
}

static void testWindowStateLayoutAndClamping(void) {
    printf("Running testWindowStateLayoutAndClamping...\n");
    CGRect usable = CGRectMake(0, 30, 2560, 1410);
    CGRect target = CGRectMake(50, 80, 1200, 800);
    CGRect clamped = [CascadeEngine clampedFrameForTargetFrame:target actualSize:CGSizeMake(1200, 800) usableFrame:usable];
    assert(clamped.origin.x == 50 && clamped.origin.y == 80);
    assert(clamped.size.width == 1200 && clamped.size.height == 800);

    CascadeWindow *w1 = makeMockWindow(@"Editor", 0, 0, 800, 600, 1);
    CascadeWindow *w2 = makeMockWindow(@"Browser", 0, 0, 800, 600, 2);
    CascadeWindow *w3 = makeMockWindow(@"Terminal", 0, 0, 800, 600, 3);
    NSArray<CascadeWindow *> *remaining = [CascadeEngine calculateLayoutForWindows:@[w1, w3] preservingOrderFrom:@[w1, w2, w3] delta:40.0 onUsableFrame:usable];
    assert(remaining.count == 2 && [remaining[0].appName isEqualToString:@"Editor"] && [remaining[1].appName isEqualToString:@"Terminal"]);
    assert(remaining[0].targetFrame.size.width == usable.size.width - 40.0);
    printf("  [PASS] Window state layout calculation and clamping verified.\n");
}

static void assertContiguousAppGrouping(NSArray<CascadeWindow *> *windows) {
    NSMutableSet *seen = [NSMutableSet set];
    NSString *currentApp = nil;
    for (CascadeWindow *w in windows) {
        NSString *app = [w.appName lowercaseString] ?: @"";
        if (currentApp && ![app isEqualToString:currentApp]) {
            assert(![seen containsObject:app]);
        }
        [seen addObject:app];
        currentApp = app;
    }
}

static void testAppGroupingMRU(void) {
    printf("Running testAppGroupingMRU...\n");
    CascadeWindow *a1 = makeMockWindow(@"AppA", 0, 0, 800, 600, 2);
    CascadeWindow *b1 = makeMockWindow(@"AppB", 0, 0, 800, 600, 1);
    CascadeWindow *a2 = makeMockWindow(@"AppA", 0, 0, 800, 600, 5);
    CascadeWindow *c1 = makeMockWindow(@"AppC", 0, 0, 800, 600, 3);
    CascadeWindow *b2 = makeMockWindow(@"AppB", 0, 0, 800, 600, 6);

    NSArray<CascadeWindow *> *planned = [CascadeEngine calculateLayoutForWindows:@[a1, b1, a2, c1, b2]
                                                                      orderMode:CascadeOrderModeMRU
                                                                          delta:40.0];
    assert(planned.count == 5);
    assertContiguousAppGrouping(planned);

    // AppB frontmost (z=1) -> [b1, b2], then AppA (z=2) -> [a1, a2], then AppC (z=3) -> [c1]
    assert([planned[0].appName isEqualToString:@"AppB"] && planned[0].zRank == 1);
    assert([planned[1].appName isEqualToString:@"AppB"] && planned[1].zRank == 6);
    assert([planned[2].appName isEqualToString:@"AppA"] && planned[2].zRank == 2);
    assert([planned[3].appName isEqualToString:@"AppA"] && planned[3].zRank == 5);
    assert([planned[4].appName isEqualToString:@"AppC"] && planned[4].zRank == 3);
    printf("  [PASS] Application grouping in MRU mode verified.\n");
}

static void testAppGroupingSpatial(void) {
    printf("Running testAppGroupingSpatial...\n");
    CascadeWindow *x1 = makeMockWindow(@"AppX", 100, 0, 800, 600, 1);
    CascadeWindow *y1 = makeMockWindow(@"AppY", 200, 0, 800, 600, 2);
    CascadeWindow *x2 = makeMockWindow(@"AppX", 400, 0, 800, 600, 3);
    CascadeWindow *z1 = makeMockWindow(@"AppZ", 300, 0, 800, 600, 4);
    CascadeWindow *y2 = makeMockWindow(@"AppY", 500, 0, 800, 600, 5);

    NSArray<CascadeWindow *> *planned = [CascadeEngine calculateLayoutForWindows:@[x1, y1, x2, z1, y2]
                                                                      orderMode:CascadeOrderModeSpatial
                                                                          delta:40.0];
    assert(planned.count == 5);
    assertContiguousAppGrouping(planned);

    // AppX leftmost (x=100) -> [x1, x2], AppY (x=200) -> [y1, y2], AppZ (x=300) -> [z1]
    assert([planned[0].appName isEqualToString:@"AppX"] && planned[0].currentFrame.origin.x == 100);
    assert([planned[1].appName isEqualToString:@"AppX"] && planned[1].currentFrame.origin.x == 400);
    assert([planned[2].appName isEqualToString:@"AppY"] && planned[2].currentFrame.origin.x == 200);
    assert([planned[3].appName isEqualToString:@"AppY"] && planned[3].currentFrame.origin.x == 500);
    assert([planned[4].appName isEqualToString:@"AppZ"] && planned[4].currentFrame.origin.x == 300);
    printf("  [PASS] Application grouping in Spatial mode verified.\n");
}

static void testAppGroupingCustomWithUnlistedApps(void) {
    printf("Running testAppGroupingCustomWithUnlistedApps...\n");
    CascadeWindow *b1 = makeMockWindow(@"Browser", 0, 0, 800, 600, 1);
    CascadeWindow *e1 = makeMockWindow(@"Editor", 0, 0, 800, 600, 2);
    CascadeWindow *t1 = makeMockWindow(@"Terminal", 0, 0, 800, 600, 3);
    CascadeWindow *b2 = makeMockWindow(@"Browser", 0, 0, 800, 600, 4);
    CascadeWindow *e2 = makeMockWindow(@"Editor", 0, 0, 800, 600, 5);
    CascadeWindow *t2 = makeMockWindow(@"Terminal", 0, 0, 800, 600, 6);

    NSArray *preferred = @[@"Editor"];
    NSArray<CascadeWindow *> *planned = [CascadeEngine calculateLayoutForWindows:@[b1, e1, t1, b2, e2, t2]
                                                                      orderMode:CascadeOrderModeCustom
                                                                 preferredOrder:preferred
                                                                          delta:40.0];
    assert(planned.count == 6);
    assertContiguousAppGrouping(planned);

    // Editor is preferred (rank 0) -> [e1, e2]
    // Browser is unlisted (best z=1) -> [b1, b2]
    // Terminal is unlisted (best z=3) -> [t1, t2]
    assert([planned[0].appName isEqualToString:@"Editor"] && planned[0].zRank == 2);
    assert([planned[1].appName isEqualToString:@"Editor"] && planned[1].zRank == 5);
    assert([planned[2].appName isEqualToString:@"Browser"] && planned[2].zRank == 1);
    assert([planned[3].appName isEqualToString:@"Browser"] && planned[3].zRank == 4);
    assert([planned[4].appName isEqualToString:@"Terminal"] && planned[4].zRank == 3);
    assert([planned[5].appName isEqualToString:@"Terminal"] && planned[5].zRank == 6);
    printf("  [PASS] Application grouping in Custom mode with unlisted apps verified.\n");
}

static void testAppGroupingOrderPreservationOnNewWindow(void) {
    printf("Running testAppGroupingOrderPreservationOnNewWindow...\n");
    CascadeWindow *s1 = makeMockWindow(@"Safari", 0, 0, 800, 600, 1);
    CascadeWindow *s2 = makeMockWindow(@"Safari", 0, 0, 800, 600, 2);
    CascadeWindow *t1 = makeMockWindow(@"Terminal", 0, 0, 800, 600, 3);

    NSArray<CascadeWindow *> *baseline = @[s1, s2, t1];

    // New window s3 opens for Safari (zRank 1)
    CascadeWindow *s3_new = makeMockWindow(@"Safari", 0, 0, 800, 600, 1);
    CascadeWindow *s1_curr = makeMockWindow(@"Safari", 0, 0, 800, 600, 2);
    CascadeWindow *s2_curr = makeMockWindow(@"Safari", 0, 0, 800, 600, 3);
    CascadeWindow *t1_curr = makeMockWindow(@"Terminal", 0, 0, 800, 600, 4);

    NSArray<CascadeWindow *> *preserved = [CascadeEngine calculateLayoutForWindows:@[s3_new, s1_curr, s2_curr, t1_curr]
                                                              preservingOrderFrom:baseline
                                                                            delta:40.0];
    assert(preserved.count == 4);
    assertContiguousAppGrouping(preserved);

    // S3 must be grouped adjacent to s1 and s2, before t1!
    assert([preserved[0].appName isEqualToString:@"Safari"]);
    assert([preserved[1].appName isEqualToString:@"Safari"]);
    assert([preserved[2].appName isEqualToString:@"Safari"]);
    assert([preserved[3].appName isEqualToString:@"Terminal"]);
    printf("  [PASS] Application grouping in order preservation on new window verified.\n");
}

static CascadeWindowOwner *makeWindowOwner(pid_t pid, NSString *name, NSString *bundleIdentifier,
                                           NSString *bundlePath, NSApplicationActivationPolicy policy) {
    CascadeWindowOwner *owner = [[CascadeWindowOwner alloc] init];
    owner.pid = pid;
    owner.name = name;
    owner.bundleIdentifier = bundleIdentifier;
    owner.bundlePath = bundlePath;
    owner.activationPolicy = policy;
    return owner;
}

static pid_t resolveStaleApp(NSString *name, NSString *bundleIdentifier, NSString *bundlePath,
                             NSArray<CascadeWindowOwner *> *owners) {
    return [CascadeEngine resolveProcessIdentifierForApplicationName:name
                                                   bundleIdentifier:bundleIdentifier
                                                         bundlePath:bundlePath
                                                       announcedPID:-1
                                                amongWindowOwners:owners];
}

static void testStaleProcessIdentifierResolution(void) {
    printf("Running testStaleProcessIdentifierResolution...\n");

    // Valid announced PIDs are the existing fast path and do not need owner records.
    assert([CascadeEngine resolveProcessIdentifierForApplicationName:@"Editor"
                                                   bundleIdentifier:@"com.example.editor"
                                                         bundlePath:@"/Applications/Editor.app"
                                                       announcedPID:4242
                                                amongWindowOwners:@[]] == 4242);

    NSString *updatedPath = @"/Users/example/Library/Application Support/discord/app-0.0.429/Discord.app";
    CascadeWindowOwner *discord = makeWindowOwner(46111, @"Discord", @"com.hnc.Discord", updatedPath,
                                                   NSApplicationActivationPolicyRegular);
    assert(resolveStaleApp(@"Discord", @"com.hnc.Discord", updatedPath, @[discord]) == 46111);

    // Matching bundle identifier alone is not enough when two installs have different bundle paths.
    CascadeWindowOwner *otherInstall = makeWindowOwner(50000, @"Discord", @"com.hnc.Discord",
                                                        @"/Applications/Discord.app",
                                                        NSApplicationActivationPolicyRegular);
    assert(resolveStaleApp(@"Discord", @"com.hnc.Discord", updatedPath, @[otherInstall]) == 0);

    // Exact name fallback for older or metadata-poor processes.
    CascadeWindowOwner *named = makeWindowOwner(50001, @"Discord", nil, nil,
                                                 NSApplicationActivationPolicyRegular);
    assert(resolveStaleApp(@"Discord", nil, nil, @[named]) == 50001);
    assert(resolveStaleApp(@"Discord", nil, nil, @[discord]) == 46111);

    CascadeWindowOwner *helper = makeWindowOwner(50002, @"Discord Helper", nil, nil,
                                                  NSApplicationActivationPolicyRegular);
    assert(resolveStaleApp(@"Discord", nil, nil, @[helper]) == 0);

    // Helper/background processes must never be selected even if their name matches.
    CascadeWindowOwner *prohibited = makeWindowOwner(50003, @"Discord", nil, nil,
                                                     NSApplicationActivationPolicyProhibited);
    assert(resolveStaleApp(@"Discord", nil, nil, @[prohibited]) == 0);

    // The first matching owner wins in CGWindow front-to-back order.
    CascadeWindowOwner *front = makeWindowOwner(50004, @"Discord", @"com.hnc.Discord", updatedPath,
                                                 NSApplicationActivationPolicyRegular);
    assert(resolveStaleApp(@"Discord", @"com.hnc.Discord", updatedPath, @[front, discord]) == 50004);

    printf("  [PASS] Stale announced PID resolves to the authoritative window owner.\n");
}

int main(int argc, const char * argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        printf("=== Running Cascade Unit Tests ===\n\n");
        CascadeLayoutStyle origStyle = [CascadeEngine savedLayoutStyle];
        [CascadeEngine saveLayoutStyle:CascadeLayoutStyleDiagonal];

        testTwoWindowLayout(); testCascadeTabDisjointness(); testSortingModes();
        testOrderPreservationOnWindowClose(); testOrderPreservationOnNewWindow();
        testOrderPreservationOnResize(); testPreferredAppOrderSorting();
        testPreferencesPersistence(); testAccessibilityDiagnostics();
        testPositionWriteDecision(); testWindowSnapshotBatchParsing();
        testMenuHostWindowExclusion();
        testSizeReadBackDecision(); testWindowLaneGrouping();
        testWindowLaneWriteDecision(); testEnhancedUserInterfaceGuardDecision();
        testAccessibilityReadBudgetPredicate();
        testAccessibilityCollectorSlotSemantics(); testConcurrentEnumerationDeterminism();
        testActualWindowSizeAndSystemBarClamping(); testWindowStateLayoutAndClamping();
        testAppGroupingMRU(); testAppGroupingSpatial();
        testAppGroupingCustomWithUnlistedApps(); testAppGroupingOrderPreservationOnNewWindow();
        testStaleProcessIdentifierResolution();

        [CascadeEngine saveLayoutStyle:origStyle];
        printf("\n=== All Tests Passed Successfully! ===\n");
    }
    return 0;
}
