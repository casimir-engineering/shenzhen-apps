// One file's blocks fetched from several sources at once (ADR 0018 § 9.6, WP6), sans I/O, as the Rust core's
// transfer/pull.rs: the same file (the same tree root) held by several devices, the friend's or this person's own,
// asked for in parts so that each part crosses one route about once and every holder serves at its own speed. The
// receiver drives WP2's scheduler with each source as a lane, in 256 KiB slices, so what a slow source is given is
// sized to its rate: a Bluetooth lane at 90 KB/s takes a slice in about 3 s, where a 1 MiB block took 12. A slice
// given to a source that takes piece asks (capability bit 9) is asked as that slice's pieces (a WANT with Pieces); one
// given a source without them is asked as its whole block (WANT BLOCKS), and the block's other slices go to that source
// with it. Of a source's first ask (one block, which brings its tree), a source with piece asks keeps only the first
// slice and hears in a HAVE's Pieces that the rest is not its to send. A slice is credited to the source whose part
// completed it once every one of its pieces arrived; blocks are still checked whole, and a block that fails is wanted
// again whole. A copy the scheduler cancels (it arrived from elsewhere) is reported to its source as a HAVE (its
// pieces, or its whole block once none of that block is asked there). A source that closes or falls silent gives its
// slices back to the others. Every part written to the copy is reported too (-partArrived:bytes:late:now:): it keeps a
// slow source from looking silent, and measures it within a second. The scheduler's request for a Bluetooth lane
// reaches the driver (an action with openLane), which may dial one to a holder that is one of the person's own
// devices; the lane then joins the pull as a source of its own. Ranges are packed (first, count) pairs.

#import <Foundation/Foundation.h>

#import "service/session/SZFriendsSession.h"
#import "service/transfer/SZFriendsTransferBlocks.h"

NS_ASSUME_NONNULL_BEGIN

typedef uint64_t SZFriendsSourceID; // a session with a device that holds the file, as the driver names it

@interface SZFriendsPullAction : NSObject
@property(nonatomic, readonly) BOOL want; // YES: ask for these blocks; NO: a HAVE, they arrived from elsewhere
@property(nonatomic, readonly) SZFriendsSourceID source;
@property(nonatomic, readonly) NSData *ranges; // blocks
// Pieces (a WANT or HAVE's Pieces field): only for a source that takes piece asks.
@property(nonatomic, readonly) NSData *pieces;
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
// The same for a source that takes piece asks or not, already asked for block `asked` at `askedAt` (the ask that
// brought its tree; negative: none): see the implementation.
- (void)sourceUp:(SZFriendsSourceID)source
           route:(SZFriendsRouteMethod)route
       pieceAsks:(BOOL)pieceAsks
           asked:(int64_t)asked
              at:(double)askedAt
             now:(double)now;
// A source's session ended: what it was asked for and did not deliver goes to the others.
- (void)sourceDown:(SZFriendsSourceID)source now:(double)now;
- (void)heard:(SZFriendsSourceID)source now:(double)now;
// Whether `source` was asked for slices that have not arrived: its session is watched for silence.
- (BOOL)awaits:(SZFriendsSourceID)source;
// Bytes from `source` reached this side (any, before a part is whole): it is alive and moving, see the scheduler's
// -moving:now:. YES when it was silent (the planner may have something to ask).
- (BOOL)bytesFrom:(SZFriendsSourceID)source now:(double)now;
// `bytes` of a PART from `source` were written to the copy (the receiver's write completion), or arrived for a block
// already complete (`late`): see the scheduler's -arrived:bytes:held:now:.
- (void)partArrived:(SZFriendsSourceID)source bytes:(uint64_t)bytes late:(BOOL)late now:(double)now;
// Whole pieces that a PART from `source` brought, in blocks not yet complete (the copy's arrived pieces): a slice all of
// whose pieces are here is credited to `source`.
- (void)piecesArrived:(SZFriendsSourceID)source pieces:(NSData *)pieces now:(double)now;
// A block completed, checked and written; the part that completed it came from `source`: its slices not credited yet
// are.
- (void)arrived:(SZFriendsSourceID)source block:(uint32_t)block now:(double)now;
// A block failed its leaf: asked for again, whole.
- (void)failed:(uint32_t)block now:(double)now;
- (void)tick:(double)now;
- (double)nextTimer; // negative: none
@property(nonatomic, readonly) BOOL done;
// What to send to whom, one WANT and one HAVE per source at most, then the lanes the scheduler asks for (one per route).
- (NSArray<SZFriendsPullAction *> *)takeActions;
// For helper.log: a source's measured rate (bytes/s), round trip (s), bytes asked and not arrived, its cap, and
// whether it is asked by slices.
- (NSString *)describeSource:(SZFriendsSourceID)source now:(double)now;
@end

NS_ASSUME_NONNULL_END
