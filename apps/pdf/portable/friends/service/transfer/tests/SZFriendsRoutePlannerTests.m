// The route planner's shared scenarios (friends/fixtures/routes/planner.json, ADR 0027 § 3), the same steps the Rust
// core's planner_scenarios.rs runs: every step's inputs through SZFriendsPlanRoutes, every expectation checked.

#import <Foundation/Foundation.h>
#include <arpa/inet.h>

#import "service/session/SZFriendsStatus.h"
#import "service/transfer/SZFriendsRoutePlanner.h"

static int planFailures = 0;
#define PCHECK(condition, ...)                                                                                        \
    do {                                                                                                              \
        if (!(condition)) {                                                                                           \
            planFailures++;                                                                                           \
            fprintf(stderr, "FAIL %s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String);                        \
        }                                                                                                             \
    } while (0)

static SZFriendsRouteMethod RouteNamed(id name) {
    if (![name isKindOfClass:[NSString class]]) return SZFriendsRouteMethodNone;
    for (SZFriendsRouteMethod route = SZFriendsRouteMethodLAN; route <= SZFriendsRouteMethodRelay; route++) {
        if ([SZFriendsPlanRouteName(route) isEqualToString:name]) return route;
    }
    return SZFriendsRouteMethodNone;
}

static SZFriendsStatus *StatusFromJSON(NSDictionary *json) {
    NSDictionary<NSString *, NSNumber *> *flagBits = @{
        @"wifi" : @(SZFriendsStatusWiFi), @"ethernet" : @(SZFriendsStatusEthernet), @"internet" : @(SZFriendsStatusInternet),
        @"bt_on" : @(SZFriendsStatusBluetoothOn), @"bt_adv" : @(SZFriendsStatusBluetoothAdvertising),
        @"bt_scan" : @(SZFriendsStatusBluetoothScan), @"metered" : @(SZFriendsStatusMetered),
        @"cellular" : @(SZFriendsStatusCellular), @"low_power" : @(SZFriendsStatusLowPower),
        @"background" : @(SZFriendsStatusBackground), @"direct_wifi" : @(SZFriendsStatusDirectWiFi),
        @"charging" : @(SZFriendsStatusCharging),
        @"bt_sees_you" : @(SZFriendsStatusBluetoothSeesYou),
        @"bt_dials" : @(SZFriendsStatusBluetoothDials),
    };
    SZFriendsStatus *status = [[SZFriendsStatus alloc] init];
    for (NSString *name in json[@"flags"]) {
        PCHECK(flagBits[name] != nil, @"unknown flag %@", name);
        status.flags |= flagBits[name].unsignedIntValue;
    }
    // Short strings stand for the 8-byte hashes: only equality matters.
    status.wifi = [json[@"wifi"] dataUsingEncoding:NSUTF8StringEncoding];
    status.lan = [json[@"lan"] dataUsingEncoding:NSUTF8StringEncoding];
    status.lan6 = [json[@"lan6"] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *vpn = json[@"vpn"];
    if (vpn) {
        NSDictionary *kinds = @{@"none" : @(SZFriendsVPNNone), @"full" : @(SZFriendsVPNFull),
                                @"split" : @(SZFriendsVPNSplit), @"proxy" : @(SZFriendsVPNProxy)};
        NSDictionary *bits = @{@"bypassable" : @(SZFriendsVPNBypassable), @"lan_blocked" : @(SZFriendsVPNKeepsOffLAN),
                               @"around" : @(SZFriendsVPNAround), @"excluded" : @(SZFriendsVPNExcluded)};
        PCHECK(kinds[vpn[@"kind"]] != nil, @"unknown VPN kind %@", vpn[@"kind"]);
        status.vpnKind = [kinds[vpn[@"kind"]] unsignedCharValue];
        for (NSString *name in vpn[@"flags"]) {
            PCHECK(bits[name] != nil, @"unknown VPN flag %@", name);
            status.vpnFlags |= [bits[name] unsignedCharValue];
        }
    }
    return status;
}

static NSArray<NSNumber *> *RoutesFromNames(NSArray *names) {
    NSMutableArray *routes = [NSMutableArray array];
    for (NSString *name in names) [routes addObject:@(RouteNamed(name))];
    return routes;
}

static NSString *NamesOf(NSArray<NSNumber *> *routes) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *route in routes) [names addObject:SZFriendsPlanRouteName(route.integerValue) ?: @"none"];
    return [NSString stringWithFormat:@"[%@]", [names componentsJoinedByString:@", "]];
}

static SZFriendsPlanInputs *InputsFromStep(NSDictionary *step, NSString *kind) {
    SZFriendsPlanInputs *in = [[SZFriendsPlanInputs alloc] init];
    in.ownDevice = [kind isEqualToString:@"own_device"];
    in.nowMs = [step[@"t_ms"] doubleValue];
    in.local = StatusFromJSON(step[@"local"] ?: @{});
    in.peer = [step[@"peer"] isKindOfClass:[NSDictionary class]] ? StatusFromJSON(step[@"peer"]) : nil;
    for (NSString *name in step[@"sightings"]) in.sightings |= 1u << RouteNamed(name);
    NSDictionary *works = @{@"idle" : @(SZFriendsPlanWorkIdle), @"open" : @(SZFriendsPlanWorkOpen),
                            @"moving" : @(SZFriendsPlanWorkMoving)};
    in.work = [works[step[@"work"]] integerValue];
    NSDictionary *live = step[@"live"];
    in.liveRoute = RouteNamed(live[@"route"]);
    in.liveMbit = [live[@"mbit"] doubleValue];
    NSMutableArray *lanes = [NSMutableArray array];
    for (NSDictionary *lane in live[@"lanes"]) [lanes addObject:@(RouteNamed(lane[@"route"]))];
    in.laneRoutes = lanes;
    NSMutableDictionary *tries = [NSMutableDictionary dictionary];
    [(NSDictionary *)step[@"tries"] enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSDictionary *entry, BOOL *__unused stop) {
        SZFriendsRouteTry *state = [[SZFriendsRouteTry alloc] init];
        state.trying = [entry[@"trying"] boolValue];
        state.ended = entry[@"ended_ms"] != nil;
        state.endedMs = [entry[@"ended_ms"] doubleValue];
        state.failures = [entry[@"failures"] unsignedIntegerValue];
        state.changed = [entry[@"changed"] boolValue];
        state.aroundFailures = [entry[@"around_failures"] unsignedIntegerValue];
        tries[@(RouteNamed(name))] = state;
    }];
    in.tries = tries;
    in.hostReachable = step[@"host"] ? [step[@"host"] boolValue] : YES;
    NSDictionary *bluetoothLane = step[@"lane_tries"][@"bluetooth"];
    in.bluetoothLaneTried = bluetoothLane[@"ended_ms"] != nil;
    in.bluetoothLaneEndedMs = [bluetoothLane[@"ended_ms"] doubleValue];
    in.laneWanted = [step[@"event"] isEqualToString:@"lane_wanted"];
    return in;
}

static void CheckStep(NSString *where, NSDictionary *expect, SZFriendsRoutePlan *plan) {
    if (expect[@"next_eval_ms"]) {
        PCHECK(plan.nextEvalMs == [expect[@"next_eval_ms"] doubleValue], @"%@: next_eval_ms %g", where, plan.nextEvalMs);
    }
    id same = expect[@"same_network"];
    if (same) {
        NSInteger want = same == [NSNull null] ? -1 : [same boolValue];
        PCHECK(plan.sameNetwork == want, @"%@: same_network %ld, expected %@", where, (long)plan.sameNetwork, same);
    }
    if (expect[@"blocked"]) {
        NSMutableDictionary *got = [NSMutableDictionary dictionary];
        [plan.blocked enumerateKeysAndObjectsUsingBlock:^(NSNumber *route, NSNumber *block, BOOL *__unused stop) {
            got[SZFriendsPlanRouteName(route.integerValue)] = SZFriendsPlanBlockName(block.integerValue);
        }];
        PCHECK([got isEqualToDictionary:expect[@"blocked"]], @"%@: blocked %@, expected %@", where, got, expect[@"blocked"]);
    }
    id lists[][2] = {{@"try", plan.tryRoutes}, {@"refresh", plan.refresh}, {@"lanes", plan.lanes},
                           {@"carried", plan.carried}};
    for (size_t i = 0; i < sizeof(lists) / sizeof(lists[0]); i++) {
        NSString *key = lists[i][0];
        if (!expect[key]) continue;
        PCHECK([lists[i][1] isEqualToArray:RoutesFromNames(expect[key])], @"%@: %@ %@, expected %@", where, key,
               NamesOf(lists[i][1]), expect[key]);
    }
    for (NSString *name in expect[@"no_try"]) {
        PCHECK(![plan.tryRoutes containsObject:@(RouteNamed(name))], @"%@: tries %@", where, name);
    }
    if (expect[@"lane_dialer"]) {
        NSArray *dialers = @[ @"none", @"us", @"them", @"either" ];
        PCHECK([dialers[plan.laneDialer] isEqualToString:expect[@"lane_dialer"]], @"%@: lane_dialer %@, expected %@",
               where, dialers[plan.laneDialer], expect[@"lane_dialer"]);
    }
    if (expect[@"relay"]) {
        PCHECK(plan.relay == [expect[@"relay"] boolValue], @"%@: relay %d", where, plan.relay);
    }
    if (expect[@"path"]) {
        NSArray *paths = @[ @"none", @"around", @"through" ];
        PCHECK([paths[plan.path] isEqualToString:expect[@"path"]], @"%@: path %@, expected %@", where, paths[plan.path],
               expect[@"path"]);
    }
    NSDictionary *vpn = expect[@"vpn"];
    if (vpn) {
        if (vpn.count == 0) {
            PCHECK(!plan.vpnReported, @"%@: vpn reported, expected none", where);
        } else {
            PCHECK(plan.vpnReported && plan.vpnOurs == [vpn[@"ours"] boolValue] && plan.vpnTheirs == [vpn[@"theirs"] boolValue],
                   @"%@: vpn reported %d ours %d theirs %d, expected %@", where, plan.vpnReported, plan.vpnOurs,
                   plan.vpnTheirs, vpn);
        }
    }
}

static NSData *HexData(NSString *hex) {
    NSMutableData *data = [NSMutableData dataWithCapacity:hex.length / 2];
    for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
        uint8_t byte = (uint8_t)strtoul([hex substringWithRange:NSMakeRange(i, 2)].UTF8String, NULL, 16);
        [data appendBytes:&byte length:1];
    }
    return data;
}

static NSString *HexOf(NSData *data) {
    NSMutableString *hex = [NSMutableString string];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static NSData *IPData(NSString *text, int family) {
    uint8_t bytes[16];
    if (inet_pton(family, text.UTF8String, bytes) != 1) return nil;
    return [NSData dataWithBytes:bytes length:family == AF_INET ? 4 : 16];
}

static SZFriendsStatus *VectorStatus(NSDictionary *f) {
    SZFriendsStatus *s = [SZFriendsStatus new];
    s.seq = (uint32_t)[f[@"seq"] unsignedLongLongValue];
    s.flags = (SZFriendsStatusFlags)[f[@"flags"] unsignedLongLongValue];
    if (f[@"wifi"]) s.wifi = HexData(f[@"wifi"]);
    if (f[@"lan"]) s.lan = HexData(f[@"lan"]);
    if (f[@"lan6"]) s.lan6 = HexData(f[@"lan6"]);
    if (f[@"vpn"]) {
        s.vpnKind = (SZFriendsVPNKind)[f[@"vpn"][@"kind"] intValue];
        s.vpnFlags = (SZFriendsVPNFlags)[f[@"vpn"][@"flags"] intValue];
    }
    if (f[@"nat"]) {
        s.hasNAT = YES;
        s.natClass = (uint8_t)[f[@"nat"][@"class"] intValue];
        s.natStep = (int16_t)[f[@"nat"][@"step"] intValue];
    }
    if (f[@"public4"]) s.public4 = IPData(f[@"public4"], AF_INET);
    NSMutableArray *measured = [NSMutableArray array];
    for (NSDictionary *m in f[@"measured"]) {
        SZFriendsStatusMeasure one = {(uint8_t)[m[@"route"] intValue], (uint32_t)[m[@"sent"] unsignedLongLongValue],
                                      (uint32_t)[m[@"received"] unsignedLongLongValue], (uint16_t)[m[@"rtt_ms"] intValue]};
        [measured addObject:[NSValue valueWithBytes:&one objCType:@encode(SZFriendsStatusMeasure)]];
    }
    s.measured = measured;
    s.battery = f[@"battery"] ? (uint8_t)[f[@"battery"] intValue] : 255;
    s.vpnInterfaces = f[@"vpn_interfaces"];
    return s;
}

// The STATUS byte vectors (friends/fixtures/routes/status-vectors.json), the same bytes the Rust core checks.
static void StatusVectorTests(NSString *path) {
    NSDictionary *doc = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL];
    PCHECK(doc != nil, @"the STATUS vectors at %@", path);
    NSData *h = HexData(doc[@"h"]);
    NSDictionary *hashes = doc[@"hashes"];
    NSDictionary *lan4 = hashes[@"lan4"];
    NSMutableData *lanInput = [IPData(lan4[@"network"], AF_INET) mutableCopy];
    uint8_t prefix = (uint8_t)[lan4[@"prefix"] intValue];
    [lanInput appendBytes:&prefix length:1];
    [lanInput appendData:IPData(lan4[@"gateway"], AF_INET)];
    NSData *six = [IPData(hashes[@"lan6"], AF_INET6) subdataWithRange:NSMakeRange(0, 8)];
    NSData *ssid = [hashes[@"ssid"] dataUsingEncoding:NSUTF8StringEncoding];
    PCHECK([HexOf(SZFriendsStatusKeyedHash(h, "szf-net-wifi", ssid)) isEqual:hashes[@"wifi"]], @"STATUS vectors: wifi hash");
    PCHECK([HexOf(SZFriendsStatusKeyedHash(h, "szf-net-lan", lanInput)) isEqual:hashes[@"lan"]], @"STATUS vectors: lan hash");
    PCHECK([HexOf(SZFriendsStatusKeyedHash(h, "szf-net-lan6", six)) isEqual:hashes[@"lan6_hash"]],
           @"STATUS vectors: lan6 hash");
    for (NSDictionary *c in doc[@"statuses"]) {
        SZFriendsStatus *s = VectorStatus(c[@"fields"]);
        PCHECK([HexOf([s encodedForOwnDevice:YES]) isEqual:c[@"hex"]], @"STATUS vectors, %@: encoding", c[@"name"]);
        PCHECK([HexOf([s encodedForOwnDevice:NO]) isEqual:c[@"friend_hex"]], @"STATUS vectors, %@: to a friend", c[@"name"]);
        SZFriendsStatus *decoded = [SZFriendsStatus statusWithData:HexData(c[@"hex"])];
        PCHECK(decoded && [HexOf([decoded encodedForOwnDevice:YES]) isEqual:c[@"hex"]], @"STATUS vectors, %@: decoding",
               c[@"name"]);
    }
    for (NSDictionary *c in doc[@"decode"]) {
        SZFriendsStatus *decoded = [SZFriendsStatus statusWithData:HexData(c[@"hex"])];
        if ([c[@"ok"] boolValue]) {
            SZFriendsStatus *want = VectorStatus(c[@"fields"]);
            PCHECK(decoded && [HexOf([decoded encodedForOwnDevice:YES]) isEqual:HexOf([want encodedForOwnDevice:YES])],
                   @"STATUS vectors: %@", c[@"name"]);
        } else {
            PCHECK(decoded == nil, @"STATUS vectors: %@ (must be refused)", c[@"name"]);
        }
    }
}

int SZFriendsRoutePlannerTests(NSString *path) {
    NSDictionary *table = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL];
    NSArray *scenarios = table[@"scenarios"];
    PCHECK(scenarios.count > 0, @"the planner scenarios at %@", path);
    NSUInteger steps = 0;
    for (NSDictionary *scenario in scenarios) {
        NSMutableDictionary *inputs = [NSMutableDictionary dictionary];
        NSUInteger index = 0;
        for (NSDictionary *step in scenario[@"steps"]) {
            // A step inherits every input of the one before that it does not set; event and expect never.
            [inputs removeObjectsForKeys:@[ @"event", @"expect" ]];
            [inputs addEntriesFromDictionary:step];
            NSString *where = [NSString stringWithFormat:@"%@, step %lu (t %@ ms)", scenario[@"name"],
                                                         (unsigned long)index++, step[@"t_ms"]];
            SZFriendsRoutePlan *plan = SZFriendsPlanRoutes(InputsFromStep(inputs, scenario[@"kind"]));
            CheckStep(where, step[@"expect"], plan);
            steps++;
        }
    }
    StatusVectorTests([path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"status-vectors.json"]);
    printf("route planner: %lu scenarios, %lu steps\n", (unsigned long)scenarios.count, (unsigned long)steps);
    return planFailures;
}
