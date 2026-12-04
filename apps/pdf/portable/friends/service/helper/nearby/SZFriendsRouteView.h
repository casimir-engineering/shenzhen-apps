// What the views show of a friend's or own device's routes (ADR 0027 § 4, PROTOCOL.md § Shared objects, Route
// `carried`, `vpn` and `moving`), from the route planner's latest plan for them (+Routes) and the route meter's
// sessions moving file bytes now (SZFriendsRouteMeter). Read on the helper's queue.

#import <Foundation/Foundation.h>

#import "service/helper/nearby/SZFriendsNearbyService.h"

NS_ASSUME_NONNULL_BEGIN

@interface SZFriendsRouteView : NSObject
// The routes carrying data now, as SZFriendsRouteMethod NSNumbers: the session's first, then its lanes'.
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *carried;
// For an Internet or relay route among them (hasVPN): whether it goes through this side's VPN, and the other side's.
@property(nonatomic, readonly) BOOL hasVPN;
@property(nonatomic, readonly) BOOL vpnOurs;
@property(nonatomic, readonly) BOOL vpnTheirs;
// The routes that moved file bytes with them in the last moments, and which way: only these icons are coloured.
@property(nonatomic, copy, nullable) NSArray<NSNumber *> *moving;
@property(nonatomic) BOOL movingSending;
@property(nonatomic) BOOL movingReceiving;
- (instancetype)initWithCarried:(NSArray<NSNumber *> *)carried
                         hasVPN:(BOOL)hasVPN
                        vpnOurs:(BOOL)vpnOurs
                      vpnTheirs:(BOOL)vpnTheirs NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface SZFriendsNearbyService (RouteView)
// Nil while no plan exists for them (no session, sighting or online attempt).
- (nullable SZFriendsRouteView *)routeViewForConversation:(NSString *)conversationID;
// One of the person's own devices, by its identity key in hex (64 digits, either case).
- (nullable SZFriendsRouteView *)routeViewForOwnDevice:(NSString *)deviceKeyHex;
// The same, by the identity key's 32 bytes.
- (nullable SZFriendsRouteView *)routeViewForDevice:(NSData *)deviceKey;
@end

NS_ASSUME_NONNULL_END
