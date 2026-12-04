// Which way a friend's direct connection takes under a VPN or TUN proxy, per network (ADR 0027 rule 6): around it
// on the physical interface, unless going around failed twice on this network since the inputs last changed (a VPN
// that forbids going around, includeAllNetworks or a kill switch, drops every packet of a socket kept there); then
// through it by the default route until the planner says the inputs changed (SZFriendsOnlineForgetAroundFailures).

#import "service/online/transport/SZFriendsOnlineTransportInternal.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>

// Networks remembered at most; the oldest goes first.
static const NSUInteger kNetworksMax = 32;
// Failures around a tunnel after which connections go through it (ADR 0027 rule 6).
static const NSUInteger kAroundFailuresMax = 2;

@implementation SZFriendsOnlineTunnelMemory {
    NSMutableDictionary<NSString *, NSNumber *> *_aroundFailures;
    NSMutableArray<NSString *> *_order; // oldest first
}

+ (instancetype)sharedMemory {
    static SZFriendsOnlineTunnelMemory *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[self alloc] init];
    });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _aroundFailures = [NSMutableDictionary dictionary];
        _order = [NSMutableArray array];
    }
    return self;
}

- (BOOL)goesAroundOnNetwork:(NSString *)network {
    return [self aroundFailuresOnNetwork:network] < kAroundFailuresMax;
}

- (NSUInteger)aroundFailuresOnNetwork:(NSString *)network {
    @synchronized(self) {
        return _aroundFailures[network].unsignedIntegerValue;
    }
}

- (void)network:(NSString *)network wentAround:(BOOL)around connected:(BOOL)connected {
    if (!around) return; // through the VPN says nothing about the way around it
    @synchronized(self) {
        if (_aroundFailures[network] == nil) {
            [_order addObject:network];
            if (_order.count > kNetworksMax) {
                [_aroundFailures removeObjectForKey:_order.firstObject];
                [_order removeObjectAtIndex:0];
            }
        }
        _aroundFailures[network] = @(connected ? 0 : _aroundFailures[network].unsignedIntegerValue + 1);
    }
}

- (void)forgetFailures {
    @synchronized(self) {
        [_aroundFailures removeAllObjects];
        [_order removeAllObjects];
    }
}

@end

// The network the next direct connection to a friend would be kept around a tunnel on, nil when none holds the route
// or nothing goes around it.
static NSString *CurrentTunnelNetwork(void) {
    NSString *around = SZFriendsOnlineInterfaceAroundTunnel();
    return around ? SZFriendsOnlineTunnelNetwork(around, SZFriendsOnlineReadDefaultRoutes().ipv4) : nil;
}

NSUInteger SZFriendsOnlineAroundFailuresHere(void) {
    NSString *network = CurrentTunnelNetwork();
    return network ? [[SZFriendsOnlineTunnelMemory sharedMemory] aroundFailuresOnNetwork:network] : 0;
}

void SZFriendsOnlineForgetAroundFailures(void) {
    [[SZFriendsOnlineTunnelMemory sharedMemory] forgetFailures];
}

NSString *SZFriendsOnlineCurrentAroundInterface(void) {
    NSString *around = SZFriendsOnlineInterfaceAroundTunnel();
    if (around == nil) return nil;
    NSString *network = SZFriendsOnlineTunnelNetwork(around, SZFriendsOnlineReadDefaultRoutes().ipv4);
    return network == nil || [[SZFriendsOnlineTunnelMemory sharedMemory] goesAroundOnNetwork:network] ? around : nil;
}

NSString *SZFriendsOnlineTunnelNetwork(NSString *around, const char *tunnel) {
    struct ifaddrs *list = NULL;
    if (around == nil || getifaddrs(&list) != 0) return nil;
    NSString *subnet = nil;
    for (const struct ifaddrs *entry = list; entry != NULL && subnet == nil; entry = entry->ifa_next) {
        if (entry->ifa_addr == NULL || entry->ifa_netmask == NULL || entry->ifa_addr->sa_family != AF_INET ||
            entry->ifa_name == NULL || strcmp(entry->ifa_name, around.UTF8String) != 0) {
            continue;
        }
        struct in_addr address = ((const struct sockaddr_in *)(const void *)entry->ifa_addr)->sin_addr;
        struct in_addr mask = ((const struct sockaddr_in *)(const void *)entry->ifa_netmask)->sin_addr;
        struct in_addr network = {address.s_addr & mask.s_addr};
        char text[INET_ADDRSTRLEN];
        if (inet_ntop(AF_INET, &network, text, sizeof text) == NULL) continue;
        subnet = [NSString stringWithFormat:@"%s/%d", text, __builtin_popcount(ntohl(mask.s_addr))];
    }
    freeifaddrs(list);
    if (subnet == nil) return nil;
    return [NSString stringWithFormat:@"%@ %@ under %s", around, subnet, tunnel != NULL && tunnel[0] ? tunnel : "?"];
}
