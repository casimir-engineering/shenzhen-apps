// szdrive's input delivery (SPDFMacTestDriverEvents.h). Test builds only: compiled in with SZPDF_TEST_DRIVER=1.
#if SZPDF_TEST_DRIVER

#import "SPDFMacTestDriverEvents.h"

#import <Carbon/Carbon.h>

static NSInteger gEventNumber = 1;
static NSTimeInterval gLastTime;

static NSTimeInterval Now(void) {
    NSTimeInterval t = NSProcessInfo.processInfo.systemUptime;
    gLastTime = MAX(t, gLastTime + 0.001);
    return gLastTime;
}

NSUInteger SZDriveModifiers(NSString *mods) {
    NSUInteger flags = 0;
    for (NSString *raw in [mods.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",+ "]]) {
        if ([raw isEqualToString:@"cmd"] || [raw isEqualToString:@"command"]) flags |= NSEventModifierFlagCommand;
        else if ([raw isEqualToString:@"shift"]) flags |= NSEventModifierFlagShift;
        else if ([raw isEqualToString:@"alt"] || [raw isEqualToString:@"option"] || [raw isEqualToString:@"opt"])
            flags |= NSEventModifierFlagOption;
        else if ([raw isEqualToString:@"ctrl"] || [raw isEqualToString:@"control"]) flags |= NSEventModifierFlagControl;
    }
    return flags;
}

#pragma mark - Mouse

static NSEvent *MouseEvent(NSEventType type, NSWindow *w, NSPoint p, NSInteger clicks, NSUInteger mods) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:mods timestamp:Now() windowNumber:w.windowNumber
                               context:nil eventNumber:gEventNumber++ clickCount:clicks
                              pressure:(type == NSEventTypeLeftMouseUp || type == NSEventTypeRightMouseUp) ? 0 : 1];
}

// The press goes to the window directly; what follows it is queued first, so a control's own tracking loop
// (nextEventMatchingMask:) finds it, and whatever that loop leaves is handed to the window after.
void SZDriveMouse(NSWindow *w, NSPoint p, NSString *button, NSInteger clicks, NSValue *dragTo, NSUInteger mods) {
    BOOL right = [button isEqualToString:@"right"];
    NSEventType down = right ? NSEventTypeRightMouseDown : NSEventTypeLeftMouseDown;
    NSEventType up = right ? NSEventTypeRightMouseUp : NSEventTypeLeftMouseUp;
    NSEventMask mask = right ? (NSEventMaskRightMouseUp | NSEventMaskRightMouseDragged)
                             : (NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged);
    for (NSInteger click = 1; click <= MAX(clicks, 1); click++) {
        NSPoint end = p;
        if (dragTo && click == 1) {
            end = dragTo.pointValue;
            for (int step = 1; step <= 12; step++) {
                NSPoint q = NSMakePoint(p.x + (end.x - p.x) * step / 12, p.y + (end.y - p.y) * step / 12);
                [NSApp postEvent:MouseEvent(right ? NSEventTypeRightMouseDragged : NSEventTypeLeftMouseDragged, w, q, 1, mods)
                         atStart:NO];
            }
        }
        NSEvent *press = MouseEvent(down, w, p, click, mods);
        [NSApp postEvent:MouseEvent(up, w, end, click, mods) atStart:NO];
        [w sendEvent:press];
        NSEvent *left;
        while ((left = [NSApp nextEventMatchingMask:mask untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]))
            [left.window ?: w sendEvent:left];
    }
}

void SZDriveMove(NSWindow *w, NSPoint p) {
    [w sendEvent:MouseEvent(NSEventTypeMouseMoved, w, p, 0, 0)];
}

NSArray *SZDriveContextMenu(NSWindow *w, NSPoint p, NSView *view, NSString *pick, NSString **error) {
    NSEvent *press = MouseEvent(NSEventTypeRightMouseDown, w, p, 1, 0);
    NSMenu *menu = nil;
    for (NSView *v = view; v && !menu; v = v.superview) menu = [v menuForEvent:press];
    if (!menu) {
        *error = @"no context menu there";
        return nil;
    }
    if ([menu.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) [menu.delegate menuNeedsUpdate:menu];
    [menu update];
    NSMutableArray *items = [NSMutableArray array];
    NSInteger chosen = -1;
    for (int pass = 0; pass < 2 && pick && chosen < 0; pass++)
        for (NSInteger i = 0; i < menu.numberOfItems && chosen < 0; i++) {
            NSString *title = [menu itemAtIndex:i].title;
            if (pass == 0 ? [title isEqualToString:pick]
                          : [title rangeOfString:pick options:NSCaseInsensitiveSearch].location != NSNotFound)
                chosen = i;
        }
    for (NSMenuItem *item in menu.itemArray)
        if (!item.separatorItem && !item.hidden) [items addObject:@{@"title" : item.title, @"enabled" : @(item.enabled)}];
    if (pick) {
        if (chosen < 0 || ![menu itemAtIndex:chosen].enabled) {
            *error = [NSString stringWithFormat:@"no enabled item %@ in %@", pick, [items valueForKey:@"title"]];
            return nil;
        }
        [menu performActionForItemAtIndex:chosen];
    }
    return items;
}

BOOL SZDriveScroll(NSView *view, double dx, double dy, NSString **error) {
    if (!view) {
        *error = @"nothing there to scroll";
        return NO;
    }
    CGEventRef cg = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, (int32_t)dy, (int32_t)dx);
    NSEvent *event = [NSEvent eventWithCGEvent:cg];
    CFRelease(cg);
    [view scrollWheel:event];
    return YES;
}

#pragma mark - Drop

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
@interface SZDriveDraggingInfo : NSObject <NSDraggingInfo>
@property(nonatomic) NSPasteboard *pasteboard;
@property(nonatomic) NSPoint location;
@property(nonatomic, weak) NSWindow *window;
@end
@implementation SZDriveDraggingInfo
@synthesize draggingFormation = _draggingFormation;
@synthesize animatesToDestination = _animatesToDestination;
@synthesize numberOfValidItemsForDrop = _numberOfValidItemsForDrop;
- (NSWindow *)draggingDestinationWindow { return _window; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric; }
- (NSPoint)draggingLocation { return _location; }
- (NSPoint)draggedImageLocation { return _location; }
- (NSImage *)draggedImage { return nil; }
- (NSPasteboard *)draggingPasteboard { return _pasteboard; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 4242; }
- (void)slideDraggedImageTo:(NSPoint)screenPoint { (void)screenPoint; }
- (NSArray<NSString *> *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)dropDestination {
    (void)dropDestination;
    return @[];
}
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)enumOpts forView:(NSView *)view
                                  classes:(NSArray<Class> *)classArray
                            searchOptions:(NSDictionary<NSPasteboardReadingOptionKey, id> *)searchOptions
                               usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))block {
    (void)enumOpts, (void)view;
    NSArray *objects = [_pasteboard readObjectsForClasses:classArray options:searchOptions] ?: @[];
    BOOL stop = NO;
    for (NSInteger i = 0; i < (NSInteger)objects.count && !stop; i++)
        block([[NSDraggingItem alloc] initWithPasteboardWriter:objects[i]], i, &stop);
}
- (NSSpringLoadingHighlight)springLoadingHighlight { return NSSpringLoadingHighlightNone; }
- (void)resetSpringLoading {}
@end
#pragma clang diagnostic pop

static BOOL TakesDrops(NSView *view, NSPasteboard *pasteboard) {
    if (!view.registeredDraggedTypes.count || ![view respondsToSelector:@selector(draggingEntered:)]) return NO;
    return [pasteboard availableTypeFromArray:view.registeredDraggedTypes] != nil;
}

NSDictionary *SZDriveDrop(NSWindow *w, NSPoint p, NSView *view, NSArray<NSString *> *files, NSString **error) {
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *path in files) {
        if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath ||
            ![NSFileManager.defaultManager fileExistsAtPath:path]) {
            *error = [NSString stringWithFormat:@"not an existing absolute path: %@", path];
            return nil;
        }
        [urls addObject:[NSURL fileURLWithPath:path]];
    }
    // A pasteboard of its own, never the general one; released once the drop has had time to read it.
    NSPasteboard *pasteboard = [NSPasteboard pasteboardWithUniqueName];
    [pasteboard clearContents];
    [pasteboard writeObjects:urls];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [pasteboard releaseGlobally];
    });
    // The named element itself (or the view under the point), else the nearest view holding it that takes the drop.
    NSView *target = view ?: [SZDriveRoot(w) hitTest:p];
    while (target && !TakesDrops(target, pasteboard)) target = target.superview;
    if (!target) {
        *error = @"no drop target there";
        return nil;
    }
    SZDriveDraggingInfo *info = [SZDriveDraggingInfo new];
    info.pasteboard = pasteboard, info.location = p, info.window = w;
    info.numberOfValidItemsForDrop = (NSInteger)urls.count;
    id<NSDraggingDestination> dest = (id<NSDraggingDestination>)target;
    NSDictionary *who = @{@"class" : NSStringFromClass(target.class)};
    NSDragOperation op = [dest draggingEntered:info];
    if ([dest respondsToSelector:@selector(draggingUpdated:)]) op = [dest draggingUpdated:info];
    if (op == NSDragOperationNone) {
        if ([dest respondsToSelector:@selector(draggingExited:)]) [dest draggingExited:info];
        *error = [NSString stringWithFormat:@"%@ refused the drag", who[@"class"]];
        return nil;
    }
    BOOL prepared = ![dest respondsToSelector:@selector(prepareForDragOperation:)] || [dest prepareForDragOperation:info];
    BOOL performed = prepared && [dest performDragOperation:info];
    if (performed && [dest respondsToSelector:@selector(concludeDragOperation:)]) [dest concludeDragOperation:info];
    if (!performed && [dest respondsToSelector:@selector(draggingExited:)]) [dest draggingExited:info];
    if ([dest respondsToSelector:@selector(draggingEnded:)]) [dest draggingEnded:info];
    if (!performed) {
        *error = [NSString stringWithFormat:@"%@ did not take the drop", who[@"class"]];
        return nil;
    }
    return @{@"dropped_on" : who, @"operation" : @(op)};
}

#pragma mark - Keys

static NSDictionary<NSString *, NSArray *> *Keys(void) {
    // name: key code, characters
    return @{
        @"return" : @[ @(kVK_Return), @"\r" ], @"enter" : @[ @(kVK_ANSI_KeypadEnter), @"\x03" ],
        @"tab" : @[ @(kVK_Tab), @"\t" ], @"space" : @[ @(kVK_Space), @" " ],
        @"delete" : @[ @(kVK_Delete), @"\x7f" ], @"backspace" : @[ @(kVK_Delete), @"\x7f" ],
        @"forward-delete" : @[ @(kVK_ForwardDelete), [NSString stringWithFormat:@"%C", (unichar)NSDeleteFunctionKey] ],
        @"escape" : @[ @(kVK_Escape), @"\x1b" ], @"esc" : @[ @(kVK_Escape), @"\x1b" ],
        @"left" : @[ @(kVK_LeftArrow), [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey] ],
        @"right" : @[ @(kVK_RightArrow), [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey] ],
        @"up" : @[ @(kVK_UpArrow), [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey] ],
        @"down" : @[ @(kVK_DownArrow), [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey] ],
        @"home" : @[ @(kVK_Home), [NSString stringWithFormat:@"%C", (unichar)NSHomeFunctionKey] ],
        @"end" : @[ @(kVK_End), [NSString stringWithFormat:@"%C", (unichar)NSEndFunctionKey] ],
        @"pageup" : @[ @(kVK_PageUp), [NSString stringWithFormat:@"%C", (unichar)NSPageUpFunctionKey] ],
        @"pagedown" : @[ @(kVK_PageDown), [NSString stringWithFormat:@"%C", (unichar)NSPageDownFunctionKey] ],
    };
}
static unsigned short LetterCode(unichar c) {
    static const unsigned short codes[26] = {kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
        kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O,
        kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
        kVK_ANSI_Y, kVK_ANSI_Z};
    unichar lower = (unichar)tolower(c);
    return lower >= 'a' && lower <= 'z' ? codes[lower - 'a'] : 0;
}

// One key press: a key equivalent first when Command is held (the window, then the main menu), else the window's
// first responder through the window, as a real press reaches it.
static void Press(NSWindow *w, NSString *chars, NSString *bare, unsigned short code, NSUInteger mods) {
    NSEvent *down = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:Now()
                                 windowNumber:w.windowNumber context:nil characters:chars charactersIgnoringModifiers:bare
                                    isARepeat:NO keyCode:code];
    NSEvent *up = [NSEvent keyEventWithType:NSEventTypeKeyUp location:NSZeroPoint modifierFlags:mods timestamp:Now()
                               windowNumber:w.windowNumber context:nil characters:chars charactersIgnoringModifiers:bare
                                  isARepeat:NO keyCode:code];
    if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) {
        if ([w performKeyEquivalent:down] || [NSApp.mainMenu performKeyEquivalent:down]) return;
    }
    [w sendEvent:down];
    [w sendEvent:up];
}

BOOL SZDriveKey(NSWindow *w, NSString *key, NSString *modNames, NSString **error) {
    NSUInteger mods = SZDriveModifiers(modNames);
    NSArray *named = Keys()[key.lowercaseString];
    if (named) {
        unsigned short code = [named[0] unsignedShortValue];
        NSUInteger flags = mods;
        if ([named[1] characterAtIndex:0] >= 0xF700) flags |= NSEventModifierFlagFunction | NSEventModifierFlagNumericPad;
        Press(w, named[1], named[1], code, flags);
        return YES;
    }
    if (key.length != 1) {
        *error = [NSString stringWithFormat:@"unknown key %@ (a single character or one of %@)", key,
                                            [Keys().allKeys sortedArrayUsingSelector:@selector(compare:)]];
        return NO;
    }
    NSString *bare = key.lowercaseString;
    NSString *chars = (mods & NSEventModifierFlagShift) ? key.uppercaseString : bare;
    if (mods & NSEventModifierFlagControl) chars = [NSString stringWithFormat:@"%C", (unichar)([bare characterAtIndex:0] & 0x1f)];
    Press(w, chars, bare, LetterCode([key characterAtIndex:0]), mods);
    return YES;
}

BOOL SZDriveType(NSWindow *w, NSString *text, BOOL insert, NSString **error) {
    NSResponder *responder = w.firstResponder;
    if (!responder || responder == w) {
        *error = @"nothing in that window has the keyboard focus: click a field first (or name it)";
        return NO;
    }
    if (insert) {  // straight to the field, as an input method hands over text
        if (![responder respondsToSelector:@selector(insertText:)]) {
            *error = [NSString stringWithFormat:@"%@ takes no text", responder.className];
            return NO;
        }
        [(id)responder insertText:text];
        return YES;
    }
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *ch, NSRange r1, NSRange r2, BOOL *stop) {
                              (void)r1, (void)r2, (void)stop;
                              if ([ch isEqualToString:@"\n"]) return Press(w, @"\r", @"\r", kVK_Return, 0);
                              unichar c = [ch characterAtIndex:0];
                              BOOL upper = ch.length == 1 && isupper(c);
                              Press(w, ch, ch.lowercaseString, LetterCode(c), upper ? NSEventModifierFlagShift : 0);
                          }];
    return YES;
}

#endif
