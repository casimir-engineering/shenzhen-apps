// Shenzhen Friends snapshot builder: how a friend shows connected, in list rows, the conversation header, details and
// the words about things still waiting to go (PROTOCOL.md § Shared objects, Route).
//
// The reader wants to know whether their message can reach the friend now. A live session answers it by its route
// ("Nearby, over Bluetooth", "Online, direct", "Online, through the Friends relay"), joined by every other way the
// friend is seen nearby ("Nearby, on your network and over Bluetooth"); without one, a helper that reaches
// friends online also says whether it is trying ("Connecting to Mei…") or tried and failed ("Couldn’t connect just
// now").
// An M1 helper never says anything about online: its friends are reached nearby only, and the words say so.

#import "service/presentation/SZFriendsPresentationPrivate.h"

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

// Every way someone can be reached right now, not only the one their session took: a friend on the same Wi-Fi with
// Bluetooth on reads "Nearby, on your network and over Bluetooth". The ways nearby (`found`, as Nearby finds them)
// come in the order Nearby lists them, whichever carries the session; a session online keeps its words and adds them
// after ("Online, direct, and nearby over Bluetooth"). With nothing more than the session's own way, its words alone.
- (NSString *)liveRouteLabelForMethod:(SZFriendsRouteMethod)method
                               online:(BOOL)online
                                found:(nullable NSArray<NSNumber *> *)found {
    SZFriendsStrings *s = self.strings;
    NSString *alone = [s routeLabelForKind:online ? SZFriendsRouteKindOnline : SZFriendsRouteKindLocal method:method];
    NSMutableSet<NSNumber *> *nearby = [NSMutableSet setWithArray:found ?: @[]];
    if (!online) [nearby addObject:@(method)];
    NSMutableArray<NSString *> *ways = [NSMutableArray array];
    NSArray *order = @[ @[ @(SZFriendsRouteMethodLAN), @"route.way.lan" ],
                        @[ @(SZFriendsRouteMethodPeerToPeerWiFi), @"route.way.p2p_wifi" ],
                        @[ @(SZFriendsRouteMethodBluetooth), @"route.way.bluetooth" ] ];
    for (NSArray *way in order) {
        if ([nearby containsObject:way[0]]) [ways addObject:[s text:way[1]]];
    }
    if (online ? ways.count == 0 : ways.count < 2) return alone;
    NSString *joined = [s joinedList:ways];
    if (online) return [s text:@"route.online.nearby" values:@{@"route" : alone, @"ways" : joined}];
    return [s text:@"route.nearby.ways" values:@{@"ways" : joined}];
}

- (NSString *)routeLabelForPerson:(SZFriendsPersonFacts *)person {
    return [self routeLabelForPerson:person allWays:YES];
}

- (NSString *)routeLabelForPerson:(SZFriendsPersonFacts *)person allWays:(BOOL)allWays {
    SZFriendsStrings *s = self.strings;
    NSArray<NSNumber *> *found = allWays ? person.foundMethods : nil;
    switch ([self shownRouteForPerson:person]) {
    case SZFriendsShownRouteNone:
        return nil;
    case SZFriendsShownRouteLocal:
        return [self liveRouteLabelForMethod:person.routeMethod online:NO found:found];
    case SZFriendsShownRouteOnline:
        return [self liveRouteLabelForMethod:person.routeMethod online:YES found:found];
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
                                               found:(nullable NSArray<NSNumber *> *)found {
    NSMutableDictionary *route = [[self routeForLiveMethod:method] mutableCopy];
    if (route == nil) return nil;
    BOOL online = method == SZFriendsRouteMethodInternet || method == SZFriendsRouteMethodRelay;
    route[@"label"] = [self liveRouteLabelForMethod:method online:online found:found];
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
    return [self.strings spokenFragment:label];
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
