// This Mac's side of STATUS (ADR 0027 § 1): its networks, VPN and power as the route planner needs them, read without
// any new permission (the Wi-Fi network's name only when macOS already lets the helper read it) and read again on a
// network, power or low power mode change. Bluetooth and direct Wi-Fi come from the nearby service, which owns those
// adapters; the network hashes are made per session from the raw inputs here (SZFriendsStatusKeyedHash).

#import <Foundation/Foundation.h>

#import "service/session/SZFriendsStatus.h"

NS_ASSUME_NONNULL_BEGIN

@interface SZFriendsLocalStatus : NSObject
// `onChange` runs on `queue` after a read found any fact below changed.
- (instancetype)initWithQueue:(dispatch_queue_t)queue onChange:(void (^)(void))onChange NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (void)stop;
// Reads everything again now (on the queue); `onChange` when something changed.
- (void)refresh;

// Wi-Fi, Ethernet, Internet (the system's default path is satisfied), metered (expensive or constrained), low power
// mode, charging (on mains power). Never background: a Mac is not a phone.
@property(nonatomic, readonly) SZFriendsStatusFlags flags;
// The hash inputs, nil when unknown: the SSID's bytes; the physical interface's IPv4 network address, prefix length
// and gateway (0.0.0.0 when it has none), 9 bytes; the first 8 bytes of its first global IPv6 address.
@property(nonatomic, readonly, nullable) NSData *ssid;
@property(nonatomic, readonly, nullable) NSData *lanInput;
@property(nonatomic, readonly, nullable) NSData *lan6Input;
@property(nonatomic, readonly) SZFriendsVPNKind vpnKind;
@property(nonatomic, readonly) SZFriendsVPNFlags vpnFlags;
@property(nonatomic, readonly, nullable) NSString *vpnInterfaces;
@property(nonatomic, readonly) uint8_t battery; // percent, 255 without a battery
// For helper.log, when it changes: "wifi, internet, vpn proxy (bypassable, around) on utun4".
@property(nonatomic, readonly) NSString *summary;
@end

NS_ASSUME_NONNULL_END
