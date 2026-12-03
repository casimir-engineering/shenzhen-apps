// szdrive's end inside the app: a local driver for test builds only (tools/szdrive/README.md).
//
// Compiled in only with `make mac-app SZPDF_TEST_DRIVER=1`; without it this file is empty. tools/release.sh refuses to
// run with SZPDF_TEST_DRIVER set, so a release never carries it.
//
// It listens on a Unix socket only this user can open ($TMPDIR/szdrive/ShenzhenPDF-<pid>.sock, 0600 in a 0700
// folder), one JSON request per line, one JSON answer per line. Every request runs on the main thread. Input is
// delivered inside the app (NSWindow sendEvent:, a drop target's NSDraggingDestination methods with a private named
// pasteboard), so it needs no Accessibility permission, never moves the real pointer, never touches the general
// pasteboard, and works on a window behind others. While a request runs the app refuses to activate itself, and the
// target window reads as key so first clicks are not swallowed.
#if SZPDF_TEST_DRIVER

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#import "SPDFMacTestDriverEvents.h"

static BOOL gDriving;
static __weak NSWindow *gDriveWindow;
static IMP oIsActive, oIsKey;
static NSString *gSocketPath;

static BOOL IsActive(id s, SEL c) { return gDriving ? YES : ((BOOL (*)(id, SEL))oIsActive)(s, c); }
static BOOL IsKey(id s, SEL c) {
    if (gDriving && s == gDriveWindow) return YES;
    return ((BOOL (*)(id, SEL))oIsKey)(s, c);
}
static IMP oActivateIgnoring, oActivate, oRunningActivate;
static void ActivateIgnoring(id s, SEL c, BOOL b) {
    if (gDriving) return NSLog(@"szdrive: refused %@ during a driver request", NSStringFromSelector(c));
    ((void (*)(id, SEL, BOOL))oActivateIgnoring)(s, c, b);
}
static void Activate(id s, SEL c) {
    if (gDriving) return NSLog(@"szdrive: refused %@ during a driver request", NSStringFromSelector(c));
    ((void (*)(id, SEL))oActivate)(s, c);
}
static BOOL RunningActivate(id s, SEL c, NSUInteger o) {
    if (gDriving) {
        NSLog(@"szdrive: refused %@ during a driver request", NSStringFromSelector(c));
        return NO;
    }
    return ((BOOL (*)(id, SEL, NSUInteger))oRunningActivate)(s, c, o);
}
static void Replace(Class cls, SEL selector, IMP imp, IMP *original) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    *original = method_getImplementation(method);
    class_replaceMethod(cls, selector, imp, method_getTypeEncoding(method));
}

void SZDriveSetTargetWindow(NSWindow *window) { gDriveWindow = window; }

#pragma mark - Views and windows

NSView *SZDriveRoot(NSWindow *w) { return w.contentView.superview ?: w.contentView; }

static NSArray<NSView *> *AllViews(NSView *root) {
    NSMutableArray *views = [NSMutableArray arrayWithObject:root];
    for (NSView *subview in root.subviews) [views addObjectsFromArray:AllViews(subview)];
    return views;
}
BOOL SZDriveVisible(NSView *view) {
    if (!view.window || NSWidth(view.bounds) < 1 || NSHeight(view.bounds) < 1) return NO;
    for (NSView *v = view; v; v = v.superview)
        if (v.hidden || v.alphaValue < 0.01) return NO;
    return YES;
}
static NSString *Label(NSView *view) {
    if ([view isKindOfClass:NSTextField.class]) {
        NSString *s = ((NSTextField *)view).stringValue;
        if (s.length) return s;
        s = ((NSTextField *)view).placeholderString;
        if (s.length) return s;
    }
    if ([view isKindOfClass:NSTextView.class] && ((NSTextView *)view).string.length) return ((NSTextView *)view).string;
    if ([view isKindOfClass:NSButton.class] && ((NSButton *)view).title.length) return ((NSButton *)view).title;
    NSString *label = view.accessibilityLabel;
    if (label.length) return label;
    label = view.accessibilityTitle;
    return label.length ? label : nil;
}
static NSString *Identifier(NSView *view) {
    NSString *ident = view.accessibilityIdentifier;
    if (ident.length) return ident;
    return view.identifier.length && ![view.identifier hasPrefix:@"_NS:"] ? view.identifier : nil;
}
// Window coordinates for szdrive: points from the window's top-left corner, y down, frame included (title bar), the
// same as a pixel of a `screenshot` divided by its scale.
NSPoint SZDriveToWindow(NSWindow *w, NSPoint topLeft) { return NSMakePoint(topLeft.x, NSHeight(w.frame) - topLeft.y); }
static NSDictionary *Frame(NSView *view) {
    NSRect r = [view convertRect:view.bounds toView:nil];
    CGFloat h = NSHeight(view.window.frame);
    return @{@"x" : @(round(NSMinX(r))), @"y" : @(round(h - NSMaxY(r))), @"w" : @(round(NSWidth(r))), @"h" : @(round(NSHeight(r)))};
}
static NSArray<NSWindow *> *Windows(void) {
    NSMutableArray *list = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows)  // popovers first: they are what a test usually means
        if (w.isVisible && [NSStringFromClass(w.class) containsString:@"Popover"]) [list addObject:w];
    for (NSWindow *w in NSApp.windows)
        if (w.isVisible && ![list containsObject:w]) [list addObject:w];
    return list;
}
static NSDictionary *DescribeWindow(NSWindow *w) {
    NSRect f = w.frame;
    return @{@"window" : @(w.windowNumber), @"title" : w.title ?: @"", @"class" : NSStringFromClass(w.class),
             @"popover" : @([NSStringFromClass(w.class) containsString:@"Popover"]),
             @"frame" : @{@"x" : @(NSMinX(f)), @"y" : @(NSMinY(f)), @"w" : @(NSWidth(f)), @"h" : @(NSHeight(f))},
             @"key" : @(((BOOL (*)(id, SEL))oIsKey)(w, @selector(isKeyWindow))), @"main" : @(w.isMainWindow)};
}
static NSDictionary *DescribeView(NSView *view) {
    NSMutableDictionary *d = [@{@"class" : NSStringFromClass(view.class), @"frame" : Frame(view),
                                @"window" : @(view.window.windowNumber)} mutableCopy];
    NSString *label = Label(view), *ident = Identifier(view), *role = view.accessibilityRole;
    if (label) d[@"label"] = label;
    if (ident) d[@"id"] = ident;
    if (role) d[@"role"] = role;
    if ([view isKindOfClass:NSControl.class]) d[@"enabled"] = @(((NSControl *)view).enabled);
    if (view.window.firstResponder == view) d[@"focused"] = @YES;
    if (view.registeredDraggedTypes.count) d[@"drop"] = @YES;
    return d;
}

static NSWindow *WindowFor(NSDictionary *req, NSString **error) {
    id want = req[@"window"];
    if (!want) {
        NSWindow *w = Windows().firstObject;
        if (!w) *error = @"no visible window";
        return w;
    }
    for (NSWindow *w in NSApp.windows) {
        if ([want isKindOfClass:NSNumber.class] && w.windowNumber == [want integerValue]) return w;
        if ([want isKindOfClass:NSString.class] && w.isVisible &&
            [w.title rangeOfString:want options:NSCaseInsensitiveSearch].location != NSNotFound)
            return w;
    }
    *error = [NSString stringWithFormat:@"no window %@", want];
    return nil;
}

static BOOL Matches(NSView *view, NSDictionary *req, BOOL exact) {
    if (req[@"id"] && ![Identifier(view) isEqualToString:req[@"id"]]) return NO;
    if (req[@"class"] && ![NSStringFromClass(view.class) isEqualToString:req[@"class"]]) return NO;
    if (req[@"role"] && ![view.accessibilityRole isEqualToString:req[@"role"]]) return NO;
    if (req[@"label"]) {
        NSString *label = Label(view);
        if (!label) return NO;
        if (exact ? ![label isEqualToString:req[@"label"]]
                  : [label rangeOfString:req[@"label"] options:NSCaseInsensitiveSearch].location == NSNotFound)
            return NO;
    }
    return YES;
}
// Elements named by id, label (exact first, then contained, any case), class or role; in `window` if given.
static NSArray<NSView *> *FindAll(NSDictionary *req) {
    NSArray<NSWindow *> *windows = Windows();
    if (req[@"window"]) {
        NSString *error = nil;
        NSWindow *w = WindowFor(req, &error);
        windows = w ? @[ w ] : @[];
    }
    for (int pass = 0; pass < 2; pass++) {
        NSMutableArray *found = [NSMutableArray array];
        for (NSWindow *w in windows)
            for (NSView *view in AllViews(SZDriveRoot(w)))
                if (SZDriveVisible(view) && Matches(view, req, pass == 0)) [found addObject:view];
        if (found.count || !req[@"label"]) return found;
    }
    return @[];
}
static BOOL NamesElement(NSDictionary *req) { return req[@"id"] || req[@"label"] || req[@"class"] || req[@"role"]; }
static NSView *FindOne(NSDictionary *req, NSString **error) {
    NSArray *found = FindAll(req);
    NSUInteger index = [req[@"index"] unsignedIntegerValue];
    if (index >= found.count) {
        *error = found.count ? [NSString stringWithFormat:@"only %lu match", (unsigned long)found.count] : @"no such element";
        return nil;
    }
    return found[index];
}
// The window and window point a request aims at: an element's centre, or x, y in `window`.
static BOOL Target(NSDictionary *req, NSWindow **window, NSPoint *point, NSView **view, NSString **error) {
    if (NamesElement(req)) {
        NSView *v = FindOne(req, error);
        if (!v) return NO;
        [v scrollRectToVisible:v.bounds];
        [v.window layoutIfNeeded];
        *window = v.window;
        *point = [v convertPoint:NSMakePoint(NSMidX(v.bounds), NSMidY(v.bounds)) toView:nil];
        if (view) *view = v;
        NSView *hit = [SZDriveRoot(v.window) hitTest:*point];
        if (!(hit == v || [hit isDescendantOf:v] || [v isDescendantOf:hit]) && ![req[@"force"] boolValue]) {
            *error = [NSString stringWithFormat:@"covered: its centre lands on %@ (force=true to click anyway)", hit.className];
            return NO;
        }
        return YES;
    }
    if (!req[@"x"] || !req[@"y"]) {
        *error = @"name an element (id, label, class, role) or give x and y";
        return NO;
    }
    *window = WindowFor(req, error);
    if (!*window) return NO;
    *point = SZDriveToWindow(*window, NSMakePoint([req[@"x"] doubleValue], [req[@"y"] doubleValue]));
    if (view) *view = [SZDriveRoot(*window) hitTest:*point];
    return YES;
}

#pragma mark - Screenshot

static NSDictionary *Screenshot(NSWindow *w) {
    NSView *view = SZDriveRoot(w);
    [view layoutSubtreeIfNeeded];
    NSRect bounds = view.bounds;
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:bounds];
    if (!rep) return @{@"ok" : @NO, @"error" : @"window has nothing to draw"};
    [view.effectiveAppearance performAsCurrentDrawingAppearance:^{ [view cacheDisplayInRect:bounds toBitmapImageRep:rep]; }];
    // Over the window's own background, so transparent parts read as they do on screen.
    NSBitmapImageRep *out = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:rep.pixelsWide pixelsHigh:rep.pixelsHigh bitsPerSample:8
                 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0
                    bitsPerPixel:0];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:out];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    NSRect all = NSMakeRect(0, 0, rep.pixelsWide, rep.pixelsHigh);
    [view.effectiveAppearance performAsCurrentDrawingAppearance:^{
        [(w.backgroundColor ?: NSColor.windowBackgroundColor) setFill];
        NSRectFill(all);
    }];
    [rep drawInRect:all fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO
              hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [out representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return @{@"ok" : @YES, @"png" : [png base64EncodedStringWithOptions:0], @"window" : @(w.windowNumber),
             @"scale" : @(rep.pixelsWide / MAX(NSWidth(bounds), 1)), @"width" : @(rep.pixelsWide),
             @"height" : @(rep.pixelsHigh)};
}

#pragma mark - Requests

static NSDictionary *Fail(NSString *error) { return @{@"ok" : @NO, @"error" : error ?: @"failed"}; }

static NSDictionary *Perform(NSDictionary *req) {
    NSString *cmd = req[@"cmd"];
    NSString *error = nil;
    if ([cmd isEqualToString:@"ping"])
        return @{@"ok" : @YES, @"pid" : @(getpid()), @"version" : NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"",
                 @"build" : NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"] ?: @""};
    if ([cmd isEqualToString:@"windows"]) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSWindow *w in Windows()) [list addObject:DescribeWindow(w)];
        return @{@"ok" : @YES, @"windows" : list};
    }
    if ([cmd isEqualToString:@"elements"] || [cmd isEqualToString:@"find"]) {
        NSMutableArray *list = [NSMutableArray array];
        NSArray *views = FindAll(req);
        BOOL all = [req[@"all"] boolValue] || [cmd isEqualToString:@"find"];
        for (NSView *v in views)
            if (all || Label(v) || Identifier(v) || v.registeredDraggedTypes.count) [list addObject:DescribeView(v)];
        return @{@"ok" : @YES, @"elements" : list};
    }
    if ([cmd isEqualToString:@"screenshot"]) {
        NSWindow *w = WindowFor(req, &error);
        return w ? Screenshot(w) : Fail(error);
    }
    NSWindow *window = nil;
    NSPoint point = NSZeroPoint;
    NSView *view = nil;
    if ([cmd isEqualToString:@"type"] || [cmd isEqualToString:@"key"]) {
        if (NamesElement(req) || req[@"x"]) {  // focus it first, with a click
            if (!Target(req, &window, &point, &view, &error)) return Fail(error);
            gDriveWindow = window;
            SZDriveMouse(window, point, @"left", 1, nil, 0);
        } else if (!(window = WindowFor(req, &error))) {
            return Fail(error);
        }
        gDriveWindow = window;
        BOOL ok = [cmd isEqualToString:@"type"] ? SZDriveType(window, req[@"text"] ?: @"", [req[@"insert"] boolValue], &error)
                                                : SZDriveKey(window, req[@"key"] ?: @"", req[@"mods"] ?: @"", &error);
        return ok ? @{@"ok" : @YES, @"focused" : DescribeView((NSView *)window.firstResponder ?: SZDriveRoot(window))}
                  : Fail(error);
    }
    if (!Target(req, &window, &point, &view, &error)) return Fail(error);
    gDriveWindow = window;
    NSMutableDictionary *result = [@{@"ok" : @YES, @"window" : @(window.windowNumber)} mutableCopy];
    if (view) result[@"target"] = DescribeView(view);
    NSUInteger mods = SZDriveModifiers(req[@"mods"] ?: @"");
    if ([cmd isEqualToString:@"click"] || [cmd isEqualToString:@"double-click"]) {
        SZDriveMouse(window, point, @"left", [cmd isEqualToString:@"click"] ? 1 : 2, nil, mods);
    } else if ([cmd isEqualToString:@"move"]) {
        SZDriveMove(window, point);
    } else if ([cmd isEqualToString:@"right-click"]) {
        NSArray *items = SZDriveContextMenu(window, point, view, req[@"pick"], &error);
        if (!items) return Fail(error);
        result[@"menu"] = items;
    } else if ([cmd isEqualToString:@"drag"]) {
        NSWindow *toWindow = window;
        NSPoint to;
        if (req[@"to"]) {
            NSMutableDictionary *dest = [req[@"to"] mutableCopy];
            if (!dest[@"window"] && !NamesElement(dest)) dest[@"window"] = @(window.windowNumber);
            dest[@"force"] = @YES;
            if (!Target(dest, &toWindow, &to, NULL, &error)) return Fail(error);
            if (toWindow != window) return Fail(@"drag stays in one window");
        } else {
            to = NSMakePoint(point.x + [req[@"dx"] doubleValue], point.y - [req[@"dy"] doubleValue]);
        }
        SZDriveMouse(window, point, @"left", 1, [NSValue valueWithPoint:to], mods);
    } else if ([cmd isEqualToString:@"scroll"]) {
        if (!SZDriveScroll(view, [req[@"dx"] doubleValue], [req[@"dy"] doubleValue], &error)) return Fail(error);
    } else if ([cmd isEqualToString:@"drop"]) {
        NSArray *files = req[@"files"];
        if (![files isKindOfClass:NSArray.class] || !files.count) return Fail(@"drop needs files: [absolute paths]");
        NSDictionary *drop = SZDriveDrop(window, point, view, files, &error);
        if (!drop) return Fail(error);
        [result addEntriesFromDictionary:drop];
    } else {
        return Fail([NSString stringWithFormat:@"unknown cmd %@", cmd]);
    }
    return result;
}

// On the main thread in every run loop mode (a menu or a drag tracking loop included), waiting at most a minute.
static NSDictionary *HandleOnMain(NSDictionary *req) {
    __block NSDictionary *answer = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
        @autoreleasepool {
            gDriving = YES;
            @try {
                answer = Perform(req);
            } @catch (NSException *exception) {
                answer = Fail([NSString stringWithFormat:@"exception: %@", exception.reason]);
            }
            gDriving = NO;
            gDriveWindow = nil;
        }
        dispatch_semaphore_signal(done);
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)))
        return Fail(@"the main thread did not take the request within 60 s");
    return answer;
}

#pragma mark - Socket

static void Serve(int client) {
    uid_t uid = (uid_t)-1;
    gid_t gid;
    if (getpeereid(client, &uid, &gid) != 0 || uid != getuid()) {
        close(client);
        return;
    }
    NSMutableData *buffer = [NSMutableData data];
    char chunk[65536];
    ssize_t n;
    while ((n = read(client, chunk, sizeof chunk)) > 0) {
        [buffer appendBytes:chunk length:(NSUInteger)n];
        for (;;) {
            const char *bytes = (const char *)buffer.bytes;
            const char *newline = (const char *)memchr(bytes, '\n', buffer.length);
            if (!newline) break;
            NSUInteger length = (NSUInteger)(newline - bytes);
            NSData *line = [buffer subdataWithRange:NSMakeRange(0, length)];
            [buffer replaceBytesInRange:NSMakeRange(0, length + 1) withBytes:NULL length:0];
            if (!line.length) continue;
            @autoreleasepool {
                id req = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
                NSDictionary *answer = [req isKindOfClass:NSDictionary.class] ? HandleOnMain(req) : Fail(@"not a JSON object");
                if (req[@"id"] && [req isKindOfClass:NSDictionary.class]) {
                    NSMutableDictionary *m = [answer mutableCopy];
                    m[@"id"] = req[@"id"];
                    answer = m;
                }
                NSMutableData *out = [[NSJSONSerialization dataWithJSONObject:answer options:0 error:nil] mutableCopy];
                [out appendBytes:"\n" length:1];
                const char *p = (const char *)out.bytes;
                size_t left = out.length;
                while (left) {
                    ssize_t w = write(client, p, left);
                    if (w <= 0) break;
                    p += w, left -= (size_t)w;
                }
            }
        }
    }
    close(client);
}

static void RemoveSocket(void) {
    if (gSocketPath) unlink(gSocketPath.fileSystemRepresentation);
}

static void Listen(void) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"szdrive"];
    mkdir(dir.fileSystemRepresentation, 0700);
    struct stat st;
    if (lstat(dir.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != getuid()) {
        NSLog(@"szdrive: %@ is not a folder of this user's; the test driver is off", dir);
        return;
    }
    chmod(dir.fileSystemRepresentation, 0700);
    gSocketPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"ShenzhenPDF-%d.sock", getpid()]];
    struct sockaddr_un addr = {};
    addr.sun_family = AF_UNIX;
    if (strlen(gSocketPath.fileSystemRepresentation) >= sizeof addr.sun_path) {
        NSLog(@"szdrive: socket path too long: %@", gSocketPath);
        return;
    }
    strlcpy(addr.sun_path, gSocketPath.fileSystemRepresentation, sizeof addr.sun_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    unlink(addr.sun_path);
    mode_t old = umask(0177);
    int bound = bind(fd, (struct sockaddr *)&addr, sizeof addr);
    umask(old);
    if (fd < 0 || bound != 0 || chmod(addr.sun_path, 0600) != 0 || listen(fd, 4) != 0) {
        NSLog(@"szdrive: cannot listen on %@: %s", gSocketPath, strerror(errno));
        if (fd >= 0) close(fd);
        return;
    }
    atexit(RemoveSocket);
    [NSThread detachNewThreadWithBlock:^{
        for (;;) {
            int client = accept(fd, NULL, NULL);
            if (client < 0) {
                if (errno == EINTR) continue;
                return;
            }
            [NSThread detachNewThreadWithBlock:^{ Serve(client); }];
        }
    }];
    NSLog(@"ShenzhenPDF TEST BUILD with the szdrive test driver (SZPDF_TEST_DRIVER): never ship it. Listening on %@",
          gSocketPath);
}

__attribute__((constructor)) static void SZDriveInstall(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Only the app itself: not szpdf, the companion or the updater's helper modes, which share this executable.
        if (!NSApp || ![NSStringFromClass([NSApp.delegate class]) isEqualToString:@"ShenzhenMacDelegate"]) return;
        Replace(NSWindow.class, @selector(isKeyWindow), (IMP)IsKey, &oIsKey);
        Replace(NSApplication.class, @selector(isActive), (IMP)IsActive, &oIsActive);
        Replace(NSApplication.class, @selector(activateIgnoringOtherApps:), (IMP)ActivateIgnoring, &oActivateIgnoring);
        if ([NSApplication instancesRespondToSelector:sel_registerName("activate")])
            Replace(NSApplication.class, sel_registerName("activate"), (IMP)Activate, &oActivate);
        Replace(NSRunningApplication.class, @selector(activateWithOptions:), (IMP)RunningActivate, &oRunningActivate);
        Listen();
    });
}

#endif
