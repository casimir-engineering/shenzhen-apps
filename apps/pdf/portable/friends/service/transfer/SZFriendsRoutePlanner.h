// The route planner (ADR 0027 § 2): one pure function from what two devices know about each other and their routes
// to which routes to try, open a lane on, refresh, and what the views show. No I/O and no clock: the caller passes
// `nowMs`. Both helpers evaluate friends/fixtures/routes/planner.json; its `about` is the exact reference.

#import <Foundation/Foundation.h>

#import "service/discovery/SZFriendsDiscovery.h"
#import "service/session/SZFriendsStatus.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SZFriendsPlanWork) {
    SZFriendsPlanWorkIdle = 0,   // an idle session, a sighting: 10 s
    SZFriendsPlanWorkOpen = 1,   // their conversation open in a view: 1 s
    SZFriendsPlanWorkMoving = 2, // a transfer or pull moving, bytes awaited, deliverables queued: 0.5 s
};

typedef NS_ENUM(NSInteger, SZFriendsPlanDialer) {
    SZFriendsPlanDialerNone = 0,
    SZFriendsPlanDialerUs,
    SZFriendsPlanDialerThem,
    SZFriendsPlanDialerEither,
};

typedef NS_ENUM(NSInteger, SZFriendsPlanPath) {
    SZFriendsPlanPathNone = 0, // no Internet try or route, or no VPN here
    SZFriendsPlanPathAround,
    SZFriendsPlanPathThrough,
};

// Why a candidate route cannot work now.
typedef NS_ENUM(NSInteger, SZFriendsPlanBlock) {
    SZFriendsPlanBlockNone = 0,
    SZFriendsPlanBlockOurVPNLAN,      // our_vpn_lan
    SZFriendsPlanBlockPeerVPNLAN,     // peer_vpn_lan
    SZFriendsPlanBlockDirectWiFiRule, // direct_wifi_rule (ADR 0022)
    SZFriendsPlanBlockHostUnreachable,
    SZFriendsPlanBlockNoInternetHere,
    SZFriendsPlanBlockNoInternetThere,
    SZFriendsPlanBlockBluetoothOffHere,
    SZFriendsPlanBlockBluetoothOffThere,
};
NSString *SZFriendsPlanBlockName(SZFriendsPlanBlock block); // the fixture's names ("peer_vpn_lan")

// One route's try state. A route with no entry was never tried.
@interface SZFriendsRouteTry : NSObject <NSCopying>
@property(nonatomic) BOOL trying;
@property(nonatomic) BOOL ended;         // a try ended at endedMs
@property(nonatomic) double endedMs;
@property(nonatomic) NSUInteger failures;
@property(nonatomic) BOOL changed;       // its inputs changed since that try
@property(nonatomic) NSUInteger aroundFailures; // Internet only: tries around our VPN that failed
@end

@interface SZFriendsPlanInputs : NSObject
@property(nonatomic) BOOL ownDevice;
@property(nonatomic, strong) SZFriendsStatus *local;
@property(nonatomic, strong, nullable) SZFriendsStatus *peer; // nil: a released helper
// Fresh sightings, one bit per SZFriendsRouteMethod (1 << method): LAN, peer-to-peer Wi-Fi, Bluetooth.
@property(nonatomic) uint32_t sightings;
@property(nonatomic) SZFriendsPlanWork work;
@property(nonatomic) SZFriendsRouteMethod liveRoute; // None when no session
@property(nonatomic) double liveMbit;
// The session's lanes: SZFriendsRouteMethod NSNumbers, and their rates in Mbit/s.
@property(nonatomic, copy) NSArray<NSNumber *> *laneRoutes;
@property(nonatomic, copy) NSDictionary<NSNumber *, SZFriendsRouteTry *> *tries; // by SZFriendsRouteMethod
@property(nonatomic) BOOL hostReachable;
@property(nonatomic) BOOL bluetoothLaneTried; // a Bluetooth lane dial ended at bluetoothLaneEndedMs
@property(nonatomic) double bluetoothLaneEndedMs;
@property(nonatomic) BOOL laneWanted; // the scheduler asked for a lane (event lane_wanted)
@property(nonatomic) double nowMs;
@end

@interface SZFriendsRoutePlan : NSObject
@property(nonatomic) double nextEvalMs;
@property(nonatomic) NSInteger sameNetwork; // 1 yes, 0 no, -1 unknown
@property(nonatomic, copy) NSDictionary<NSNumber *, NSNumber *> *blocked; // route -> SZFriendsPlanBlock
@property(nonatomic, copy) NSArray<NSNumber *> *tryRoutes;                // rank order
@property(nonatomic, copy) NSArray<NSNumber *> *refresh;
@property(nonatomic, copy) NSArray<NSNumber *> *lanes;
@property(nonatomic) SZFriendsPlanDialer laneDialer;
@property(nonatomic) BOOL relay;
@property(nonatomic) SZFriendsPlanPath path;
@property(nonatomic, copy) NSArray<NSNumber *> *carried;
@property(nonatomic) BOOL vpnReported; // carried holds an Internet or relay route
@property(nonatomic) BOOL vpnOurs;
@property(nonatomic) BOOL vpnTheirs;
// What the log says of it; equal descriptions are the same plan.
@property(nonatomic, readonly) NSString *summary;
@end

SZFriendsRoutePlan *SZFriendsPlanRoutes(SZFriendsPlanInputs *inputs);
// The fixture's names: lan, p2p_wifi, internet, bluetooth, relay; nil for None.
NSString *_Nullable SZFriendsPlanRouteName(SZFriendsRouteMethod route);

NS_ASSUME_NONNULL_END
