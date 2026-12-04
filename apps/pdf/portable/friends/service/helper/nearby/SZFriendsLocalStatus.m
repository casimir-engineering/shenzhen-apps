// This Mac's side of STATUS (SZFriendsLocalStatus.h). Wi-Fi through CoreWLAN's state (no scan, no prompt), the
// default path through Network.framework, gateways from the routing table, addresses from getifaddrs, power from
// IOKit's power sources. A VPN is told by the routes: a tunnel interface holding the route toward the Internet is a
// full tunnel, or a proxy TUN when its address is in sing-box's or Clash's ranges (198.18.0.0/15, 172.19.0.0/16); a
// tunnel with an IPv4 address that holds no such route is a split tunnel. This app may go around it when the
// physical interface beneath has a route of its own, and does now unless that failed twice on this network (the
// transport's tunnel memory); the VPN keeps it off the LAN when the LAN's gateway is routed through the tunnel.

#import "service/helper/nearby/SZFriendsLocalStatus.h"

#import <CoreWLAN/CoreWLAN.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>
#import <Network/Network.h>

#import "service/online/SZFriendsOnlineTransport.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/route.h>
#include <netinet/in.h>
#include <notify.h>
#include <sys/sysctl.h>

static BOOL IsTunnel(const char *name) {
    static const char *const tunnels[] = {"utun", "ipsec", "ppp", "tun", "tap", "wg"};
    for (size_t i = 0; i < sizeof tunnels / sizeof tunnels[0]; i++) {
        if (strncmp(name, tunnels[i], strlen(tunnels[i])) == 0) return YES;
    }
    return NO;
}

// Each interface's default gateway (IPv4), by interface name, from the routing table's default routes, the scoped ones
// (one per interface, kept while a VPN holds the unscoped route) included.
static NSDictionary<NSString *, NSNumber *> *DefaultGateways(void) {
    int mib[6] = {CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_GATEWAY};
    size_t length = 0;
    if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0 || length == 0) return @{};
    NSMutableData *buffer = [NSMutableData dataWithLength:length + 1024];
    length = buffer.length;
    if (sysctl(mib, 6, buffer.mutableBytes, &length, NULL, 0) != 0) return @{};
    NSMutableDictionary<NSString *, NSNumber *> *gateways = [NSMutableDictionary dictionary];
    const uint8_t *cursor = buffer.bytes, *end = cursor + length;
    while (cursor + sizeof(struct rt_msghdr) <= end) {
        const struct rt_msghdr *header = (const struct rt_msghdr *)(const void *)cursor;
        if (header->rtm_msglen == 0 || cursor + header->rtm_msglen > end) break;
        const uint8_t *at = cursor + sizeof *header, *stop = cursor + header->rtm_msglen;
        const struct sockaddr *addresses[RTAX_MAX] = {NULL};
        for (int bit = 0; bit < RTAX_MAX && at < stop; bit++) {
            if (!(header->rtm_addrs & (1 << bit))) continue;
            const struct sockaddr *address = (const struct sockaddr *)(const void *)at;
            addresses[bit] = address;
            at += address->sa_len > 0 ? (address->sa_len + 3u) & ~3u : sizeof(uint32_t);
        }
        const struct sockaddr *destination = addresses[RTAX_DST], *gateway = addresses[RTAX_GATEWAY];
        const struct sockaddr *mask = addresses[RTAX_NETMASK];
        BOOL toAny = destination != NULL && destination->sa_family == AF_INET &&
                     ((const struct sockaddr_in *)(const void *)destination)->sin_addr.s_addr == 0;
        // A default route's mask is empty, or all zero.
        if (toAny && mask != NULL && mask->sa_len > offsetof(struct sockaddr_in, sin_addr)) {
            const struct sockaddr_in *bits = (const struct sockaddr_in *)(const void *)mask;
            size_t available = mask->sa_len - offsetof(struct sockaddr_in, sin_addr);
            uint32_t value = 0;
            memcpy(&value, &bits->sin_addr, MIN(available, sizeof value));
            toAny = value == 0;
        }
        char name[IF_NAMESIZE];
        if (toAny && gateway != NULL && gateway->sa_family == AF_INET && if_indextoname(header->rtm_index, name)) {
            NSString *key = @(name);
            uint32_t address = ((const struct sockaddr_in *)(const void *)gateway)->sin_addr.s_addr;
            if (gateways[key] == nil) gateways[key] = @(address);
        }
        cursor += header->rtm_msglen;
    }
    return gateways;
}

@implementation SZFriendsLocalStatus {
    dispatch_queue_t _queue;
    void (^_onChange)(void);
    nw_path_monitor_t _monitor, _wired;
    BOOL _pathSatisfied, _pathExpensive, _wiredSatisfied;
    int _networkToken, _powerToken;
    id _lowPowerObserver;
    BOOL _refreshScheduled, _stopped;
    NSDictionary *_facts;
}

- (instancetype)initWithQueue:(dispatch_queue_t)queue onChange:(void (^)(void))onChange {
    if ((self = [super init])) {
        _queue = queue;
        _onChange = [onChange copy];
        _battery = 255;
        _summary = @"";
        _networkToken = _powerToken = NOTIFY_TOKEN_INVALID;
        __weak SZFriendsLocalStatus *weakSelf = self;
        _monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(_monitor, queue);
        nw_path_monitor_set_update_handler(_monitor, ^(nw_path_t path) {
            SZFriendsLocalStatus *strongSelf = weakSelf;
            if (strongSelf == nil) return;
            strongSelf->_pathSatisfied = nw_path_get_status(path) == nw_path_status_satisfied;
            strongSelf->_pathExpensive = nw_path_is_expensive(path) || nw_path_is_constrained(path);
            [strongSelf scheduleRefresh];
        });
        nw_path_monitor_start(_monitor);
        _wired = nw_path_monitor_create_with_type(nw_interface_type_wired);
        nw_path_monitor_set_queue(_wired, queue);
        nw_path_monitor_set_update_handler(_wired, ^(nw_path_t path) {
            SZFriendsLocalStatus *strongSelf = weakSelf;
            if (strongSelf == nil) return;
            strongSelf->_wiredSatisfied = nw_path_get_status(path) == nw_path_status_satisfied;
            [strongSelf scheduleRefresh];
        });
        nw_path_monitor_start(_wired);
        notify_handler_t handler = ^(int __unused token) { [weakSelf scheduleRefresh]; };
        notify_register_dispatch("com.apple.system.config.network_change", &_networkToken, queue, handler);
        notify_register_dispatch(kIOPSNotifyPowerSource, &_powerToken, queue, handler);
        _lowPowerObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:NSProcessInfoPowerStateDidChangeNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *__unused note) {
                        SZFriendsLocalStatus *strongSelf = weakSelf;
                        if (strongSelf) dispatch_async(strongSelf->_queue, ^{ [weakSelf scheduleRefresh]; });
                    }];
        [self scheduleRefresh];
    }
    return self;
}

- (void)stop {
    if (_stopped) return;
    _stopped = YES;
    nw_path_monitor_cancel(_monitor);
    nw_path_monitor_cancel(_wired);
    if (_networkToken != NOTIFY_TOKEN_INVALID) notify_cancel(_networkToken);
    if (_powerToken != NOTIFY_TOKEN_INVALID) notify_cancel(_powerToken);
    _networkToken = _powerToken = NOTIFY_TOKEN_INVALID;
    if (_lowPowerObserver) [NSNotificationCenter.defaultCenter removeObserver:_lowPowerObserver];
    _lowPowerObserver = nil;
}

- (void)dealloc {
    [self stop];
}

// Several changes usually come together (a network change is a path update, a notification and more): one read.
- (void)scheduleRefresh {
    if (_refreshScheduled || _stopped) return;
    _refreshScheduled = YES;
    __weak SZFriendsLocalStatus *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), _queue, ^{
        SZFriendsLocalStatus *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        strongSelf->_refreshScheduled = NO;
        [strongSelf refresh];
    });
}

- (void)refresh {
    if (_stopped) return;
    CWInterface *wifi = [CWWiFiClient sharedWiFiClient].interface;
    BOOL onWiFi = wifi.powerOn && wifi.serviceActive;
    NSString *wifiName = onWiFi ? wifi.interfaceName : nil;
    SZFriendsStatusFlags flags = 0;
    if (onWiFi) flags |= SZFriendsStatusWiFi;
    if (_wiredSatisfied) flags |= SZFriendsStatusEthernet;
    if (_pathSatisfied) flags |= SZFriendsStatusInternet;
    if (_pathExpensive) flags |= SZFriendsStatusMetered;
    if (NSProcessInfo.processInfo.lowPowerModeEnabled) flags |= SZFriendsStatusLowPower;
    uint8_t battery = 255;
    BOOL mains = YES;
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (info != NULL) {
        CFStringRef providing = IOPSGetProvidingPowerSourceType(info);
        mains = providing == NULL || CFStringCompare(providing, CFSTR(kIOPSACPowerValue), 0) == kCFCompareEqualTo;
        CFArrayRef sources = IOPSCopyPowerSourcesList(info);
        for (CFIndex i = 0; sources != NULL && i < CFArrayGetCount(sources); i++) {
            NSDictionary *source = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(sources, i));
            if (![source[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType]) continue;
            double now = [source[@kIOPSCurrentCapacityKey] doubleValue], max = [source[@kIOPSMaxCapacityKey] doubleValue];
            if (max > 0) battery = (uint8_t)MIN(100.0, round(100.0 * now / max));
            break;
        }
        if (sources != NULL) CFRelease(sources);
        CFRelease(info);
    }
    if (mains) flags |= SZFriendsStatusCharging;

    // The physical interface the LAN is on: Wi-Fi first, else the first other with a default gateway of its own.
    NSDictionary<NSString *, NSNumber *> *gateways = DefaultGateways();
    NSString *physical = nil;
    if (wifiName != nil) physical = wifiName;
    NSArray<NSString *> *names = [gateways.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSNumericSearch];
    }];
    for (NSString *name in names) {
        if (physical == nil && SZFriendsOnlineInterfaceMayOfferHostCandidates(name.UTF8String)) physical = name;
    }
    NSData *lanInput = nil, *lan6Input = nil;
    NSMutableOrderedSet<NSString *> *tunnelNames = [NSMutableOrderedSet orderedSet];
    NSMutableDictionary<NSString *, NSNumber *> *tunnelIPv4 = [NSMutableDictionary dictionary];
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) == 0) {
        for (const struct ifaddrs *entry = list; entry != NULL; entry = entry->ifa_next) {
            if (entry->ifa_addr == NULL || entry->ifa_name == NULL) continue;
            if ((entry->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) continue;
            int family = entry->ifa_addr->sa_family;
            NSString *name = @(entry->ifa_name);
            if (IsTunnel(entry->ifa_name)) {
                // macOS keeps utun interfaces of its own with only link-local IPv6: not a VPN.
                if (family == AF_INET) {
                    [tunnelNames addObject:name];
                    tunnelIPv4[name] = @(((const struct sockaddr_in *)(const void *)entry->ifa_addr)->sin_addr.s_addr);
                } else if (family == AF_INET6) {
                    const struct in6_addr *six = &((const struct sockaddr_in6 *)(const void *)entry->ifa_addr)->sin6_addr;
                    if ((six->s6_addr[0] & 0xe0) == 0x20) [tunnelNames addObject:name];
                }
                continue;
            }
            if (![name isEqualToString:physical]) continue;
            if (family == AF_INET && lanInput == nil && entry->ifa_netmask != NULL) {
                uint32_t address = ((const struct sockaddr_in *)(const void *)entry->ifa_addr)->sin_addr.s_addr;
                uint32_t mask = ((const struct sockaddr_in *)(const void *)entry->ifa_netmask)->sin_addr.s_addr;
                uint32_t network = address & mask, gateway = gateways[name].unsignedIntValue;
                uint8_t prefix = (uint8_t)__builtin_popcount(mask);
                NSMutableData *input = [NSMutableData dataWithBytes:&network length:4]; // network order, as on the wire
                [input appendBytes:&prefix length:1];
                [input appendBytes:&gateway length:4];
                lanInput = input;
            } else if (family == AF_INET6 && lan6Input == nil) {
                const struct in6_addr *six = &((const struct sockaddr_in6 *)(const void *)entry->ifa_addr)->sin6_addr;
                if ((six->s6_addr[0] & 0xe0) == 0x20) lan6Input = [NSData dataWithBytes:six->s6_addr length:8];
            }
        }
        freeifaddrs(list);
    }

    // The VPN, from the routes.
    SZFriendsOnlineDefaultRoutes routes = SZFriendsOnlineReadDefaultRoutes();
    NSString *holder = routes.ipv4[0] != '\0' && IsTunnel(routes.ipv4) ? @(routes.ipv4) : nil;
    SZFriendsVPNKind kind = SZFriendsVPNNone;
    SZFriendsVPNFlags vpnFlags = 0;
    if (holder != nil) {
        uint32_t address = ntohl(tunnelIPv4[holder].unsignedIntValue);
        BOOL proxy = (address & 0xfffe0000u) == 0xc6120000u || (address & 0xffff0000u) == 0xac130000u;
        kind = proxy ? SZFriendsVPNProxy : SZFriendsVPNFull;
        if (SZFriendsOnlineInterfaceAroundTunnel() != nil) vpnFlags |= SZFriendsVPNBypassable;
        if (SZFriendsOnlineCurrentAroundInterface() != nil) vpnFlags |= SZFriendsVPNAround;
    } else if (tunnelIPv4.count > 0) {
        kind = SZFriendsVPNSplit;
    }
    if (kind != SZFriendsVPNNone && lanInput.length == 9) {
        uint32_t gateway;
        [lanInput getBytes:&gateway range:NSMakeRange(5, 4)];
        char text[INET_ADDRSTRLEN];
        struct in_addr in = {.s_addr = gateway};
        NSString *through = gateway != 0 && inet_ntop(AF_INET, &in, text, sizeof text)
                                ? SZFriendsOnlineRouteInterfaceTo(@(text))
                                : nil;
        if (through != nil && IsTunnel(through.UTF8String)) vpnFlags |= SZFriendsVPNKeepsOffLAN;
    }
    NSString *interfaces = tunnelNames.count ? [tunnelNames.array componentsJoinedByString:@","] : nil;

    NSData *ssid = onWiFi ? wifi.ssidData : nil;
    NSDictionary *facts = @{
        @"flags" : @(flags), @"ssid" : ssid ?: [NSNull null], @"lan" : lanInput ?: [NSNull null],
        @"lan6" : lan6Input ?: [NSNull null], @"kind" : @(kind), @"vpnFlags" : @(vpnFlags),
        @"interfaces" : interfaces ?: [NSNull null], @"battery" : @(battery),
    };
    if ([facts isEqualToDictionary:_facts]) return;
    _facts = facts;
    _flags = flags;
    _ssid = ssid.length ? ssid : nil;
    _lanInput = lanInput;
    _lan6Input = lan6Input;
    _vpnKind = kind;
    _vpnFlags = vpnFlags;
    _vpnInterfaces = interfaces;
    _battery = battery;
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    if (flags & SZFriendsStatusWiFi) [words addObject:_ssid ? @"wifi" : @"wifi (name hidden)"];
    if (flags & SZFriendsStatusEthernet) [words addObject:@"ethernet"];
    [words addObject:(flags & SZFriendsStatusInternet) ? @"internet" : @"no internet"];
    if (flags & SZFriendsStatusMetered) [words addObject:@"metered"];
    if (flags & SZFriendsStatusLowPower) [words addObject:@"low power"];
    if (!(flags & SZFriendsStatusCharging)) [words addObject:@"on battery"];
    if (kind != SZFriendsVPNNone) {
        static NSString *const kinds[] = {@"none", @"full", @"split", @"proxy"};
        NSMutableArray<NSString *> *notes = [NSMutableArray array];
        if (vpnFlags & SZFriendsVPNBypassable) [notes addObject:@"bypassable"];
        if (vpnFlags & SZFriendsVPNAround) [notes addObject:@"around"];
        if (vpnFlags & SZFriendsVPNKeepsOffLAN) [notes addObject:@"keeps off the LAN"];
        [words addObject:[NSString stringWithFormat:@"vpn %@%@ on %@", kinds[kind],
                                                    notes.count ? [NSString stringWithFormat:@" (%@)", [notes componentsJoinedByString:@", "]] : @"",
                                                    holder ?: interfaces]];
    }
    _summary = [words componentsJoinedByString:@", "];
    if (_onChange) _onChange();
}

@end
