// One file's blocks fetched from several sources at once (SZFriendsPull.h).

#import "service/transfer/SZFriendsPull.h"

#import "service/transfer/SZFriendsBlockFlow.h"
#import "service/transfer/SZFriendsScheduler.h"
#import "service/transfer/SZFriendsSlices.h"

static const SZFriendsTransferKey SZFriendsPullKey = 0;

@implementation SZFriendsPullAction
+ (instancetype)want:(BOOL)want source:(SZFriendsSourceID)source ranges:(NSData *)ranges pieces:(NSData *)pieces {
    SZFriendsPullAction *action = [[self alloc] init];
    action->_want = want;
    action->_source = source;
    action->_ranges = ranges;
    action->_pieces = pieces;
    return action;
}
+ (instancetype)openLane:(SZFriendsRouteMethod)route {
    SZFriendsPullAction *action = [[self alloc] init];
    action->_openLane = YES;
    action->_route = route;
    action->_ranges = [NSData data];
    action->_pieces = [NSData data];
    return action;
}
@end

// Appends (first, count) to packed ranges, merged with the last pair when they touch.
static void SZFPullMerge(NSMutableData *out, uint32_t first, uint32_t count) {
    if (count == 0) return;
    uint32_t *pairs = out.mutableBytes;
    NSUInteger n = out.length / 8;
    if (n > 0 && pairs[2 * n - 2] + pairs[2 * n - 1] == first) {
        pairs[2 * n - 1] += count;
        return;
    }
    uint32_t pair[2] = {first, count};
    [out appendBytes:pair length:8];
}

static NSMutableIndexSet *SZFPullEntry(NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *map, uint64_t key) {
    NSMutableIndexSet *set = map[@(key)];
    if (set == nil) map[@(key)] = set = [NSMutableIndexSet indexSet];
    return set;
}

@implementation SZFriendsPull {
    SZFriendsScheduler *_scheduler;
    SZFriendsBlockGeometry _units; // the scheduler's units: 256 KiB slices of the file
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_asked; // per source: slices asked, not delivered nor told
    NSMutableSet<NSNumber *> *_pieceAsks;                         // sources that take piece asks (capability bit 9)
    // Blocks asked whole of each source without piece asks, while any of their slices is asked there.
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_whole;
    // When each slice was asked of each source (source -> slice -> time): its arrival then measures that source's
    // round trip, asking included. Credited at arrival alone, every round trip read 0 and the lane stayed at its floor;
    // by slice alone, a slice asked again of a second source credited the first with its time.
    NSMutableDictionary<NSNumber *, NSMutableDictionary<NSNumber *, NSNumber *> *> *_askedAt;
    // Pieces that arrived of slices still wanted (slice -> mask, one bit each).
    NSMutableDictionary<NSNumber *, NSNumber *> *_arrivedPieces;
    double _now;
    uint8_t _nextIndex;
    // The blocks to fetch, wanted of the scheduler once the first source is up: wanted with no lane at all, the
    // scheduler would ask for Bluetooth at once (nothing measured, so nothing beside it is fast).
    NSData *_pending;
    // A source's first block that nobody wants from it any more (source -> blocks): it hears so in a HAVE.
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_notWanted;
    // Slices of a source's first block that are not its to send (source -> slices; a source with piece asks keeps its
    // first slice): it hears so in a HAVE's Pieces.
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_trimmed;
    // When each source last completed a slice: a slice asked meanwhile waited behind it there.
    NSMutableDictionary<NSNumber *, NSNumber *> *_doneAt;
}

- (instancetype)initWithGeometry:(SZFriendsBlockGeometry)geometry missing:(NSData *)missing now:(double)now {
    if ((self = [super init])) {
        _geometry = geometry;
        uint8_t shift = MIN(SZFriendsSliceShift, geometry.shift);
        uint64_t count = (geometry.size + (1ull << shift) - 1) >> shift;
        _units = (SZFriendsBlockGeometry){geometry.size, shift, (uint32_t)MAX(count, 1)};
        _scheduler = [[SZFriendsScheduler alloc] initWithPhone:NO directWiFi:NO];
        [_scheduler addTransfer:SZFriendsPullKey geometry:_units];
        _pending = [missing copy];
        _asked = [NSMutableDictionary dictionary];
        _pieceAsks = [NSMutableSet set];
        _whole = [NSMutableDictionary dictionary];
        _askedAt = [NSMutableDictionary dictionary];
        _arrivedPieces = [NSMutableDictionary dictionary];
        _notWanted = [NSMutableDictionary dictionary];
        _trimmed = [NSMutableDictionary dictionary];
        _doneAt = [NSMutableDictionary dictionary];
        _now = now;
    }
    return self;
}

// The slices of `block`.
- (NSRange)slicesOf:(uint32_t)block {
    uint64_t per = 1ull << (_geometry.shift - _units.shift);
    uint64_t start = MIN(block * per, (uint64_t)_units.blocks), end = MIN((block + 1) * per, (uint64_t)_units.blocks);
    return NSMakeRange((NSUInteger)start, (NSUInteger)(end - start));
}

- (uint32_t)blockOf:(uint32_t)slice {
    return slice >> (_geometry.shift - _units.shift);
}

// Blocks as slice ranges.
- (NSData *)sliceRanges:(NSData *)blocks {
    NSMutableData *out = [NSMutableData data];
    const uint32_t *pairs = blocks.bytes;
    for (NSUInteger i = 0; i < blocks.length / 8; i++) {
        if (pairs[2 * i + 1] == 0) continue;
        NSRange first = [self slicesOf:pairs[2 * i]], last = [self slicesOf:pairs[2 * i] + pairs[2 * i + 1] - 1];
        if (NSMaxRange(last) > first.location) {
            SZFPullMerge(out, (uint32_t)first.location, (uint32_t)(NSMaxRange(last) - first.location));
        }
    }
    return out;
}

// The pieces of `slice`.
- (NSRange)piecesOf:(uint32_t)slice {
    uint64_t per = 1ull << (_units.shift - SZFriendsPieceShift);
    uint64_t all = MAX((_geometry.size + (1ull << SZFriendsPieceShift) - 1) >> SZFriendsPieceShift, 1);
    uint64_t first = MIN(slice * per, all), end = MIN((slice + 1) * per, all);
    return NSMakeRange((NSUInteger)first, (NSUInteger)(end - first));
}

// Slices as piece ranges.
- (NSData *)piecesOfSlices:(nullable NSIndexSet *)slices {
    NSMutableData *out = [NSMutableData data];
    [slices enumerateIndexesUsingBlock:^(NSUInteger slice, BOOL *stop) {
            (void)stop;
        NSRange pieces = [self piecesOf:(uint32_t)slice];
        SZFPullMerge(out, (uint32_t)pieces.location, (uint32_t)pieces.length);
    }];
    return out;
}

- (void)sourceUp:(SZFriendsSourceID)source route:(SZFriendsRouteMethod)route now:(double)now {
    [self sourceUp:source route:route pieceAsks:NO asked:-1 at:now now:now];
}

// The same for a source that takes piece asks (`pieceAsks`) or not, already asked for one block (`asked`, at `askedAt`;
// negative for none), the ask that brought its tree: it holds that block first, and it is not asked for it again (asked
// twice, a holder sends it twice, the second time from its start: dec2's slow first block, asked again while it still
// arrived at 25 KB/s). A source with piece asks keeps that block's first slice (and any other the scheduler gives it)
// and hears that the rest is not its to send; when nobody wants that block any more, the source hears so.
- (void)sourceUp:(SZFriendsSourceID)source
           route:(SZFriendsRouteMethod)route
       pieceAsks:(BOOL)pieceAsks
           asked:(int64_t)asked
              at:(double)askedAt
             now:(double)now {
    if (_asked[@(source)] != nil) return;
    if (pieceAsks) [_pieceAsks addObject:@(source)];
    BOOL hasAsked = asked >= 0 && asked < _geometry.blocks;
    uint32_t block = hasAsked ? (uint32_t)asked : 0;
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    _asked[@(source)] = set;
    uint8_t index = _nextIndex;
    if (_nextIndex < UINT8_MAX) _nextIndex++;
    NSRange slices = hasAsked ? [self slicesOf:block] : NSMakeRange(0, 0);
    // Asked for whole blocks, it takes every slice of one together.
    if (!pieceAsks) [_scheduler setLane:source group:1u << (_geometry.shift - _units.shift)];
    if (_pending != nil) {
        NSData *missing = _pending;
        _pending = nil;
        [_scheduler laneEvent:[SZFriendsLaneEvent up:source index:index route:route] now:now];
        // That block first, so it is the lane's oldest, then the rest.
        NSMutableIndexSet *rest = [NSMutableIndexSet indexSet];
        const uint32_t *pairs = missing.bytes;
        for (NSUInteger i = 0; i < missing.length / 8; i++) {
            [rest addIndexesInRange:NSMakeRange(pairs[2 * i], pairs[2 * i + 1])];
        }
        if (hasAsked && [rest containsIndex:block]) {
            [_scheduler want:SZFriendsPullKey ranges:[self sliceRanges:SZFriendsRange(block, 1)] now:now];
            [rest removeIndex:block];
            [_scheduler want:SZFriendsPullKey ranges:[self sliceRanges:SZFriendsIndexesAsRanges(rest)] now:now];
        } else {
            [_scheduler want:SZFriendsPullKey ranges:[self sliceRanges:missing] now:now];
        }
    } else {
        NSMutableArray<NSNumber *> *first = [NSMutableArray array];
        for (NSUInteger slice = slices.location; slice < NSMaxRange(slices); slice++) {
            [first addObject:@(slice)];
            if (pieceAsks) break;
        }
        [_scheduler laneUp:source index:index route:route transfer:SZFriendsPullKey asked:first now:now];
    }
    if (!hasAsked) return;
    if (![_scheduler holds:source transfer:SZFriendsPullKey block:(uint32_t)slices.location]) {
        [SZFPullEntry(_notWanted, source) addIndex:block];
        return;
    }
    for (NSUInteger slice = slices.location; slice < NSMaxRange(slices); slice++) {
        if ([_scheduler holds:source transfer:SZFriendsPullKey block:(uint32_t)slice]) {
            [set addIndex:slice];
            if (_askedAt[@(source)] == nil) _askedAt[@(source)] = [NSMutableDictionary dictionary];
            _askedAt[@(source)][@(slice)] = @(askedAt);
        } else if (pieceAsks) {
            [SZFPullEntry(_trimmed, source) addIndex:slice];
        }
    }
    if (!pieceAsks) [SZFPullEntry(_whole, source) addIndex:block];
}

- (void)sourceDown:(SZFriendsSourceID)source now:(double)now {
    if (_asked[@(source)] != nil) {
        [_asked removeObjectForKey:@(source)];
        [_scheduler laneEvent:[SZFriendsLaneEvent down:source] now:now];
    }
    [_whole removeObjectForKey:@(source)];
    [_pieceAsks removeObject:@(source)];
    [_askedAt removeObjectForKey:@(source)];
    [_doneAt removeObjectForKey:@(source)];
}

- (void)heard:(SZFriendsSourceID)source now:(double)now {
    _now = now;
    [_scheduler heard:source now:now];
}

- (BOOL)awaits:(SZFriendsSourceID)source {
    return _asked[@(source)].count > 0;
}

- (BOOL)bytesFrom:(SZFriendsSourceID)source now:(double)now {
    _now = now;
    return [_scheduler moving:source now:now];
}

- (void)partArrived:(SZFriendsSourceID)source bytes:(uint64_t)bytes late:(BOOL)late now:(double)now {
    _now = now;
    [_scheduler arrived:source bytes:bytes held:!late now:now];
}

- (void)piecesArrived:(SZFriendsSourceID)source pieces:(NSData *)pieces now:(double)now {
    _now = now;
    uint8_t shift = _units.shift - SZFriendsPieceShift;
    const uint32_t *pairs = pieces.bytes;
    for (NSUInteger i = 0; i < pieces.length / 8; i++) {
        uint64_t end = (uint64_t)pairs[2 * i] + pairs[2 * i + 1];
        for (uint64_t piece = pairs[2 * i]; piece < end; piece++) {
            uint32_t slice = (uint32_t)(piece >> shift);
            if (slice >= _units.blocks || ![_scheduler isWanted:SZFriendsPullKey block:slice]) continue;
            NSRange range = [self piecesOf:slice];
            uint64_t mask = _arrivedPieces[@(slice)].unsignedLongLongValue | (1ull << (piece - range.location));
            _arrivedPieces[@(slice)] = @(mask);
            if (mask == (1ull << range.length) - 1) [self credit:source slice:slice now:now];
        }
    }
}

- (void)arrived:(SZFriendsSourceID)source block:(uint32_t)block now:(double)now {
    if (block >= _geometry.blocks) return;
    _now = now;
    NSRange slices = [self slicesOf:block];
    for (NSUInteger slice = slices.location; slice < NSMaxRange(slices); slice++) {
        [self credit:source slice:(uint32_t)slice now:now];
    }
}

// A slice arrived whole, from `source` last.
- (void)credit:(SZFriendsSourceID)source slice:(uint32_t)slice now:(double)now {
    if ([_scheduler isDone:SZFriendsPullKey] || ![_scheduler isWanted:SZFriendsPullKey block:slice]) return;
    [_arrivedPieces removeObjectForKey:@(slice)];
    [_asked[@(source)] removeIndex:slice];
    [self settle:source block:[self blockOf:slice]];
    // Credited to that source as a copy sent whole: its rate and round trip are measured this way. The round trip is
    // from the ask (or the source's previous slice, which it waited behind) to the slice, less the slice's own time on
    // the route at the source's rate: at 25 KB/s a 1 MiB block took 40 s, and Bluetooth's second block waited 13 s
    // behind its first; counted as round trip, they doubled that source's expected time per block.
    NSNumber *askedAtNumber = _askedAt[@(source)][@(slice)];
    double askedAt = askedAtNumber ? askedAtNumber.doubleValue : now;
    NSNumber *done = _doneAt[@(source)];
    _doneAt[@(source)] = @(now);
    double started = done ? MAX(askedAt, done.doubleValue) : askedAt;
    double rate = INFINITY, rtt = 0;
    BOOL measured = NO, silent = NO, reaches = NO;
    uint64_t inFlight = 0;
    [_scheduler describeLane:source rate:&rate rtt:&rtt measured:&measured inFlight:&inFlight silent:&silent
                     reaches:&reaches now:now];
    uint64_t offset = 0;
    NSUInteger length = 0;
    SZFriendsGeometrySpan(_units, slice, &offset, &length);
    double carried = MIN((double)length / rate, 1e6);
    double sent = MIN(started + carried, now);
    for (NSMutableDictionary *times in _askedAt.allValues) [times removeObjectForKey:@(slice)];
    [_scheduler sent:source transfer:SZFriendsPullKey block:slice at:sent now:now];
    [_scheduler have:SZFriendsPullKey ranges:SZFriendsRange(slice, 1) now:now];
}

// A source without piece asks that has none of `block`'s slices asked any more no longer owes that block.
- (void)settle:(SZFriendsSourceID)source block:(uint32_t)block {
    NSRange slices = [self slicesOf:block];
    if (![_asked[@(source)] intersectsIndexesInRange:slices]) [_whole[@(source)] removeIndex:block];
}

- (void)failed:(uint32_t)block now:(double)now {
    if (block >= _geometry.blocks) return;
    NSRange slices = [self slicesOf:block];
    for (NSMutableIndexSet *asked in _asked.allValues) [asked removeIndexesInRange:slices];
    for (NSMutableIndexSet *whole in _whole.allValues) [whole removeIndex:block];
    for (NSUInteger slice = slices.location; slice < NSMaxRange(slices); slice++) {
        [_arrivedPieces removeObjectForKey:@(slice)];
        for (NSMutableDictionary *times in _askedAt.allValues) [times removeObjectForKey:@(slice)];
    }
    [_scheduler want:SZFriendsPullKey ranges:SZFriendsRange((uint32_t)slices.location, (uint32_t)slices.length)
                 now:now];
}

- (void)tick:(double)now {
    _now = now;
    [_scheduler tick:now];
}

- (double)nextTimer {
    return [_scheduler nextTimer];
}

- (NSString *)describeSource:(SZFriendsSourceID)source now:(double)now {
    double rate = 0, rtt = 0;
    BOOL measured = NO, silent = NO, reaches = NO;
    uint64_t inFlight = 0;
    if (![_scheduler describeLane:source rate:&rate rtt:&rtt measured:&measured inFlight:&inFlight silent:&silent
                          reaches:&reaches now:now]) {
        return @"no lane";
    }
    uint64_t unit = 1ull << _units.shift;
    return [NSString stringWithFormat:@"lane %.3f MB/s, rtt %.0f ms, %.1f MB asked, cap %.1f MB, %@%@", rate / 1e6,
                                      rtt * 1000, inFlight / 1e6, [_scheduler capOfLane:source blockBytes:unit] / 1e6,
                                      [_pieceAsks containsObject:@(source)] ? @"asked by slices" : @"asked by blocks",
                                      silent ? @", silent" : @""];
}

- (BOOL)done {
    return _pending.length == 0 && [_scheduler isDone:SZFriendsPullKey];
}

// What to send to whom, one WANT and one HAVE per source at most.
- (NSArray<SZFriendsPullAction *> *)takeActions {
    // Per source: blocks asked whole, slices asked by pieces; blocks and slices to drop.
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *wantBlocks = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *wantSlices = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *haveBlocks = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *haveSlices = [NSMutableDictionary dictionary];
    NSMutableArray<NSNumber *> *opens = [NSMutableArray array];
    for (NSNumber *source in _notWanted) {
        [SZFPullEntry(haveBlocks, source.unsignedLongLongValue) addIndexes:_notWanted[source]];
    }
    [_notWanted removeAllObjects];
    for (NSNumber *source in _trimmed) {
        [SZFPullEntry(haveSlices, source.unsignedLongLongValue) addIndexes:_trimmed[source]];
    }
    [_trimmed removeAllObjects];
    for (SZFriendsScheduleAction *action in [_scheduler takeActions]) {
        SZFriendsSourceID lane = action.lane;
        uint32_t slice = action.block;
        NSMutableIndexSet *asked = _asked[@(lane)];
        BOOL pieceAsks = [_pieceAsks containsObject:@(lane)];
        switch (action.kind) {
        case SZFriendsScheduleSend: {
            // Not asked again of a source asked already (its first ask, a block it sends whole).
            if (asked == nil || [asked containsIndex:slice]) break;
            [asked addIndex:slice];
            if (_askedAt[@(lane)] == nil) _askedAt[@(lane)] = [NSMutableDictionary dictionary];
            _askedAt[@(lane)][@(slice)] = @(_now);
            [haveSlices[@(lane)] removeIndex:slice];
            if (pieceAsks) {
                [SZFPullEntry(wantSlices, lane) addIndex:slice];
                break;
            }
            uint32_t block = [self blockOf:slice];
            NSMutableIndexSet *whole = SZFPullEntry(_whole, lane);
            if (![whole containsIndex:block]) {
                [whole addIndex:block];
                [SZFPullEntry(wantBlocks, lane) addIndex:block];
                [haveBlocks[@(lane)] removeIndex:block];
            }
            break;
        }
        case SZFriendsScheduleCancel: {
            [_askedAt[@(lane)] removeObjectForKey:@(slice)];
            [wantSlices[@(lane)] removeIndex:slice];
            if (![asked containsIndex:slice]) break;
            [asked removeIndex:slice];
            if (pieceAsks) {
                [SZFPullEntry(haveSlices, lane) addIndex:slice];
                break;
            }
            // A block asked whole is dropped there once none of its slices is asked there.
            uint32_t block = [self blockOf:slice];
            BOOL had = [_whole[@(lane)] containsIndex:block];
            [self settle:lane block:block];
            if (had && ![_whole[@(lane)] containsIndex:block]) {
                BOOL unasked = [wantBlocks[@(lane)] containsIndex:block];
                [wantBlocks[@(lane)] removeIndex:block];
                if (!unasked) [SZFPullEntry(haveBlocks, lane) addIndex:block];
            }
            break;
        }
        // A lane to a holder: the driver's to open (it becomes a source of its own once it serves). Closing a silent
        // source is the session's own liveness, not the pull's.
        case SZFriendsScheduleOpenLane:
        case SZFriendsScheduleOpenLaneBeside:
            if (![opens containsObject:@(action.route)]) [opens addObject:@(action.route)];
            break;
        case SZFriendsScheduleCloseLane: break;
        }
    }
    NSMutableArray<SZFriendsPullAction *> *out = [NSMutableArray array];
    NSMutableSet<NSNumber *> *wanting = [NSMutableSet setWithArray:wantBlocks.allKeys];
    [wanting addObjectsFromArray:wantSlices.allKeys];
    for (NSNumber *source in [wanting.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        NSData *ranges = SZFriendsIndexesAsRanges(wantBlocks[source] ?: [NSIndexSet indexSet]);
        NSData *pieces = [self piecesOfSlices:wantSlices[source]];
        if (ranges.length || pieces.length) {
            [out addObject:[SZFriendsPullAction want:YES source:source.unsignedLongLongValue ranges:ranges
                                              pieces:pieces]];
        }
    }
    NSMutableSet<NSNumber *> *having = [NSMutableSet setWithArray:haveBlocks.allKeys];
    [having addObjectsFromArray:haveSlices.allKeys];
    for (NSNumber *source in [having.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        NSIndexSet *blocks = haveBlocks[source] ?: [NSIndexSet indexSet];
        NSMutableIndexSet *slices = [NSMutableIndexSet indexSet];
        [haveSlices[source] enumerateIndexesUsingBlock:^(NSUInteger slice, BOOL *stop) {
            (void)stop;
            if (![blocks containsIndex:[self blockOf:(uint32_t)slice]]) [slices addIndex:slice];
        }];
        NSData *ranges = SZFriendsIndexesAsRanges(blocks), *pieces = [self piecesOfSlices:slices];
        if (ranges.length || pieces.length) {
            [out addObject:[SZFriendsPullAction want:NO source:source.unsignedLongLongValue ranges:ranges
                                              pieces:pieces]];
        }
    }
    for (NSNumber *route in opens) [out addObject:[SZFriendsPullAction openLane:(SZFriendsRouteMethod)route.intValue]];
    return out;
}

@end
