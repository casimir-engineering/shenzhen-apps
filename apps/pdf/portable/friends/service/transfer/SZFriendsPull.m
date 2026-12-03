// One file's blocks fetched from several sources at once (SZFriendsPull.h).

#import "service/transfer/SZFriendsPull.h"

#import "service/transfer/SZFriendsBlockFlow.h"
#import "service/transfer/SZFriendsScheduler.h"

static const SZFriendsTransferKey SZFriendsPullKey = 0;

@implementation SZFriendsPullAction
+ (instancetype)want:(BOOL)want source:(SZFriendsSourceID)source ranges:(NSData *)ranges {
    SZFriendsPullAction *action = [[self alloc] init];
    action->_want = want;
    action->_source = source;
    action->_ranges = ranges;
    return action;
}
+ (instancetype)openLane:(SZFriendsRouteMethod)route {
    SZFriendsPullAction *action = [[self alloc] init];
    action->_openLane = YES;
    action->_route = route;
    action->_ranges = [NSData data];
    return action;
}
@end

@implementation SZFriendsPull {
    SZFriendsScheduler *_scheduler;
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_asked; // per source: asked, not delivered nor told about
    // When each block was asked of each source (source -> block -> time): its arrival then measures that source's round
    // trip, asking included. Credited at arrival alone, every round trip read 0 and the lane stayed at its floor of 8
    // blocks in flight; by block alone, a block asked again of a second source credited the first with its time.
    NSMutableDictionary<NSNumber *, NSMutableDictionary<NSNumber *, NSNumber *> *> *_askedAt;
    double _now;
    uint8_t _nextIndex;
    // The blocks to fetch, wanted of the scheduler once the first source is up: wanted with no lane at all, the
    // scheduler would ask for Bluetooth at once (nothing measured, so nothing beside it is fast).
    NSData *_pending;
    // Blocks a source was asked for before it came up that nobody wants any more (source -> blocks): it hears so in a
    // HAVE.
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *_notWanted;
    // When each source last completed a block: a block asked meanwhile waited behind it there.
    NSMutableDictionary<NSNumber *, NSNumber *> *_doneAt;
}

- (instancetype)initWithGeometry:(SZFriendsBlockGeometry)geometry missing:(NSData *)missing now:(double)now {
    if ((self = [super init])) {
        _geometry = geometry;
        _scheduler = [[SZFriendsScheduler alloc] initWithPhone:NO directWiFi:NO];
        [_scheduler addTransfer:SZFriendsPullKey geometry:geometry];
        _pending = [missing copy];
        _asked = [NSMutableDictionary dictionary];
        _askedAt = [NSMutableDictionary dictionary];
        _notWanted = [NSMutableDictionary dictionary];
        _doneAt = [NSMutableDictionary dictionary];
        _now = now;
    }
    return self;
}

- (void)sourceUp:(SZFriendsSourceID)source route:(SZFriendsRouteMethod)route now:(double)now {
    [self sourceUp:source route:route asked:-1 at:now now:now];
}

// The same for a source already asked for one block (`asked`, at `askedAt`; negative for none), the ask that brought
// its tree: it holds that block first, and it is not asked for it again (asked twice, a holder sends it twice, the
// second time from its start: dec2's slow first block, asked again while it still arrived at 25 KB/s). When nobody
// wants that block any more, the source hears so.
- (void)sourceUp:(SZFriendsSourceID)source
           route:(SZFriendsRouteMethod)route
           asked:(int64_t)asked
              at:(double)askedAt
             now:(double)now {
    if (_asked[@(source)] != nil) return;
    BOOL hasAsked = asked >= 0 && asked < _geometry.blocks;
    uint32_t block = hasAsked ? (uint32_t)asked : 0;
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    if (hasAsked) {
        [set addIndex:block];
        _askedAt[@(source)] = [NSMutableDictionary dictionaryWithObject:@(askedAt) forKey:@(block)];
    }
    _asked[@(source)] = set;
    uint8_t index = _nextIndex;
    if (_nextIndex < UINT8_MAX) _nextIndex++;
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
            [_scheduler want:SZFriendsPullKey ranges:SZFriendsRange(block, 1) now:now];
            [rest removeIndex:block];
            [_scheduler want:SZFriendsPullKey ranges:SZFriendsIndexesAsRanges(rest) now:now];
        } else {
            [_scheduler want:SZFriendsPullKey ranges:missing now:now];
        }
    } else {
        [_scheduler laneUp:source index:index route:route asked:hasAsked transfer:SZFriendsPullKey block:block now:now];
    }
    if (hasAsked && ![_scheduler holds:source transfer:SZFriendsPullKey block:block]) {
        [set removeIndex:block];
        [_askedAt[@(source)] removeObjectForKey:@(block)];
        NSMutableIndexSet *notWanted = _notWanted[@(source)];
        if (notWanted == nil) _notWanted[@(source)] = notWanted = [NSMutableIndexSet indexSet];
        [notWanted addIndex:block];
    }
}

- (void)sourceDown:(SZFriendsSourceID)source now:(double)now {
    if (_asked[@(source)] == nil) return;
    [_asked removeObjectForKey:@(source)];
    [_askedAt removeObjectForKey:@(source)];
    [_scheduler laneEvent:[SZFriendsLaneEvent down:source] now:now];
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

- (void)arrived:(SZFriendsSourceID)source block:(uint32_t)block now:(double)now {
    if (block >= _geometry.blocks || [_scheduler isDone:SZFriendsPullKey]) return;
    _now = now;
    [_asked[@(source)] removeIndex:block];
    // Credited to that source as a copy sent whole: its rate and round trip are measured this way. The round trip is
    // from the ask (or the source's previous block, which it waited behind) to the block, less the block's own time on
    // the route at the source's rate: at 25 KB/s a 1 MiB block takes 40 s, and Bluetooth's second block waits 13 s
    // behind its first; counted as round trip, they doubled that source's expected time per block.
    NSNumber *askedAtNumber = _askedAt[@(source)][@(block)];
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
    SZFriendsGeometrySpan(_geometry, block, &offset, &length);
    double carried = MIN((double)length / rate, 1e6);
    double sent = MIN(started + carried, now);
    for (NSMutableDictionary *times in _askedAt.allValues) [times removeObjectForKey:@(block)];
    [_scheduler sent:source transfer:SZFriendsPullKey block:block at:sent now:now];
    [_scheduler have:SZFriendsPullKey ranges:SZFriendsRange(block, 1) now:now];
}

- (void)failed:(uint32_t)block now:(double)now {
    for (NSMutableIndexSet *asked in _asked.allValues) [asked removeIndex:block];
    for (NSMutableDictionary *times in _askedAt.allValues) [times removeObjectForKey:@(block)];
    [_scheduler want:SZFriendsPullKey ranges:SZFriendsRange(block, 1) now:now];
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
    uint64_t block = 1ull << _geometry.shift;
    return [NSString stringWithFormat:@"lane %.3f MB/s, rtt %.0f ms, %.1f MB asked, cap %.1f MB%@", rate / 1e6,
                                      rtt * 1000, inFlight / 1e6, [_scheduler capOfLane:source blockBytes:block] / 1e6,
                                      silent ? @", silent" : @""];
}

- (BOOL)done {
    return _pending.length == 0 && [_scheduler isDone:SZFriendsPullKey];
}

- (NSArray<SZFriendsPullAction *> *)takeActions {
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *wants = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *haves = [NSMutableDictionary dictionary];
    NSMutableIndexSet *(^entry)(NSMutableDictionary *, SZFriendsLaneID) = ^(NSMutableDictionary *map, SZFriendsLaneID lane) {
        NSMutableIndexSet *set = map[@(lane)];
        if (set == nil) map[@(lane)] = set = [NSMutableIndexSet indexSet];
        return set;
    };
    NSMutableArray<NSNumber *> *opens = [NSMutableArray array];
    for (NSNumber *source in _notWanted) [entry(haves, source.unsignedLongLongValue) addIndexes:_notWanted[source]];
    [_notWanted removeAllObjects];
    for (SZFriendsScheduleAction *action in [_scheduler takeActions]) {
        NSMutableIndexSet *asked = _asked[@(action.lane)];
        switch (action.kind) {
        case SZFriendsScheduleSend:
            // Not asked again of a source asked already (its first ask, before it came up).
            if (asked == nil || [asked containsIndex:action.block]) break;
            [asked addIndex:action.block];
            if (_askedAt[@(action.lane)] == nil) _askedAt[@(action.lane)] = [NSMutableDictionary dictionary];
            _askedAt[@(action.lane)][@(action.block)] = @(_now);
            [entry(wants, action.lane) addIndex:action.block];
            [haves[@(action.lane)] removeIndex:action.block];
            break;
        case SZFriendsScheduleCancel:
            if ([asked containsIndex:action.block]) {
                [asked removeIndex:action.block];
                [entry(haves, action.lane) addIndex:action.block];
            }
            [_askedAt[@(action.lane)] removeObjectForKey:@(action.block)];
            [wants[@(action.lane)] removeIndex:action.block];
            break;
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
    for (NSNumber *source in [wants.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (wants[source].count) {
            [out addObject:[SZFriendsPullAction want:YES source:source.unsignedLongLongValue
                                              ranges:SZFriendsIndexesAsRanges(wants[source])]];
        }
    }
    for (NSNumber *source in [haves.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (haves[source].count) {
            [out addObject:[SZFriendsPullAction want:NO source:source.unsignedLongLongValue
                                              ranges:SZFriendsIndexesAsRanges(haves[source])]];
        }
    }
    for (NSNumber *route in opens) [out addObject:[SZFriendsPullAction openLane:(SZFriendsRouteMethod)route.intValue]];
    return out;
}

@end
