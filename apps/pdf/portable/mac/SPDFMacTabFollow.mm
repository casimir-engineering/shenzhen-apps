#import "SPDFMacTabFollow.h"
#import "SPDFMacCollectionIntegration.h"
#import "SPDFMacCollectionReaderNavigation.h"
#import "SPDFMacCollectionStore.h"
#import "SPDFMacMarkdownDelegatePrivate.h"
#import <fcntl.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <unistd.h>

static char SPDFTabFileKey;

void SPDFTabRememberFile(SPDFDocumentTab* tab, NSString* path) {
    struct stat info = {};
    if (!tab || !path.length || stat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode)) return;
    objc_setAssociatedObject(tab, &SPDFTabFileKey, @[ @((unsigned long long)info.st_dev), @((unsigned long long)info.st_ino) ],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Where that file is now: macOS finds a file by its volume and number (/.vol), the way a Finder alias does.
static NSString* SPDFPathOfFile(NSArray<NSNumber*>* file) {
    if (file.count != 2) return nil;
    NSString* lookup = [NSString stringWithFormat:@"/.vol/%llu/%llu", file[0].unsignedLongLongValue,
                        file[1].unsignedLongLongValue];
    int fd = open(lookup.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return nil;
    char buffer[MAXPATHLEN] = {0};
    BOOL found = fcntl(fd, F_GETPATH, buffer) == 0;
    close(fd);
    return found ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:buffer length:strlen(buffer)] : nil;
}

// A file in the Trash is on its way to being deleted: the tab says so rather than showing it from there.
static BOOL SPDFIsUsablePlace(NSString* path, NSString* previous) {
    if (!path.length || [path isEqualToString:previous]) return NO;
    for (NSString* component in path.pathComponents)
        if ([component isEqualToString:@".Trash"] || [component isEqualToString:@".Trashes"]) return NO;
    struct stat info = {};
    return stat(path.fileSystemRepresentation, &info) == 0 && S_ISREG(info.st_mode);
}

@implementation ShenzhenMacDelegate (SPDFTabFollow)

- (NSString*)movedPlaceOfTab:(SPDFDocumentTab*)tab path:(NSString*)path {
    NSString* found = SPDFPathOfFile(objc_getAssociatedObject(tab, &SPDFTabFileKey));
    if (SPDFIsUsablePlace(found, path)) return found;
    // Collection keeps following a document it holds (received files, and any capture of the moved file).
    NSString* recorded = [SPDFMacCollectionStore.defaultStore documentForPath:path][@"path"];
    return [recorded isKindOfClass:NSString.class] && SPDFIsUsablePlace(recorded, path) ? recorded : nil;
}

- (BOOL)followMovedTab:(SPDFDocumentTab*)tab path:(NSString*)path {
    if (!tab || !path.length || [NSFileManager.defaultManager fileExistsAtPath:path]) return NO;
    NSString* now = [self movedPlaceOfTab:tab path:path];
    if (!now) return NO;
    // As Collection's Locate does when it finds a moved original (SPDFMacCollectionIntegration.mm).
    [self discardCachedRuntimeForTab:tab];
    [self collectionSetVersionInfo:nil forTab:tab];
    tab.workingPath = nil;
    tab.readOnly = NO;
    tab.collectionVersionLabel = nil;
    tab.path = now;
    tab.title = now.lastPathComponent.stringByDeletingPathExtension;
    tab.missingFile = NO;
    tab.missingMessage = @"";
    SPDFTabRememberFile(tab, now);
    [self savePersistentState];
    // The load that found the file gone is still on the stack: the tab reloads once it has returned.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSInteger index = (NSInteger)[self->_tabs indexOfObjectIdenticalTo:tab];
        if (index == self->_selectedTabIndex && [tab.path isEqualToString:now]) [self loadSelectedTab];
        else [self updateTabStrip];
    });
    return YES;
}

@end
