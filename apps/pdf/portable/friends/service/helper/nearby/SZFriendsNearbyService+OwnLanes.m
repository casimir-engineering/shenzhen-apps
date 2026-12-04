// Lanes that carry copies (ADR 0018 § 6 and § 9.6), as the Rust helper's service/own_lanes.rs. With the person's own
// devices: the sync session with another of the person's devices forms a group like a friend's first session (+Sync,
// +Blocks), and a copy pulled over a slow route gets a Bluetooth lane beside it. Either side dials it: the puller when its pull's scheduler
// asks for Bluetooth (its holders measure under 4 MB/s together), the holder when its serve moves under 4 MB/s for
// 3 s, as one may see the other on Bluetooth when the other cannot (a phone's scans are held in the background while
// its advertising goes on). Bluetooth only, to where the device is seen on it; never the session race, never the sync.
//
// On such a lane a copy's own frames are the lane's: blocks asked there (SYNC WANT BLOCKS) are served there, by a serve
// kept on the lane, and its HAVEs reach that serve; the answer (BLOCKS FOLLOW or NONE), HASHES and PARTs that come
// there are the lane's holder's, which the pull counts as a holder of its own. Everything else on it is handled as on
// the sync session. The side that dialed a lane closes it once no pull and no serve used it for 30 s; the session's end
// ends its lanes.
//
// With a friend (Get again, a pull from the friend who sent the file): the puller acts on its pull's lane requests by
// the friends' lane rules (+Blocks' -openLaneOfLink:route:, where the friend's device is seen, never the relay, one lane
// on Bluetooth, peer-to-peer Wi-Fi only under ADR 0022), and the group's live lanes join the pull as holders of their
// own. AGAIN WANT BLOCKS asked on a lane is served there, and the answer, HASHES and PARTs there are the lane's holder's,
// as above; a released helper answers on the session instead, and the copy finishes there. A lane dialed for a pull
// closes once no copy used it for 30 s and no file moves by blocks in the group.

#import "service/helper/nearby/SZFriendsNearbyDevices.h"
#import "service/helper/nearby/SZFriendsNearbyInternal.h"
#import "service/session/SZFriendsStatus.h"
#import "service/sync/SZFriendsSync.h"
#import "service/transfer/SZFriendsLaneGroup.h"

// How often the own-device groups are looked at (serves that want a lane, lanes nobody uses).
static const NSTimeInterval SZFriendsOwnLanesPassEvery = 0.25;
// How long a lane wanted with a phone that sees this Mac waits for the phone's dial before this Mac dials it.
static const double SZFriendsBluetoothLaneLeftToPhone = 20;
// A lane this side dialed closes once no pull and no serve used it for this long.
static const double SZFriendsOwnLaneIdleClose = 30;
// A route whose lane was dialed, failed or closed is dialed again after this long: the route planner's gap for a
// Bluetooth lane, whose link setup holds the radio (ADR 0027 rule 4).
static const double SZFriendsOwnLaneRedial = 2;

static double SZFriendsOwnLanesNow(void) {
    return NSProcessInfo.processInfo.systemUptime;
}

// SYNC 8 BLOCKS FOLLOW (id, root, shift) or 6 NONE (id): a holder's answer to a pull's ask. NO for anything else.
static BOOL SZFriendsOwnLanePullAnswer(NSData *message, NSString **transferID, NSData **root, uint8_t *shift) {
    const uint8_t *p = message.bytes;
    if (message.length < 3) return NO;
    NSUInteger length = p[1];
    BOOL follow = p[0] == 8 && message.length == 2 + length + 33;
    if (!follow && !(p[0] == 6 && message.length == 2 + length)) return NO;
    NSString *name = [[NSString alloc] initWithData:[message subdataWithRange:NSMakeRange(2, length)]
                                           encoding:NSUTF8StringEncoding];
    if (name.length == 0) return NO;
    *transferID = name;
    *root = follow ? [message subdataWithRange:NSMakeRange(2 + length, 32)] : nil;
    *shift = follow ? p[2 + length + 32] : 0;
    return YES;
}

@implementation SZFriendsNearbyService (OwnLanes)

- (void)formOwnLaneGroupOnLink:(SZFriendsPeerLink *)link {
    SZFriendsSecureChannel *channel = link.channel;
    if (link.ownLanes != nil || !channel.fastTransfers || channel.handshakeHash.length != 64) return;
    SZFriendsLaneGroup *group = [[SZFriendsLaneGroup alloc] initWithFirst:SZFriendsHeadLane
                                                            handshakeHash:channel.handshakeHash
                                                                initiator:channel.isInitiator
                                                                    route:link.raceRoute];
    [group admitCrossedLanes]; // both sides open lanes
    [group takeEvents];
    link.ownLanes = group;
    [self scheduleOwnLanesPass];
}

#pragma mark - Frames on a lane

- (BOOL)ownLane:(SZFriendsPeerLink *)lane receivedFrame:(SZFriendsFrame *)frame {
    SZFriendsPeerLink *head = lane.laneHead;
    if (head.ownLanes == nil || head.closed) return NO;
    switch (frame.type) {
    case SZFriendsFrameTypeSync: return [self ownLane:lane head:head receivedSync:frame];
    case SZFriendsFrameTypeHave: return [self link:lane receivedCopyHave:frame]; // a serve kept on the lane
    case SZFriendsFrameTypeWant: return [self link:lane receivedCopyWant:frame]; // a pull's slices of that serve
    case SZFriendsFrameTypeHashes:
    case SZFriendsFrameTypePart:
        if (![self pullHolderLink:lane sentFrame:frame]) return NO;
        // The lane's own holder of the pull; a PART of it is acknowledged by pieces there (+Copies).
        [self link:lane receivedCopyFrame:frame];
        return YES;
    default: return NO;
    }
}

- (BOOL)ownLane:(SZFriendsPeerLink *)lane head:(SZFriendsPeerLink *)head receivedSync:(SZFriendsFrame *)frame {
    NSData *message = [frame dataForTag:SZFriendsFieldSync];
    if (message.length == 0 || head.syncExchange == nil || ![self isOwnDeviceKey:head.channel.remoteIdentityKey]) {
        return NO;
    }
    // A holder's answer to a pull from several holders (+Pulls): the lane's, or the session's.
    NSString *transferID = nil;
    NSData *root = nil;
    uint8_t shift = 0;
    if (SZFriendsOwnLanePullAnswer(message, &transferID, &root, &shift)) {
        return [self link:lane pullAnswer:transferID root:root shift:shift gone:root == nil] ||
               [self link:head pullAnswer:transferID root:root shift:shift gone:root == nil];
    }
    if (((const uint8_t *)message.bytes)[0] != 7) return NO; // anything else on a lane is the session's own
    // Blocks asked on the lane: the answer (BLOCKS FOLLOW or NONE), the tree and the parts go on the lane, and the
    // serve is kept there. What the exchange had to say before already went on the session (it sends at once).
    __weak SZFriendsPeerLink *weakLane = lane;
    void (^via)(NSData *) = ^(NSData *answer) {
        SZFriendsPeerLink *strongLane = weakLane;
        if (strongLane == nil || strongLane.closed) return;
        [strongLane.channel sendFrame:[SZFriendsFrame frameWithType:SZFriendsFrameTypeSync
                                                             fields:@{@(SZFriendsFieldSync) : answer}]];
    };
    self.ownLaneAnswering = lane;
    NSError *error = nil;
    BOOL ok = [head.syncExchange receiveMessage:message via:via error:&error];
    self.ownLaneAnswering = nil;
    if (!ok) {
        BOOL left = [error.domain isEqualToString:SZFriendsSyncErrorDomain] && error.code == SZFriendsSyncErrorInactive;
        SZFriendsHelperLog(@"sync with one of our devices %@: %@", left ? @"ended" : @"failed",
                           error.localizedDescription ?: @"no message");
        [head.channel closeWithReason:left ? SZFriendsCloseReasonNormal : SZFriendsCloseReasonProtocolError];
    }
    return YES;
}

#pragma mark - Frames on a friend's lane

- (BOOL)friendLane:(SZFriendsPeerLink *)lane receivedFrame:(SZFriendsFrame *)frame {
    SZFriendsPeerLink *head = lane.laneHead;
    if (head == nil || head.closed || head.ownLanes != nil) return NO;
    switch (frame.type) {
    case SZFriendsFrameTypeAgain: {
        NSData *message = [frame dataForTag:SZFriendsFieldAgain];
        const uint8_t *p = message.bytes;
        if (message.length < 17 || [self againExchangeForLink:head] == nil ||
            [self.services.store personWithConversationID:head.conversationID].relation != SZFriendsRelationFriend) {
            return NO;
        }
        NSString *transferID = SZFriendsLinkHex([message subdataWithRange:NSMakeRange(1, 16)]);
        if (p[0] == 4 && message.length > 18) { // WANT BLOCKS: served on the lane
            NSData *ranges = SZFriendsCopyRangesDecode(p + 18, message.length - 18);
            if (ranges == nil) return NO;
            [self lane:lane againWantBlocks:transferID shift:p[17] ranges:ranges];
            return YES;
        }
        if (p[0] == 5 && message.length == 17 + 33) { // BLOCKS FOLLOW: the lane's holder's tree
            return [self link:lane pullAnswer:transferID root:[message subdataWithRange:NSMakeRange(17, 32)] shift:p[49]
                         gone:NO];
        }
        if (p[0] == 3 && message.length == 18) { // NONE
            return [self link:lane pullAnswer:transferID root:nil shift:0 gone:p[17] == 0];
        }
        return NO; // anything else on a lane is the session's own
    }
    case SZFriendsFrameTypeHave: return [self link:lane receivedCopyHave:frame]; // a serve kept on the lane
    case SZFriendsFrameTypeWant: return [self link:lane receivedCopyWant:frame]; // a pull's slices of that serve
    case SZFriendsFrameTypeHashes:
    case SZFriendsFrameTypePart:
        if (![self pullHolderLink:lane sentFrame:frame]) return NO;
        // The lane's own holder of the pull; a PART of it is acknowledged by pieces there (+Copies).
        [self link:lane receivedCopyFrame:frame];
        return YES;
    default: return NO;
    }
}

#pragma mark - Opening

- (void)pullWantsLane:(SZFriendsRouteMethod)route {
    if (route == SZFriendsRouteMethodBluetooth) { // other routes are not opened for own devices
        for (SZFriendsPeerLink *head in [self pullOwnHeads]) {
            [self openOwnLaneOfLink:head why:@"the pull's holders move under 4 MB/s"];
        }
    }
    // The friend the file is pulled from: a lane on that route by the friends' rules (+Blocks).
    for (SZFriendsPeerLink *head in [self pullFriendHeads]) {
        if (head.closed || [self blocksOnLink:head] == nil) continue;
        uint64_t serial = 0;
        if (![self openLaneOfLink:head route:route serial:&serial]) continue;
        if (head.pullLaneSerials == nil) head.pullLaneSerials = [NSMutableIndexSet indexSet];
        [head.pullLaneSerials addIndex:(NSUInteger)serial];
        [self scheduleOwnLanesPass];
    }
}

- (void)traceOwnLaneWanted:(NSString *)who line:(NSString *)line {
    [self traceKey:[@"lane|" stringByAppendingString:who] line:line];
}

// Dials a Bluetooth lane to the device of own-device group `head`, unless the group has one on Bluetooth (live, being
// dialed, or the session itself), dialed one there within the last 2 s, or the device is not seen there.
- (BOOL)openOwnLaneOfLink:(SZFriendsPeerLink *)head why:(NSString *)why {
    return [self openOwnLaneOfLink:head why:why weDial:NO];
}

- (BOOL)openOwnLaneOfLink:(SZFriendsPeerLink *)head why:(NSString *)why weDial:(BOOL)weDial {
    SZFriendsRouteMethod route = SZFriendsRouteMethodBluetooth;
    SZFriendsLaneGroup *group = head.ownLanes;
    NSData *device = head.channel.remoteIdentityKey;
    NSData *remoteStatic = head.channel.remoteStaticKey;
    if (group == nil || head.closed || device.length != 32 || remoteStatic == nil || ![self isOwnDeviceKey:device]) {
        return NO;
    }
    double now = SZFriendsOwnLanesNow();
    if ([group hasRoute:route] || (head.ownLaneDialedAt > 0 && now - head.ownLaneDialedAt < SZFriendsOwnLaneRedial)) {
        return NO;
    }
    NSString *hex = SZFriendsLinkHex(device);
    NSString *name = [@"dev-" stringByAppendingString:hex];
    NSString *who = [@"own device " stringByAppendingString:[hex substringToIndex:8]];
    SZFriendsSighting *found = nil;
    for (SZFriendsCandidate *candidate in self.coordinator.merger.candidates) {
        if (![candidate.conversationID isEqualToString:name]) continue;
        for (SZFriendsSighting *sighting in candidate.sightings) {
            if (sighting.route == route && sighting.method == SZFriendsDiscoveryMethodBluetooth && !sighting.isPublic) {
                found = sighting;
                break;
            }
        }
        if (found != nil) break;
    }
    if (found == nil) {
        [self traceOwnLaneWanted:who
                            line:[NSString stringWithFormat:@"lane wanted on Bluetooth for %@ (%@): not seen on "
                                                            @"Bluetooth here",
                                                            who, why]];
        return NO;
    }
    // An Android phone dials its own lane (as the holder after 3 s of a slow serve, as the puller at once) at a 15 ms
    // interval; one this Mac dials runs at 30 ms, 20 to 57 KB/s instead of 85 to 98 (+PhoneDials). So the Mac waits
    // for the phone's, as it does for a session, and dials only if none came.
    // A phone that says in its STATUS that it dials lanes and sees this Mac (ADR 0027 § 2, lane_dialer) is left to
    // dial, with no timer: its dial, not a fallback of ours, is what makes the lane fast. One that says it does not see
    // us is dialed at once. Only when the phone's lane has not come for 20 s does this Mac dial it anyway.
    SZFriendsStatus *peer = head.peerStatus;
    const SZFriendsStatusFlags phoneDials = SZFriendsStatusBluetoothDials | SZFriendsStatusBluetoothScan;
    BOOL phoneDialsHere = peer != nil && (peer.flags & phoneDials) == phoneDials;
    if (!weDial && phoneDialsHere && (peer.flags & SZFriendsStatusBluetoothSeesYou) != 0) {
        if (head.ownLaneWantedAt <= 0 || now - head.ownLaneWantedAt > 3 * SZFriendsBluetoothLaneLeftToPhone) {
            head.ownLaneWantedAt = now;
        }
        if (now - head.ownLaneWantedAt < SZFriendsBluetoothLaneLeftToPhone) {
            [self traceOwnLaneWanted:who
                                line:[NSString stringWithFormat:@"lane wanted on Bluetooth for %@ (%@): the phone sees "
                                                                @"this Mac and dials it",
                                                                who, why]];
            return NO;
        }
    }
    SZFriendsDialPlan *probe = [[SZFriendsDialPlan alloc] init];
    probe.purpose = SZFriendsLinkPurposeOwnDevice;
    probe.ownDeviceHex = hex;
    if (!weDial && !phoneDialsHere && [self bluetoothPeerDialsItself:probe]) {
        if (head.ownLaneWantedAt <= 0 || now - head.ownLaneWantedAt > 3 * SZFriendsBluetoothDialDeferToPhone) {
            head.ownLaneWantedAt = now;
        }
        if (now - head.ownLaneWantedAt < SZFriendsBluetoothDialDeferToPhone) {
            [self traceOwnLaneWanted:who
                                line:[NSString stringWithFormat:@"lane wanted on Bluetooth for %@ (%@): waiting %.0f s "
                                                                @"for the phone to dial it",
                                                                who, why, SZFriendsBluetoothDialDeferToPhone]];
            return NO;
        }
    }
    head.ownLaneDialedAt = now;
    uint64_t serial = SZFriendsTakeLaneSerial();
    NSData *token = nil;
    if ([group reserve:serial route:route token:&token] == 0) return NO;
    // The device the session is with, and no other: its static key and identity, the lane bound to the session.
    SZFriendsHandshakeOptions *options = [[SZFriendsHandshakeOptions alloc] init];
    options.pattern = SZFriendsHandshakeIK;
    options.route = route;
    options.remoteStaticKey = remoteStatic;
    options.expectedIdentityKey = device;
    options.lane = token;
    SZFriendsDialPlan *plan = [SZFriendsDialPlan planWithSighting:found
                                                          purpose:SZFriendsLinkPurposeOwnDevice
                                                          options:options];
    plan.conversationID = name;
    plan.ownDeviceHex = hex;
    plan.laneHead = head;
    plan.laneSerial = serial;
    plan.laneRoute = route; // its own attempt beside any dial of that entry for the sync
    [self traceOwnLaneWanted:who
                        line:[NSString stringWithFormat:@"lane wanted on Bluetooth for %@ (%@): dialing", who, why]];
    if (![self dial:plan]) {
        [self laneOfHead:head down:serial];
        return NO;
    }
    return YES;
}

- (void)traceOwnLane:(SZFriendsPeerLink *)lane what:(NSString *)what {
    SZFriendsPeerLink *head = lane.laneHead;
    NSData *device = head.channel.remoteIdentityKey;
    NSString *who = head.ownLanes == nil ? [self traceWhoOfLink:head]
                    : device.length == 32
                        ? [@"own device " stringByAppendingString:[SZFriendsLinkHex(device) substringToIndex:8]]
                        : @"own device";
    SZFriendsHelperLog(@"lane #%llu (%@) of %@, session #%llu: %@", (unsigned long long)lane.traceID,
                       SZFriendsTraceRouteName(lane.raceRoute), who, (unsigned long long)head.traceID, what);
}

#pragma mark - The pass

// Four times a second while a group with one of our devices lives: serves on a slow route ask for a Bluetooth lane,
// and lanes nobody uses close.
- (void)scheduleOwnLanesPass {
    if (self.ownLanesPassScheduled || self.shutDown) return;
    BOOL any = NO;
    for (SZFriendsPeerLink *link in self.syncLinkTable.allValues) any |= link.ownLanes != nil && !link.closed;
    for (SZFriendsPeerLink *link in self.links) any |= link.pullLaneSerials.count > 0 && !link.closed;
    if (!any) return;
    self.ownLanesPassScheduled = YES;
    __weak SZFriendsNearbyService *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SZFriendsOwnLanesPassEvery * NSEC_PER_SEC)), self.queue, ^{
        SZFriendsNearbyService *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        strongSelf.ownLanesPassScheduled = NO;
        double now = SZFriendsOwnLanesNow();
        for (NSArray *slow in [strongSelf ownCopiesServedSlowly:now]) [strongSelf openOwnLaneOfLink:slow[0] why:slow[1]];
        [strongSelf closeIdleOwnLanes:now];
        [strongSelf scheduleOwnLanesPass];
    });
}

// Lanes this side dialed to the person's devices, or to a friend's for a pull, close once no pull and no serve used them
// for 30 s (a friend's, also while no file moves by blocks in the group).
- (void)closeIdleOwnLanes:(double)now {
    NSMutableArray<SZFriendsPeerLink *> *idle = [NSMutableArray array];
    NSMutableArray<SZFriendsPeerLink *> *heads = [NSMutableArray array];
    for (SZFriendsPeerLink *head in self.syncLinkTable.allValues) {
        if (head.ownLanes != nil) [heads addObject:head];
    }
    for (SZFriendsPeerLink *head in self.links) {
        if (head.ownLanes == nil && head.pullLaneSerials.count > 0) [heads addObject:head];
    }
    for (SZFriendsPeerLink *head in heads) {
        if (head.closed) continue;
        BOOL own = head.ownLanes != nil;
        BOOL transfers = !own && (head.blocks.sending.count > 0 || head.blocks.receiving.count > 0);
        for (SZFriendsPeerLink *lane in head.lanes.allObjects) {
            if (!lane.live || lane.closed || !lane.channel.isInitiator || lane.channel.localCloseReason >= 0) continue;
            if (!own && ![head.pullLaneSerials containsIndex:(NSUInteger)lane.laneSerial]) continue;
            BOOL used = transfers || [self pullHoldsLink:lane] || lane.servedCopies.count > 0;
            if (used || lane.ownLaneUsedAt <= 0) {
                lane.ownLaneUsedAt = now;
            } else if (now - lane.ownLaneUsedAt >= SZFriendsOwnLaneIdleClose) {
                [idle addObject:lane];
            }
        }
    }
    for (SZFriendsPeerLink *lane in idle) {
        [self traceOwnLane:lane what:@"closed: no copy used it for 30 s"];
        [lane.channel closeWithReason:SZFriendsCloseReasonNormal];
    }
}

@end
