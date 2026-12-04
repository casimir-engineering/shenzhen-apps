// The route planner (SZFriendsRoutePlanner.h). Each rule cites friends/fixtures/routes/planner.json's `about`, which
// the Rust core's routes/planner.rs follows word for word too.

#import "service/transfer/SZFriendsRoutePlanner.h"

static const double kLaneUnderMbit = 32; // 4 MB/s (ADR 0018 § 7)
static const double kBluetoothLaneGapMs = 2000;

// The direct routes in rank order; the relay is never tried by rule 3.
static const SZFriendsRouteMethod kDirect[] = {SZFriendsRouteMethodLAN, SZFriendsRouteMethodPeerToPeerWiFi,
                                               SZFriendsRouteMethodInternet, SZFriendsRouteMethodBluetooth};

NSString *SZFriendsPlanRouteName(SZFriendsRouteMethod route) {
    switch (route) {
    case SZFriendsRouteMethodLAN: return @"lan";
    case SZFriendsRouteMethodPeerToPeerWiFi: return @"p2p_wifi";
    case SZFriendsRouteMethodInternet: return @"internet";
    case SZFriendsRouteMethodBluetooth: return @"bluetooth";
    case SZFriendsRouteMethodRelay: return @"relay";
    case SZFriendsRouteMethodNone: break;
    }
    return nil;
}

NSString *SZFriendsPlanBlockName(SZFriendsPlanBlock block) {
    switch (block) {
    case SZFriendsPlanBlockNone: return @"none";
    case SZFriendsPlanBlockOurVPNLAN: return @"our_vpn_lan";
    case SZFriendsPlanBlockPeerVPNLAN: return @"peer_vpn_lan";
    case SZFriendsPlanBlockDirectWiFiRule: return @"direct_wifi_rule";
    case SZFriendsPlanBlockHostUnreachable: return @"host_unreachable";
    case SZFriendsPlanBlockNoInternetHere: return @"no_internet_here";
    case SZFriendsPlanBlockNoInternetThere: return @"no_internet_there";
    case SZFriendsPlanBlockBluetoothOffHere: return @"bt_off_here";
    case SZFriendsPlanBlockBluetoothOffThere: return @"bt_off_there";
    }
    return @"none";
}

@implementation SZFriendsRouteTry
- (id)copyWithZone:(NSZone *)zone {
    SZFriendsRouteTry *copy = [[SZFriendsRouteTry allocWithZone:zone] init];
    copy.trying = _trying;
    copy.ended = _ended;
    copy.endedMs = _endedMs;
    copy.failures = _failures;
    copy.changed = _changed;
    copy.aroundFailures = _aroundFailures;
    return copy;
}
@end

@implementation SZFriendsPlanInputs
- (instancetype)init {
    if ((self = [super init])) {
        _local = [[SZFriendsStatus alloc] init];
        _laneRoutes = @[];
        _tries = @{};
        _hostReachable = YES;
    }
    return self;
}
@end

@implementation SZFriendsRoutePlan

// The log's words for a route.
static NSString *PlanRouteWord(SZFriendsRouteMethod route) {
    NSString *name = SZFriendsPlanRouteName(route);
    return [name isEqualToString:@"p2p_wifi"] ? @"direct wifi" : (name ?: @"none");
}

static NSString *Names(NSArray<NSNumber *> *routes) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *route in routes) [names addObject:PlanRouteWord(route.integerValue)];
    return [NSString stringWithFormat:@"[%@]", [names componentsJoinedByString:@", "]];
}

// What helper.log says of a block.
static NSString *BlockWords(SZFriendsPlanBlock block) {
    switch (block) {
    case SZFriendsPlanBlockOurVPNLAN: return @"our VPN keeps apps off the LAN";
    case SZFriendsPlanBlockPeerVPNLAN: return @"peer VPN keeps apps off the LAN";
    case SZFriendsPlanBlockDirectWiFiRule: return @"direct Wi-Fi only off Wi-Fi networks";
    case SZFriendsPlanBlockHostUnreachable: return @"Friends host unreachable";
    case SZFriendsPlanBlockNoInternetHere: return @"no Internet here";
    case SZFriendsPlanBlockNoInternetThere: return @"no Internet there";
    case SZFriendsPlanBlockBluetoothOffHere: return @"Bluetooth off here";
    case SZFriendsPlanBlockBluetoothOffThere: return @"Bluetooth off there";
    case SZFriendsPlanBlockNone: break;
    }
    return @"none";
}

- (NSString *)summary {
    NSMutableString *line = [NSMutableString stringWithFormat:@"carried %@", Names(_carried)];
    if (_tryRoutes.count) [line appendFormat:@", try %@", Names(_tryRoutes)];
    if (_refresh.count) [line appendFormat:@", refresh %@", Names(_refresh)];
    if (_lanes.count) {
        static NSString *const dialers[] = {@"", @"we dial", @"they dial", @"either dials"};
        [line appendFormat:@", lane %@ (%@)", Names(_lanes), dialers[_laneDialer]];
    }
    if (_relay) [line appendString:@", relay"];
    NSArray *blockedRoutes = [_blocked.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [@(SZFriendsRouteRank(a.integerValue)) compare:@(SZFriendsRouteRank(b.integerValue))];
    }];
    for (NSNumber *route in blockedRoutes) {
        [line appendFormat:@", blocked %@ (%@)", PlanRouteWord(route.integerValue),
                           BlockWords([_blocked[route] integerValue])];
    }
    if (_path != SZFriendsPlanPathNone) {
        [line appendString:_path == SZFriendsPlanPathAround ? @", around our vpn" : @", through our vpn"];
    }
    if (_vpnReported && (_vpnOurs || _vpnTheirs)) {
        [line appendString:_vpnOurs && _vpnTheirs ? @", vpn ours and theirs" : (_vpnOurs ? @", vpn ours" : @", vpn theirs")];
    }
    if (_sameNetwork == 1) [line appendString:@", same network"];
    return line;
}

@end

static BOOL Sighted(SZFriendsPlanInputs *in, SZFriendsRouteMethod route) {
    return (in.sightings & (1u << route)) != 0;
}

// same_network: true if any of wifi/lan/lan6 is present on both sides and equal; false if at least one is present on
// both and all such pairs differ; null otherwise and whenever the peer sends no STATUS.
static NSInteger SameNetwork(SZFriendsStatus *local, SZFriendsStatus *_Nullable peer) {
    if (peer == nil) return -1;
    NSData *ours[] = {local.wifi, local.lan, local.lan6}, *theirs[] = {peer.wifi, peer.lan, peer.lan6};
    BOOL compared = NO;
    for (int i = 0; i < 3; i++) {
        if (ours[i] == nil || theirs[i] == nil) continue;
        if ([ours[i] isEqualToData:theirs[i]]) return 1;
        compared = YES;
    }
    return compared ? 0 : -1;
}

static SZFriendsPlanBlock LANBlock(SZFriendsStatus *local, SZFriendsStatus *_Nullable peer) {
    if (local.vpnKeepsOffLAN) return SZFriendsPlanBlockOurVPNLAN;
    if (peer.vpnKeepsOffLAN) return SZFriendsPlanBlockPeerVPNLAN;
    return SZFriendsPlanBlockNone;
}

static BOOL Has(SZFriendsStatus *_Nullable status, SZFriendsStatusFlags flag) {
    return status != nil && (status.flags & flag) != 0;
}

// A device that says it is on cellular with neither Wi-Fi nor a cable is on no LAN: a LAN sighting of it is stale.
static BOOL OffLAN(SZFriendsStatus *_Nullable status) {
    return Has(status, SZFriendsStatusCellular) && !Has(status, SZFriendsStatusWiFi) &&
        !Has(status, SZFriendsStatusEthernet);
}

// Whether `route` is a candidate, and why it is blocked (None when it is not).
static BOOL Candidate(SZFriendsPlanInputs *in, NSInteger same, SZFriendsRouteMethod route, SZFriendsPlanBlock *block) {
    SZFriendsStatus *local = in.local, *peer = in.peer;
    *block = SZFriendsPlanBlockNone;
    switch (route) {
    case SZFriendsRouteMethodLAN:
        if (!Sighted(in, route) && same != 1) return NO;
        if (OffLAN(local) || OffLAN(peer)) return NO;
        *block = LANBlock(local, peer);
        return YES;
    case SZFriendsRouteMethodPeerToPeerWiFi:
        if (!Sighted(in, route)) return NO;
        if (!Has(local, SZFriendsStatusDirectWiFi) || !Has(peer, SZFriendsStatusDirectWiFi)) {
            *block = SZFriendsPlanBlockDirectWiFiRule;
        } else {
            *block = LANBlock(local, peer);
        }
        return YES;
    case SZFriendsRouteMethodInternet:
        if (!in.hostReachable) *block = SZFriendsPlanBlockHostUnreachable;
        else if (!Has(local, SZFriendsStatusInternet)) *block = SZFriendsPlanBlockNoInternetHere;
        else if (peer != nil && !Has(peer, SZFriendsStatusInternet)) *block = SZFriendsPlanBlockNoInternetThere;
        return YES;
    case SZFriendsRouteMethodBluetooth:
        if (!Sighted(in, route) && !Has(peer, SZFriendsStatusBluetoothAdvertising)) return NO;
        if (!Has(local, SZFriendsStatusBluetoothOn)) *block = SZFriendsPlanBlockBluetoothOffHere;
        else if (peer != nil && !Has(peer, SZFriendsStatusBluetoothOn)) *block = SZFriendsPlanBlockBluetoothOffThere;
        return YES;
    case SZFriendsRouteMethodRelay:
    case SZFriendsRouteMethodNone: break;
    }
    return NO;
}

static BOOL Feasible(SZFriendsPlanInputs *in, NSInteger same, SZFriendsRouteMethod route) {
    SZFriendsPlanBlock block;
    if (!Candidate(in, same, route, &block) || block != SZFriendsPlanBlockNone) return NO;
    switch (route) {
    case SZFriendsRouteMethodLAN:
    case SZFriendsRouteMethodPeerToPeerWiFi: return Sighted(in, route);
    case SZFriendsRouteMethodBluetooth:
        return Sighted(in, route) ||
               (Has(in.peer, SZFriendsStatusBluetoothAdvertising) && Has(in.local, SZFriendsStatusBluetoothScan));
    default: return YES;
    }
}

// The gap after a try ended before the same route is tried again; < 0: never (only input changes start a try).
static double RetryGap(SZFriendsPlanWork work, SZFriendsRouteMethod route) {
    switch (work) {
    case SZFriendsPlanWorkMoving: return route == SZFriendsRouteMethodPeerToPeerWiFi ? 30000 : 1000;
    case SZFriendsPlanWorkOpen: return route == SZFriendsRouteMethodPeerToPeerWiFi ? 30000 : 5000;
    case SZFriendsPlanWorkIdle: break;
    }
    return -1;
}

static BOOL DueForTry(SZFriendsPlanInputs *in, SZFriendsRouteMethod route) {
    SZFriendsRouteTry *state = in.tries[@(route)];
    if (state == nil) return YES;
    if (state.trying) return NO;
    if (state.changed) return YES;
    double gap = RetryGap(in.work, route);
    if (gap < 0) return NO;
    return !state.ended || in.nowMs - state.endedMs >= gap;
}

SZFriendsRoutePlan *SZFriendsPlanRoutes(SZFriendsPlanInputs *in) {
    SZFriendsRoutePlan *plan = [[SZFriendsRoutePlan alloc] init];
    SZFriendsStatus *local = in.local, *peer = in.peer;
    NSInteger same = SameNetwork(local, peer);
    plan.sameNetwork = same;
    plan.nextEvalMs = in.work == SZFriendsPlanWorkMoving ? 500 : in.work == SZFriendsPlanWorkOpen ? 1000 : 10000;

    // Rule 1: candidates, blocked reasons, feasible routes.
    NSMutableDictionary<NSNumber *, NSNumber *> *blocked = [NSMutableDictionary dictionary];
    BOOL feasible[6] = {NO};
    for (size_t i = 0; i < sizeof(kDirect) / sizeof(kDirect[0]); i++) {
        SZFriendsRouteMethod route = kDirect[i];
        SZFriendsPlanBlock block;
        if (Candidate(in, same, route, &block) && block != SZFriendsPlanBlockNone) blocked[@(route)] = @(block);
        feasible[route] = Feasible(in, same, route);
    }
    plan.blocked = blocked;

    // Rules 2 and 3: the same Wi-Fi stays put; otherwise every feasible route ranked above the live one is tried
    // when due.
    NSMutableArray<NSNumber *> *tries = [NSMutableArray array];
    SZFriendsRouteMethod live = in.liveRoute;
    BOOL stayPut = live == SZFriendsRouteMethodLAN && same != 0;
    if (!stayPut) {
        for (size_t i = 0; i < sizeof(kDirect) / sizeof(kDirect[0]); i++) {
            SZFriendsRouteMethod route = kDirect[i];
            if (!feasible[route]) continue;
            if (live != SZFriendsRouteMethodNone && SZFriendsRouteRank(route) >= SZFriendsRouteRank(live)) continue;
            if (DueForTry(in, route)) [tries addObject:@(route)];
        }
    }
    plan.tryRoutes = tries;

    // Rule 4: a Bluetooth lane beside a slow route while a transfer moves.
    BOOL bluetoothLane = [in.laneRoutes containsObject:@(SZFriendsRouteMethodBluetooth)];
    if (in.work == SZFriendsPlanWorkMoving && live != SZFriendsRouteMethodNone && live != SZFriendsRouteMethodBluetooth &&
        feasible[SZFriendsRouteMethodBluetooth] && !bluetoothLane && (in.liveMbit < kLaneUnderMbit || in.laneWanted) &&
        (!in.bluetoothLaneTried || in.nowMs - in.bluetoothLaneEndedMs >= kBluetoothLaneGapMs)) {
        plan.lanes = @[ @(SZFriendsRouteMethodBluetooth) ];
        // Whoever dials a Bluetooth link sets its interval: a phone that dials gets 15 ms, this Mac's own dial 30 ms
        // (+PhoneDials). So the side that says it dials (a phone) does, and the other waits for it while it sees us.
        BOOL weDial = Has(local, SZFriendsStatusBluetoothDials), theyDial = peer != nil && Has(peer, SZFriendsStatusBluetoothDials);
        if (!Has(local, SZFriendsStatusBluetoothScan)) plan.laneDialer = SZFriendsPlanDialerThem;
        else if (peer == nil) plan.laneDialer = SZFriendsPlanDialerEither;
        else if (!Has(peer, SZFriendsStatusBluetoothScan)) plan.laneDialer = SZFriendsPlanDialerUs;
        else if (weDial && !theyDial) plan.laneDialer = SZFriendsPlanDialerUs;
        else if (theyDial && !weDial) {
            plan.laneDialer = Has(peer, SZFriendsStatusBluetoothSeesYou) ? SZFriendsPlanDialerThem : SZFriendsPlanDialerUs;
        } else plan.laneDialer = SZFriendsPlanDialerEither;
    } else {
        plan.lanes = @[];
    }

    // Refresh: both say the same network and the LAN is not seen yet: discovery looks again at once.
    BOOL lanBlocked = blocked[@(SZFriendsRouteMethodLAN)] != nil;
    plan.refresh = same == 1 && !lanBlocked && !Sighted(in, SZFriendsRouteMethodLAN) ? @[ @(SZFriendsRouteMethodLAN) ] : @[];

    // Rule 5: the relay, once every feasible direct route failed since the inputs last changed.
    BOOL relay = live == SZFriendsRouteMethodNone && blocked[@(SZFriendsRouteMethodInternet)] == nil;
    for (size_t i = 0; relay && i < sizeof(kDirect) / sizeof(kDirect[0]); i++) {
        SZFriendsRouteMethod route = kDirect[i];
        if (!feasible[route]) continue;
        SZFriendsRouteTry *state = in.tries[@(route)];
        relay = state != nil && !state.trying && state.failures >= 1 && !state.changed;
    }
    plan.relay = relay;

    // Rule 6: around or through our VPN for the Internet.
    BOOL internet = [tries containsObject:@(SZFriendsRouteMethodInternet)] || live == SZFriendsRouteMethodInternet;
    if (internet && local.activeVPN) {
        SZFriendsRouteTry *state = in.tries[@(SZFriendsRouteMethodInternet)];
        BOOL failedAround = state != nil && state.aroundFailures >= 2 && !state.changed;
        plan.path = !(local.vpnFlags & SZFriendsVPNBypassable) || failedAround ? SZFriendsPlanPathThrough
                                                                                : SZFriendsPlanPathAround;
    }

    // Rule 7: what carries data now, and through whose VPN.
    NSMutableArray<NSNumber *> *carried = [NSMutableArray array];
    if (live != SZFriendsRouteMethodNone) {
        [carried addObject:@(live)];
        [carried addObjectsFromArray:in.laneRoutes];
    }
    plan.carried = carried;
    for (NSNumber *route in carried) {
        if (route.integerValue != SZFriendsRouteMethodInternet && route.integerValue != SZFriendsRouteMethodRelay) continue;
        BOOL internetRoute = route.integerValue == SZFriendsRouteMethodInternet;
        plan.vpnReported = YES;
        plan.vpnOurs = local.activeVPN && !(internetRoute && plan.path == SZFriendsPlanPathAround);
        plan.vpnTheirs = peer.activeVPN && !(internetRoute && (peer.vpnFlags & SZFriendsVPNAround));
        break;
    }
    return plan;
}
