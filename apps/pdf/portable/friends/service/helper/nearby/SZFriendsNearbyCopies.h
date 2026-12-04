// The nearby service's copies by blocks that are not offers (ADR 0018 § 4, § 9.6): Get again and own-device copies
// pulled from every holder at once (SZFriendsNearbyService+Pulls.m) and served to whoever asks
// (SZFriendsNearbyService+Copies.m). Part of SZFriendsNearbyInternal.h, which imports it.

#import <Foundation/Foundation.h>

#import "service/helper/nearby/SZFriendsNearbyService.h"

@class SZFriendsFrame, SZFriendsPeerLink;

NS_ASSUME_NONNULL_BEGIN

// Get again and own-device copies pulled from every holder at once (ADR 0018 § 9.6; SZFriendsNearbyService+Pulls.m).
@interface SZFriendsNearbyService (Pulls)
// How many devices serve `transferID` in the pull running now, and in `own` how many of them are the person's own
// computers ("From 2 of your computers").
- (NSUInteger)holdersServingTransfer:(NSString *)transferID own:(NSUInteger *)own;
// Copies on this session are the pull's to make (it negotiated fast transfers).
- (BOOL)pullsOnLink:(SZFriendsPeerLink *)link;
// Looks again, soon, at what to pull and who holds it (coalesced to four times a second).
- (void)schedulePullReconsider;
- (void)reconsiderPulls;
// A holder's answer to a pull's ask: BLOCKS FOLLOW (`root`) or NONE. YES when it was the pull's.
- (BOOL)link:(SZFriendsPeerLink *)link pullAnswer:(NSString *)transferID root:(nullable NSData *)root
       shift:(uint8_t)shift gone:(BOOL)gone;
// HASHES or a PART for the file being pulled: YES when it was.
- (BOOL)link:(SZFriendsPeerLink *)link receivedPullFrame:(SZFriendsFrame *)frame;
// Holders owing the pull blocks are watched for silence; called whenever the pull moves or ends.
- (void)watchPullHolders;
// Bytes arrived on `link`, before any frame in them is whole.
- (void)pullBytesFromLink:(SZFriendsPeerLink *)link;
- (void)pullLinkClosed:(SZFriendsPeerLink *)link;
// The share of a file the pull has, when it is the one being pulled.
- (BOOL)pullFractionOfTransfer:(NSString *)transferID fraction:(double *)fraction;
// Whether `link` is a holder of the pull running now that may still serve it (+OwnLanes: a lane in use).
- (BOOL)pullHoldsLink:(SZFriendsPeerLink *)link;
// Whether `frame` (HASHES or a PART) is for the pull running now and `link` is one of its holders, out or not.
- (BOOL)pullHolderLink:(SZFriendsPeerLink *)link sentFrame:(SZFriendsFrame *)frame;
// The sync sessions with our own devices that hold the file being pulled (not their lanes).
- (NSArray<SZFriendsPeerLink *> *)pullOwnHeads;
// The sessions with the friend the file is pulled from (not their lanes).
- (NSArray<SZFriendsPeerLink *> *)pullFriendHeads;
@end

// Get again and own-device copies served by blocks (ADR 0018 § 4; SZFriendsNearbyService+Copies.m).
@interface SZFriendsNearbyService (Copies)
// Serves the file at `path` by blocks on the link: BLOCKS FOLLOW (AGAIN 5, or SYNC 8 when `sync`) with its tree at
// `shift`, then the leaves and the blocks in `ranges`. NO when it cannot (the caller answers NONE).
- (BOOL)serveCopyOnLink:(SZFriendsPeerLink *)link
               transfer:(NSString *)transferID
                   path:(NSString *)path
                   size:(uint64_t)size
                  shift:(uint8_t)shift
                 ranges:(NSData *)ranges
                   sync:(BOOL)sync;
// A file served by blocks on this link is done or given up (its session or lane ended, every block acknowledged).
- (void)endServe:(NSString *)transferID onLink:(SZFriendsPeerLink *)link;
// A HAVE for a file served by blocks on this link: YES when it was one.
- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyHave:(SZFriendsFrame *)frame;
// A pull asking by slices (capability bit 9): a WANT's blocks and pieces of a copy served on `link`. NO for a file not
// served there.
- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyWant:(SZFriendsFrame *)frame;
// HASHES or a PART of a file this side copies by blocks on this link (Get again, or from another of our devices): YES
// when it was one.
- (BOOL)link:(SZFriendsPeerLink *)link receivedCopyFrame:(SZFriendsFrame *)frame;
// A friend's AGAIN WANT BLOCKS that came on `lane` of their group: served there, or NONE there.
- (void)lane:(SZFriendsPeerLink *)lane againWantBlocks:(NSString *)transferID shift:(uint8_t)shift ranges:(NSData *)ranges;
// Copies served on the sync session with one of our devices, off Bluetooth, that had blocks to send for
// SZFriendsOwnLaneServeWeighedOver and moved under 4 MB/s over it: (that session, why) each (+OwnLanes asks for a lane).
- (NSArray<NSArray *> *)ownCopiesServedSlowly:(double)now;
@end

// A serve's rate is weighed over this long while it has blocks to send (+OwnLanes).
static const double SZFriendsOwnLaneServeWeighedOver = 3;

NS_ASSUME_NONNULL_END
