// Files the person moved (SZFriendsTransfers.h, ReceivedMoves): received ones, and their own (a copy from another of
// their computers, the file one was sent from). A bookmark finds a file by what it is, not by its path, so a file
// moved in Finder, or inside a folder that moved, is found where it is now; the row then names that path, and Open,
// Show in Finder, the received view and the person's other computers all use it.

#import <sys/stat.h>
#import <objc/runtime.h>
#import "service/store/SZFriendsStoreInternal.h"

NS_ASSUME_NONNULL_BEGIN

static NSString *const SZFriendsReceivedBookmarksFileName = @"received-bookmarks.plist";
// A file that cannot be found is looked for again after this long, not on every snapshot.
static const NSTimeInterval SZFriendsReceivedLookAgainSeconds = 10;

// transfer id -> {path, bookmark}, kept in memory and written to the state directory a moment after it changes.
@interface SZFriendsReceivedBookmarks : NSObject
@property(nonatomic, copy) NSString *file;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *entries;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *notFound;
@property(nonatomic) BOOL saving;
@end

@implementation SZFriendsReceivedBookmarks
@end

static BOOL SZFriendsIsRegularFile(NSString *path) {
    struct stat info;
    return path.length && lstat(path.fileSystemRepresentation, &info) == 0 && S_ISREG(info.st_mode);
}

// The Trash is where a deletion starts: a file there is gone, as far as the item is concerned.
static BOOL SZFriendsIsInTrash(NSURL *url) {
    for (NSString *component in url.pathComponents)
        if ([component isEqualToString:@".Trash"] || [component isEqualToString:@".Trashes"]) return YES;
    NSURL *trash = [NSFileManager.defaultManager URLForDirectory:NSTrashDirectory inDomain:NSUserDomainMask
                                               appropriateForURL:url create:NO error:NULL];
    return trash.path.length && [url.path hasPrefix:[trash.path stringByAppendingString:@"/"]];
}

@implementation SZFriendsTransfers (ReceivedMoves)

- (SZFriendsReceivedBookmarks *)receivedBookmarks {
    static char key;
    @synchronized(self) {
        SZFriendsReceivedBookmarks *bookmarks = objc_getAssociatedObject(self, &key);
        if (bookmarks) return bookmarks;
        bookmarks = [SZFriendsReceivedBookmarks new];
        bookmarks.file = [self.receivedDirectory.stringByDeletingLastPathComponent // the state directory
                                     stringByAppendingPathComponent:SZFriendsReceivedBookmarksFileName];
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:bookmarks.file];
        bookmarks.entries = [NSMutableDictionary dictionary];
        for (NSString *transferID in saved) {
            NSDictionary *entry = saved[transferID];
            if ([transferID isKindOfClass:NSString.class] && [entry isKindOfClass:NSDictionary.class] &&
                [entry[@"path"] isKindOfClass:NSString.class] && [entry[@"bookmark"] isKindOfClass:NSData.class])
                bookmarks.entries[transferID] = entry;
        }
        bookmarks.notFound = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(self, &key, bookmarks, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return bookmarks;
    }
}

// Written once for a burst of changes (the first snapshot after an update remembers every listed file at once).
- (void)saveReceivedBookmarksSoon:(SZFriendsReceivedBookmarks *)bookmarks {
    if (bookmarks.saving) return;
    bookmarks.saving = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC / 2)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *copy;
        @synchronized(self) {
            bookmarks.saving = NO;
            copy = [bookmarks.entries copy];
        }
        [copy writeToURL:[NSURL fileURLWithPath:bookmarks.file] error:NULL];
        chmod(bookmarks.file.fileSystemRepresentation, 0600);
    });
}

- (void)rememberReceivedFileWithID:(NSString *)transferID path:(NSString *)path {
    SZFriendsReceivedBookmarks *bookmarks = [self receivedBookmarks];
    @synchronized(self) {
        if ([bookmarks.entries[transferID][@"path"] isEqualToString:path]) return;
    }
    NSData *bookmark = [[NSURL fileURLWithPath:path] bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                                               relativeToURL:nil error:NULL];
    if (!bookmark) return;
    @synchronized(self) {
        bookmarks.entries[transferID] = @{@"path" : path, @"bookmark" : bookmark};
        [bookmarks.notFound removeObjectForKey:transferID];
        [self saveReceivedBookmarksSoon:bookmarks];
    }
}

// Where the file `key` remembers is now, when it moved: nil while it is at `path`, cannot be found, is in the Trash, or
// was looked for a moment ago.
- (nullable NSURL *)movedFileWithKey:(NSString *)key path:(NSString *)path {
    if (SZFriendsIsRegularFile(path)) {
        [self rememberReceivedFileWithID:key path:path];
        return nil;
    }
    SZFriendsReceivedBookmarks *bookmarks = [self receivedBookmarks];
    NSData *bookmark;
    @synchronized(self) {
        NSDate *looked = bookmarks.notFound[key];
        if (looked && -looked.timeIntervalSinceNow < SZFriendsReceivedLookAgainSeconds) return nil;
        bookmarks.notFound[key] = [NSDate date];
        bookmark = bookmarks.entries[key][@"bookmark"];
    }
    if (!bookmark) return nil;
    BOOL stale = NO;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark
                                           options:NSURLBookmarkResolutionWithoutUI |
                                                   NSURLBookmarkResolutionWithoutMounting
                                     relativeToURL:nil
                               bookmarkDataIsStale:&stale
                                             error:NULL];
    NSString *now = url.filePathURL.URLByStandardizingPath.path;
    if (!now.length || [now isEqualToString:path] || !SZFriendsIsRegularFile(now) || SZFriendsIsInTrash(url))
        return nil;
    return [NSURL fileURLWithPath:now];
}

// Moves the row's `column` from `path` to where the file is now, for a row of the right direction that still names
// `path` (so a copy published meanwhile, Get again or Download here, is kept). The new path, or nil.
- (nullable NSString *)followFileWithKey:(NSString *)key
                              transferID:(NSString *)transferID
                                  column:(NSString *)column
                                outgoing:(BOOL)outgoing
                                    path:(NSString *)path {
    if (!transferID.length || !path.length) return nil;
    NSString *now = [self movedFileWithKey:key path:path].path;
    if (!now) return nil;
    BOOL moved = [self.store performWrite:^BOOL(SZFriendsStoreDB *db, NSError **inner) {
        SZFriendsTransferRecord *row = SZFriendsTransferRowLoad(db, transferID);
        NSString *named = [column isEqualToString:@"source_path"] ? row.sourcePath : row.receivedPath;
        if (!row || row.outgoing != outgoing || ![named isEqualToString:path]) return NO;
        return SZFriendsTransferRowUpdate(db, transferID, @{column : now}, inner);
    } error:NULL];
    if (!moved) return nil;
    [self rememberReceivedFileWithID:key path:now];
    return now;
}

- (nullable NSString *)followReceivedFileWithID:(NSString *)transferID path:(NSString *)path {
    return [self followFileWithKey:transferID transferID:transferID column:@"received_path" outgoing:NO path:path];
}

- (SZFriendsTransferRecord *)followReceivedFile:(SZFriendsTransferRecord *)transfer {
    if (!transfer.outgoing) {
        if (transfer.state != SZFriendsTransferStateReceived || !transfer.receivedPath.length) return transfer;
        NSString *now = [self followReceivedFileWithID:transfer.transferID path:transfer.receivedPath];
        if (!now) return transfer;
        SZFriendsTransferRecord *moved = [transfer copy];
        moved.receivedPath = now;
        return moved;
    }
    // One of ours: a copy from another of our computers, and the file it was sent from, each followed on its own (the
    // same key as a received file for the copy; the source under its own).
    SZFriendsTransferRecord *moved = transfer;
    NSString *copy = transfer.receivedPath.length
                         ? [self followFileWithKey:transfer.transferID transferID:transfer.transferID
                                            column:@"received_path" outgoing:YES path:transfer.receivedPath]
                         : nil;
    NSString *source = transfer.sourcePath.length
                           ? [self followFileWithKey:[@"source/" stringByAppendingString:transfer.transferID]
                                          transferID:transfer.transferID column:@"source_path" outgoing:YES
                                                path:transfer.sourcePath]
                           : nil;
    if (copy || source) {
        moved = [transfer copy];
        if (copy) moved.receivedPath = copy;
        if (source) moved.sourcePath = source;
    }
    return moved;
}

@end

NS_ASSUME_NONNULL_END
