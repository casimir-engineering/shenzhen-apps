// The route planner on the Mac (ADR 0027 § 2; the Rust helper's service/routes.rs). One pair record per person or own
// device with a session, a sighting or an online attempt, named as the racer names them (a conversation, or "dev-" and
// one of our devices' keys), evaluated by the pure SZFriendsPlanRoutes every 0.5 s while work moves between the two,
// every second while their conversation is open, every 10 s otherwise, and at once on any input event; one timer on
// the service's queue, armed for the pair due first.
//
// STATUS (ADR 0027 § 1) goes on each first session: when it is adopted, when any fact changes (coalesced over 250 ms),
// and with fresh measurements at most once a second while work moves; the peer's newest by seq is kept on the link.
//
// Acting on a plan: a route to try has its backoffs end (the person's or device's, the racer's per endpoint) and is
// dialed on the next pass, Bluetooth scanning afresh; the Internet's direct path starts now in the online attempt
// (SZFriendsOnlineDriver -tryDirectNowForFriend:). A try counts as failed when its route did not come live within its
// window. The LAN's discovery browses again; a Bluetooth lane is dialed beside a slow route; the next direct Internet
// connection goes around our VPN again once its inputs changed. When the plan says the relay (rule 5), the online
// attempt opens it now (SZFriendsOnlineDriver -openRelayNowForFriend:), as its spent budget would (ADR 0020).

#import "service/helper/nearby/SZFriendsNearbyCopies.h"
#import "service/helper/nearby/SZFriendsNearbyInternal.h"
#import "service/helper/nearby/SZFriendsNearbyParts.h"
#import "service/helper/nearby/SZFriendsLocalStatus.h"
#import "service/online/SZFriendsOnlineTransport.h"
#import "service/session/SZFriendsStatus.h"
#import "service/transfer/SZFriendsRoutePlanner.h"

#include <arpa/inet.h>

NS_ASSUME_NONNULL_BEGIN

static const double kStatusCoalesceMs = 250;
static const double kMeasuredEveryMs = 1000;
static const double kLocalRereadMs = 1000;   // the VPN's around state is read again at most this often
static const double kRefreshEveryMs = 2000;  // a discovery asked to look again
static const double kRateWindowMs = 3000, kRateTrustMs = 2000;
static const double kUnknownMbit = 1000;     // too early to say: no lane for a slow route yet
static const double kInternetStartMs = 3000; // a direct try that never started counts as failed after this
static const double kInternetMaxMs = 60000;
static const double kRelayAskEveryMs = 5000; // the relay asked for again while the plan still wants it

static double RoutesNowMs(void) {
    return NSProcessInfo.processInfo.systemUptime * 1000;
}

// How long a nearby try waits for its route to come live: a dial, a handshake, and for Bluetooth the wait for an
// Android phone's own dial (8 s) before ours.
static double TryWindowMs(SZFriendsRouteMethod route) {
    switch (route) {
    case SZFriendsRouteMethodLAN: return 6000;
    case SZFriendsRouteMethodPeerToPeerWiFi: return 10000;
    case SZFriendsRouteMethodBluetooth: return 16000;
    default: return 0;
    }
}

static NSData *_Nullable KeyFromHex(NSString *hex) {
    if (hex.length != 64) return nil;
    NSMutableData *key = [NSMutableData dataWithLength:32];
    uint8_t *bytes = key.mutableBytes;
    for (NSUInteger i = 0; i < 32; i++) {
        unsigned value = 0;
        if (sscanf([hex substringWithRange:NSMakeRange(i * 2, 2)].UTF8String, "%2x", &value) != 1) return nil;
        bytes[i] = (uint8_t)value;
    }
    return key;
}

@interface SZFRoutePair : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) BOOL ownDevice;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, SZFriendsRouteTry *> *tries;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *tryStartedMs;
@property(nonatomic) BOOL internetSeenRunning;
@property(nonatomic) double dueMs;
@property(nonatomic) uint32_t sightings;
@property(nonatomic) BOOL laneTried;
@property(nonatomic) double laneEndedMs, laneDialingUntilMs;
@property(nonatomic) uint64_t rateLink;
@property(nonatomic, strong) NSMutableArray<NSArray<NSNumber *> *> *rateSamples; // [ms, bytes]
@property(nonatomic) double refreshedMs;
@property(nonatomic) double relayAskedMs; // when the plan last asked for the relay; 0 while it does not want it
@property(nonatomic, strong, nullable) SZFriendsRoutePlan *plan;
@property(nonatomic, copy, nullable) NSString *logged;
@end
@implementation SZFRoutePair
@end

@interface SZFRoutesState : NSObject
@property(nonatomic, strong, nullable) SZFriendsLocalStatus *local;
@property(nonatomic, strong) NSMutableDictionary<NSString *, SZFRoutePair *> *pairs;
@property(nonatomic, strong, nullable) dispatch_source_t timer;
@property(nonatomic) double timerDueMs;
@property(nonatomic) uint32_t seq;
@property(nonatomic) BOOL sendScheduled;
@property(nonatomic) BOOL acting; // a plan is being acted on: what that does at once is not a new event
@property(nonatomic) double localReadMs, bluetoothRefreshedMs;
// By session trace id: the STATUS last sent there, and where its measurements start ([ms, out, in] per link).
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, SZFriendsStatus *> *sent;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *measureBase;
@end
@implementation SZFRoutesState
@end

@implementation SZFriendsNearbyService (Routes)

- (nullable SZFRoutesState *)routesState {
    return [self.routesStore isKindOfClass:[SZFRoutesState class]] ? self.routesStore : nil;
}

- (void)startRoutes {
    if (self.routesStore != nil || self.shutDown) return;
    SZFRoutesState *state = [SZFRoutesState new];
    state.pairs = [NSMutableDictionary dictionary];
    state.sent = [NSMutableDictionary dictionary];
    state.measureBase = [NSMutableDictionary dictionary];
    state.timerDueMs = INFINITY;
    self.routesStore = state;
    __weak SZFriendsNearbyService *weakSelf = self;
    state.local = [[SZFriendsLocalStatus alloc] initWithQueue:self.queue onChange:^{ [weakSelf routesLocalChanged]; }];
    state.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.queue);
    dispatch_source_set_event_handler(state.timer, ^{ [weakSelf routesPass]; });
    dispatch_source_set_timer(state.timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    dispatch_resume(state.timer);
    [self routesArmAt:RoutesNowMs()];
    SZFriendsHelperLog(@"route planner: started");
}

- (void)stopRoutes {
    SZFRoutesState *state = [self routesState];
    if (state == nil) return;
    [state.local stop];
    if (state.timer) dispatch_source_cancel(state.timer);
    state.timer = nil;
    self.routesStore = [NSNull null]; // never again in this helper
}

- (void)routesArmAt:(double)dueMs {
    SZFRoutesState *state = [self routesState];
    if (state.timer == nil || dueMs >= state.timerDueMs) return;
    state.timerDueMs = dueMs;
    double delay = MAX(0, dueMs - RoutesNowMs());
    dispatch_source_set_timer(state.timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_MSEC)),
                              DISPATCH_TIME_FOREVER, 10 * NSEC_PER_MSEC);
}

#pragma mark - Events

- (void)routesEvaluateSoon:(nullable NSString *)name {
    SZFRoutesState *state = [self routesState];
    if (state == nil) return;
    double now = RoutesNowMs();
    if (name == nil) {
        for (SZFRoutePair *pair in state.pairs.allValues) pair.dueMs = now;
    } else {
        state.pairs[name].dueMs = now; // a new name becomes a pair on the pass
    }
    [self routesArmAt:now];
}

// Their inputs changed: every route of theirs may be tried again at once (rule 3).
- (void)routesInputsChangedOfPair:(nullable SZFRoutePair *)pair {
    for (SZFriendsRouteTry *state in pair.tries.allValues) state.changed = YES;
}

- (void)routesLocalChanged {
    SZFRoutesState *state = [self routesState];
    if (state == nil) return;
    if (state.local.summary.length > 0) {
        [self traceKey:@"routes|local" line:[@"local status: " stringByAppendingString:state.local.summary]];
    }
    for (SZFRoutePair *pair in state.pairs.allValues) [self routesInputsChangedOfPair:pair];
    [self routesScheduleStatus];
    [self routesEvaluateSoon:nil];
}

- (nullable NSString *)routesNameOfLink:(SZFriendsPeerLink *)link {
    if (link.ownDevice || link.purpose == SZFriendsLinkPurposeOwnDevice) {
        NSData *key = link.channel.remoteIdentityKey;
        return key.length == 32 ? [@"dev-" stringByAppendingString:SZFriendsLinkHex(key)] : nil;
    }
    return link.conversationID;
}

- (void)routesSessionAdopted:(SZFriendsPeerLink *)link {
    SZFRoutesState *state = [self routesState];
    NSString *name = [self routesNameOfLink:link];
    if (state == nil || name == nil || link.closed) return;
    if (!link.ownDevice && ![self linkIsWithFriend:link]) return; // a request's session: no STATUS to strangers
    SZFRoutePair *pair = state.pairs[name];
    [self routesNoteRoute:link.raceRoute cameLiveForPair:pair];
    [self routesSendStatusOnLink:link measured:NO];
    [self routesEvaluateSoon:name];
}

- (void)routesLinkEnded:(SZFriendsPeerLink *)link {
    SZFRoutesState *state = [self routesState];
    if (state == nil) return;
    [state.sent removeObjectForKey:@(link.traceID)];
    [state.measureBase removeObjectForKey:@(link.traceID)];
    if (link.lane || link.laneHead != nil) {
        [self routesLaneChangedOfHead:link.laneHead];
        return;
    }
    NSString *name = [self routesNameOfLink:link];
    if (name == nil) return;
    SZFRoutePair *pair = state.pairs[name];
    // A dial of a route the plan is trying that ended before going live: that try failed now, not at its window's end.
    SZFriendsRouteTry *tried = pair.tries[@(link.raceRoute)];
    if (link.channel.isInitiator && !link.live && tried.trying) [self routesEndTry:tried ofPair:pair route:link.raceRoute worked:NO];
    [self routesEvaluateSoon:name];
}

- (void)routesLaneChangedOfHead:(nullable SZFriendsPeerLink *)head {
    SZFRoutesState *state = [self routesState];
    NSString *name = head ? [self routesNameOfLink:head] : nil;
    SZFRoutePair *pair = name ? state.pairs[name] : nil;
    if (pair == nil || state.acting) return; // a lane our plan could not dial: its gap applies (-routesAct:)
    if (pair.laneDialingUntilMs > 0) {
        pair.laneDialingUntilMs = 0;
        pair.laneEndedMs = RoutesNowMs();
    }
    [self routesEvaluateSoon:name];
}

- (void)link:(SZFriendsPeerLink *)link receivedStatus:(NSData *)data {
    if (link.closed || link.lane) return; // STATUS goes on first sessions only
    SZFriendsStatus *status = [SZFriendsStatus statusWithData:data];
    if (status == nil) {
        [self traceKey:[NSString stringWithFormat:@"routes|bad|%llu", (unsigned long long)link.traceID]
                  line:[NSString stringWithFormat:@"session #%llu: a malformed STATUS, ignored", (unsigned long long)link.traceID]];
        return;
    }
    if (link.peerStatus != nil && status.seq <= link.peerStatus.seq) return; // the newest by seq
    BOOL changed = ![status sameRouteFactsAs:link.peerStatus];
    link.peerStatus = status;
    NSString *name = [self routesNameOfLink:link];
    if (!changed || name == nil) return;
    [self routesInputsChangedOfPair:[self routesState].pairs[name]];
    [self routesEvaluateSoon:name];
}

- (nullable id)routesPlanForName:(NSString *)name {
    return [self routesState].pairs[name].plan;
}

#pragma mark - STATUS

// Our STATUS for the session `link` (nil: without the network hashes, which need its handshake hash).
- (SZFriendsStatus *)routesStatusForLink:(nullable SZFriendsPeerLink *)link {
    SZFriendsLocalStatus *local = [self routesState].local;
    SZFriendsStatus *status = [SZFriendsStatus new];
    SZFriendsStatusFlags flags = local.flags;
    if ([self stateOfMethod:SZFriendsDiscoveryMethodBluetooth] == SZFriendsAdapterStateWorking) {
        flags |= SZFriendsStatusBluetoothOn | SZFriendsStatusBluetoothAdvertising | SZFriendsStatusBluetoothScan;
    }
    SZFriendsOnlineDriver *driver = self.onlineDriver;
    if (driver.available) flags |= SZFriendsStatusInternet; // the Friends host is checked in
    if ([self p2pAllowedHere]) flags |= SZFriendsStatusDirectWiFi;
    status.flags = flags;
    NSData *h = link.channel.handshakeHash;
    if (h.length > 0) {
        if (local.ssid) status.wifi = SZFriendsStatusKeyedHash(h, "szf-net-wifi", local.ssid);
        if (local.lanInput) status.lan = SZFriendsStatusKeyedHash(h, "szf-net-lan", local.lanInput);
        if (local.lan6Input) status.lan6 = SZFriendsStatusKeyedHash(h, "szf-net-lan6", local.lan6Input);
    }
    status.vpnKind = local.vpnKind;
    status.vpnFlags = local.vpnFlags;
    status.vpnInterfaces = local.vpnInterfaces;
    status.battery = local.battery;
    if (driver != nil && driver.natClass != SZFriendsNATClassUnknown) {
        status.hasNAT = YES;
        status.natClass = (uint8_t)driver.natClass;
        status.natStep = driver.natStep;
    }
    struct in_addr address;
    if (driver.publicIPv4 != nil && inet_pton(AF_INET, driver.publicIPv4.UTF8String, &address) == 1) {
        status.public4 = [NSData dataWithBytes:&address length:4];
    }
    return status;
}

// The session's and its lanes' bytes per second each way since the last measured STATUS, by route, with the round
// trip the scheduler measured.
- (NSArray<NSValue *> *)routesMeasuredOnLink:(SZFriendsPeerLink *)head nowMs:(double)now {
    SZFRoutesState *state = [self routesState];
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *byRoute = [NSMutableDictionary dictionary];
    NSMutableArray<SZFriendsPeerLink *> *members = [NSMutableArray arrayWithObject:head];
    for (SZFriendsPeerLink *lane in head.lanes.allObjects) {
        if (lane.live && !lane.closed) [members addObject:lane];
    }
    for (SZFriendsPeerLink *member in members) {
        NSArray<NSNumber *> *base = state.measureBase[@(member.traceID)];
        state.measureBase[@(member.traceID)] = @[ @(now), @(member.meteredOut), @(member.meteredIn) ];
        double span = base ? now - base[0].doubleValue : 0;
        if (span <= 0) continue;
        double out = (member.meteredOut - base[1].unsignedLongLongValue) * 1000.0 / span;
        double in = (member.meteredIn - base[2].unsignedLongLongValue) * 1000.0 / span;
        NSArray<NSNumber *> *sum = byRoute[@(member.raceRoute)];
        byRoute[@(member.raceRoute)] = @[ @(out + sum[0].doubleValue), @(in + sum[1].doubleValue) ];
    }
    // Each route's round trip as the group's scheduler measured it (the shortest of its measured lanes; 0: none yet).
    NSMutableDictionary<NSNumber *, NSNumber *> *rttMs = [NSMutableDictionary dictionary];
    for (NSDictionary<NSString *, NSNumber *> *lane in [head.blocks laneSnapshot]) {
        if (lane[@"rtt"] == nil || !lane[@"measured"].boolValue) continue;
        double ms = MAX(1, MIN(round(lane[@"rtt"].doubleValue * 1000), UINT16_MAX));
        NSNumber *route = lane[@"route"], *best = rttMs[route];
        if (best == nil || ms < best.doubleValue) rttMs[route] = @(ms);
    }
    NSMutableArray<NSValue *> *measured = [NSMutableArray array];
    for (NSNumber *route in byRoute) {
        SZFriendsStatusMeasure m = {(uint8_t)route.integerValue, (uint32_t)MIN(byRoute[route][0].doubleValue, UINT32_MAX),
                                    (uint32_t)MIN(byRoute[route][1].doubleValue, UINT32_MAX),
                                    (uint16_t)rttMs[route].unsignedIntValue};
        [measured addObject:[NSValue valueWithBytes:&m objCType:@encode(SZFriendsStatusMeasure)]];
    }
    return measured;
}

- (void)routesSendStatusOnLink:(SZFriendsPeerLink *)link measured:(BOOL)measured {
    SZFRoutesState *state = [self routesState];
    if (state == nil || link.closed || !link.live || link.lane) return;
    double now = RoutesNowMs();
    SZFriendsStatus *status = [self routesStatusForLink:link];
    if (measured) status.measured = [self routesMeasuredOnLink:link nowMs:now];
    status.seq = ++state.seq;
    NSData *wire = [status encodedForOwnDevice:link.ownDevice];
    if (wire == nil || ![link.channel sendStatus:wire]) return;
    state.sent[@(link.traceID)] = status;
    link.statusSentMs = now;
}

// Each first session: a friend's carrying their conversation, and the one carrying the sync with each of our devices.
- (NSArray<SZFriendsPeerLink *> *)routesFirstSessions {
    NSMutableArray<SZFriendsPeerLink *> *links = [NSMutableArray array];
    for (SZFriendsPeerLink *link in self.activeLinks.allValues) {
        if (link.live && !link.closed && !link.lane && [self linkIsWithFriend:link]) [links addObject:link];
    }
    for (SZFriendsPeerLink *link in self.syncLinkTable.allValues) {
        if (link.live && !link.closed && !link.superseded) [links addObject:link];
    }
    return links;
}

// A fact changed: within 250 ms, every first session whose last STATUS says otherwise gets a new one.
- (void)routesScheduleStatus {
    SZFRoutesState *state = [self routesState];
    if (state == nil || state.sendScheduled) return;
    state.sendScheduled = YES;
    __weak SZFriendsNearbyService *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStatusCoalesceMs * NSEC_PER_MSEC)), self.queue, ^{
        SZFriendsNearbyService *strongSelf = weakSelf;
        SZFRoutesState *current = [strongSelf routesState];
        if (current == nil) return;
        current.sendScheduled = NO;
        for (SZFriendsPeerLink *link in [strongSelf routesFirstSessions]) {
            SZFriendsStatus *now = [strongSelf routesStatusForLink:link];
            if (![now sameRouteFactsAs:current.sent[@(link.traceID)]]) [strongSelf routesSendStatusOnLink:link measured:NO];
        }
    });
}

#pragma mark - The pass

- (NSSet<NSString *> *)routesPairNames {
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (SZFriendsPeerLink *link in [self routesFirstSessions]) {
        NSString *name = [self routesNameOfLink:link];
        if (name) [names addObject:name];
    }
    for (SZFriendsCandidate *candidate in self.coordinator.merger.candidates) {
        if (candidate.isPublic || candidate.conversationID == nil) continue;
        NSString *name = SZFriendsNearbyFriendDeviceConversation(candidate.conversationID, NULL) ?: candidate.conversationID;
        [names addObject:name];
    }
    SZFriendsStore *store = self.services.store;
    NSSet<NSString *> *focused = self.services.notifier.focusedConversations ? self.services.notifier.focusedConversations() : nil;
    for (NSString *conversationID in focused) {
        if ([store personWithConversationID:conversationID].relation == SZFriendsRelationFriend) [names addObject:conversationID];
    }
    return names;
}

// Fresh sightings of `name` nearby, one bit per route.
- (uint32_t)routesSightingsOf:(NSString *)name {
    uint32_t bits = 0;
    for (SZFriendsCandidate *candidate in self.coordinator.merger.candidates) {
        if (candidate.isPublic || candidate.conversationID == nil) continue;
        NSString *of = SZFriendsNearbyFriendDeviceConversation(candidate.conversationID, NULL) ?: candidate.conversationID;
        if (![of isEqualToString:name]) continue;
        for (SZFriendsSighting *sighting in candidate.sightings) {
            if (sighting.isPublic) continue;
            for (NSNumber *route in sighting.routes) bits |= 1u << route.unsignedIntValue;
        }
    }
    return bits;
}

- (void)routesPass {
    SZFRoutesState *state = [self routesState];
    if (state == nil || self.shutDown) return;
    state.timerDueMs = INFINITY;
    double now = RoutesNowMs();
    if (![self ready] || self.resetting) {
        [self routesArmAt:now + 10000]; // no profile yet: looked at again later, and at once on any event
        return;
    }
    if (now - state.localReadMs >= kLocalRereadMs) {
        state.localReadMs = now;
        [state.local refresh]; // a VPN's around state follows the transport's tunnel memory
    }
    NSSet<NSString *> *names = [self routesPairNames];
    for (NSString *name in names) {
        if (state.pairs[name] != nil) continue;
        SZFRoutePair *pair = [SZFRoutePair new];
        pair.name = name;
        pair.ownDevice = [name hasPrefix:@"dev-"];
        pair.tries = [NSMutableDictionary dictionary];
        pair.tryStartedMs = [NSMutableDictionary dictionary];
        pair.rateSamples = [NSMutableArray array];
        pair.dueMs = now;
        state.pairs[name] = pair;
    }
    for (SZFRoutePair *pair in state.pairs.allValues) {
        BOOL trying = NO;
        for (SZFriendsRouteTry *tried in pair.tries.allValues) trying |= tried.trying;
        if (![names containsObject:pair.name] && !trying) [state.pairs removeObjectForKey:pair.name];
    }
    double next = now + 10000; // someone may become a pair without an event (a request accepted on its session)
    for (SZFRoutePair *pair in state.pairs.allValues) {
        if (pair.dueMs <= now) [self routesEvaluatePair:pair nowMs:now];
        next = MIN(next, pair.dueMs);
    }
    [self routesArmAt:next];
}

#pragma mark - One pair

- (void)routesNoteRoute:(SZFriendsRouteMethod)route cameLiveForPair:(nullable SZFRoutePair *)pair {
    SZFriendsRouteTry *tried = pair.tries[@(route)];
    if (tried != nil) [self routesEndTry:tried ofPair:pair route:route worked:YES];
}

- (void)routesEndTry:(SZFriendsRouteTry *)tried ofPair:(SZFRoutePair *)pair route:(SZFriendsRouteMethod)route worked:(BOOL)worked {
    tried.trying = NO;
    tried.ended = YES;
    tried.endedMs = RoutesNowMs();
    tried.failures = worked ? 0 : tried.failures + 1;
    [pair.tryStartedMs removeObjectForKey:@(route)];
}

// Tries end: their route came live, a dial failed, the window passed, or the online attempt's direct try is over.
- (void)routesSettleTriesOfPair:(SZFRoutePair *)pair live:(SZFriendsRouteMethod)live lanes:(NSArray<NSNumber *> *)lanes
                      onlineKey:(nullable NSData *)onlineKey nowMs:(double)now {
    [pair.tries enumerateKeysAndObjectsUsingBlock:^(NSNumber *key, SZFriendsRouteTry *tried, BOOL *__unused stop) {
        SZFriendsRouteMethod route = key.integerValue;
        if (route == live && (tried.trying || tried.failures > 0)) {
            [self routesEndTry:tried ofPair:pair route:route worked:YES];
            return;
        }
        if (!tried.trying) return;
        double started = pair.tryStartedMs[key].doubleValue;
        if (route == SZFriendsRouteMethodInternet) {
            BOOL running = onlineKey != nil && [self.onlineDriver directTryRunningForFriend:onlineKey];
            if (running) pair.internetSeenRunning = YES;
            BOOL over = running ? now - started >= kInternetMaxMs
                                : pair.internetSeenRunning || now - started >= kInternetStartMs;
            if (over) [self routesEndTry:tried ofPair:pair route:route worked:NO];
            return;
        }
        if ([lanes containsObject:key]) {
            [self routesEndTry:tried ofPair:pair route:route worked:YES];
        } else if (now - started >= TryWindowMs(route)) {
            [self routesEndTry:tried ofPair:pair route:route worked:NO];
        }
    }];
    SZFriendsRouteTry *internet = pair.tries[@(SZFriendsRouteMethodInternet)];
    internet.aroundFailures = SZFriendsOnlineAroundFailuresHere();
}

- (SZFriendsPlanWork)routesWorkOfPair:(SZFRoutePair *)pair head:(nullable SZFriendsPeerLink *)head
                               person:(nullable SZFriendsPersonRecord *)person {
    BOOL moving = head != nil && (head.senders.count > 0 || head.receivers.count > 0 || head.blocks.carriesTransfers ||
                                  head.blocks.awaitingPeer || head.pullAwaited || head.servedCopies.count > 0 ||
                                  (self.pullCurrent != nil && [self pullHoldsLink:head]));
    if (!moving && person != nil) moving = [self hasDeliverableEntriesForPerson:person];
    if (moving) return SZFriendsPlanWorkMoving;
    NSSet<NSString *> *focused = self.services.notifier.focusedConversations ? self.services.notifier.focusedConversations() : nil;
    return !pair.ownDevice && [focused containsObject:pair.name] ? SZFriendsPlanWorkOpen : SZFriendsPlanWorkIdle;
}

// The session route's rate in Mbit/s while work moves: the block scheduler's measure, else the session's PART and CHUNK
// bytes over the last 3 s; kUnknownMbit until 2 s are measured.
- (double)routesMbitOfPair:(SZFRoutePair *)pair head:(nullable SZFriendsPeerLink *)head moving:(BOOL)moving nowMs:(double)now {
    if (head == nil || !moving) {
        [pair.rateSamples removeAllObjects];
        return kUnknownMbit;
    }
    if (pair.rateLink != head.traceID) [pair.rateSamples removeAllObjects];
    pair.rateLink = head.traceID;
    [pair.rateSamples addObject:@[ @(now), @(head.meteredOut + head.meteredIn) ]];
    while (pair.rateSamples.count > 2 && now - pair.rateSamples[1][0].doubleValue >= kRateWindowMs) {
        [pair.rateSamples removeObjectAtIndex:0];
    }
    double scheduler = [head.blocks rateOfRoute:head.raceRoute];
    if (scheduler > 0) return scheduler * 8 / 1e6;
    double span = now - pair.rateSamples.firstObject[0].doubleValue;
    if (span < kRateTrustMs) return kUnknownMbit;
    double bytes = pair.rateSamples.lastObject[1].doubleValue - pair.rateSamples.firstObject[1].doubleValue;
    return bytes * 8 / (span * 1000);
}

- (void)routesEvaluatePair:(SZFRoutePair *)pair nowMs:(double)now {
    BOOL own = pair.ownDevice;
    NSString *hex = own ? [pair.name substringFromIndex:4] : nil;
    SZFriendsPeerLink *head = own ? self.syncLinkTable[hex] : self.activeLinks[pair.name];
    if (head.closed || !head.live) head = nil;
    SZFriendsPersonRecord *person = own ? nil : [self.services.store personWithConversationID:pair.name];
    NSData *onlineKey = own ? (head.channel.remoteIdentityKey ?: KeyFromHex(hex)) : person.identityKey;

    uint32_t sightings = [self routesSightingsOf:pair.name];
    uint32_t gained = sightings & ~pair.sightings;
    pair.sightings = sightings;
    for (SZFriendsRouteMethod route = SZFriendsRouteMethodLAN; route <= SZFriendsRouteMethodBluetooth; route++) {
        if (gained & (1u << route)) pair.tries[@(route)].changed = YES; // a sighting is a changed input
    }
    SZFriendsRouteMethod live = head ? head.raceRoute : SZFriendsRouteMethodNone;
    NSMutableArray<NSNumber *> *lanes = [NSMutableArray array];
    for (SZFriendsPeerLink *lane in head.lanes.allObjects) {
        if (lane.live && !lane.closed) [lanes addObject:@(lane.raceRoute)];
    }
    [self routesSettleTriesOfPair:pair live:live lanes:lanes onlineKey:onlineKey nowMs:now];
    SZFriendsPlanWork work = [self routesWorkOfPair:pair head:head person:person];
    if (pair.laneDialingUntilMs > 0 && now >= pair.laneDialingUntilMs) {
        pair.laneEndedMs = pair.laneDialingUntilMs; // the lane never came: that dial is over
        pair.laneDialingUntilMs = 0;
    }

    SZFriendsPlanInputs *inputs = [SZFriendsPlanInputs new];
    inputs.ownDevice = own;
    inputs.local = [self routesStatusForLink:head];
    inputs.peer = head.peerStatus;
    inputs.sightings = sightings;
    inputs.work = work;
    inputs.liveRoute = live;
    inputs.liveMbit = [self routesMbitOfPair:pair head:head moving:work == SZFriendsPlanWorkMoving nowMs:now];
    inputs.laneRoutes = lanes;
    inputs.tries = [[NSDictionary alloc] initWithDictionary:pair.tries copyItems:YES];
    inputs.hostReachable = self.onlineDriver.available;
    inputs.bluetoothLaneTried = pair.laneTried;
    inputs.bluetoothLaneEndedMs = pair.laneDialingUntilMs > 0 ? now : pair.laneEndedMs;
    inputs.nowMs = now;
    SZFriendsRoutePlan *plan = SZFriendsPlanRoutes(inputs);
    pair.plan = plan;
    pair.dueMs = now + plan.nextEvalMs;

    [self routesState].acting = YES;
    [self routesAct:plan pair:pair head:head work:work onlineKey:onlineKey nowMs:now];
    [self routesState].acting = NO;
    NSString *line = plan.summary;
    if (![line isEqualToString:pair.logged]) {
        pair.logged = line;
        NSString *who = own ? [@"own device " stringByAppendingString:SZFriendsTraceShort(hex)]
                            : [@"friend " stringByAppendingString:SZFriendsTraceShort(pair.name)];
        [self traceKey:[@"plan|" stringByAppendingString:pair.name]
                  line:[NSString stringWithFormat:@"plan %@: %@", who, line]];
    }
    if (head != nil && [self routesState].sent[@(head.traceID)] == nil) {
        [self routesSendStatusOnLink:head measured:NO]; // a session that became a friend's after it was adopted
    } else if (work == SZFriendsPlanWorkMoving && head != nil && now - head.statusSentMs >= kMeasuredEveryMs) {
        [self routesSendStatusOnLink:head measured:YES];
    }
}

- (void)routesAct:(SZFriendsRoutePlan *)plan
             pair:(SZFRoutePair *)pair
             head:(nullable SZFriendsPeerLink *)head
             work:(SZFriendsPlanWork)work
        onlineKey:(nullable NSData *)onlineKey
            nowMs:(double)now {
    SZFRoutesState *state = [self routesState];
    BOOL reconsider = NO;
    for (NSNumber *route in plan.tryRoutes) {
        if (route.integerValue == SZFriendsRouteMethodInternet) {
            // The direct path now, in the online attempt: one that runs, or one this pair has reason for (a session
            // to upgrade, work, an open conversation); who to reach online at all stays +Online's and +Sync's.
            SZFriendsOnlineDriver *driver = self.onlineDriver;
            if (onlineKey == nil || !driver.available) continue;
            if (head == nil && work == SZFriendsPlanWorkIdle && ![driver hasAttemptForFriend:onlineKey]) continue;
            [driver tryDirectNowForFriend:onlineKey];
            pair.internetSeenRunning = NO;
        } else {
            // The dial backoffs end; the next pass dials what the racer allows.
            if (pair.ownDevice) [self.syncDialAfter removeObjectForKey:[pair.name substringFromIndex:4]];
            else [self.retryAfter removeObjectForKey:pair.name];
            [self.coordinator.racer endBackoffsForConversation:pair.name];
            if (route.integerValue == SZFriendsRouteMethodBluetooth && now - state.bluetoothRefreshedMs >= 1000) {
                state.bluetoothRefreshedMs = now; // a device back in range is reported only by a new scan
                [self routesRefreshDiscovery:SZFriendsDiscoveryMethodBluetooth];
            }
            reconsider = YES;
        }
        SZFriendsRouteTry *tried = pair.tries[route] ?: [SZFriendsRouteTry new];
        tried.trying = YES;
        tried.changed = NO;
        pair.tries[route] = tried;
        pair.tryStartedMs[route] = @(now);
    }
    if (reconsider) [self scheduleReconsider];
    // Rule 5: the relay now, through the online attempt (it opens it as its spent budget would and keeps its own rules
    // for leaving it, ADR 0020); asked when the plan starts wanting it and again every 5 s while it still does.
    if (!plan.relay) {
        pair.relayAskedMs = 0;
    } else if (onlineKey != nil && self.onlineDriver.available &&
               (pair.relayAskedMs == 0 || now - pair.relayAskedMs >= kRelayAskEveryMs)) {
        pair.relayAskedMs = now;
        [self.onlineDriver openRelayNowForFriend:onlineKey];
    }
    if (plan.refresh.count > 0 && now - pair.refreshedMs >= kRefreshEveryMs) {
        pair.refreshedMs = now; // both say the same network and the LAN has not shown them yet
        [self routesRefreshDiscovery:SZFriendsDiscoveryMethodNetwork];
    }
    BOOL bluetoothLane = [plan.lanes containsObject:@(SZFriendsRouteMethodBluetooth)];
    if (bluetoothLane && head != nil && plan.laneDialer != SZFriendsPlanDialerThem && pair.laneDialingUntilMs == 0) {
        BOOL weDial = plan.laneDialer == SZFriendsPlanDialerUs;
        BOOL dialed = pair.ownDevice
                          ? [self openOwnLaneOfLink:head why:@"the session's route moves under 4 MB/s" weDial:weDial]
                          : head.blocks != nil && [self openLaneOfLink:head route:SZFriendsRouteMethodBluetooth];
        // Not dialed (not seen there yet, waiting for the phone's own dial): asked again after the lane's gap.
        pair.laneTried = YES;
        if (dialed) pair.laneDialingUntilMs = now + TryWindowMs(SZFriendsRouteMethodBluetooth);
        else pair.laneEndedMs = now;
    }
    // Rule 6: around our VPN again once the Internet's inputs changed since around failed twice here.
    if (plan.path == SZFriendsPlanPathAround && SZFriendsOnlineAroundFailuresHere() >= 2) SZFriendsOnlineForgetAroundFailures();
}

- (void)routesRefreshDiscovery:(SZFriendsDiscoveryMethod)method {
    for (id<SZFriendsDiscoveryAdapter> adapter in self.adapters) {
        if (adapter.method == method && [adapter respondsToSelector:@selector(refreshDiscovery)]) [adapter refreshDiscovery];
    }
}

@end

NS_ASSUME_NONNULL_END
