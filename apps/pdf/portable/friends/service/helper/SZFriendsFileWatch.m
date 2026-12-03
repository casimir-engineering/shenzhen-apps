// The files the open conversations show and their folders, watched (SZFriendsFileWatch.h).

#import "service/helper/SZFriendsFileWatch.h"

#include <fcntl.h>
#include <unistd.h>

static const int64_t SZFriendsFileWatchCoalesce = 250 * NSEC_PER_MSEC;

@implementation SZFriendsFileWatch {
    dispatch_queue_t _queue;
    dispatch_block_t _onChange;
    NSMutableDictionary<NSString *, dispatch_source_t> *_sources; // by the path of the folder or file watched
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

- (NSUInteger)watchedCount {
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

// One vnode source on `path`, which runs changed: (keyed by that path, files and folders alike).
- (void)watch:(NSString *)path events:(unsigned long)events {
    int descriptor = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (descriptor < 0) return;
    dispatch_source_t source =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)descriptor, events, _queue);
    if (source == nil) {
        close(descriptor);
        return;
    }
    __weak SZFriendsFileWatch *weakSelf = self;
    dispatch_source_set_event_handler(source, ^{ [weakSelf changed:path]; });
    dispatch_source_set_cancel_handler(source, ^{ close(descriptor); });
    dispatch_resume(source);
    _sources[path] = source;
}

- (void)watchFilesAtPaths:(NSSet<NSString *> *)paths {
    NSMutableSet<NSString *> *folders = [NSMutableSet set];
    NSMutableSet<NSString *> *files = [NSMutableSet set];
    for (NSString *path in paths) {
        if (!path.isAbsolutePath) continue;
        NSString *folder = SZFriendsWatchedFolder(path);
        if (folder != nil) [folders addObject:folder];
        BOOL isFolder = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isFolder] && !isFolder)
            [files addObject:path];
    }
    for (NSString *path in _sources.allKeys) {
        if ([folders containsObject:path] || [files containsObject:path]) continue;
        dispatch_source_cancel(_sources[path]);
        [_sources removeObjectForKey:path];
    }
    // A folder: entries added, removed or renamed, or the folder itself moved or deleted. A file: written in place,
    // its size or dates changed, or the file moved or deleted.
    unsigned long gone = DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE;
    for (NSString *folder in folders)
        if (_sources[folder] == nil) [self watch:folder events:DISPATCH_VNODE_WRITE | gone];
    for (NSString *file in files)
        if (_sources[file] == nil)
            [self watch:file events:DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_ATTRIB | gone];
}

- (void)changed:(NSString *)path {
    dispatch_source_t source = _sources[path];
    // The file or folder itself moved or went away: this watch is over; the next watchFilesAtPaths: finds where to
    // look.
    if (source != nil && (dispatch_source_get_data(source) &
                          (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE))) {
        dispatch_source_cancel(source);
        [_sources removeObjectForKey:path];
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
