// What the views show of a pair's routes (SZFriendsRouteView.h). A stub until the route planner lands: the live
// session's route and its lanes' live routes, and no VPN.

#import "service/helper/nearby/SZFriendsNearbyInternal.h"
#import "service/helper/nearby/SZFriendsRouteView.h"

@implementation SZFriendsRouteView
- (instancetype)init {
    if ((self = [super init])) _carried = @[];
    return self;
}
@end

@implementation SZFriendsNearbyService (RouteView)

// The session's route first, then each live lane's, each once.
static SZFriendsRouteView *SZFriendsRouteViewOfLink(SZFriendsPeerLink *_Nullable link) {
    SZFriendsRouteView *view = [[SZFriendsRouteView alloc] init];
    if (link == nil || link.closed) return view;
    SZFriendsPeerLink *head = link.laneHead ?: link;
    NSMutableArray<NSNumber *> *carried = [NSMutableArray array];
    if (link.raceRoute != SZFriendsRouteMethodNone) [carried addObject:@(link.raceRoute)];
    for (SZFriendsPeerLink *lane in head.lanes.allObjects) {
        if (lane == link || !lane.live || lane.closed || lane.raceRoute == SZFriendsRouteMethodNone) continue;
        if (![carried containsObject:@(lane.raceRoute)]) [carried addObject:@(lane.raceRoute)];
    }
    view.carried = carried;
    return view;
}

- (SZFriendsRouteView *)routeViewForConversation:(NSString *)conversationID {
    return SZFriendsRouteViewOfLink([self liveLinkForConversation:conversationID]);
}

- (SZFriendsRouteView *)routeViewForDevice:(NSData *)deviceKey {
    return SZFriendsRouteViewOfLink([self liveSyncLinkForDeviceHex:SZFriendsLinkHex(deviceKey)]);
}

@end
