// The files the open conversations show and their folders, watched (DISPATCH_SOURCE_TYPE_VNODE): a file received
// here, a copy from another device, or the file one was sent from, moved, edited, deleted or put back changes what
// its item says ("Moved or deleted", "Here and on …", "Changed since you sent it") and what our other devices hear
// we hold, and nothing else would bring the views up to date then. Internal to the helper; the Rust helper looks at
// the same paths once a second (core-rs szfriends-helper service/shown_files.rs).
//
// One source per shown file (written in place, size or dates changed, moved, deleted) and one per folder holding
// them (entries added, removed or renamed, or the folder itself moved or deleted). A folder that is not there is
// watched through its nearest existing parent, so putting it back counts.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SZFriendsFileWatch : NSObject
// `onChange` runs on `queue`, once per burst of changes (coalesced over a quarter second).
- (instancetype)initWithQueue:(dispatch_queue_t)queue onChange:(dispatch_block_t)onChange NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
// Watches `paths` and the folders holding them, and nothing else: watches no longer needed are released. An empty set
// releases every watch.
- (void)watchFilesAtPaths:(NSSet<NSString *> *)paths;
@property(nonatomic, readonly) NSUInteger watchedCount; // files and folders

@end

NS_ASSUME_NONNULL_END
