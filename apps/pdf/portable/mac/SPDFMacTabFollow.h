#pragma once
#import "SPDFMacDelegatePrivate.h"

// A tab whose file the person moved in Finder (or whose folder they moved) follows it instead of saying "File moved
// or deleted". The tab remembers which file it shows (its volume and file number) each time it is shown; when that
// path is gone, the file is looked up by that number, then by Collection's record of the document, which follows
// received files and files it captured. A file in the Trash, deleted, or replaced by another file is not followed.

// Remembers the file at `path` for `tab` (nothing when no regular file is there, so a missing file keeps the last).
void SPDFTabRememberFile(SPDFDocumentTab* tab, NSString* path);

@interface ShenzhenMacDelegate (SPDFTabFollow)
// YES when `tab`'s file at `path` moved and the tab now shows it where it is (its reload is under way).
- (BOOL)followMovedTab:(SPDFDocumentTab*)tab path:(NSString*)path;
@end
