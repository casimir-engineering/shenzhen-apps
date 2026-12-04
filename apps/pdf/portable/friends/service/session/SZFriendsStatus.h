// STATUS (ADR 0027 § 1): what two devices tell each other so each can plan its routes. It travels as field 57 of a
// PING (SZFriendsFieldStatus), a nested `tag:u8 len:u16be value` list in its own tag space, at most
// SZFriendsStatusMax bytes. The Rust core's szfriends-wire status module encodes the same bytes.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern const NSUInteger SZFriendsStatusMax; // 512

typedef NS_OPTIONS(uint32_t, SZFriendsStatusFlags) {
    SZFriendsStatusWiFi = 1u << 0,                 // associated to a Wi-Fi network
    SZFriendsStatusEthernet = 1u << 1,
    SZFriendsStatusInternet = 1u << 2,             // the default network is validated, or the host checked in
    SZFriendsStatusBluetoothOn = 1u << 3,
    SZFriendsStatusBluetoothAdvertising = 1u << 4,
    SZFriendsStatusBluetoothScan = 1u << 5,        // can scan and dial over Bluetooth now
    SZFriendsStatusMetered = 1u << 6,
    SZFriendsStatusCellular = 1u << 7,
    SZFriendsStatusLowPower = 1u << 8,
    SZFriendsStatusBackground = 1u << 9,           // phones only
    SZFriendsStatusDirectWiFi = 1u << 10,          // ADR 0022's bit 6, live
    SZFriendsStatusCharging = 1u << 11,            // on mains power or charging
    SZFriendsStatusBluetoothSeesYou = 1u << 12,    // sees the recipient over Bluetooth now (sent with bit 13)
    SZFriendsStatusBluetoothDials = 1u << 13,      // dials Bluetooth lanes itself, at a faster interval (a phone)
};

typedef NS_ENUM(uint8_t, SZFriendsVPNKind) {
    SZFriendsVPNNone = 0,
    SZFriendsVPNFull = 1,  // a tunnel holds the default route
    SZFriendsVPNSplit = 2, // a tunnel holds only some routes
    SZFriendsVPNProxy = 3, // a proxy TUN such as sing-box
};

typedef NS_OPTIONS(uint8_t, SZFriendsVPNFlags) {
    SZFriendsVPNBypassable = 1 << 0, // this app may bind the physical interface
    SZFriendsVPNKeepsOffLAN = 1 << 1,
    SZFriendsVPNAround = 1 << 2,     // this app's direct Internet connections go around it now
    SZFriendsVPNExcluded = 1 << 3,   // this app is excluded from it
};

typedef NS_ENUM(uint8_t, SZFriendsStatusTag) {
    SZFriendsStatusTagSeq = 1,
    SZFriendsStatusTagFlags = 2,
    SZFriendsStatusTagWiFi = 3,
    SZFriendsStatusTagLAN = 4,
    SZFriendsStatusTagLAN6 = 5,
    SZFriendsStatusTagVPN = 6,
    SZFriendsStatusTagNAT = 7,
    SZFriendsStatusTagPublic4 = 8,       // own devices only
    SZFriendsStatusTagMeasured = 9,
    SZFriendsStatusTagBattery = 10,      // own devices only
    SZFriendsStatusTagVPNInterfaces = 11, // own devices only
};

// One route's last 10 s as the scheduler measured it.
typedef struct {
    uint8_t route; // SZFriendsRouteMethod wire number
    uint32_t sentPerSecond;
    uint32_t receivedPerSecond;
    uint16_t rttMilliseconds;
} SZFriendsStatusMeasure;

@interface SZFriendsStatus : NSObject <NSCopying>
@property(nonatomic) uint32_t seq;
@property(nonatomic) SZFriendsStatusFlags flags;
// The 8-byte keyed hashes (SZFriendsStatusKeyedHash); nil when unknown.
@property(nonatomic, copy, nullable) NSData *wifi;
@property(nonatomic, copy, nullable) NSData *lan;
@property(nonatomic, copy, nullable) NSData *lan6;
@property(nonatomic) SZFriendsVPNKind vpnKind;
@property(nonatomic) SZFriendsVPNFlags vpnFlags;
@property(nonatomic) BOOL hasNAT;
@property(nonatomic) uint8_t natClass; // 0 unknown, 1 endpoint-independent, 2 per destination
@property(nonatomic) int16_t natStep;
@property(nonatomic, copy, nullable) NSData *public4; // 4 bytes, network order
// SZFriendsStatusMeasure values, at most 6.
@property(nonatomic, copy) NSArray<NSValue *> *measured;
@property(nonatomic) uint8_t battery; // percent, 255 unknown
@property(nonatomic, copy, nullable) NSString *vpnInterfaces;

// A VPN that carries this app's traffic: full or proxy, and the app not excluded (ADR 0027 rule 7).
@property(nonatomic, readonly) BOOL activeVPN;
// The VPN keeps this app off the LAN (and the app is not excluded from it).
@property(nonatomic, readonly) BOOL vpnKeepsOffLAN;

// The wire value: own-device-only fields (public4, battery, VPN interfaces) only when `ownDevice`. Nil if it would
// exceed SZFriendsStatusMax (it never does with the limits above).
- (nullable NSData *)encodedForOwnDevice:(BOOL)ownDevice;
// Nil for a malformed value: over SZFriendsStatusMax, a length that runs past the end, a duplicate tag, or a known
// tag of the wrong size. Unknown tags are skipped.
+ (nullable instancetype)statusWithData:(NSData *)data;
// Every field but seq and measured equal: what "the status changed" compares.
- (BOOL)sameRouteFactsAs:(nullable SZFriendsStatus *)other;
@end

// HMAC-SHA-256 keyed by the session's handshake hash `h` over `label` (ASCII, no terminator) followed by `input`; the
// first 8 bytes. Labels: "szf-net-wifi" (SSID bytes), "szf-net-lan" (IPv4 network address, prefix length u8, gateway
// address), "szf-net-lan6" (the first 8 bytes of the first global IPv6 address).
NSData *SZFriendsStatusKeyedHash(NSData *h, const char *label, NSData *input);

NS_ASSUME_NONNULL_END
