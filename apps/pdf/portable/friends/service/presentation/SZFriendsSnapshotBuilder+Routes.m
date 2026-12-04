// Shenzhen Friends snapshot builder: how a friend shows connected, in list rows, the conversation header, details and
// the words about things still waiting to go (PROTOCOL.md § Shared objects, Route).
//
// The reader wants to know whether their message can reach the friend now. A live session answers it by its route
// ("Nearby, over Bluetooth", "Online, direct", "Online, through the Friends relay"), joined by every other way the
// friend is seen nearby ("Nearby, on your network and over Bluetooth"); without one, a helper that reaches
// friends online also says whether it is trying ("Connecting to Mei…") or tried and failed ("Couldn’t connect just
// now").
// An M1 helper never says anything about online: its friends are reached nearby only, and the words say so.

#import "service/presentation/SZFriendsPresentationDevices.h"
#import "service/presentation/SZFriendsPresentationPrivate.h"

// What carries data now (ADR 0027 rule 7), for a route's icons and words: the session's route first, then its lanes',
// and whether a carried Internet or relay route goes through a VPN. `first` names the friend whose VPN it may be; nil
// for one of the person's own devices ("its VPN", the row naming it).
@implementation SZFriendsCarried
+ (instancetype)carriedForPerson:(SZFriendsPersonFacts *)person first:(NSString *)first {
    SZFriendsCarried *carried = [[SZFriendsCarried alloc] init];
    carried.methods = person.carried ?: @[];
    carried.hasVPN = person.hasVPN;
    carried.ours = person.vpnOurs;
    carried.theirs = person.vpnTheirs;
    carried.first = first;
    carried.moving = person.moving ?: @[];
    carried.sending = person.movingSending;
    carried.receiving = person.movingReceiving;
    return carried;
}
+ (instancetype)carriedForDevice:(SZFriendsDeviceFacts *)device {
    SZFriendsCarried *carried = [[SZFriendsCarried alloc] init];
    carried.methods = device.carried ?: @[];
    carried.hasVPN = device.hasVPN;
    carried.ours = device.vpnOurs;
    carried.theirs = device.vpnTheirs;
    carried.moving = device.moving ?: @[];
    carried.sending = device.movingSending;
    carried.receiving = device.movingReceiving;
    return carried;
}
- (BOOL)onlineCarried {
    return [self.methods containsObject:@(SZFriendsRouteMethodInternet)] ||
           [self.methods containsObject:@(SZFriendsRouteMethodRelay)];
}
// The VPN a carried Internet or relay route goes through, when it goes through one.
- (BOOL)vpnShown {
    return self.hasVPN && (self.ours || self.theirs) && [self onlineCarried];
}
@end

@implementation SZFriendsSnapshotBuilder (SZFriendsRoutes)

- (SZFriendsShownRoute)shownRouteForPerson:(SZFriendsPersonFacts *)person {
    SZFriendsRouteMethod method = person.routeMethod;
    switch (person.routeKind) {
    case SZFriendsRouteKindLocal:
    case SZFriendsRouteKindOnline:
        // The nearby service reports every live session as its route; one over the Internet is not nearby.
        if (person.routeKind == SZFriendsRouteKindOnline || method == SZFriendsRouteMethodInternet ||
            method == SZFriendsRouteMethodRelay)
            return SZFriendsShownRouteOnline;
        return SZFriendsShownRouteLocal;
    case SZFriendsRouteKindNone:
        return SZFriendsShownRouteNone;
    case SZFriendsRouteKindOffline:
        break;
    }
    // Attempts reach friends only, and never one whose new key waits for review.
    if (!self.strings.reachesOnline || person.relation != SZFriendsPersonRelationFriend || person.keyChangePending)
        return SZFriendsShownRouteOffline;
    if (person.onlineReach == SZFriendsOnlineReachConnecting) return SZFriendsShownRouteConnecting;
    if (person.onlineReach == SZFriendsOnlineReachUnreachable) return SZFriendsShownRouteUnreachable;
    return SZFriendsShownRouteOffline;
}

// An online route's words, saying the VPN it goes through: "Online, direct, through Mei’s VPN", "Online, through the
// Friends relay and your VPN"; for the person's own devices "this computer’s VPN" and "its VPN".
- (NSString *)onlineRouteLabelForMethod:(SZFriendsRouteMethod)method carried:(nullable SZFriendsCarried *)carried {
    SZFriendsStrings *s = self.strings;
    NSString *alone = [s routeLabelForKind:SZFriendsRouteKindOnline method:method];
    NSString *route = method == SZFriendsRouteMethodInternet ? @"internet"
                      : method == SZFriendsRouteMethodRelay  ? @"relay"
                                                             : nil;
    if (route == nil || ![carried vpnShown]) return alone;
    NSString *whose = carried.ours && carried.theirs ? @"both" : carried.ours ? @"ours" : @"theirs";
    NSString *key = [NSString stringWithFormat:@"route.%@.vpn.%@", route, whose];
    if (carried.first != nil) return [s text:key values:@{@"first" : carried.first}];
    return [s text:[key stringByAppendingString:@".device"]];
}

// Every way someone can be reached right now, not only the one their session took: a friend on the same Wi-Fi with
// Bluetooth on reads "Nearby, on your network and over Bluetooth". The ways nearby (`found`, as Nearby finds them, and
// the lanes carrying data beside the session) come in the order Nearby lists them, whichever carries the session; a
// session online keeps its words, its VPN said, and adds them after ("Online, direct, through your VPN, and nearby
// over Bluetooth"). A nearby session with a lane online adds that lane's words ("Nearby, over Bluetooth, and online,
// direct"). With nothing more than the session's own way, its words alone.
- (NSString *)liveRouteLabelForMethod:(SZFriendsRouteMethod)method
                               online:(BOOL)online
                                found:(nullable NSArray<NSNumber *> *)found
                              carried:(nullable SZFriendsCarried *)carried {
    SZFriendsStrings *s = self.strings;
    NSString *alone = online ? [self onlineRouteLabelForMethod:method carried:carried]
                             : [s routeLabelForKind:SZFriendsRouteKindLocal method:method];
    NSArray<NSNumber *> *lanes =
        carried.methods.count > 1 ? [carried.methods subarrayWithRange:NSMakeRange(1, carried.methods.count - 1)] : @[];
    NSMutableSet<NSNumber *> *nearby = [NSMutableSet setWithArray:found ?: @[]];
    [nearby addObjectsFromArray:lanes];
    if (!online) [nearby addObject:@(method)];
    NSMutableArray<NSString *> *ways = [NSMutableArray array];
    NSArray *order = @[ @[ @(SZFriendsRouteMethodLAN), @"route.way.lan" ],
                        @[ @(SZFriendsRouteMethodPeerToPeerWiFi), @"route.way.p2p_wifi" ],
                        @[ @(SZFriendsRouteMethodBluetooth), @"route.way.bluetooth" ] ];
    for (NSArray *way in order) {
        if ([nearby containsObject:way[0]]) [ways addObject:[s text:way[1]]];
    }
    if (online) {
        if (ways.count == 0) return alone;
        return [s text:@"route.online.nearby" values:@{@"route" : alone, @"ways" : [s joinedList:ways]}];
    }
    NSString *words = ways.count < 2 ? alone : [s text:@"route.nearby.ways" values:@{@"ways" : [s joinedList:ways]}];
    for (NSNumber *lane in lanes) {
        SZFriendsRouteMethod laneMethod = (SZFriendsRouteMethod)lane.integerValue;
        if (laneMethod != SZFriendsRouteMethodInternet && laneMethod != SZFriendsRouteMethodRelay) continue;
        NSString *online = [s spokenFragment:[self onlineRouteLabelForMethod:laneMethod carried:carried]];
        return [s text:@"route.local.online" values:@{@"route" : words, @"online" : online}];
    }
    return words;
}

// `carried`, `vpn`, `moving` and `moving_label` on a live route (PROTOCOL.md § Shared objects, Route, carried and
// VPN): nothing when no route carries data and nothing moves, so a helper that does not know leaves the route as it
// was. A route moving data is always among those drawn.
- (void)addCarried:(nullable SZFriendsCarried *)carried toRoute:(NSMutableDictionary *)route {
    NSMutableArray *moving = [NSMutableArray array];
    for (NSNumber *method in carried.moving) {
        id name = [self routeMethodName:(SZFriendsRouteMethod)method.integerValue];
        if ([name isKindOfClass:NSString.class]) [moving addObject:name];
    }
    if (carried.methods.count == 0 && moving.count == 0) return;
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *method in carried.methods) {
        id name = [self routeMethodName:(SZFriendsRouteMethod)method.integerValue];
        if ([name isKindOfClass:NSString.class] && ![names containsObject:name]) [names addObject:name];
    }
    for (NSString *name in moving)
        if (![names containsObject:name]) [names addObject:name];
    route[@"carried"] = names;
    route[@"vpn"] = carried.hasVPN && [carried onlineCarried]
                        ? @{@"ours" : @(carried.ours), @"theirs" : @(carried.theirs)}
                        : (id)[NSNull null];
    NSString *label = [self movingLabelForCarried:carried];
    if (label != nil) {
        route[@"moving"] = moving;
        route[@"moving_label"] = label;
    }
}

- (NSString *)movingLabelForCarried:(SZFriendsCarried *)carried {
    SZFriendsStrings *s = self.strings;
    NSArray *order = @[
        @[ @(SZFriendsRouteMethodLAN), @"route.way.lan" ], @[ @(SZFriendsRouteMethodPeerToPeerWiFi), @"route.way.p2p_wifi" ],
        @[ @(SZFriendsRouteMethodInternet), @"route.way.internet" ],
        @[ @(SZFriendsRouteMethodBluetooth), @"route.way.bluetooth" ], @[ @(SZFriendsRouteMethodRelay), @"route.way.relay" ]
    ];
    NSMutableArray<NSString *> *ways = [NSMutableArray array];
    for (NSArray *way in order)
        if ([carried.moving containsObject:way[0]]) [ways addObject:[s text:way[1]]];
    if (ways.count == 0) return nil;
    NSString *key = carried.sending && carried.receiving ? @"route.moving.both"
                    : carried.receiving && !carried.sending ? @"route.moving.receiving"
                                                            : @"route.moving.sending";
    return [s text:key values:@{@"ways" : [s joinedList:ways]}];
}

- (NSString *)spoken:(NSString *)spoken withMoving:(SZFriendsCarried *)carried {
    NSString *label = [self movingLabelForCarried:carried];
    if (label == nil) return spoken;
    return [self.strings text:@"route.moving.spoken"
                       values:@{@"route" : spoken, @"moving" : [self.strings spokenFragment:label]}];
}

- (NSString *)routeLabelForPerson:(SZFriendsPersonFacts *)person {
    return [self routeLabelForPerson:person allWays:YES];
}

- (NSString *)routeLabelForPerson:(SZFriendsPersonFacts *)person allWays:(BOOL)allWays {
    SZFriendsStrings *s = self.strings;
    NSArray<NSNumber *> *found = allWays ? person.foundMethods : nil;
    SZFriendsCarried *carried = [SZFriendsCarried carriedForPerson:person first:[self firstNameForPerson:person]];
    switch ([self shownRouteForPerson:person]) {
    case SZFriendsShownRouteNone:
        return nil;
    case SZFriendsShownRouteLocal:
        return [self liveRouteLabelForMethod:person.routeMethod online:NO found:found carried:carried];
    case SZFriendsShownRouteOnline:
        return [self liveRouteLabelForMethod:person.routeMethod online:YES found:found carried:carried];
    case SZFriendsShownRouteConnecting:
        return [s text:@"route.connecting" values:@{@"first" : [self firstNameForPerson:person]}];
    case SZFriendsShownRouteUnreachable:
        return [s text:@"route.unreachable"];
    case SZFriendsShownRouteOffline:
        // "Not nearby" would suggest nearby is the only way once friends are reached online too.
        return [s text:s.reachesOnline ? @"route.offline.online" : @"route.offline"];
    }
    return nil;
}

- (NSDictionary<NSString *, id> *)routeForPerson:(SZFriendsPersonFacts *)person {
    return [self routeForPerson:person allWays:YES];
}

- (NSDictionary<NSString *, id> *)routeForPerson:(SZFriendsPersonFacts *)person allWays:(BOOL)allWays {
    SZFriendsShownRoute shown = [self shownRouteForPerson:person];
    if (shown == SZFriendsShownRouteLocal || shown == SZFriendsShownRouteOnline) {
        // The icon is the session's own way; the words name every way (-liveRouteLabelForMethod:online:found:).
        BOOL online = shown == SZFriendsShownRouteOnline;
        SZFriendsRouteKind kind = online ? SZFriendsRouteKindOnline : SZFriendsRouteKindLocal;
        NSMutableDictionary *route = [[self routeForKind:kind method:person.routeMethod] mutableCopy];
        route[@"label"] = [self routeLabelForPerson:person allWays:allWays];
        [self addCarried:[SZFriendsCarried carriedForPerson:person first:[self firstNameForPerson:person]]
                 toRoute:route];
        return route;
    }
    if (shown == SZFriendsShownRouteNone) return [self routeForKind:SZFriendsRouteKindNone method:person.routeMethod];
    // Connecting draws the globe in the colour of a route that is not up yet; offline and unreachable the crossed dot.
    return @{
        @"kind" : shown == SZFriendsShownRouteConnecting ? @"connecting" : @"offline",
        @"method" : [NSNull null],
        @"label" : [self routeLabelForPerson:person]
    };
}

- (NSDictionary<NSString *, id> *)routeForLiveMethod:(SZFriendsRouteMethod)method {
    if (method == SZFriendsRouteMethodNone) return nil;
    BOOL online = method == SZFriendsRouteMethodInternet || method == SZFriendsRouteMethodRelay;
    return [self routeForKind:online ? SZFriendsRouteKindOnline : SZFriendsRouteKindLocal method:method];
}

- (NSDictionary<NSString *, id> *)routeForLiveMethod:(SZFriendsRouteMethod)method
                                               found:(nullable NSArray<NSNumber *> *)found
                                             carried:(nullable SZFriendsCarried *)carried {
    NSMutableDictionary *route = [[self routeForLiveMethod:method] mutableCopy];
    if (route == nil) return nil;
    BOOL online = method == SZFriendsRouteMethodInternet || method == SZFriendsRouteMethodRelay;
    route[@"label"] = [self liveRouteLabelForMethod:method online:online found:found carried:carried];
    [self addCarried:carried toRoute:route];
    return route;
}

- (NSString *)spokenRouteForPerson:(SZFriendsPersonFacts *)person {
    return [self spokenRouteForPerson:person allWays:YES];
}

- (NSString *)spokenRouteForPerson:(SZFriendsPersonFacts *)person allWays:(BOOL)allWays {
    NSString *label = [self routeLabelForPerson:person allWays:allWays];
    if (!label.length) return nil;
    // "connecting to Mei" inside a longer sentence: the ellipsis would read as a pause in the middle of it.
    if ([label hasSuffix:@"…"]) label = [label substringToIndex:label.length - 1];
    NSString *spoken = [self.strings spokenFragment:label];
    // Only a live route moves anything.
    SZFriendsShownRoute shown = [self shownRouteForPerson:person];
    if (shown != SZFriendsShownRouteLocal && shown != SZFriendsShownRouteOnline) return spoken;
    return [self spoken:spoken
             withMoving:[SZFriendsCarried carriedForPerson:person first:[self firstNameForPerson:person]]];
}

- (NSString *)waitingKeyInFamily:(NSString *)family person:(SZFriendsPersonFacts *)person {
    NSString *suffix = @"queued";
    if ([self shownRouteForPerson:person] == SZFriendsShownRouteConnecting) suffix = @"connecting";
    else if (self.strings.reachesOnline) suffix = @"queued_online";
    return [NSString stringWithFormat:@"%@.%@", family, suffix];
}

- (NSString *)composerReachNoteForPerson:(SZFriendsPersonFacts *)person {
    SZFriendsStrings *s = self.strings;
    NSString *first = [self firstNameForPerson:person];
    switch ([self shownRouteForPerson:person]) {
    case SZFriendsShownRouteLocal:
    case SZFriendsShownRouteOnline:
    case SZFriendsShownRouteConnecting:
        return nil;
    case SZFriendsShownRouteUnreachable:
        return [s text:@"composer.note.unreachable" values:@{@"first" : first}];
    case SZFriendsShownRouteNone:
    case SZFriendsShownRouteOffline:
        break;
    }
    return [s text:s.reachesOnline ? @"static.queued_note.online" : @"static.queued_note"
            values:@{@"first" : first, @"apps" : [s text:@"apps.with_friends"]}];
}

@end
