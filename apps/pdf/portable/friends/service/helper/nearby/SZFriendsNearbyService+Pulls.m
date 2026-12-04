// One file pulled from every device that holds it at once (ADR 0018 § 9.6), as the Rust helper's service/pulls.rs:
// Get again from a friend's devices (AGAIN 4 and 5), and a copy from the person's own devices (SYNC 7 and 8) together
// with the friend who sent the file. WP6's planner (SZFriendsPull) gives each holder 256 KiB slices by its measured
// speed; this file asks for them (by pieces of a holder that sets capability bit 9, by whole blocks of one without),
// takes what arrives into one copy by blocks (SZFriendsBlockCopy, which resumes from its map after a cut or a
// restart), and drops a holder that leaves, whose slices the others then serve.
//
// Holders must hold the same file: each serves only after checking its bytes against the file's digest (a stale
// version is answered NONE), and one whose tree differs from the copy's is not asked again. Only on sessions that
// negotiated fast transfers; on others the per-session requesters copy as before, from one holder, by offset.

#import <time.h>

#import "service/helper/nearby/SZFriendsNearbyDevices.h"
#import "service/helper/nearby/SZFriendsNearbyInternal.h"
#import "service/helper/nearby/SZFriendsNearbyPullState.h"
#import "service/sync/SZFriendsAgain.h"
#import "service/sync/SZFriendsSync.h"
#import "service/transfer/SZFriendsBlockCopy.h"
#import "service/transfer/SZFriendsPull.h"

const NSTimeInterval SZFriendsPullNotNow = 5;
// The pull's timers (silent holders, the endgame), and how often a copy running by itself looks for a Get again.
static const NSTimeInterval SZFriendsPullTick = 0.25;

double SZFriendsPullNow(void) {
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9;
}

@implementation SZFriendsPullHolder
@end
@implementation SZFriendsPullCopy
@end

static uint64_t SZFriendsNextPullSource = 0;

uint32_t SZFriendsNthBlock(NSData *ranges, uint32_t n) {
    const uint32_t *pairs = ranges.bytes;
    uint64_t total = 0;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) total += pairs[2 * i + 1];
    if (total == 0) return 0;
    uint64_t left = n % total;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) {
        if (left < pairs[2 * i + 1]) return pairs[2 * i] + (uint32_t)left;
        left -= pairs[2 * i + 1];
    }
    return 0;
}

@implementation SZFriendsNearbyService (Pulls)

- (BOOL)pullsOnLink:(SZFriendsPeerLink *)link {
    return link.live && !link.closed && !link.superseded && !link.lane && link.channel.fastTransfers;
}

- (nullable SZFriendsPullCopy *)currentPull {
    return self.pullCurrent;
}

- (NSUInteger)holdersServingTransfer:(NSString *)transferID own:(NSUInteger *)own {
    SZFriendsPullCopy *current = self.currentPull;
    NSUInteger serving = 0, ours = 0;
    if ([current.transferID isEqualToString:transferID]) {
        // A device serving on its session and a lane counts once.
        NSMutableSet<NSNumber *> *devices = [NSMutableSet set];
        for (SZFriendsPullHolder *holder in current.holders) {
            if (!holder.up || holder.out || [devices containsObject:@(holder.headTraceID)]) continue;
            [devices addObject:@(holder.headTraceID)];
            serving++;
            if (holder.sync) ours++;
        }
    }
    if (own) *own = ours;
    return serving;
}

- (void)schedulePullReconsider {
    if (self.pullReconsiderScheduled || self.shutDown) return;
    self.pullReconsiderScheduled = YES;
    __weak SZFriendsNearbyService *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SZFriendsPullTick * NSEC_PER_SEC)), self.queue, ^{
        SZFriendsNearbyService *strongSelf = weakSelf;
        strongSelf.pullReconsiderScheduled = NO;
        [strongSelf reconsiderPulls];
    });
}

- (void)reconsiderPulls {
    if (self.shutDown) return;
    [self dropUnwantedPull];
    [self preemptForAsked];
    [self unstickPull];
    if (self.currentPull == nil) [self startPull];
    [self attachHolders];
    [self drivePull];
    [self schedulePullTick];
}

// Holders the pull running now asked for blocks that have not arrived are watched for silence, like a session that
// carries a transfer: one whose route died closes, and the pull goes on with whoever serves next. Whenever the pull
// moves or ends.
- (void)watchPullHolders {
    SZFriendsPullCopy *current = self.currentPull;
    for (SZFriendsPeerLink *link in [self.links copy]) {
        SZFriendsPullHolder *holder = current.pull != nil ? [self holderOfLink:link] : nil;
        BOOL awaited = holder != nil && holder.up && !holder.out && [current.pull awaits:holder.source];
        if (link.pullAwaited == awaited) continue;
        link.pullAwaited = awaited;
        [self updateLivenessOnLink:link];
    }
}

// The pull's timers while it runs, and files waiting to be tried again.
- (void)schedulePullTick {
    if (self.pullTickScheduled || (self.currentPull == nil && self.pullNotBefore.count == 0)) return;
    self.pullTickScheduled = YES;
    __weak SZFriendsNearbyService *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SZFriendsPullTick * NSEC_PER_SEC)), self.queue, ^{
        SZFriendsNearbyService *strongSelf = weakSelf;
        strongSelf.pullTickScheduled = NO;
        [strongSelf reconsiderPulls];
    });
}

#pragma mark - What to pull

- (BOOL)pullWaiting:(NSString *)transferID {
    NSDate *until = self.pullNotBefore[transferID];
    if (until != nil && until.timeIntervalSinceNow <= 0) {
        [self.pullNotBefore removeObjectForKey:transferID];
        return NO;
    }
    return until != nil;
}

// A Get again the person asked a friend for, with the friend's conversation.
- (nullable SZFriendsAgainFile *)againCandidate:(NSString *_Nullable *_Nullable)conversation {
    for (SZFriendsPeerLink *link in self.links) {
        if (![self pullsOnLink:link] || link.ownDevice || link.conversationID == nil || !link.adopted) continue;
        for (SZFriendsAgainFile *file in [self againFilesWantedInConversation:link.conversationID]) {
            if ([self pullWaiting:file.transferID]) continue;
            if (conversation) *conversation = link.conversationID;
            return file;
        }
    }
    return nil;
}

// The first copy from the person's own devices that a live fast session with a holder can give.
- (nullable SZFriendsSyncFileRecord *)ownCandidate {
    SZFriendsSyncEngine *engine = self.syncEngine;
    if (engine == nil || !engine.active) return nil;
    for (SZFriendsSyncFileRecord *file in [engine filesWanted]) {
        if ([self pullWaiting:file.transferID]) continue;
        for (SZFriendsPeerLink *link in self.syncLinkTable.allValues) {
            if ([self pullsOnLink:link] && link.syncExchange != nil &&
                [file.holders containsObject:link.syncExchange.peerKey]) {
                return file;
            }
        }
    }
    return nil;
}

// Cancel (Get again, or Get) stopped the file being pulled, and nobody waits on it any more: the pull stops, what
// arrived stays in its map, and its holders hear a HAVE of every block, so they stop and their rows clear at once.
- (void)dropUnwantedPull {
    SZFriendsPullCopy *current = self.currentPull;
    if (current == nil) return;
    BOOL wanted = current.again != nil ? [self againStateOfTransfer:current.transferID] == SZFriendsAgainAsked
                                       : [[self.syncEngine.filesWanted valueForKey:@"transferID"]
                                             containsObject:current.transferID];
    if (wanted) return;
    [self stopHoldersOf:current];
    [current.blockCopy pause];
    self.pullCurrent = nil;
    [self watchPullHolders];
    [self changed];
}

// A Get again the person asked for, waiting behind a copy that runs by itself: the copy steps aside (what arrived
// stays in its map, its holders stop) and is pulled again afterwards. Looked at four times a second.
- (void)preemptForAsked {
    SZFriendsPullCopy *current = self.currentPull;
    if (current.own == nil || [self.syncEngine isFileRequested:current.transferID]) return;
    if (self.pullCheckedAt != nil && -self.pullCheckedAt.timeIntervalSinceNow < SZFriendsPullTick) return;
    self.pullCheckedAt = [NSDate date];
    if ([self againCandidate:NULL] == nil) return;
    [self stopHoldersOf:current];
    [current.blockCopy pause];
    self.pullCurrent = nil;
    [self watchPullHolders];
    [self changed];
}

- (void)startPull {
    NSString *conversation = nil;
    SZFriendsAgainFile *again = [self againCandidate:&conversation];
    SZFriendsSyncFileRecord *own = again == nil ? [self ownCandidate] : nil;
    if (again == nil && own == nil) return;
    SZFriendsPullCopy *current = [[SZFriendsPullCopy alloc] init];
    current.transferID = again ? again.transferID : own.transferID;
    current.again = again;
    current.own = own;
    current.friendConversation = again ? conversation : (own.outgoing ? nil : own.conversationID);
    current.size = again ? again.size : own.size;
    current.startedAt = SZFriendsPullNow();
    NSString *partial = [self.services.transfers.receivedDirectory stringByAppendingPathComponent:@".partial"];
    [NSFileManager.defaultManager createDirectoryAtPath:partial withIntermediateDirectories:YES
                                             attributes:@{NSFilePosixPermissions : @0700} error:NULL];
    NSString *path = [partial stringByAppendingPathComponent:[@"pull-" stringByAppendingString:current.transferID]];
    current.blockCopy = [SZFriendsBlockCopy openWithSize:current.size digest:again ? again.digest : own.contentDigest
                                            partial:path];
    if (current.blockCopy == nil) return;
    current.holders = [NSMutableArray array];
    self.pullCurrent = current;
}

#pragma mark - Holders

- (nullable SZFriendsPullHolder *)holderOfLink:(SZFriendsPeerLink *)link {
    for (SZFriendsPullHolder *holder in self.currentPull.holders) {
        if (holder.link == link) return holder;
    }
    return nil;
}

// Every live session that can serve the file and is not asked yet gets its first WANT BLOCKS: one block, so it answers
// with its tree.
- (void)attachHolders {
    SZFriendsPullCopy *current = self.currentPull;
    if (current == nil) return;
    NSMutableArray<NSArray *> *found = [NSMutableArray array]; // (link, sync, head)
    if (current.own != nil) {
        for (SZFriendsPeerLink *link in self.syncLinkTable.allValues) {
            if ([self pullsOnLink:link] && link.syncExchange != nil &&
                [current.own.holders containsObject:link.syncExchange.peerKey]) {
                [found addObject:@[ link, @YES, link ]];
                // Its live lanes (+OwnLanes: Bluetooth beside a slow route) serve as holders of their own.
                for (SZFriendsPeerLink *lane in link.ownLanes != nil ? link.lanes.allObjects : @[]) {
                    if (lane.live && !lane.closed) [found addObject:@[ lane, @YES, link ]];
                }
            }
        }
    }
    if (current.friendConversation != nil) {
        for (SZFriendsPeerLink *link in self.links) {
            if (![self pullsOnLink:link] || link.ownDevice || !link.adopted ||
                ![link.conversationID isEqualToString:current.friendConversation]) {
                continue;
            }
            if ([self againExchangeForLink:link] == nil) continue;
            [found addObject:@[ link, @NO, link ]];
            // Its group's live lanes (+OwnLanes: one the pull asked for, or one a transfer opened) serve as holders of
            // their own; a released helper answers on the session instead.
            for (SZFriendsPeerLink *lane in link.blocks != nil ? link.lanes.allObjects : @[]) {
                if (lane.live && !lane.closed) [found addObject:@[ lane, @NO, link ]];
            }
        }
    }
    for (NSArray *entry in found) {
        SZFriendsPeerLink *link = entry[0];
        if ([self holderOfLink:link] != nil) continue;
        SZFriendsPullHolder *holder = [[SZFriendsPullHolder alloc] init];
        SZFriendsPeerLink *head = entry[2];
        holder.link = link;
        holder.head = head;
        holder.traceID = link.traceID;
        holder.headTraceID = head.traceID;
        holder.source = ++SZFriendsNextPullSource;
        holder.sync = [entry[1] boolValue];
        holder.route = link.raceRoute;
        holder.pieceAsks = link.channel.pieceAsks;
        [current.holders addObject:holder];
        uint32_t probe = SZFriendsNthBlock(current.blockCopy.missing, current.probes++);
        holder.probe = probe;
        holder.probeAt = SZFriendsPullNow();
        [self askHolder:holder ranges:SZFriendsRange(probe, 1)];
        if (head != link) [self traceOwnLane:link what:@"joins the pull as a holder, asked for one block"];
    }
}

- (void)askHolder:(SZFriendsPullHolder *)holder ranges:(NSData *)ranges {
    SZFriendsPullCopy *current = self.currentPull;
    SZFriendsPeerLink *link = holder.link;
    if (link == nil || link.closed) return;
    uint8_t shift = current.blockCopy.shift;
    if (holder.sync) {
        NSData *message = SZFriendsSyncWantBlocks(current.transferID, shift, ranges);
        if (message) {
            [link.channel sendFrame:[SZFriendsFrame frameWithType:SZFriendsFrameTypeSync
                                                          fields:@{@(SZFriendsFieldSync) : message}]];
        }
    } else {
        NSData *message = SZFriendsAgainWantBlocks(current.transferID, shift, ranges);
        if (message) {
            [link.channel sendFrame:[SZFriendsFrame frameWithType:SZFriendsFrameTypeAgain
                                                          fields:@{@(SZFriendsFieldAgain) : message}]];
        }
    }
}

- (void)sendHave:(NSData *)ranges toHolder:(SZFriendsPullHolder *)holder {
    [self sendHave:ranges pieces:[NSData data] toHolder:holder];
}

// A HAVE's Pieces go only to a holder that takes piece asks (capability bit 9).
- (void)sendHave:(NSData *)ranges pieces:(NSData *)pieces toHolder:(SZFriendsPullHolder *)holder {
    NSData *wire = SZFriendsLinkBytesFromHex(self.currentPull.transferID);
    if (wire == nil || holder.link == nil || holder.link.closed) return;
    if (!holder.pieceAsks) pieces = [NSData data];
    if (ranges.length == 0 && pieces.length == 0) return;
    for (SZFriendsFrame *frame in SZFriendsHaveFramesWithPieces(wire, ranges, [NSData data], pieces)) {
        [holder.link.channel sendFrame:frame];
    }
}

// A slice's pieces, asked on the session or lane that serves the file (capability bit 9).
- (void)askHolder:(SZFriendsPullHolder *)holder pieces:(NSData *)pieces {
    NSData *wire = SZFriendsLinkBytesFromHex(self.currentPull.transferID);
    if (wire == nil || !holder.pieceAsks || pieces.length == 0 || holder.link == nil || holder.link.closed) return;
    for (SZFriendsFrame *frame in SZFriendsWantFramesWithPieces(wire, [NSData data], pieces)) {
        [holder.link.channel sendFrame:frame];
    }
}

// Every holder still serving hears that every block is here: it stops.
- (void)stopHoldersOf:(SZFriendsPullCopy *)current {
    SZFriendsBlockGeometry geometry;
    uint32_t blocks = SZFriendsGeometryMake(current.size, current.blockCopy.shift, &geometry) ? geometry.blocks : 1;
    NSData *wire = SZFriendsLinkBytesFromHex(current.transferID);
    for (SZFriendsPullHolder *holder in current.holders) {
        if (holder.out || holder.link == nil || holder.link.closed || wire == nil) continue;
        // Not a lane that never served: a released helper answers a lane's ask on its session, and this helper took a
        // HAVE on a friend's lane it serves nothing on for an error.
        if (!holder.up && holder.head != holder.link) continue;
        for (SZFriendsFrame *frame in SZFriendsHaveFrames(wire, SZFriendsRange(0, blocks), [NSData data])) {
            [holder.link.channel sendFrame:frame];
        }
    }
}

// The planner's decisions, sent: WANT BLOCKS (or a WANT of pieces) to the holders it gave slices, HAVE to those it
// took them from.
- (void)drivePull {
    SZFriendsPullCopy *current = self.currentPull;
    if (current.pull == nil) return;
    [current.pull tick:SZFriendsPullNow()];
    NSArray<SZFriendsPullAction *> *actions = [current.pull takeActions];
    uint64_t blocks = 0, pieces = 0;
    for (SZFriendsPullAction *action in actions) {
        if (!action.want) continue;
        const uint32_t *pairs = action.ranges.bytes;
        for (NSUInteger i = 0; i < action.ranges.length / 8; i++) blocks += pairs[2 * i + 1];
        pairs = action.pieces.bytes;
        for (NSUInteger i = 0; i < action.pieces.length / 8; i++) pieces += pairs[2 * i + 1];
    }
    if (actions.count > 0) {
        SZFriendsHelperLog(@"pull %@: planner asks %llu blocks and %llu pieces in %lu actions",
                           [current.transferID substringToIndex:MIN((NSUInteger)8, current.transferID.length)],
                           (unsigned long long)blocks, (unsigned long long)pieces, (unsigned long)actions.count);
    }
    for (SZFriendsPullAction *action in actions) {
        if (action.openLane) {
            [self pullWantsLane:action.route]; // a lane to a holder that is one of our devices (+OwnLanes)
            continue;
        }
        for (SZFriendsPullHolder *holder in current.holders) {
            if (holder.source != action.source) continue;
            if (action.want) {
                if (action.ranges.length) [self askHolder:holder ranges:action.ranges];
                [self askHolder:holder pieces:action.pieces];
            } else {
                [self sendHave:action.ranges pieces:action.pieces toHolder:holder];
            }
        }
    }
    [self watchPullHolders];
}

#pragma mark - Answers and frames

- (BOOL)link:(SZFriendsPeerLink *)link pullAnswer:(NSString *)transferID root:(NSData *)root
       shift:(uint8_t)shift gone:(BOOL)gone {
    SZFriendsPullCopy *current = self.currentPull;
    SZFriendsPullHolder *holder = [current.transferID isEqualToString:transferID] ? [self holderOfLink:link] : nil;
    if (holder == nil) return NO;
    double now = SZFriendsPullNow();
    current.heardAt = now;
    if (root == nil) {
        holder.out = YES;
        if (!holder.sync) {
            if (gone) current.saidGone = YES;
            else current.saidNotNow = YES;
        }
        [current.pull sourceDown:holder.source now:now];
        NSUInteger left = 0;
        for (SZFriendsPullHolder *other in current.holders) left += !other.out;
        if (left == 0 && current.again != nil && current.saidGone && !current.saidNotNow) {
            // The friend no longer has it: Get again ends. One of their devices saying so is not enough while another
            // still serves it (a phone of theirs never had the file their Mac sent).
            self.pullCurrent = nil;
            [self watchPullHolders];
            [self stopHoldersOf:current];
            SZFriendsRemoveCopy(current.blockCopy.partial);
            [self againFileNotThere:transferID];
            [self changed];
            [self schedulePullReconsider];
            return YES;
        }
        if (left == 0) {
            [self pullGivesUp];
        } else if (!holder.sync && gone) {
            SZFriendsHelperLog(@"pull %@: a holder does not have it; %lu other holders left",
                               [transferID substringToIndex:MIN((NSUInteger)8, transferID.length)],
                               (unsigned long)left);
        }
    } else {
        if (current.root == nil && [current.blockCopy followRoot:root shift:shift]) {
            current.root = root;
            current.shift = shift;
        }
        if ([current.root isEqualToData:root] && current.shift == shift) {
            holder.up = YES;
            [current.pull sourceUp:holder.source
                                 route:holder.route
                             pieceAsks:holder.pieceAsks
                                 asked:holder.probe
                                    at:holder.probeAt
                                   now:now];
        } else {
            holder.out = YES; // another tree: not this file
        }
    }
    [self drivePull];
    [self progressChanged];
    return YES;
}

// Bytes arrived on `link`: when it is a holder of the pull running now, it is moving (a slow route's parts take
// seconds each to arrive whole).
- (void)pullBytesFromLink:(SZFriendsPeerLink *)link {
    SZFriendsPullCopy *current = self.currentPull;
    if (current.pull == nil) return;
    SZFriendsPullHolder *holder = [self holderOfLink:link];
    if (holder == nil || !holder.up || holder.out) return;
    if ([current.pull bytesFrom:holder.source now:SZFriendsPullNow()]) [self drivePull];
}

- (BOOL)link:(SZFriendsPeerLink *)link receivedPullFrame:(SZFriendsFrame *)frame {
    SZFriendsPullCopy *current = self.currentPull;
    if (current == nil) return NO;
    NSString *transferID = SZFriendsLinkHex([frame dataForTag:SZFriendsFieldID] ?: [NSData data]);
    if (![current.transferID isEqualToString:transferID]) return NO;
    SZFriendsPullHolder *holder = [self holderOfLink:link];
    if (holder == nil || !holder.up || holder.out) return NO;
    double now = SZFriendsPullNow();
    current.heardAt = now;
    [current.pull heard:holder.source now:now];
    if (now - MAX(current.loggedAt, current.startedAt) >= 2) {
        uint64_t received = current.blockCopy.receivedBytes;
        double since = now - MAX(current.loggedAt, current.startedAt);
        SZFriendsHelperLog(@"pull %@ after %.1f s: %.1f MB of %.1f MB here (%.2f MB/s lately), over %@; %@; %@",
                           [transferID substringToIndex:MIN((NSUInteger)8, transferID.length)], now - current.startedAt,
                           received / 1e6, current.size / 1e6, (received - MIN(received, current.loggedBytes)) / 1e6 / since,
                           SZFriendsTraceRouteName(holder.route),
                           current.pull ? [current.pull describeSource:holder.source now:now] : @"no planner yet",
                           [self holderLinesOfPull:current]);
        current.loggedAt = now;
        current.loggedBytes = received;
    }
    if (frame.type == SZFriendsFrameTypeHashes) {
        NSData *index = [frame dataForTag:SZFriendsFieldIndex], *hashes = [frame dataForTag:SZFriendsFieldHashes];
        const uint8_t *b = index.bytes;
        uint32_t first = index.length == 4
                             ? ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3]
                             : 0;
        BOOL done = NO;
        if (hashes == nil || ![current.blockCopy acceptHashes:hashes index:first done:&done]) {
            holder.out = YES;
            [current.pull sourceDown:holder.source now:now];
        } else if (current.blockCopy.leavesKnown && current.pull == nil) {
            // The tree is known: the planner starts with what is missing and every holder that serves it.
            SZFriendsBlockGeometry geometry;
            if (!SZFriendsGeometryMake(current.size, current.shift, &geometry)) return YES;
            current.pull = [[SZFriendsPull alloc] initWithGeometry:geometry missing:current.blockCopy.missing now:now];
            for (SZFriendsPullHolder *up in current.holders) {
                if (up.up && !up.out) {
                    [current.pull sourceUp:up.source
                                     route:up.route
                                 pieceAsks:up.pieceAsks
                                     asked:up.probe
                                        at:up.probeAt
                                       now:now];
                }
            }
            if (current.blockCopy.complete) return [self pullComplete]; // every block was here already
        }
    } else if (frame.type == SZFriendsFrameTypePart) {
        uint64_t offset = 0;
        NSData *data = [frame dataForTag:SZFriendsFieldData];
        if (![frame getUInt64:&offset forTag:SZFriendsFieldOffset] || data == nil) return YES;
        uint32_t block = 0;
        SZFriendsCopyPart part = [current.blockCopy acceptPart:data offset:offset block:&block];
        // The slices whose pieces are all here now are credited to this holder.
        NSData *pieces = [current.blockCopy takeArrivedPieces];
        if (pieces.length > 0) [current.pull piecesArrived:holder.source pieces:pieces now:now];
        BOOL late = part == SZFriendsCopyPartLate;
        if (part == SZFriendsCopyPartPending || part == SZFriendsCopyPartWritten || part == SZFriendsCopyPartComplete) {
            holder.bytes += data.length;
        }
        if (part == SZFriendsCopyPartPending || part == SZFriendsCopyPartWritten || part == SZFriendsCopyPartComplete ||
            late) {
            // The receiver's write completion: the holder is moving, and its rate shows within a second. A part of a
            // block that arrived from elsewhere meanwhile counts too: its route still carries what it was given, and
            // without it a holder draining such parts stayed silent while they arrived.
            [current.pull partArrived:holder.source bytes:data.length late:late now:now];
        }
        switch (part) {
        case SZFriendsCopyPartWritten:
            holder.delivered++;
            [current.pull arrived:holder.source block:block now:now];
            [self sendHave:SZFriendsRange(block, 1) toHolder:holder]; // the holder's own window moves on its HAVE
            break;
        case SZFriendsCopyPartCorrupt: [current.pull failed:block now:now]; break;
        case SZFriendsCopyPartComplete: holder.delivered++; return [self pullComplete];
        case SZFriendsCopyPartPending:
        case SZFriendsCopyPartLate:
        case SZFriendsCopyPartRefused: break;
        }
    } else {
        return NO;
    }
    [self drivePull];
    [self progressChanged];
    return YES;
}

// Every block is here: the whole file checked against its digest, then kept; every holder hears to stop.
- (BOOL)pullComplete {
    SZFriendsPullCopy *current = self.currentPull;
    self.pullCurrent = nil;
    [self watchPullHolders];
    [self stopHoldersOf:current];
    NSMutableArray<NSString *> *shares = [NSMutableArray array];
    for (SZFriendsPullHolder *holder in current.holders) {
        [shares addObject:[NSString stringWithFormat:@"%@ on %@ %u%@", holder.sync ? @"own device" : @"friend",
                                                     SZFriendsTraceRouteName(holder.route), holder.delivered,
                                                     holder.out ? @" (out)" : @""]];
    }
    double seconds = MAX(SZFriendsPullNow() - current.startedAt, 0.001);
    NSMutableArray<NSString *> *routes = [NSMutableArray array];
    for (SZFriendsPullHolder *holder in current.holders) [routes addObject:SZFriendsTraceRouteName(holder.route)];
    SZFriendsHelperLog(@"pulled a file from %lu holders, blocks each: %@; %.1f MB in %.1f s, %.2f MB/s, over %@",
                       (unsigned long)current.holders.count, [shares componentsJoinedByString:@", "],
                       current.size / 1e6, seconds, current.size / 1e6 / seconds,
                       [routes componentsJoinedByString:@", "]);
    NSString *path = [current.blockCopy finish];
    if (path == nil) {
        SZFriendsHelperLog(@"a file pulled from its holders did not check");
    } else if (current.again != nil) {
        [self adoptAgainCopy:current.again path:path];
    } else if (![self.syncEngine adoptCopiedFile:current.transferID atPath:path error:NULL]) {
        SZFriendsHelperLog(@"a file pulled from its holders could not be kept");
    }
    [self changed];
    [self schedulePullReconsider];
    return YES;
}

- (void)pullLinkClosed:(SZFriendsPeerLink *)link {
    SZFriendsPullCopy *current = self.currentPull;
    SZFriendsPullHolder *holder = [self holderOfLink:link];
    if (holder == nil) return;
    if (holder.headTraceID != holder.traceID) {
        SZFriendsHelperLog(@"pull: the %@ lane #%llu of %@ #%llu left the pull", SZFriendsTraceRouteName(holder.route),
                           (unsigned long long)holder.traceID, holder.sync ? @"own device" : @"friend",
                           (unsigned long long)holder.headTraceID);
    }
    [current.holders removeObject:holder];
    [current.pull sourceDown:holder.source now:SZFriendsPullNow()];
    // The session that replaced this one (a race lost, a better route) serves at once, with what arrived kept.
    [self attachHolders];
    BOOL anyLeft = NO;
    for (SZFriendsPullHolder *other in current.holders) anyLeft |= !other.out;
    if (!anyLeft) {
        // No holder right now: the next session with one starts the copy again at once. Waiting SZFriendsPullNotNow
        // here held it 5 s after every change of route (2026-12-02), though nobody had refused it.
        [current.blockCopy pause];
        self.pullCurrent = nil;
        [self watchPullHolders];
        [self changed];
        return;
    }
    [self drivePull];
}

// Nobody left to ask: what arrived waits in its map, and the file is tried again later.
- (void)pullGivesUp {
    SZFriendsPullCopy *current = self.currentPull;
    if (current == nil) return;
    if (self.pullNotBefore == nil) self.pullNotBefore = [NSMutableDictionary dictionary];
    self.pullNotBefore[current.transferID] = [NSDate dateWithTimeIntervalSinceNow:SZFriendsPullNotNow];
    [current.blockCopy pause];
    self.pullCurrent = nil;
    [self watchPullHolders];
    [self changed];
    [self schedulePullTick];
}

// Each holder's share so far for the progress line: who, on which route, and how much.
- (NSString *)holderLinesOfPull:(SZFriendsPullCopy *)current {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (SZFriendsPullHolder *holder in current.holders) {
        NSString *kind = holder.sync ? @"own device" : @"friend";
        NSString *who = holder.headTraceID == holder.traceID
                            ? [NSString stringWithFormat:@"%@ #%llu", kind, (unsigned long long)holder.traceID]
                            : [NSString stringWithFormat:@"%@ #%llu lane #%llu", kind,
                                                         (unsigned long long)holder.headTraceID,
                                                         (unsigned long long)holder.traceID];
        NSString *state = holder.out ? @" (out)" : !holder.up ? @" (asked)" : @"";
        [lines addObject:[NSString stringWithFormat:@"%@ on %@ %.2f MB%@", who, SZFriendsTraceRouteName(holder.route),
                                                    holder.bytes / 1e6, state]];
    }
    return [lines componentsJoinedByString:@", "];
}

- (BOOL)pullHoldsLink:(SZFriendsPeerLink *)link {
    SZFriendsPullHolder *holder = [self holderOfLink:link];
    return holder != nil && !holder.out;
}

- (BOOL)pullHolderLink:(SZFriendsPeerLink *)link sentFrame:(SZFriendsFrame *)frame {
    SZFriendsPullCopy *current = self.currentPull;
    NSString *transferID = SZFriendsLinkHex([frame dataForTag:SZFriendsFieldID] ?: [NSData data]);
    return current != nil && [current.transferID isEqualToString:transferID] && [self holderOfLink:link] != nil;
}

- (NSArray<SZFriendsPeerLink *> *)pullFriendHeads {
    NSMutableArray<SZFriendsPeerLink *> *heads = [NSMutableArray array];
    for (SZFriendsPullHolder *holder in self.currentPull.holders) {
        if (!holder.sync && holder.link != nil && holder.head == holder.link) [heads addObject:holder.link];
    }
    return heads;
}

- (NSArray<SZFriendsPeerLink *> *)pullOwnHeads {
    NSMutableArray<SZFriendsPeerLink *> *heads = [NSMutableArray array];
    for (SZFriendsPullHolder *holder in self.currentPull.holders) {
        if (holder.sync && holder.link != nil && holder.head == holder.link) [heads addObject:holder.link];
    }
    return heads;
}

- (BOOL)pullFractionOfTransfer:(NSString *)transferID fraction:(double *)fraction {
    SZFriendsPullCopy *current = self.currentPull;
    if (![current.transferID isEqualToString:transferID]) return NO;
    if (fraction) *fraction = current.size > 0 ? (double)current.blockCopy.arrivedBytes / (double)current.size : 0;
    return YES;
}

@end
