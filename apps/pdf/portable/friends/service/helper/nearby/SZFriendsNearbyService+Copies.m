// Get again and own-device copies served by blocks (ADR 0018 § 4, as the Rust helper's service/again.rs): on a session
// with fast transfers, the other side asks for a file by blocks (AGAIN 4 from a friend, SYNC 7 from another of our
// devices). This side answers with the file's tree at the asked shift (AGAIN 5 or SYNC 8), sends the leaves (HASHES),
// then the blocks asked for as PARTs, each read from the file and checked against its leaf, while the channel has room
// and within a window of unacknowledged blocks that the other side's HAVEs move on. The requester checks each block
// and, before the file counts, its whole digest. Trees are kept per file while it is unchanged.

#import <fcntl.h>
#import <time.h>
#import <sys/stat.h>
#import <unistd.h>

#import "service/helper/nearby/SZFriendsNearbyDevices.h"
#import "service/helper/nearby/SZFriendsNearbyInternal.h"
#import "service/sync/SZFriendsAgain.h"
#import "service/sync/SZFriendsSync.h"
#import "service/transfer/SZFriendsBlockFlow.h"
#import "service/transfer/SZFriendsScheduler.h"
#import "service/transfer/SZFriendsTransferBlocks.h"

// 48 KiB parts, as the copies by offset; 8 MiB sent and not yet in a HAVE.
static const NSUInteger SZFriendsCopyPartBytes = 48 * 1024;
// A test home's paced route serves 8 KiB parts, so its bytes arrive at the route's rate rather than one 48 KiB part
// every two seconds at 25 KB/s (the Rust helper's test homes write 8 KiB pieces the same way).
static const NSUInteger SZFriendsCopyPacedPartBytes = 8 * 1024;
static const uint64_t SZFriendsCopyWindowBytes = 8ull << 20;
// The channel's bulk queue is kept this shallow, as the block exchange keeps it.
static const NSUInteger SZFriendsCopyBulkDepth = 4;
// A serve with nothing asked left ends after this long (a computer resuming asks only for the blocks it misses, so
// its last HAVE need not cover the file); one waiting this long on a HAVE ends too (the other computer stopped, or
// took the rest from another holder). As the Rust helper's serving.rs.
static const double SZFriendsCopyIdleEnd = 2, SZFriendsCopyHaveWait = 30;
// While serving, the copies are pumped at least this often (writes completing pump them sooner).
static const NSTimeInterval SZFriendsCopyTick = 0.25;
static const NSUInteger SZFriendsCopyTreesKept = 16;

// One file served by blocks on one session.
@interface SZFriendsCopyServe : NSObject {
  @public
    int fd;
}
@property(nonatomic, strong) SZFriendsBlockServe *serve;
@property(nonatomic) BOOL sync;
@property(nonatomic, copy) NSData *root;
@property(nonatomic) uint64_t size;
@property(nonatomic) double lastActivity; // monotonic seconds: last ask or HAVE
@property(nonatomic) double lastSent;     // monotonic seconds: last PART sent
// For helper.log: when the serve began, what it sent, how often it was asked, the last progress line.
@property(nonatomic) double startedAt, loggedAt;
@property(nonatomic) uint64_t bytesSent, loggedBytes;
@property(nonatomic) NSUInteger asks;
// A pull asked it for pieces (capability bit 9): pieces sent wait for no HAVE, so it keeps serving through a pause in
// the asks as long as it would wait for a HAVE (the asker has nothing to restart it with).
@property(nonatomic) BOOL piecesAsked;
// While it has blocks to send: since when (negative: not now), and the bytes sent then (+OwnLanes weighs its rate by
// it).
@property(nonatomic) double busySince;
@property(nonatomic) uint64_t busyBytes;
@end

@implementation SZFriendsCopyServe
- (instancetype)init {
    if ((self = [super init])) {
        fd = -1;
        _busySince = -1;
    }
    return self;
}
- (void)dealloc {
    if (fd >= 0) close(fd);
}
@end

// Trees served, by transfer, path, size, modification time and shift: leaves, then the root.
static NSMutableDictionary<NSString *, NSArray<NSData *> *> *SZFriendsCopyTrees(void) {
    static NSMutableDictionary *trees;
    if (trees == nil) trees = [NSMutableDictionary dictionary];
    return trees;
}

static double SZFriendsCopyNow(void) {
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9;
}

// Test homes only (SZFRIENDS_STATE_DIR set): SZFRIENDS_TEST_ROUTE_RATES ("lan=25000,bluetooth=90000"), the bytes per
// second copies are served at on each route, as the Rust helper's test homes write at, so a lane beside a slow route
// can be measured on one Mac. tools/release.sh refuses to run with any SZFRIENDS_TEST_* variable set; 0 otherwise.
static double SZFriendsCopyTestRate(SZFriendsRouteMethod route) {
    static NSDictionary<NSNumber *, NSNumber *> *rates;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
        NSMutableDictionary<NSNumber *, NSNumber *> *found = [NSMutableDictionary dictionary];
        NSDictionary<NSString *, NSNumber *> *names = @{
            @"lan" : @(SZFriendsRouteMethodLAN),
            @"p2p_wifi" : @(SZFriendsRouteMethodPeerToPeerWiFi),
            @"bluetooth" : @(SZFriendsRouteMethodBluetooth),
            @"internet" : @(SZFriendsRouteMethodInternet),
            @"relay" : @(SZFriendsRouteMethodRelay),
        };
        NSString *text = env[@"SZFRIENDS_STATE_DIR"] != nil ? env[@"SZFRIENDS_TEST_ROUTE_RATES"] : nil;
        for (NSString *pair in [text ?: @"" componentsSeparatedByString:@","]) {
            NSArray<NSString *> *parts = [pair componentsSeparatedByString:@"="];
            NSNumber *named = parts.count == 2 ? names[[parts[0] stringByTrimmingCharactersInSet:
                                                                   NSCharacterSet.whitespaceCharacterSet]]
                                               : nil;
            if (named != nil && parts[1].doubleValue > 0) found[named] = @(parts[1].doubleValue);
        }
        if (found.count > 0) SZFriendsHelperLog(@"test home: copies served at %@ bytes/s by route", text);
        rates = found;
    });
    return rates[@(route)].doubleValue;
}

@implementation SZFriendsNearbyService (Copies)

// The sync exchange a copy served on this link belongs to: its own, or on a lane with one of our devices (+OwnLanes)
// its session's, which notes what is being copied while the lane carries it.
- (nullable SZFriendsSyncExchange *)syncExchangeServingOnLink:(SZFriendsPeerLink *)link {
    if (link.syncExchange != nil) return link.syncExchange;
    return link.lane && link.laneHead.ownLanes != nil ? link.laneHead.syncExchange : nil;
}

// What a sync message goes through on this link when it is such a lane: the lane itself; nil on the session.
- (nullable void (^)(NSData *))syncSendOnLane:(SZFriendsPeerLink *)link {
    if (link.syncExchange != nil || !link.lane) return nil;
    __weak SZFriendsPeerLink *weakLink = link;
    return ^(NSData *message) {
        SZFriendsPeerLink *strongLink = weakLink;
        if (strongLink == nil || strongLink.closed) return;
        [strongLink.channel sendFrame:[SZFriendsFrame frameWithType:SZFriendsFrameTypeSync
                                                             fields:@{@(SZFriendsFieldSync) : message}]];
    };
}

// The Get again exchange a copy served on this link belongs to: its own, or on a lane of a friend's group (+OwnLanes)
// its first session's, whose one-file-at-a-time slot it takes.
- (nullable SZFriendsAgainExchange *)againExchangeServingOnLink:(SZFriendsPeerLink *)link {
    if (link.againExchange != nil || !link.lane) return link.againExchange;
    SZFriendsPeerLink *head = link.laneHead;
    return head != nil && head.ownLanes == nil && !head.closed ? [self againExchangeForLink:head] : nil;
}

// AGAIN NONE on this link itself (a lane has no exchange of its own).
- (void)sendAgainNone:(NSString *)transferID reason:(SZFriendsAgainAnswer)reason onLink:(SZFriendsPeerLink *)link {
    NSData *wire = SZFriendsLinkBytesFromHex(transferID);
    if (wire.length != 16 || link.closed) return;
    NSMutableData *none = [NSMutableData dataWithBytes:(uint8_t[]){3} length:1];
    [none appendData:wire];
    uint8_t byte = reason;
    [none appendBytes:&byte length:1];
    [link.channel sendFrame:[SZFriendsFrame frameWithType:SZFriendsFrameTypeAgain fields:@{@(SZFriendsFieldAgain) : none}]];
}

- (void)lane:(SZFriendsPeerLink *)lane againWantBlocks:(NSString *)transferID shift:(uint8_t)shift ranges:(NSData *)ranges {
    SZFriendsAgainExchange *exchange = [self againExchangeServingOnLink:lane];
    if (exchange == nil) return;
    uint64_t size = 0;
    SZFriendsAgainAnswer answer = SZFriendsAgainAnswerNotHere;
    NSString *path = [exchange beginServingBlocks:transferID size:&size answer:&answer];
    BOOL served = path != nil && [self serveCopyOnLink:lane transfer:transferID path:path size:size shift:shift
                                                ranges:ranges sync:NO];
    if (!served) {
        [self sendAgainNone:transferID reason:path != nil ? SZFriendsAgainAnswerNotHere : answer onLink:lane];
    } else if (((SZFriendsCopyServe *)lane.servedCopies[transferID]).asks == 1) {
        [self traceOwnLane:lane what:@"serves the blocks asked there"];
    }
}

// Whether a friend's group (the first session and its lanes) still serves this file by blocks elsewhere than `link`.
- (BOOL)groupOfLink:(SZFriendsPeerLink *)link servesElsewhere:(NSString *)transferID {
    SZFriendsPeerLink *head = link.lane ? link.laneHead : link;
    if (head == nil) return NO;
    NSMutableArray<SZFriendsPeerLink *> *members = [NSMutableArray arrayWithObject:head];
    [members addObjectsFromArray:head.lanes.allObjects];
    for (SZFriendsPeerLink *member in members) {
        if (member != link && !member.closed && member.servedCopies[transferID] != nil) return YES;
    }
    return NO;
}

// One line for helper.log about a copy served by blocks: who, how long, what went and what came back.
- (void)logServe:(SZFriendsCopyServe *)served transfer:(NSString *)transferID link:(SZFriendsPeerLink *)link
            what:(NSString *)what {
    double now = SZFriendsCopyNow(), seconds = MAX(now - served.startedAt, 0.001);
    double since = MAX(now - served.loggedAt, 0.001);
    SZFriendsHelperLog(@"copy %@ to %@ (%@) %@ after %.1f s: %.1f MB sent (%.2f MB/s, %.2f MB/s lately), %.1f MB "
                       @"acknowledged of %.1f MB, %lu asks, %lu frames queued",
                       [transferID substringToIndex:MIN((NSUInteger)8, transferID.length)],
                       served.sync ? @"own device" : @"friend", SZFriendsTraceRouteName(link.raceRoute), what,
                       seconds, served.bytesSent / 1e6, served.bytesSent / 1e6 / seconds,
                       (served.bytesSent - served.loggedBytes) / 1e6 / since, served.serve.acknowledgedBytes / 1e6,
                       served.size / 1e6, (unsigned long)served.asks, (unsigned long)link.channel.queuedBulkFrames);
    served.loggedAt = now;
    served.loggedBytes = served.bytesSent;
}

- (BOOL)serveCopyOnLink:(SZFriendsPeerLink *)link
               transfer:(NSString *)transferID
                   path:(NSString *)path
                   size:(uint64_t)size
                  shift:(uint8_t)shift
                 ranges:(NSData *)ranges
                   sync:(BOOL)sync {
    NSData *wire = SZFriendsLinkBytesFromHex(transferID);
    SZFriendsBlockGeometry geometry;
    if (link.closed || !link.channel.fastTransfers || wire == nil || !SZFriendsGeometryMake(size, shift, &geometry)) {
        return NO;
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat info;
    if (fd < 0 || fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || (uint64_t)info.st_size != size) {
        if (fd >= 0) close(fd);
        return NO;
    }
    // A WANT BLOCKS for a file already served on this session adds to that serve, and its tree goes again (a pull
    // asks bit by bit: what it asked before stays asked).
    SZFriendsCopyServe *existing = link.servedCopies[transferID];
    if (existing != nil && existing.serve.geometry.shift == shift && existing.serve.geometry.size == size) {
        close(fd);
        if (![existing.serve want:ranges]) return NO;
        existing.lastActivity = SZFriendsCopyNow();
        existing.asks++;
        [self sendFollowOf:existing transfer:transferID onLink:link];
        [self pumpCopiesOnLink:link];
        return YES;
    }
    NSString *key = [NSString stringWithFormat:@"%@|%@|%llu|%ld.%09ld|%u", transferID, path, size,
                                               (long)info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, shift];
    NSArray<NSData *> *tree = SZFriendsCopyTrees()[key];
    if (tree == nil) {
        NSData *leaves = nil, *digest = nil;
        if (!SZFriendsHashFileTree(fd, geometry, &leaves, &digest) || leaves == nil) {
            close(fd);
            return NO;
        }
        NSData *root = SZFriendsTreeRootOfLeaves(geometry, leaves);
        if (root == nil) {
            close(fd);
            return NO;
        }
        if (SZFriendsCopyTrees().count >= SZFriendsCopyTreesKept) [SZFriendsCopyTrees() removeAllObjects];
        tree = @[ leaves, root ];
        SZFriendsCopyTrees()[key] = tree;
    }
    NSUInteger partBytes =
        SZFriendsCopyTestRate(link.raceRoute) > 0 ? SZFriendsCopyPacedPartBytes : SZFriendsCopyPartBytes;
    SZFriendsBlockServe *serve = [[SZFriendsBlockServe alloc] initWithTransferID:wire geometry:geometry
                                                                          leaves:tree[0]
                                                                       partBytes:partBytes
                                                                     windowBytes:SZFriendsCopyWindowBytes];
    if (![serve want:ranges]) {
        close(fd);
        return NO;
    }
    SZFriendsCopyServe *served = [[SZFriendsCopyServe alloc] init];
    served->fd = fd;
    served.serve = serve;
    served.sync = sync;
    served.root = tree[1];
    served.size = size;
    served.lastActivity = SZFriendsCopyNow();
    served.startedAt = served.loggedAt = served.lastActivity;
    served.asks = 1;
    [self logServe:served transfer:transferID link:link what:@"starts"];
    if (link.servedCopies == nil) link.servedCopies = [NSMutableDictionary dictionary];
    link.servedCopies[transferID] = served;
    [self sendFollowOf:served transfer:transferID onLink:link];
    [self watchWritesOfLink:link];
    [self pumpCopiesOnLink:link];
    return YES;
}

// BLOCKS FOLLOW (AGAIN 5 or SYNC 8) with the file's tree, then its leaves.
- (void)sendFollowOf:(SZFriendsCopyServe *)served transfer:(NSString *)transferID onLink:(SZFriendsPeerLink *)link {
    uint8_t shift = served.serve.geometry.shift;
    if (served.sync) {
        NSData *follow = SZFriendsSyncBlocksFollow(transferID, served.root, shift);
        void (^lane)(NSData *) = [self syncSendOnLane:link];
        // On a lane with one of our devices, there; the session's exchange notes it as being copied.
        if (follow && lane) [[self syncExchangeServingOnLink:link] sendServing:transferID message:follow via:lane];
        else if (follow) [link.syncExchange sendServing:transferID message:follow];
    } else {
        NSData *follow = SZFriendsAgainBlocksFollow(transferID, served.root, shift);
        if (follow) {
            [link.channel sendFrame:[SZFriendsFrame frameWithType:SZFriendsFrameTypeAgain
                                                          fields:@{@(SZFriendsFieldAgain) : follow}]];
        }
    }
    for (SZFriendsFrame *frame in served.serve.hashesFrames) [link.channel sendFrame:frame];
}

// A file served by blocks on this link is done or given up: a friend's Get again slot is free again at once, and a
// copy to another of our computers is no longer shown as being copied.
- (void)endServe:(NSString *)transferID onLink:(SZFriendsPeerLink *)link {
    SZFriendsCopyServe *served = link.servedCopies[transferID];
    [link.servedCopies removeObjectForKey:transferID];
    if (served == nil) return;
    // A copy to another of our computers: the You row stops saying it is being copied from here.
    if (served.sync) [[self syncExchangeServingOnLink:link] finishedServing:transferID];
    // A lane and its session may serve the same file: the slot is free once neither does.
    else if (![self groupOfLink:link servesElsewhere:transferID]) {
        [[self againExchangeServingOnLink:link] finishedServing:transferID];
    }
}

// Writes completing on the link pump the copies (after whatever else listens), and a tick does while any is served.
- (void)watchWritesOfLink:(SZFriendsPeerLink *)link {
    void (^before)(void) = link.channel.onWritten;
    __weak SZFriendsNearbyService *weakSelf = self;
    __weak SZFriendsPeerLink *weakLink = link;
    link.channel.onWritten = ^{
        if (before) before();
        SZFriendsPeerLink *strongLink = weakLink;
        if (strongLink.servedCopies.count > 0) [weakSelf pumpCopiesOnLink:strongLink];
    };
    [self scheduleCopyTickOnLink:link];
}

- (void)scheduleCopyTickOnLink:(SZFriendsPeerLink *)link {
    if (link.servedCopiesTickScheduled || link.closed || link.servedCopies.count == 0) return;
    link.servedCopiesTickScheduled = YES;
    __weak SZFriendsPeerLink *weakLink = link;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SZFriendsCopyTick * NSEC_PER_SEC)), self.queue, ^{
        SZFriendsPeerLink *strongLink = weakLink;
        if (strongLink == nil) return;
        strongLink.servedCopiesTickScheduled = NO;
        [self pumpCopiesOnLink:strongLink];
        [self scheduleCopyTickOnLink:strongLink];
    });
}

// The next parts of what this link serves by blocks, while its bulk queue is shallow.
- (void)pumpCopiesOnLink:(SZFriendsPeerLink *)link {
    if (link.closed) {
        link.servedCopies = nil;
        return;
    }
    double now = SZFriendsCopyNow();
    for (NSString *transferID in link.servedCopies.allKeys) {
        SZFriendsCopyServe *served = link.servedCopies[transferID];
        SZFriendsBlockServe *serve = served.serve;
        // Quiet: every block asked for was acknowledged and nothing more came for a while, or a HAVE never came.
        double quiet = served.piecesAsked ? SZFriendsCopyHaveWait : SZFriendsCopyIdleEnd;
        BOOL done = serve.idle && !serve.awaitingHave && now - served.lastActivity >= quiet;
        // Waiting from its last ask, HAVE or PART: a 1 MiB block takes 40 s at 25 KB/s, and a serve ended half way
        // through it left the other computer waiting until its session went silent.
        BOOL stuck = serve.awaitingHave && now - MAX(served.lastActivity, served.lastSent) >= SZFriendsCopyHaveWait;
        if (done || stuck) {
            [self logServe:served transfer:transferID link:link
                      what:done ? @"ends, nothing more asked" : @"ends, no HAVE came"];
            [self endServe:transferID onLink:link];
            [self changed];
            continue;
        }
        if (now - served.loggedAt >= 2) [self logServe:served transfer:transferID link:link what:@"runs"];
        while (link.channel.queuedBulkFrames < SZFriendsCopyBulkDepth) {
            NSUInteger partLength = serve.nextPartLength;
            double rate = partLength > 0 ? SZFriendsCopyTestRate(link.raceRoute) : 0;
            if (rate > 0 && [self paceCopiesOnLink:link bytes:partLength rate:rate]) return;
            SZFriendsFrame *part = [serve nextPart];
            if (part != nil) {
                if (![link.channel sendFrame:part]) return;
                served.bytesSent += partLength;
                served.lastSent = now;
                if (rate > 0) link.paceBytes += partLength;
                continue;
            }
            uint32_t block = 0;
            if (![serve nextBlock:&block]) break;
            uint64_t offset = 0;
            NSUInteger length = 0;
            SZFriendsGeometrySpan(serve.geometry, block, &offset, &length);
            NSMutableData *data = [NSMutableData dataWithLength:length];
            ssize_t got = length ? pread(served->fd, data.mutableBytes, length, (off_t)offset) : 0;
            if (got != (ssize_t)length || ![serve loadBlock:block data:data]) {
                // Changed or gone since it was checked: the other side hears it is gone.
                [self endServe:transferID onLink:link];
                void (^lane)(NSData *) = served.sync ? [self syncSendOnLane:link] : nil;
                if (lane) [[self syncExchangeServingOnLink:link] sendNone:transferID via:lane];
                else if (served.sync) [link.syncExchange sendNone:transferID];
                else [self sendAgainNone:transferID reason:SZFriendsAgainAnswerNotHere onLink:link];
                break;
            }
        }
    }
}

// A test home's rate (SZFriendsCopyTestRate): YES holds the part back, and the copies are pumped again when it is due.
- (BOOL)paceCopiesOnLink:(SZFriendsPeerLink *)link bytes:(NSUInteger)bytes rate:(double)rate {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (link.paceStart == 0) link.paceStart = now;
    double due = (double)(link.paceBytes + bytes) / rate - (now - link.paceStart);
    if (due <= 0) return NO;
    if (!link.pumpScheduled) {
        link.pumpScheduled = YES;
        __weak SZFriendsNearbyService *weakSelf = self;
        __weak SZFriendsPeerLink *weakLink = link;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(due * NSEC_PER_SEC)), self.queue, ^{
            SZFriendsPeerLink *strongLink = weakLink;
            strongLink.pumpScheduled = NO;
            if (strongLink != nil) [weakSelf pumpCopiesOnLink:strongLink];
        });
    }
    return YES;
}

- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyFrame:(SZFriendsFrame *)frame {
    BOOL handled = [self link:link receivedCopyOrPullFrame:frame];
    if (handled && frame.type == SZFriendsFrameTypePart) [self link:link acknowledgePiecesOfPart:frame];
    return handled;
}

// On Bluetooth the pieces a copy's or a pull's PART completes go back at once in a HAVE's Pieces (ADR 0018 § 3), as a
// friend's transfer's do: the computer serving it paces its radio by them. Without them an Android phone's Bluetooth
// stack took four times what its radio carried, and its messages waited seconds behind that file data. Whole blocks
// still come in the Ranges of the HAVEs the copy sends; the serving side needs nothing else from these. A block's
// parts come in order on one session, so a piece is whole when a part reaches its end.
- (void)link:(SZFriendsPeerLink *)link acknowledgePiecesOfPart:(SZFriendsFrame *)frame {
    if (link.raceRoute != SZFriendsRouteMethodBluetooth || !link.channel.pieces) return;
    NSData *wire = [frame dataForTag:SZFriendsFieldID], *data = [frame dataForTag:SZFriendsFieldData];
    uint64_t offset = 0;
    if (wire.length != 16 || data.length == 0 || ![frame getUInt64:&offset forTag:SZFriendsFieldOffset]) return;
    uint64_t piece = 1ull << SZFriendsPieceShift, end = offset + data.length;
    NSMutableIndexSet *whole = [NSMutableIndexSet indexSet];
    for (uint64_t p = offset / piece; (p + 1) * piece <= end; p++) [whole addIndex:(NSUInteger)p];
    if (whole.count == 0) return;
    for (SZFriendsFrame *have in SZFriendsHaveFramesWithPieces(wire, [NSData data], [NSData data],
                                                               SZFriendsIndexesAsRanges(whole))) {
        [link.channel sendFrame:have];
    }
}

- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyOrPullFrame:(SZFriendsFrame *)frame {
    if ([self link:link receivedPullFrame:frame]) return YES; // a file pulled from several holders (+Pulls)
    NSString *again = link.againExchange.copyingByBlocks, *sync = link.syncExchange.copyingByBlocks;
    if (again == nil && sync == nil) return NO;
    NSData *wire = [frame dataForTag:SZFriendsFieldID];
    if (wire.length != 16) return NO;
    NSMutableString *transferID = [NSMutableString stringWithCapacity:32];
    for (NSUInteger i = 0; i < 16; i++) [transferID appendFormat:@"%02x", ((const uint8_t *)wire.bytes)[i]];
    BOOL handled = NO;
    if (frame.type == SZFriendsFrameTypeHashes) {
        NSData *index = [frame dataForTag:SZFriendsFieldIndex], *hashes = [frame dataForTag:SZFriendsFieldHashes];
        if (index.length != 4 || hashes == nil) return NO;
        const uint8_t *b = index.bytes;
        uint32_t first = ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
        handled = [again isEqualToString:transferID]
                      ? [link.againExchange receiveHashes:hashes index:first forTransfer:transferID]
                      : [sync isEqualToString:transferID] &&
                            [link.syncExchange receiveHashes:hashes index:first forTransfer:transferID];
    } else {
        uint64_t offset = 0;
        NSData *data = [frame dataForTag:SZFriendsFieldData];
        if (![frame getUInt64:&offset forTag:SZFriendsFieldOffset] || data == nil) return NO;
        handled = [again isEqualToString:transferID]
                      ? [link.againExchange receivePart:data offset:offset forTransfer:transferID]
                      : [sync isEqualToString:transferID] &&
                            [link.syncExchange receivePart:data offset:offset forTransfer:transferID];
    }
    if (handled) [self progressChanged];
    return handled;
}

// The copy served on `link` that a block frame names, and its transfer ID; nil for none.
- (nullable SZFriendsCopyServe *)link:(SZFriendsPeerLink *)link servedCopyOf:(SZFriendsFrame *)frame
                           transferID:(NSString *_Nullable *_Nonnull)transferIDOut {
    if (link.servedCopies.count == 0) return nil;
    NSData *wire = [frame dataForTag:SZFriendsFieldID];
    if (wire.length != 16) return nil;
    NSMutableString *transferID = [NSMutableString stringWithCapacity:32];
    for (NSUInteger i = 0; i < 16; i++) [transferID appendFormat:@"%02x", ((const uint8_t *)wire.bytes)[i]];
    *transferIDOut = transferID;
    return link.servedCopies[transferID];
}

- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyWant:(SZFriendsFrame *)frame {
    NSString *transferID = nil;
    SZFriendsCopyServe *served = [self link:link servedCopyOf:frame transferID:&transferID];
    if (served == nil) return NO;
    NSData *ranges = SZFriendsFrameRanges(frame, SZFriendsFieldRanges);
    NSData *pieces = SZFriendsFrameRanges(frame, SZFriendsFieldPieces);
    if (ranges != nil) [served.serve want:ranges];
    if (pieces.length > 0 && [served.serve wantPieces:pieces]) served.piecesAsked = YES;
    served.lastActivity = SZFriendsCopyNow();
    [self pumpCopiesOnLink:link];
    return YES;
}

- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyHave:(SZFriendsFrame *)frame {
    NSString *transferID = nil;
    SZFriendsCopyServe *served = [self link:link servedCopyOf:frame transferID:&transferID];
    if (served == nil) return NO;
    NSData *ranges = SZFriendsFrameRanges(frame, SZFriendsFieldRanges);
    // Pieces here already, or coming from elsewhere: not sent (a pull's slices, capability bit 9).
    NSData *pieces = SZFriendsFrameRanges(frame, SZFriendsFieldPieces);
    if (pieces != nil) [served.serve havePieces:pieces];
    if (ranges != nil) [served.serve have:ranges];
    served.lastActivity = SZFriendsCopyNow();
    // The You row rises with what the other computer acknowledged.
    if (served.sync && served.size > 0) {
        [[self syncExchangeServingOnLink:link] servingProgress:transferID
                                                      fraction:(double)served.serve.acknowledgedBytes /
                                                               (double)served.size];
        [self progressChanged];
    }
    if (served.serve.allAcknowledged) {
        [self logServe:served transfer:transferID link:link what:@"ends, every block asked acknowledged"];
        [self endServe:transferID onLink:link];
    }
    [self pumpCopiesOnLink:link];
    return YES;
}

// The holder's side of a lane with one of our devices (+OwnLanes): each copy it serves on the sync session with such a
// device, on a route other than Bluetooth, that had blocks to send for 3 s and moved under 4 MB/s over them, as (that
// session, why). The window starts again after each look and when the serve has nothing to send.
- (NSArray<NSArray *> *)ownCopiesServedSlowly:(double)now {
    NSMutableArray<NSArray *> *slow = [NSMutableArray array];
    for (SZFriendsPeerLink *link in self.syncLinkTable.allValues) {
        if (link.closed || link.ownLanes == nil || link.raceRoute == SZFriendsRouteMethodBluetooth) continue;
        for (NSString *transferID in link.servedCopies.allKeys) {
            SZFriendsCopyServe *served = link.servedCopies[transferID];
            if (!served.sync) continue;
            if (served.serve.idle && !served.serve.awaitingHave) {
                served.busySince = -1;
                continue;
            }
            if (served.busySince < 0) {
                served.busySince = now;
                served.busyBytes = served.bytesSent;
            }
            double elapsed = now - served.busySince;
            if (elapsed < SZFriendsOwnLaneServeWeighedOver) continue;
            double rate = (double)(served.bytesSent - MIN(served.bytesSent, served.busyBytes)) / elapsed;
            served.busySince = now;
            served.busyBytes = served.bytesSent;
            if (rate < SZFriendsBluetoothHelpsBelow) {
                NSString *why = [NSString stringWithFormat:@"serving %.0f KB/s on %@", rate / 1e3,
                                                           SZFriendsTraceRouteName(link.raceRoute)];
                [slow addObject:@[ link, why ]];
            }
        }
    }
    return slow;
}

@end
