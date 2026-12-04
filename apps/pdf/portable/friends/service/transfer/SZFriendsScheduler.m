// The multi-route scheduler (SZFriendsScheduler.h), line for line the Rust core's transfer/scheduler.rs.

#import "service/transfer/SZFriendsSchedulerInternal.h"

const double SZFriendsBluetoothHelpsBelow = 4e6;

@implementation SZFriendsScheduleAction
+ (instancetype)kind:(SZFriendsScheduleKind)kind lane:(SZFriendsLaneID)lane transfer:(SZFriendsTransferKey)transfer
               block:(uint32_t)block route:(SZFriendsRouteMethod)route {
    SZFriendsScheduleAction *action = [[self alloc] init];
    action->_kind = kind;
    action->_lane = lane;
    action->_transfer = transfer;
    action->_block = block;
    action->_route = route;
    return action;
}
@end

@implementation SZFPlacement
@end

@implementation SZFTransfer
- (uint64_t)bytes:(uint32_t)block {
    uint64_t offset = 0;
    NSUInteger length = 0;
    SZFriendsGeometrySpan(geometry, block, &offset, &length);
    return length;
}
- (BOOL)isWanted:(uint32_t)block {
    return ((const uint8_t *)wanted.bytes)[block] != 0;
}
- (void)setWanted:(uint32_t)block to:(BOOL)value {
    ((uint8_t *)wanted.mutableBytes)[block] = value;
}
@end

@implementation SZFLane
// What it holds and has still to deliver: a pull's bytes already arrived toward its blocks are not counted.
- (uint64_t)outstanding {
    return inFlight - MIN(arriving, inFlight);
}
- (double)eta:(uint64_t)bytes {
    return (double)(self.outstanding + bytes) / rate + rtt;
}
// A block of `bytes` it held is no longer its to send.
- (void)dropBytes:(uint64_t)bytes {
    inFlight -= bytes;
    arriving = MIN(arriving, inFlight);
}
- (double)silentAfter {
    double floor = route == SZFriendsRouteMethodBluetooth ? SZFSilentAfterBluetooth : SZFSilentAfter;
    return MAX(floor, rtt * 3);
}
- (BOOL)working {
    return !silent && !closing && !unused;
}
// Silent by what it hears: both ends of a fast session ping every second while a file moves (ADR 0018 § 7), so a lane
// holding blocks that hears nothing for this long has lost its route, however long its measured round trip.
- (double)unheardAfter {
    return route == SZFriendsRouteMethodBluetooth ? SZFUnheardAfterBluetooth : SZFUnheardAfter;
}
// The route still reaches the peer: open, and something heard from it lately (both ends ping every second while a
// file moves). A lane that is only slow, or held up behind parts it no longer needs, reaches; one out of range or cut
// does not. While a direct lane reaches, the relay carries nothing (ADR 0020).
- (BOOL)reaches:(double)now {
    return !closing && !unused && now - heardAt < self.unheardAfter;
}
// The best of the samples of the last SZFSampleWindow seconds, the newest `value` included: the highest when `highest`,
// else the lowest. A sliding window's monotonic queue: a sample that a newer one equals or beats can never be the best
// again and goes at once, so each sample is added and removed once (a fast route samples hundreds of times a second).
static double SZFWindowBest(NSMutableData *samples, double value, double now, BOOL highest) {
    SZFSample *kept = samples.mutableBytes;
    NSUInteger count = samples.length / sizeof(SZFSample);
    while (count > 0 && (highest ? kept[count - 1].value <= value : kept[count - 1].value >= value)) count--;
    samples.length = count * sizeof(SZFSample);
    SZFSample sample = {now, value};
    [samples appendBytes:&sample length:sizeof sample];
    kept = samples.mutableBytes;
    count++;
    NSUInteger old = 0;
    while (old < count && now - kept[old].at > SZFSampleWindow) old++;
    if (old > 0) [samples replaceBytesInRange:NSMakeRange(0, old * sizeof(SZFSample)) withBytes:NULL length:0];
    return count > old ? ((const SZFSample *)samples.bytes)[0].value : value;
}
- (void)sampleRate:(double)value now:(double)now {
    rate = MAX(1e3, SZFWindowBest(rates, MIN(value, 1e11), now, YES));
    measured = YES;
}
- (void)sampleRTT:(double)value now:(double)now {
    rtt = SZFWindowBest(rtts, value, now, NO);
}
- (NSArray<NSNumber *> *)holdSeqs {
    return [holds.allKeys sortedArrayUsingSelector:@selector(compare:)];
}
@end

@implementation SZFriendsScheduler

- (instancetype)initWithPhone:(BOOL)phone directWiFi:(BOOL)directWiFi {
    if ((self = [super init])) {
        _phone = phone;
        _directWiFi = directWiFi;
        _lanes = [NSMutableDictionary dictionary];
        _transfers = [NSMutableArray array];
        _actions = [NSMutableArray array];
        _requested = [NSMutableDictionary dictionary];
        _groups = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)setDirectWiFi:(BOOL)directWiFi {
    _directWiFi = directWiFi;
    [self closeDirectWiFiUnlessAllowed];
}

- (void)allowDirectWiFi:(BOOL)allowed {
    _boostDirectWiFi = allowed;
    [self closeDirectWiFiUnlessAllowed];
}

- (void)closeDirectWiFiUnlessAllowed {
    if (_directWiFi || _boostDirectWiFi) return;
    for (NSNumber *laneID in [self laneIDs]) {
        SZFLane *lane = _lanes[laneID];
        if (lane->route != SZFriendsRouteMethodPeerToPeerWiFi || lane->index == 0 || lane->closing) continue;
        lane->closing = YES;
        [_actions addObject:[SZFriendsScheduleAction kind:SZFriendsScheduleCloseLane lane:laneID.unsignedLongLongValue
                                                transfer:0 block:0 route:SZFriendsRouteMethodNone]];
    }
}

- (NSArray<SZFriendsScheduleAction *> *)takeActions {
    NSArray *actions = [_actions copy];
    [_actions removeAllObjects];
    return actions;
}

- (void)act:(SZFriendsScheduleKind)kind lane:(SZFriendsLaneID)lane transfer:(SZFriendsTransferKey)key
      block:(uint32_t)block {
    [_actions addObject:[SZFriendsScheduleAction kind:kind lane:lane transfer:key block:block
                                                 route:SZFriendsRouteMethodNone]];
}

- (NSArray<NSNumber *> *)laneIDs {
    return [_lanes.allKeys sortedArrayUsingSelector:@selector(compare:)];
}

- (nullable SZFTransfer *)transfer:(SZFriendsTransferKey)key {
    for (SZFTransfer *transfer in _transfers) {
        if (transfer->key == key) return transfer;
    }
    return nil;
}

#pragma mark - Inputs

- (void)laneEvent:(SZFriendsLaneEvent *)event now:(double)now {
    if (event.up) {
        [self addLane:event.lane index:event.index route:event.route now:now];
    } else {
        [_groups removeObjectForKey:@(event.lane)];
        SZFLane *gone = _lanes[@(event.lane)];
        if (gone) {
            [_lanes removeObjectForKey:@(event.lane)];
            for (NSNumber *seq in gone.holdSeqs) {
                NSArray<NSNumber *> *hold = gone->holds[seq];
                SZFTransfer *transfer = [self transfer:hold[0].unsignedLongLongValue];
                if (transfer == nil) continue;
                NSMutableArray<SZFPlacement *> *placements = transfer->open[hold[1]];
                for (NSInteger i = (NSInteger)placements.count - 1; i >= 0; i--) {
                    if (placements[i]->lane == event.lane) [placements removeObjectAtIndex:i];
                }
                [self releaseIfUnplaced:transfer block:hold[1].unsignedIntValue];
            }
        }
    }
    [self fill:now];
}

// A lane that comes up already asked for the units `asked` of `key` (a pull's first ask of a holder, which brings its
// tree): it holds those first, in that order, as the oldest of its units (what the holder sends first), then takes
// others as any lane. The Sends for them are not to be acted on again.
- (void)laneUp:(SZFriendsLaneID)laneID
         index:(uint8_t)index
         route:(SZFriendsRouteMethod)route
      transfer:(SZFriendsTransferKey)key
         asked:(NSArray<NSNumber *> *)asked
           now:(double)now {
    [self addLane:laneID index:index route:route now:now];
    for (NSNumber *unit in asked) [self placeAsked:laneID transfer:key block:unit.unsignedIntValue now:now];
    [self fill:now];
}

- (BOOL)holds:(SZFriendsLaneID)laneID transfer:(SZFriendsTransferKey)key block:(uint32_t)block {
    SZFTransfer *transfer = [self transfer:key];
    for (SZFPlacement *p in transfer->open[@(block)]) {
        if (p->lane == laneID) return YES;
    }
    return NO;
}

- (BOOL)isWanted:(SZFriendsTransferKey)key block:(uint32_t)block {
    SZFTransfer *transfer = [self transfer:key];
    return transfer != nil && block < transfer->geometry.blocks && [transfer isWanted:block];
}

// `lane` (up or about to come up) takes units only in aligned groups of `units` (a pull's holder asked for whole
// blocks, each `units` slices): given one, it takes the group's others that no lane holds with it, and it is not given
// one of a group another lane holds part of (that lane's part would come twice).
- (void)setLane:(SZFriendsLaneID)laneID group:(uint32_t)units {
    if (units > 1) {
        _groups[@(laneID)] = @(units);
    } else {
        [_groups removeObjectForKey:@(laneID)];
    }
}

- (BOOL)placeAsked:(SZFriendsLaneID)laneID transfer:(SZFriendsTransferKey)key block:(uint32_t)block now:(double)now {
    SZFTransfer *transfer = [self transfer:key];
    if (transfer == nil) return NO;
    SZFLane *lane = _lanes[@(laneID)];
    BOOL working = lane != nil && [lane working];
    if (!working || block >= transfer->geometry.blocks || ![transfer isWanted:block] ||
        [self holds:laneID transfer:key block:block]) {
        return [self holds:laneID transfer:key block:block];
    }
    [self assign:transfer block:block lane:laneID now:now];
    return YES;
}

- (void)addLane:(SZFriendsLaneID)laneID index:(uint8_t)index route:(SZFriendsRouteMethod)route now:(double)now {
    SZFLane *lane = [[SZFLane alloc] init];
    lane->index = index;
    lane->route = route;
    SZFTypical(route, &lane->rate, &lane->rtt);
    lane->rates = [NSMutableData data];
    lane->rtts = [NSMutableData data];
    lane->deliveredAt = lane->progressAt = lane->heardAt = now;
    lane->holds = [NSMutableDictionary dictionary];
    lane->lowSince = lane->lossySince = lane->unofferedSince = -1;
    lane->arrivalSince = -1;
    // The first session is wherever the route racer put it; only a lane can be refused.
    lane->unused = route == SZFriendsRouteMethodPeerToPeerWiFi && !_directWiFi && !_boostDirectWiFi && index != 0;
    lane->closing = lane->unused;
    if (lane->unused) {
        [_actions addObject:[SZFriendsScheduleAction kind:SZFriendsScheduleCloseLane lane:laneID transfer:0 block:0
                                                    route:SZFriendsRouteMethodNone]];
    }
    _lanes[@(laneID)] = lane;
    [self healthLaneUp:laneID route:route now:now];
}

- (void)addTransfer:(SZFriendsTransferKey)key geometry:(SZFriendsBlockGeometry)geometry {
    if ([self transfer:key]) return;
    SZFTransfer *transfer = [[SZFTransfer alloc] init];
    transfer->key = key;
    transfer->geometry = geometry;
    transfer->wanted = [NSMutableData dataWithLength:geometry.blocks];
    transfer->unassigned = [NSMutableIndexSet indexSet];
    transfer->open = [NSMutableDictionary dictionary];
    [_transfers addObject:transfer];
}

- (BOOL)hasTransfer:(SZFriendsTransferKey)key {
    return [self transfer:key] != nil;
}

- (void)removeTransfer:(SZFriendsTransferKey)key {
    SZFTransfer *transfer = [self transfer:key];
    if (transfer == nil) return;
    [_transfers removeObject:transfer];
    for (NSNumber *block in [transfer->open.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        for (SZFPlacement *p in transfer->open[block]) {
            SZFLane *lane = _lanes[@(p->lane)];
            if (lane == nil) continue;
            [lane->holds removeObjectForKey:@(p->seq)];
            [lane dropBytes:p->bytes];
            [self act:SZFriendsScheduleCancel lane:p->lane transfer:key block:block.unsignedIntValue];
        }
    }
}

static BOOL SZFRangesFit(NSData *ranges, uint32_t blocks) {
    const uint32_t *pairs = ranges.bytes;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) {
        if ((uint64_t)pairs[2 * i] + pairs[2 * i + 1] > blocks) return NO;
    }
    return YES;
}

- (BOOL)want:(SZFriendsTransferKey)key ranges:(NSData *)ranges now:(double)now {
    SZFTransfer *transfer = [self transfer:key];
    if (transfer == nil || !SZFRangesFit(ranges, transfer->geometry.blocks)) return NO;
    const uint32_t *pairs = ranges.bytes;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) {
        for (uint32_t block = pairs[2 * i]; block < pairs[2 * i] + pairs[2 * i + 1]; block++) {
            if (![transfer isWanted:block]) {
                [transfer setWanted:block to:YES];
                transfer->wantedCount++;
            }
            // A block already open is wanted again because it failed its check: its copies are cancelled.
            NSMutableArray<SZFPlacement *> *placements = transfer->open[@(block)];
            if (placements) transfer->open[@(block)] = [NSMutableArray array];
            [transfer->unassigned addIndex:block];
            for (SZFPlacement *p in placements) {
                SZFLane *lane = _lanes[@(p->lane)];
                if (lane == nil) continue;
                [lane->holds removeObjectForKey:@(p->seq)];
                [lane dropBytes:p->bytes];
                [self act:SZFriendsScheduleCancel lane:p->lane transfer:key block:block];
            }
        }
    }
    [self fill:now];
    return YES;
}

- (BOOL)have:(SZFriendsTransferKey)key ranges:(NSData *)ranges now:(double)now {
    SZFTransfer *transfer = [self transfer:key];
    if (transfer == nil || !SZFRangesFit(ranges, transfer->geometry.blocks)) return NO;
    const uint32_t *pairs = ranges.bytes;
    for (NSUInteger i = 0; i < ranges.length / 8; i++) {
        for (uint32_t block = pairs[2 * i]; block < pairs[2 * i] + pairs[2 * i + 1]; block++) {
            if (![transfer isWanted:block]) continue;
            [transfer setWanted:block to:NO];
            transfer->wantedCount--;
            [transfer->unassigned removeIndex:block];
            NSMutableArray<SZFPlacement *> *placements = transfer->open[@(block)];
            if (placements == nil) continue;
            [transfer->open removeObjectForKey:@(block)];
            transfer->openBytes -= [transfer bytes:block];
            // The copy that finished: the one whose last part was written first, else the first assigned.
            SZFPlacement *winner = nil;
            for (SZFPlacement *p in placements) {
                if (winner == nil) {
                    winner = p;
                    continue;
                }
                BOOL better = (p->hasSent && !winner->hasSent) ||
                              (p->hasSent == winner->hasSent &&
                               ((p->hasSent && p->sentAt < winner->sentAt) ||
                                ((!p->hasSent || p->sentAt == winner->sentAt) && p->seq < winner->seq)));
                if (better) winner = p;
            }
            for (SZFPlacement *p in placements) {
                SZFLane *lane = _lanes[@(p->lane)];
                if (lane == nil) continue;
                [lane->holds removeObjectForKey:@(p->seq)];
                // Its bytes all arrived (a pull's): no longer toward what it holds.
                if (p == winner) lane->arriving -= MIN(lane->arriving, p->bytes);
                [lane dropBytes:p->bytes];
                if (p != winner) {
                    [self act:SZFriendsScheduleCancel lane:p->lane transfer:key block:block];
                    continue;
                }
                lane->delivered += p->bytes;
                [self noteAcked:p->lane bytes:p->bytes now:now];
                double elapsed = MAX(now - p->deliveredAt, 0.0001);
                [lane sampleRate:(double)(lane->delivered - p->delivered) / elapsed now:now];
                if (p->hasSent) [lane sampleRTT:MAX(now - p->sentAt, 0) now:now];
                lane->deliveredAt = now;
                lane->progressAt = now;
                if (lane->silent) [self recover:p->lane];
            }
        }
    }
    [self watchHealthSoon:now];
    [self fill:now];
    return YES;
}

- (void)written:(SZFriendsLaneID)laneID now:(double)now {
    SZFLane *lane = _lanes[@(laneID)];
    if (lane == nil || lane->inFlight == 0) return;
    lane->progressAt = now;
    if (lane->silent) {
        [self recover:laneID];
        [self fill:now];
    }
}

// A receiver's write completion (a pull, ADR 0018 § 9.6): `bytes` of PARTs from `lane` reached the copy. The lane is
// moving (its progress time is now, and a silent lane recovers), they count toward the blocks it holds, and its rate is
// sampled from what arrives: every SZFArrivalSample or more, the bytes since the run of arrivals started over its time,
// into the same 10 s best-of window the HAVEs feed. A run starts when the lane is given a block from idle, or at the
// first arrival otherwise (whose bytes it does not count). So a source sending 20 KB/s measures so within about a
// second, not only when a whole block completed, and one whose blocks take many seconds each (Bluetooth beside a slow
// network) is not silent while its parts keep coming. Over the run, not per second: the best of one-second samples of a
// paced radio read 95 KB/s where it moved 80, and a slow network lane was then refused a block it would have finished
// in time. Bytes of a block that completed elsewhere meanwhile (`held` NO) count for the rate and the progress, not
// toward what it holds.
- (void)arrived:(SZFriendsLaneID)laneID bytes:(uint64_t)bytes held:(BOOL)held now:(double)now {
    SZFLane *lane = _lanes[@(laneID)];
    if (lane == nil) return;
    lane->progressAt = now;
    if (held) lane->arriving = MIN(lane->arriving + bytes, lane->inFlight);
    if (lane->arrivalSince < 0) {
        lane->arrivalSince = lane->arrivalSampled = now;
        lane->arrivalSum = 0;
    } else {
        lane->arrivalSum += bytes;
        if (now - lane->arrivalSampled >= SZFArrivalSample) {
            double elapsed = MAX(now - lane->arrivalSince, 0.0001);
            [lane sampleRate:(double)lane->arrivalSum / elapsed now:now];
            lane->arrivalSampled = now;
        }
    }
    if (lane->silent) {
        [self recover:laneID];
        [self fill:now];
    }
}

// A pull's bytes from `lane`'s peer reached this side, before any part they carry is whole: the lane is heard and
// moving (a silent one recovers). Over a 25 KB/s route a 48 KiB part takes two seconds whole, longer than a lane may go
// without progress; its bytes arrive all the while. YES when it was silent.
- (BOOL)moving:(SZFriendsLaneID)laneID now:(double)now {
    SZFLane *lane = _lanes[@(laneID)];
    if (lane == nil) return NO;
    lane->heardAt = now;
    lane->unheardNoted = NO;
    lane->progressAt = now;
    if (!lane->silent) return NO;
    [self recover:laneID];
    [self fill:now];
    return YES;
}

- (void)sent:(SZFriendsLaneID)laneID transfer:(SZFriendsTransferKey)key block:(uint32_t)block now:(double)now {
    [self sent:laneID transfer:key block:block at:now now:now];
}

- (void)sent:(SZFriendsLaneID)laneID
    transfer:(SZFriendsTransferKey)key
       block:(uint32_t)block
          at:(double)sentAt
         now:(double)now {
    SZFTransfer *transfer = [self transfer:key];
    if (transfer == nil) return;
    for (SZFPlacement *p in transfer->open[@(block)]) {
        if (p->lane != laneID) continue;
        if (!p->hasSent) {
            p->hasSent = YES;
            p->sentAt = sentAt;
        }
        break;
    }
    [self written:laneID now:now];
}

- (void)heard:(SZFriendsLaneID)laneID now:(double)now {
    SZFLane *lane = _lanes[@(laneID)];
    if (lane) {
        lane->heardAt = now;
        lane->unheardNoted = NO;
    }
}

- (void)cpuBound:(SZFriendsLaneID)laneID now:(double)now {
    SZFLane *lane = _lanes[@(laneID)];
    if (lane == nil) return;
    [self noteCPUBound:laneID now:now];
    NSUInteger onRoute = 0;
    for (SZFLane *other in _lanes.allValues) onRoute += other->route == lane->route;
    if (SZFriendsOneLaneOnly(lane->route) || onRoute >= SZFriendsLanesPerRoute ||
        [self unassignedBytes] < (8ull << 20)) {
        return;
    }
    [self request:lane->route now:now];
}

- (void)tick:(double)now {
    // A timer set for progressAt + silentAfter fires at exactly that sum, which minus progressAt may round below
    // silentAfter: compared with a nanosecond's slack, as the Rust core's integer durations compare exactly.
    now += 1e-9;
    for (NSNumber *laneID in self.laneIDs) {
        SZFLane *lane = _lanes[laneID];
        BOOL unheard = now - lane->heardAt >= lane.unheardAfter;
        if (unheard) lane->unheardNoted = YES;
        if (!lane->silent && lane->inFlight > 0 && (now - lane->progressAt >= lane.silentAfter || unheard)) {
            [self goSilent:laneID.unsignedLongLongValue];
        }
        if (lane->silent && !lane->closing && lane->index != 0 && now - lane->heardAt >= SZFCloseSilentAfter) {
            lane->closing = YES;
            [_actions addObject:[SZFriendsScheduleAction kind:SZFriendsScheduleCloseLane
                                                         lane:laneID.unsignedLongLongValue transfer:0 block:0
                                                        route:SZFriendsRouteMethodNone]];
        }
    }
    [self watchHealth:now];
    [self fill:now];
}

// Beside a relay lane, also when each direct lane would stop reaching the peer unheard: the relay may carry from then
// on (ADR 0020).
- (double)nextTimer {
    double next = -1;
    BOOL relay = NO;
    for (SZFLane *lane in _lanes.allValues) relay |= lane->route == SZFriendsRouteMethodRelay;
    for (SZFLane *lane in _lanes.allValues) {
        double at = -1;
        if (!lane->silent && lane->inFlight > 0) {
            at = MIN(lane->progressAt + lane.silentAfter, lane->heardAt + lane.unheardAfter);
        }
        else if (lane->silent && !lane->closing && lane->index != 0) at = lane->heardAt + SZFCloseSilentAfter;
        if (at >= 0 && (next < 0 || at < next)) next = at;
        if (relay && lane->route != SZFriendsRouteMethodRelay && !lane->closing && !lane->unused && !lane->unheardNoted) {
            double unheard = lane->heardAt + lane.unheardAfter;
            if (next < 0 || unheard < next) next = unheard;
        }
    }
    return next;
}

#pragma mark - Queries

- (BOOL)isDone:(SZFriendsTransferKey)key {
    SZFTransfer *transfer = [self transfer:key];
    return transfer != nil && transfer->wantedCount == 0;
}

- (NSUInteger)openBlocks:(SZFriendsTransferKey)key bytes:(uint64_t *)bytes {
    SZFTransfer *transfer = [self transfer:key];
    if (bytes) *bytes = transfer ? transfer->openBytes : 0;
    return transfer ? transfer->open.count : 0;
}

- (double)rateOfRoute:(SZFriendsRouteMethod)route {
    double sum = 0;
    for (SZFLane *lane in _lanes.allValues) {
        if (lane->route == route && lane->measured && [lane working]) sum += lane->rate;
    }
    return sum;
}

- (uint64_t)inFlightOfLane:(SZFriendsLaneID)laneID {
    SZFLane *lane = _lanes[@(laneID)];
    return lane ? lane->inFlight : 0;
}

- (BOOL)describeLane:(SZFriendsLaneID)laneID
                rate:(double *)rate
                 rtt:(double *)rtt
            measured:(BOOL *)measured
            inFlight:(uint64_t *)inFlight
              silent:(BOOL *)silent
             reaches:(BOOL *)reaches
                 now:(double)now {
    SZFLane *lane = _lanes[@(laneID)];
    if (lane == nil) return NO;
    *rate = lane->rate;
    *rtt = lane->rtt;
    *measured = lane->measured;
    *inFlight = lane->inFlight;
    *silent = lane->silent;
    *reaches = [lane reaches:now];
    return YES;
}

- (uint64_t)capOfLane:(SZFriendsLaneID)laneID blockBytes:(uint64_t)blockBytes {
    SZFLane *lane = _lanes[@(laneID)];
    return lane ? [self cap:lane blockBytes:blockBytes] : 0;
}

- (BOOL)hasLane:(SZFriendsLaneID)lane {
    return _lanes[@(lane)] != nil;
}

@end
