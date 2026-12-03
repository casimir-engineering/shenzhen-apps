#import "SPDFMacClipboardIntegration.h"
@interface ShenzhenMacDelegate (SPDFMacClipboardPrivate)
- (NSString*)pathForStateFile:(NSString*)name;
- (void)showError:(NSString*)message detail:(NSString*)detail;
@end
@implementation ShenzhenMacDelegate (SPDFMacClipboard)
// Paste was pressed in this app, so the document it opens is meant to be seen: when another of its windows had the
// keyboard (Settings, the assistant's chat window, a panel), the document window comes in front of it. Before, the
// document opened behind that window and a second Cmd+V seemed needed.
- (void)showWindowForPastedDocument {
    if (_window && !_window.isKeyWindow) [_window makeKeyAndOrderFront:nil];
}
- (BOOL)pasteClipboardDocument:(NSPasteboard*)pasteboard {
    if ([self openFilesFromPasteboard:pasteboard]) {
        [self showWindowForPastedDocument];
        return YES;
    }
    NSData* imageData = SPDFClipboardImageData(pasteboard);
    if (!imageData) return NO;
    // Durable, app-owned sources allow normal YAML session restoration even
    // when Collection is disabled. Nothing is created until an explicit paste.
    NSString* directory = [self pathForStateFile:@"Pasted Images"];
    __weak ShenzhenMacDelegate* weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSError* error = nil;
            NSString* path = SPDFStoreClipboardImage(imageData, directory, &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                ShenzhenMacDelegate* owner = weakSelf;
                if (!owner) return;
                if (path) {
                    [owner openPath:path];
                    [owner showWindowForPastedDocument];
                }
                else [owner showError:@"Could not open clipboard image" detail:error.localizedDescription];
            });
        }
    });
    return YES;
}
@end
