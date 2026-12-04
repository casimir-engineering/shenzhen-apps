// The radio's central side (SZFriendsCoreBluetoothRadio+Central.m): scanning for the Friends service, reading a
// device's presence (connect, discover, read, disconnect) and opening its L2CAP channels, each within kRadioTimeout.

#include "bluetooth_internal.h"

void SZFRadioCentralLoaded(void) {}

@implementation SZFRadio (Central)

- (void)startScanning {
    _wantScanning = YES;
    if (_central.state != CBManagerStatePoweredOn) return;
    [_central scanForPeripheralsWithServices:@[ UUID(kServiceUUID), UUID(kPublicUUID) ]
                                     options:@{CBCentralManagerScanOptionAllowDuplicatesKey : @NO}];
    if (!_scanning) SZFLog(@"Bluetooth: scanning");
    _scanning = YES;
}

- (void)stopScanning {
    _wantScanning = NO;
    _scanning = NO;
    [_central stopScan];
}

- (void)centralManager:(CBCentralManager *)central
    didDiscoverPeripheral:(CBPeripheral *)peripheral
        advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                     RSSI:(NSNumber *)RSSI {
    (void)central;
    (void)RSSI;
    NSString *identifier = peripheral.identifier.UUIDString;
    _peripherals[identifier] = peripheral; // CoreBluetooth drops peripherals nobody retains
    NSMutableArray<CBUUID *> *uuids = [NSMutableArray array];
    [uuids addObjectsFromArray:advertisementData[CBAdvertisementDataServiceUUIDsKey] ?: @[]];
    [uuids addObjectsFromArray:advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] ?: @[]];
    BOOL publicEntry = [uuids containsObject:UUID(kPublicUUID)];
    SZFEmit(SZF_BT_DISCOVERED, publicEntry ? 1 : 0, identifier, NULL, 0);
}

- (void)read:(NSString *)identifier public:(BOOL)publicEntry {
    CBPeripheral *peripheral = _peripherals[identifier];
    if (!peripheral || _reads[identifier]) {
        if (!peripheral) {
            dispatch_async(SZFRadioQueue(), ^{
                SZFEmit(SZF_BT_READ, 0, SZFJSON(@{@"peripheral" : identifier}), NULL, 0);
            });
        }
        return;
    }
    SZFPendingRead *read = [SZFPendingRead new];
    read.wantsPublic = publicEntry;
    _reads[identifier] = read;
    peripheral.delegate = self;
    if (peripheral.state == CBPeripheralStateConnected) {
        [peripheral discoverServices:@[ UUID(kServiceUUID) ]];
    } else {
        [_central connectPeripheral:peripheral options:nil];
    }
    __weak SZFRadio *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRadioTimeout * NSEC_PER_SEC)), SZFRadioQueue(), ^{
        [weakSelf finishRead:identifier failed:YES];
    });
}

- (void)finishRead:(NSString *)identifier failed:(BOOL)failed {
    SZFPendingRead *read = _reads[identifier];
    if (!read) return;
    [_reads removeObjectForKey:identifier];
    NSMutableDictionary *event = [NSMutableDictionary dictionaryWithObject:identifier forKey:@"peripheral"];
    if (!failed && read.value) event[@"value"] = SZFHex(read.value);
    if (!failed && read.publicValue) event[@"public"] = SZFHex(read.publicValue);
    SZFEmit(SZF_BT_READ, 0, SZFJSON(event), NULL, 0);
    [self disconnectIfIdle:identifier];
}

- (void)disconnectIfIdle:(NSString *)identifier {
    // An open L2CAP channel rides on this connection; cancelling it would close the session.
    BOOL busy = _reads[identifier] != nil || _opens[identifier].count || SZFAnyLive(_channels[identifier]);
    CBPeripheral *peripheral = _peripherals[identifier];
    if (!busy && peripheral) [_central cancelPeripheralConnection:peripheral];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    (void)central;
    NSString *identifier = peripheral.identifier.UUIDString;
    if (_reads[identifier]) [peripheral discoverServices:@[ UUID(kServiceUUID) ]];
    for (SZFPendingOpen *open in _opens[identifier]) [peripheral openL2CAPChannel:open.psm];
}

- (void)centralManager:(CBCentralManager *)central
    didFailToConnectPeripheral:(CBPeripheral *)peripheral
                         error:(NSError *)error {
    (void)central;
    [self noteError:error peripheral:peripheral.identifier.UUIDString connecting:YES];
    [self connectionEnded:peripheral.identifier.UUIDString];
}

- (void)centralManager:(CBCentralManager *)central
    didDisconnectPeripheral:(CBPeripheral *)peripheral
                      error:(NSError *)error {
    (void)central;
    [self noteError:error peripheral:peripheral.identifier.UUIDString connecting:NO];
    [self connectionEnded:peripheral.identifier.UUIDString];
}

// A device that dropped this Mac's pairing refuses every connection the Mac makes ("PIN or key missing"); only its
// own dials get through. Logged once per device and kind, as is any other reason a connection could not be made.
- (void)noteError:(NSError *)error peripheral:(NSString *)identifier connecting:(BOOL)connecting {
    BOOL unpaired = [error.domain isEqualToString:CBErrorDomain] && error.code == CBErrorPeerRemovedPairingInformation;
    if (error == nil || (!connecting && !unpaired)) return;
    NSString *key = [NSString stringWithFormat:@"%@|%@|%ld", identifier, error.domain, (long)error.code];
    if ([_loggedErrors containsObject:key]) return;
    [_loggedErrors addObject:key];
    NSString *who = [identifier substringToIndex:MIN((NSUInteger)8, identifier.length)];
    if (unpaired) {
        SZFLog(@"Bluetooth: %@ refuses this Mac's connections: this Mac keeps a pairing the device no longer has "
               @"(remove the device in Bluetooth settings); only its own dials reach this Mac",
               who);
    } else {
        SZFLog(@"Bluetooth: could not connect to %@: %@ %ld", who, error.domain, (long)error.code);
    }
}

- (void)connectionEnded:(NSString *)identifier {
    [self finishRead:identifier failed:YES];
    [self failOpensFor:identifier];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    SZFPendingRead *read = _reads[peripheral.identifier.UUIDString];
    for (CBService *service in error || !read ? @[] : peripheral.services) {
        if (![service.UUID isEqual:UUID(kServiceUUID)]) continue;
        NSMutableArray<CBUUID *> *wanted = [NSMutableArray arrayWithObject:UUID(kPresenceCharacteristicUUID)];
        if (read.wantsPublic) [wanted addObject:UUID(kPublicCharacteristicUUID)];
        [peripheral discoverCharacteristics:wanted forService:service];
        return;
    }
    [self finishRead:peripheral.identifier.UUIDString failed:YES];
}

- (void)peripheral:(CBPeripheral *)peripheral
    didDiscoverCharacteristicsForService:(CBService *)service
                                   error:(NSError *)error {
    SZFPendingRead *read = _reads[peripheral.identifier.UUIDString];
    if (!read || read.outstanding) return;
    for (CBCharacteristic *characteristic in error ? @[] : service.characteristics) {
        BOOL wanted = [characteristic.UUID isEqual:UUID(kPresenceCharacteristicUUID)] ||
                      (read.wantsPublic && [characteristic.UUID isEqual:UUID(kPublicCharacteristicUUID)]);
        if (!wanted) continue;
        read.outstanding++;
        [peripheral readValueForCharacteristic:characteristic];
    }
    if (!read.outstanding) [self finishRead:peripheral.identifier.UUIDString failed:YES];
}

- (void)peripheral:(CBPeripheral *)peripheral
    didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
                              error:(NSError *)error {
    SZFPendingRead *read = _reads[peripheral.identifier.UUIDString];
    if (!read || !read.outstanding) return;
    if (!error && [characteristic.UUID isEqual:UUID(kPublicCharacteristicUUID)]) {
        read.publicValue = characteristic.value;
    } else if (!error) {
        read.value = characteristic.value;
    }
    if (--read.outstanding == 0) [self finishRead:peripheral.identifier.UUIDString failed:NO];
}

#pragma mark Central: opening channels

- (void)open:(NSString *)identifier psm:(uint16_t)psm dial:(uint64_t)dial {
    CBPeripheral *peripheral = _peripherals[identifier];
    if (!peripheral) {
        dispatch_async(SZFRadioQueue(), ^{
            SZFEmit(SZF_BT_OPENED, dial, @"0", NULL, 0);
        });
        return;
    }
    SZFPendingOpen *open = [SZFPendingOpen new];
    open.psm = psm;
    open.dial = dial;
    if (!_opens[identifier]) _opens[identifier] = [NSMutableArray array];
    [_opens[identifier] addObject:open];
    peripheral.delegate = self;
    if (peripheral.state == CBPeripheralStateConnected) {
        [peripheral openL2CAPChannel:psm];
    } else {
        [_central connectPeripheral:peripheral options:nil];
    }
    __weak SZFRadio *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRadioTimeout * NSEC_PER_SEC)), SZFRadioQueue(), ^{
        [weakSelf finishOpen:open peripheral:identifier channel:nil];
    });
}

- (void)finishOpen:(SZFPendingOpen *)open peripheral:(NSString *)identifier channel:(CBL2CAPChannel *)channel {
    if (![_opens[identifier] containsObject:open]) return;
    [_opens[identifier] removeObject:open];
    if (channel == nil) {
        SZFEmit(SZF_BT_OPENED, open.dial, @"0", NULL, 0);
        [self disconnectIfIdle:identifier];
        return;
    }
    SZFChannelEnd *end = [[SZFChannelEnd alloc] initWithChannel:channel];
    end.identifier = SZFStreamAdd(end);
    if (!_channels[identifier]) _channels[identifier] = [NSHashTable weakObjectsHashTable];
    [_channels[identifier] addObject:end];
    SZFEmit(SZF_BT_OPENED, open.dial, [NSString stringWithFormat:@"%llu", end.identifier], NULL, 0);
    [end start];
}

- (void)failOpensFor:(NSString *)identifier {
    for (SZFPendingOpen *open in [_opens[identifier] copy]) [self finishOpen:open peripheral:identifier channel:nil];
}

- (void)peripheral:(CBPeripheral *)peripheral didOpenL2CAPChannel:(CBL2CAPChannel *)channel error:(NSError *)error {
    NSString *identifier = peripheral.identifier.UUIDString;
    SZFPendingOpen *match = nil;
    for (SZFPendingOpen *open in _opens[identifier]) {
        if (!channel || open.psm == channel.PSM) {
            match = open;
            break;
        }
    }
    if (!match) return;
    [self finishOpen:match peripheral:identifier channel:error ? nil : channel];
}
@end
