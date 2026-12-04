// The views' hook into the route planner (SZFriendsRouteView.h).

#import "service/helper/nearby/SZFriendsRouteView.h"

#import "service/helper/nearby/SZFriendsNearbyInternal.h"
#import "service/transfer/SZFriendsRoutePlanner.h"

NS_ASSUME_NONNULL_BEGIN

@implementation SZFriendsRouteView

- (instancetype)initWithCarried:(NSArray<NSNumber *> *)carried hasVPN:(BOOL)hasVPN vpnOurs:(BOOL)vpnOurs vpnTheirs:(BOOL)vpnTheirs {
    if ((self = [super init])) {
        _carried = [carried copy];
        _hasVPN = hasVPN;
        _vpnOurs = hasVPN && vpnOurs;
        _vpnTheirs = hasVPN && vpnTheirs;
    }
    return self;
}

@end

@implementation SZFriendsNearbyService (RouteView)

- (nullable SZFriendsRouteView *)routeViewForName:(NSString *)name {
    id found = [self routesPlanForName:name];
    if (![found isKindOfClass:[SZFriendsRoutePlan class]]) return nil;
    SZFriendsRoutePlan *plan = found;
    return [[SZFriendsRouteView alloc] initWithCarried:plan.carried
                                                hasVPN:plan.vpnReported && (plan.vpnOurs || plan.vpnTheirs)
                                               vpnOurs:plan.vpnOurs
                                             vpnTheirs:plan.vpnTheirs];
}

- (nullable SZFriendsRouteView *)routeViewForConversation:(NSString *)conversationID {
    return [self routeViewForName:conversationID];
}

- (nullable SZFriendsRouteView *)routeViewForOwnDevice:(NSString *)deviceKeyHex {
    return [self routeViewForName:[@"dev-" stringByAppendingString:deviceKeyHex.lowercaseString]];
}

- (nullable SZFriendsRouteView *)routeViewForDevice:(NSData *)deviceKey {
    if (deviceKey.length != 32) return nil;
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    const uint8_t *bytes = deviceKey.bytes;
    for (NSUInteger i = 0; i < 32; i++) [hex appendFormat:@"%02x", bytes[i]];
    return [self routeViewForOwnDevice:hex];
}

@end

NS_ASSUME_NONNULL_END
