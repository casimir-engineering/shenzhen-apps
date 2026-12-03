// szdrive's input delivery inside the app (SPDFMacTestDriver.mm). Test builds only: SZPDF_TEST_DRIVER.
#pragma once
#if SZPDF_TEST_DRIVER
#import <AppKit/AppKit.h>

NSView *SZDriveRoot(NSWindow *window);
BOOL SZDriveVisible(NSView *view);
NSPoint SZDriveToWindow(NSWindow *window, NSPoint topLeft);
void SZDriveSetTargetWindow(NSWindow *window);

NSUInteger SZDriveModifiers(NSString *mods);
// Mouse down and up at `point` (window base coordinates), `clicks` times; with `dragTo`, dragged events to there first.
void SZDriveMouse(NSWindow *window, NSPoint point, NSString *button, NSInteger clicks, NSValue *dragTo, NSUInteger mods);
void SZDriveMove(NSWindow *window, NSPoint point);
// The context menu `view` gives a right click there, as {title, enabled} items; with `pick`, runs that item's action
// without showing the menu.
NSArray *SZDriveContextMenu(NSWindow *window, NSPoint point, NSView *view, NSString *pick, NSString **error);
BOOL SZDriveScroll(NSView *view, double dx, double dy, NSString **error);
// Files dropped through the NSDraggingDestination under `point`, on a private named pasteboard.
NSDictionary *SZDriveDrop(NSWindow *window, NSPoint point, NSView *view, NSArray<NSString *> *files, NSString **error);
BOOL SZDriveType(NSWindow *window, NSString *text, BOOL insert, NSString **error);
BOOL SZDriveKey(NSWindow *window, NSString *key, NSString *mods, NSString **error);
#endif
