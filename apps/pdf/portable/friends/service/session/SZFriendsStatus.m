// STATUS's codec (SZFriendsStatus.h, ADR 0027 § 1).

#import "service/session/SZFriendsStatus.h"

#import <sodium.h>

const NSUInteger SZFriendsStatusMax = 512;

static const NSUInteger kMeasureBytes = 11, kMeasuredMax = 6, kInterfacesMax = 64;

static void PutU16(NSMutableData *out, uint16_t value) {
    uint8_t bytes[2] = {(uint8_t)(value >> 8), (uint8_t)value};
    [out appendBytes:bytes length:2];
}

static void PutU32(NSMutableData *out, uint32_t value) {
    uint8_t bytes[4] = {(uint8_t)(value >> 24), (uint8_t)(value >> 16), (uint8_t)(value >> 8), (uint8_t)value};
    [out appendBytes:bytes length:4];
}

static uint32_t GetU32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint16_t GetU16(const uint8_t *p) {
    return (uint16_t)(p[0] << 8 | p[1]);
}

static void PutField(NSMutableData *out, uint8_t tag, NSData *value) {
    [out appendBytes:&tag length:1];
    PutU16(out, (uint16_t)value.length);
    [out appendData:value];
}

@implementation SZFriendsStatus

- (instancetype)init {
    if ((self = [super init])) {
        _measured = @[];
        _battery = 255;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    SZFriendsStatus *copy = [[SZFriendsStatus allocWithZone:zone] init];
    copy.seq = _seq;
    copy.flags = _flags;
    copy.wifi = _wifi;
    copy.lan = _lan;
    copy.lan6 = _lan6;
    copy.vpnKind = _vpnKind;
    copy.vpnFlags = _vpnFlags;
    copy.hasNAT = _hasNAT;
    copy.natClass = _natClass;
    copy.natStep = _natStep;
    copy.public4 = _public4;
    copy.measured = _measured;
    copy.battery = _battery;
    copy.vpnInterfaces = _vpnInterfaces;
    return copy;
}

- (BOOL)activeVPN {
    return (_vpnKind == SZFriendsVPNFull || _vpnKind == SZFriendsVPNProxy) && !(_vpnFlags & SZFriendsVPNExcluded);
}

- (BOOL)vpnKeepsOffLAN {
    return (_vpnFlags & SZFriendsVPNKeepsOffLAN) && !(_vpnFlags & SZFriendsVPNExcluded);
}

static BOOL SameData(NSData *a, NSData *b) {
    return a == b || [a isEqualToData:b];
}

- (BOOL)sameRouteFactsAs:(SZFriendsStatus *)other {
    return other != nil && _flags == other.flags && SameData(_wifi, other.wifi) && SameData(_lan, other.lan) &&
           SameData(_lan6, other.lan6) && _vpnKind == other.vpnKind && _vpnFlags == other.vpnFlags &&
           _hasNAT == other.hasNAT && _natClass == other.natClass && _natStep == other.natStep &&
           SameData(_public4, other.public4) && _battery == other.battery &&
           (_vpnInterfaces == other.vpnInterfaces || [_vpnInterfaces isEqualToString:other.vpnInterfaces]);
}

- (NSData *)encodedForOwnDevice:(BOOL)ownDevice {
    NSMutableData *out = [NSMutableData data];
    NSMutableData *value = [NSMutableData data];
    PutU32(value, _seq);
    PutField(out, SZFriendsStatusTagSeq, value);
    value = [NSMutableData data];
    PutU32(value, _flags);
    PutField(out, SZFriendsStatusTagFlags, value);
    if (_wifi.length == 8) PutField(out, SZFriendsStatusTagWiFi, _wifi);
    if (_lan.length == 8) PutField(out, SZFriendsStatusTagLAN, _lan);
    if (_lan6.length == 8) PutField(out, SZFriendsStatusTagLAN6, _lan6);
    if (_vpnKind != SZFriendsVPNNone || _vpnFlags != 0) {
        uint8_t vpn[2] = {_vpnKind, _vpnFlags};
        PutField(out, SZFriendsStatusTagVPN, [NSData dataWithBytes:vpn length:2]);
    }
    if (_hasNAT) {
        uint8_t nat[3] = {_natClass, (uint8_t)((uint16_t)_natStep >> 8), (uint8_t)_natStep};
        PutField(out, SZFriendsStatusTagNAT, [NSData dataWithBytes:nat length:3]);
    }
    if (ownDevice && _public4.length == 4) PutField(out, SZFriendsStatusTagPublic4, _public4);
    if (_measured.count) {
        value = [NSMutableData data];
        for (NSUInteger i = 0; i < MIN(_measured.count, kMeasuredMax); i++) {
            SZFriendsStatusMeasure m;
            [_measured[i] getValue:&m size:sizeof(m)];
            [value appendBytes:&m.route length:1];
            PutU32(value, m.sentPerSecond);
            PutU32(value, m.receivedPerSecond);
            PutU16(value, m.rttMilliseconds);
        }
        PutField(out, SZFriendsStatusTagMeasured, value);
    }
    if (ownDevice) {
        PutField(out, SZFriendsStatusTagBattery, [NSData dataWithBytes:&_battery length:1]);
        NSData *names = [_vpnInterfaces dataUsingEncoding:NSUTF8StringEncoding];
        if (names.length > 0 && names.length <= kInterfacesMax) PutField(out, SZFriendsStatusTagVPNInterfaces, names);
    }
    return out.length <= SZFriendsStatusMax ? out : nil;
}

// The exact size of each known tag; 0 for a variable one.
static BOOL SizeAllowed(uint8_t tag, NSUInteger length) {
    switch ((SZFriendsStatusTag)tag) {
    case SZFriendsStatusTagSeq:
    case SZFriendsStatusTagFlags:
    case SZFriendsStatusTagPublic4: return length == 4;
    case SZFriendsStatusTagWiFi:
    case SZFriendsStatusTagLAN:
    case SZFriendsStatusTagLAN6: return length == 8;
    case SZFriendsStatusTagVPN: return length == 2;
    case SZFriendsStatusTagNAT: return length == 3;
    case SZFriendsStatusTagMeasured: return length % kMeasureBytes == 0 && length <= kMeasureBytes * kMeasuredMax;
    case SZFriendsStatusTagBattery: return length == 1;
    case SZFriendsStatusTagVPNInterfaces: return length <= kInterfacesMax;
    }
    return YES;
}

+ (instancetype)statusWithData:(NSData *)data {
    if (data.length > SZFriendsStatusMax) return nil;
    const uint8_t *bytes = data.bytes;
    NSUInteger offset = 0, length = data.length;
    uint32_t seen[8] = {0}; // one bit per tag
    SZFriendsStatus *status = [[SZFriendsStatus alloc] init];
    while (offset < length) {
        if (length - offset < 3) return nil;
        uint8_t tag = bytes[offset];
        NSUInteger size = GetU16(bytes + offset + 1);
        offset += 3;
        if (size > length - offset) return nil;
        if (seen[tag / 32] & (1u << (tag % 32))) return nil;
        seen[tag / 32] |= 1u << (tag % 32);
        if (!SizeAllowed(tag, size)) return nil;
        const uint8_t *p = bytes + offset;
        NSData *value = [NSData dataWithBytes:p length:size];
        switch ((SZFriendsStatusTag)tag) {
        case SZFriendsStatusTagSeq: status.seq = GetU32(p); break;
        case SZFriendsStatusTagFlags: status.flags = GetU32(p); break;
        case SZFriendsStatusTagWiFi: status.wifi = value; break;
        case SZFriendsStatusTagLAN: status.lan = value; break;
        case SZFriendsStatusTagLAN6: status.lan6 = value; break;
        case SZFriendsStatusTagVPN:
            status.vpnKind = p[0];
            status.vpnFlags = p[1];
            break;
        case SZFriendsStatusTagNAT:
            status.hasNAT = YES;
            status.natClass = p[0];
            status.natStep = (int16_t)GetU16(p + 1);
            break;
        case SZFriendsStatusTagPublic4: status.public4 = value; break;
        case SZFriendsStatusTagMeasured: {
            NSMutableArray<NSValue *> *measured = [NSMutableArray array];
            for (NSUInteger i = 0; i + kMeasureBytes <= size; i += kMeasureBytes) {
                SZFriendsStatusMeasure m = {p[i], GetU32(p + i + 1), GetU32(p + i + 5), GetU16(p + i + 9)};
                [measured addObject:[NSValue valueWithBytes:&m objCType:@encode(SZFriendsStatusMeasure)]];
            }
            status.measured = measured;
            break;
        }
        case SZFriendsStatusTagBattery: status.battery = p[0]; break;
        case SZFriendsStatusTagVPNInterfaces:
            status.vpnInterfaces = [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
            break;
        }
        offset += size;
    }
    return status;
}

@end

NSData *SZFriendsStatusKeyedHash(NSData *h, const char *label, NSData *input) {
    crypto_auth_hmacsha256_state state;
    crypto_auth_hmacsha256_init(&state, h.bytes, h.length);
    crypto_auth_hmacsha256_update(&state, (const unsigned char *)label, strlen(label));
    crypto_auth_hmacsha256_update(&state, input.bytes, input.length);
    unsigned char mac[crypto_auth_hmacsha256_BYTES];
    crypto_auth_hmacsha256_final(&state, mac);
    sodium_memzero(&state, sizeof(state));
    return [NSData dataWithBytes:mac length:8];
}
