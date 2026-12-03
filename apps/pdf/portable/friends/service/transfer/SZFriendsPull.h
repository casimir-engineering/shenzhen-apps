// One file's blocks fetched from several sources at once (ADR 0018 § 9.6, WP6), sans I/O, as the Rust core's
// transfer/pull.rs: the same file (the same tree root) held by several devices, the friend's or this person's own,
// asked for in parts so that each block crosses one route about once and every holder serves at its own speed. The
// receiver drives WP2's scheduler with each source as a lane: a block given to a lane is asked of that source (WANT
// BLOCKS); a block that completes is credited to the source whose part completed it, which measures each source's
// rate; a copy the scheduler cancels (the block arrived from elsewhere) is reported to that source as a HAVE. A source
// that closes or falls silent gives its blocks back to the others. Every part written to the copy is reported too
// (-partArrived:bytes:now:): it keeps a source whose blocks take many seconds from looking silent, and measures a slow
// one within a second. The scheduler's request for a Bluetooth lane reaches the driver (an action with openLane), which
// may dial one to a holder that is one of the person's own devices; the lane then joins the pull as a source of its
// own. Ranges are packed (first, count) pairs.

#import <Foundation/Foundation.h>

#import "service/session/SZFriendsSession.h"
#import "service/transfer/SZFriendsTransferBlocks.h"

NS_ASSUME_NONNULL_BEGIN

typedef uint64_t SZFriendsSourceID; // a session with a device that holds the file, as the driver names it

@interface SZFriendsPullAction : NSObject
@property(nonatomic, readonly) BOOL want; // YES: ask for these blocks; NO: a HAVE, they arrived from elsewhere
@property(nonatomic, readonly) SZFriendsSourceID source;
@property(nonatomic, readonly) NSData *ranges;
// YES: no source nor ranges; the scheduler asks for a lane on `route` (Bluetooth beside slow sources): the driver may
// open one to a holder it can reach there, and adds it as a source once it serves.
@property(nonatomic, readonly) BOOL openLane;
@property(nonatomic, readonly) SZFriendsRouteMethod route;
@end

@interface SZFriendsPull : NSObject
// A pull of the blocks `missing` names (all of them for a new copy; what the map lacks when resuming).
- (instancetype)initWithGeometry:(SZFriendsBlockGeometry)geometry missing:(NSData *)missing now:(double)now
    NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property(nonatomic, readonly) SZFriendsBlockGeometry geometry;
// A source is ready to serve (its BLOCKS FOLLOW arrived, and its leaves checked against the root).
- (void)sourceUp:(SZFriendsSourceID)source route:(SZFriendsRouteMethod)route now:(double)now;
// The same for a source already asked for block `asked` at `askedAt` (the ask that brought its tree; negative: none):
// it holds that block first and is not asked for it again.
- (void)sourceUp:(SZFriendsSourceID)source
           route:(SZFriendsRouteMethod)route
           asked:(int64_t)asked
              at:(double)askedAt
             now:(double)now;
// A source's session ended: what it was asked for and did not deliver goes to the others.
- (void)sourceDown:(SZFriendsSourceID)source now:(double)now;
- (void)heard:(SZFriendsSourceID)source now:(double)now;
// Whether `source` was asked for blocks that have not arrived: its session is watched for silence.
- (BOOL)awaits:(SZFriendsSourceID)source;
// Bytes from `source` reached this side (any, before a part is whole): it is alive and moving, see the scheduler's
// -moving:now:. YES when it was silent (the planner may have something to ask).
- (BOOL)bytesFrom:(SZFriendsSourceID)source now:(double)now;
// `bytes` of a PART from `source` were written to the copy (the receiver's write completion), or arrived for a block
// already complete (`late`): see the scheduler's -arrived:bytes:held:now:.
- (void)partArrived:(SZFriendsSourceID)source bytes:(uint64_t)bytes late:(BOOL)late now:(double)now;
// A block completed, checked and written; the part that completed it came from `source`.
- (void)arrived:(SZFriendsSourceID)source block:(uint32_t)block now:(double)now;
// A block failed its leaf: asked for again, alone.
- (void)failed:(uint32_t)block now:(double)now;
- (void)tick:(double)now;
- (double)nextTimer; // negative: none
@property(nonatomic, readonly) BOOL done;
// What to send to whom, one WANT and one HAVE per source at most, then the lanes the scheduler asks for (one per route).
- (NSArray<SZFriendsPullAction *> *)takeActions;
// For helper.log: a source's measured rate (bytes/s), round trip (s), bytes asked and not arrived, and its cap.
- (NSString *)describeSource:(SZFriendsSourceID)source now:(double)now;
@end

NS_ASSUME_NONNULL_END
