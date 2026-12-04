// What the views show of a pair's routes (ADR 0027 rule 7; the Rust core's service/route_view.rs): the routes carrying
// data now, the session's first, then its lanes', and whether a carried Internet or relay route goes through this
// side's VPN or the other side's.

#import <Foundation/Foundation.h>

#import "service/helper/nearby/SZFriendsNearbyService.h"

NS_ASSUME_NONNULL_BEGIN

@interface SZFriendsRouteView : NSObject
// SZFriendsRouteMethod numbers, each once; empty without a live session.
@property(nonatomic, copy) NSArray<NSNumber *> *carried;
// A carried Internet or relay route goes through a VPN: this side's (`vpnOurs`), the other side's (`vpnTheirs`).
@property(nonatomic) BOOL hasVPN;
@property(nonatomic) BOOL vpnOurs;
@property(nonatomic) BOOL vpnTheirs;
@end

@interface SZFriendsNearbyService (RouteView)
// A friend's conversation (its live session and that session's lanes).
- (SZFriendsRouteView *)routeViewForConversation:(NSString *)conversationID;
// Another of the person's own devices, by its key (its live sync session and that session's lanes).
- (SZFriendsRouteView *)routeViewForDevice:(NSData *)deviceKey;
@end

NS_ASSUME_NONNULL_END
