// A click on a file's card in a conversation opens the file, as its Open link does: a format the app reads in the app,
// any other file in the app the Mac opens it with (SZFriendsHost -friendsOpenReceivedFileAtURL:). The links and
// buttons on the card keep their own clicks; a card without the file here (moved or deleted, not yet received) does
// nothing.

#import "mac/SZFriendsItemViewsInternal.h"
#import "mac/SZFriendsPage.h"
#import "mac/SZFriendsUI.h"

NS_ASSUME_NONNULL_BEGIN

@implementation SZFriendsTransferItemView (Click)

- (nullable NSString *)clickOpensPath {
    NSString *show = nil;
    for (NSDictionary *action in SZFArr(self.item, @"actions")) {
        if (![action isKindOfClass:NSDictionary.class]) continue;
        NSString *name = SZFStr(action, @"action"), *path = SZFStr(action, @"path");
        if (!path.length) continue;
        if ([name isEqualToString:@"open_file"]) return path;
        if ([name isEqualToString:@"show_file"]) show = path;
    }
    // Without Open, a file the app does not read: Show in Finder names the file itself, except a document's folder.
    BOOL folder = YES;
    return show && [NSFileManager.defaultManager fileExistsAtPath:show isDirectory:&folder] && !folder ? show : nil;
}

- (BOOL)clickIsOnCard:(NSEvent *)event {
    NSPoint point = [self.card convertPoint:event.locationInWindow fromView:nil];
    return event.clickCount == 1 && NSPointInRect(point, self.card.bounds);
}

- (void)mouseDown:(NSEvent *)event {
    if ([self clickIsOnCard:event] && [self clickOpensPath]) return; // opens on release, as a button does
    [super mouseDown:event];
}

- (void)mouseUp:(NSEvent *)event {
    NSString *path = [self clickIsOnCard:event] ? [self clickOpensPath] : nil;
    if (!path) {
        [super mouseUp:event];
        return;
    }
    [self.context performAction:@{@"action" : @"open_file", @"path" : path} ids:@{} reply:nil];
}

@end

NS_ASSUME_NONNULL_END
