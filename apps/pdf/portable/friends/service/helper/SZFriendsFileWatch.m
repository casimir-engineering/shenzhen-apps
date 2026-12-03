// The folders of the files the open conversations show, watched (SZFriendsFileWatch.h).

#import "service/helper/SZFriendsFileWatch.h"

#include <fcntl.h>
#include <unistd.h>

static const int64_t SZFriendsFileWatchCoalesce = 250 * NSEC_PER_MSEC;

@implementation SZFriendsFileWatch {
    dispatch_queue_t _queue;
    dispatch_block_t _onChange;
    NSMutableDictionary<NSString *, dispatch_source_t> *_sources; // by folder path
    BOOL _pending;
}

- (instancetype)initWithQueue:(dispatch_queue_t)queue onChange:(dispatch_block_t)onChange {
    if ((self = [super init])) {
        _queue = queue;
        _onChange = [onChange copy];
        _sources = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)dealloc {
    for (dispatch_source_t source in _sources.allValues) dispatch_source_cancel(source);
}

- (NSUInteger)watchedFolderCount {
    return _sources.count;
}

// The folder holding `path`, or its nearest existing parent while that folder is not there.
static NSString *_Nullable SZFriendsWatchedFolder(NSString *path) {
    NSString *folder = path.stringByDeletingLastPathComponent;
    BOOL isFolder = NO;
    NSFileManager *files = NSFileManager.defaultManager;
    while (folder.length > 1 && !([files fileExistsAtPath:folder isDirectory:&isFolder] && isFolder)) {
        folder = folder.stringByDeletingLastPathComponent;
    }
    return folder.length > 1 ? folder : nil;
}

- (void)watchFilesAtPaths:(NSSet<NSString *> *)paths {
    NSMutableSet<NSString *> *folders = [NSMutableSet set];
    for (NSString *path in paths) {
        if (!path.isAbsolutePath) continue;
        NSString *folder = SZFriendsWatchedFolder(path);
        if (folder != nil) [folders addObject:folder];
    }
    for (NSString *folder in _sources.allKeys) {
        if ([folders containsObject:folder]) continue;
        dispatch_source_cancel(_sources[folder]);
        [_sources removeObjectForKey:folder];
    }
    for (NSString *folder in folders) {
        if (_sources[folder] != nil) continue;
        int descriptor = open(folder.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
        if (descriptor < 0) continue;
        dispatch_source_t source = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)descriptor,
            DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE, _queue);
        if (source == nil) {
            close(descriptor);
            continue;
        }
        __weak SZFriendsFileWatch *weakSelf = self;
        NSString *watched = folder;
        dispatch_source_set_event_handler(source, ^{ [weakSelf folderChanged:watched]; });
        dispatch_source_set_cancel_handler(source, ^{ close(descriptor); });
        dispatch_resume(source);
        _sources[folder] = source;
    }
}

- (void)folderChanged:(NSString *)folder {
    dispatch_source_t source = _sources[folder];
    // The folder itself moved or went away: this watch is over; the next watchFilesAtPaths: finds where to look.
    if (source != nil && (dispatch_source_get_data(source) &
                          (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE))) {
        dispatch_source_cancel(source);
        [_sources removeObjectForKey:folder];
    }
    if (_pending) return;
    _pending = YES;
    __weak SZFriendsFileWatch *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, SZFriendsFileWatchCoalesce), _queue, ^{
        SZFriendsFileWatch *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        strongSelf->_pending = NO;
        strongSelf->_onChange();
    });
}

@end
