#import "SPDFMacDelegatePrivate.h"
#import "SPDFMacSupport.h"
#import "SPDFMacCommentActions.h"
#import "SPDFMacFileCopy.h"
#import "SPDFMacMarkdownDelegatePrivate.h"
#import "SPDFMacMarkdownSession.h"

@interface ShenzhenMacDelegate (SPDFTabFileActionsPrivate)
- (void)showPathInFolder:(NSString*)path;
- (NSString*)trimmedSelectedTextForCommand;
@end

@implementation ShenzhenMacDelegate (SPDFTabFileActions)
- (void)showTabInFolderAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_tabs.count) {
        NSBeep();
        return;
    }
    SPDFDocumentTab* tab = _tabs[(NSUInteger)index];
    [self showPathInFolder:tab.path];
}

- (void)copyPathStringToPasteboard:(NSString*)path statusMessage:(NSString*)statusMessage {
    if (!path.length) {
        NSBeep();
        return;
    }

    NSPasteboard* pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    if (![pasteboard setString:path forType:NSPasteboardTypeString]) {
        NSBeep();
        return;
    }
    _statusLabel.stringValue = statusMessage ?: @"Path copied.";
}

- (void)copyTabFileToPasteboardAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_tabs.count) {
        NSBeep();
        return;
    }
    SPDFDocumentTab* tab = _tabs[(NSUInteger)index];
    if (!tab.path.length) {
        NSBeep();
        return;
    }

    // A Markdown document's comments live in a file beside it; the copy takes both, so they stay together.
    NSMutableArray<NSString*>* files = [NSMutableArray arrayWithObject:tab.path];
    NSString* comments = [self existingCommentsFileForPath:tab.path];
    if (comments) [files addObject:comments];
    if (!SPDFWriteFilesToPasteboard(files, NSPasteboard.generalPasteboard)) {
        NSBeep();
        return;
    }
    _statusLabel.stringValue = comments ? @"Document and comments copied." : @"File copied.";
}

- (void)copyTabPathToPasteboardAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_tabs.count) {
        NSBeep();
        return;
    }
    SPDFDocumentTab* tab = _tabs[(NSUInteger)index];
    [self copyPathStringToPasteboard:tab.path statusMessage:@"Path copied."];
}

// Copy the tab's title — the document name without its .pdf extension.
- (void)copyTabTitleToPasteboardAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_tabs.count) {
        NSBeep();
        return;
    }
    SPDFDocumentTab* tab = _tabs[(NSUInteger)index];
    NSString* title = tab.path.length ? spdf_display_name_for_path(tab.path) : tab.title;
    [self copyPathStringToPasteboard:title ?: @"" statusMessage:@"Title copied."];
}

// Cmd+C and Edit > Copy. What is selected (text, a Markdown picture) is copied as before; with nothing selected, the
// document in front is copied as its file, so it pastes into Finder, Mail, Messages, WeChat or Slack as the file.
// Annotate's canvases and pictures copy their whole image themselves (SPDFMacAnnotateMenus.mm).
- (BOOL)hasCopyableSelection {
    return [self trimmedSelectedTextForCommand].length > 0 ||
           ([self isMarkdownActive] && [self.activeMarkdownSession selectionContainsImage]);
}

- (BOOL)canCopyFrontDocument {
    NSString* path = [self hasActiveDocument] ? [self selectedTab].path : nil;
    BOOL directory = YES;
    return path.length && [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory] && !directory;
}

- (void)copy:(id)sender {
    if ([self hasCopyableSelection]) {
        [self copySelection:sender];
        return;
    }
    if (![self canCopyFrontDocument]) {
        NSBeep();
        return;
    }
    [self copyTabFileToPasteboardAtIndex:_selectedTabIndex];
}

@end
