/* The Apple framework calls the Rust helper needs on macOS (ADR 0028 § 1), behind a plain C interface that
 * src/macos/mod.rs wraps. Each one mirrors the Objective-C helper's own (service/helper/SZFriendsPeerCheck.m,
 * service/identity/SZFriendsEnvironmentPolicy.m, SZFriendsKeychainKeyStore.m, nearby/SZFriendsWakeMonitor.m). */

#ifndef SZF_MAC_GLUE_H
#define SZF_MAC_GLUE_H

#include <stddef.h>
#include <stdint.h>

/* This process's signing Team ID (any non-empty string the signature carries), copied with its NUL into `out`.
 * Returns its length, 0 for an ad hoc or unsigned build, -1 when it does not fit. */
int szf_mac_own_team(char *out, size_t cap);

/* What the kernel says about the other end of the connected Unix socket `fd`. Returns 1 when the uid was read. */
int szf_mac_peer_credentials(int fd, uint32_t *uid, int32_t *pid, uint32_t token[8], int *has_token);

/* Whether the process named by the audit token satisfies the code requirement `requirement`, checked without network
 * access (SZFriendsSecurityRequirementChecker). 1 yes, 0 no or unknown. */
int szf_mac_peer_satisfies(const uint32_t token[8], const char *requirement);

/* The executable of the process named by the audit token (or, without one, by `pid`). Returns its length, 0 when the
 * kernel cannot say. */
int szf_mac_peer_path(const uint32_t token[8], int has_token, int32_t pid, char *out, size_t cap);

/* SZFriendsBuildNumber and CFBundleVersion of the property list at `path`, read only when it is a regular file of at
 * most 64 KiB (no final symlink, no pipe). Returns how many of `out`'s two slots were written (zeros left out). */
int szf_mac_plist_builds(const char *path, uint64_t out[2]);

/* The Keychain item <service, account> of the login keychain, as SZFriendsKeychainKeyStore reads, adds and deletes
 * it: never with a prompt (the interaction switch off under one process-wide lock, kSecUseAuthenticationUIFail and a
 * non-interactive LAContext). Each returns an OSStatus: errSecSuccess, errSecItemNotFound, or why not. A read copies
 * the secret into `out` and its length into `length`; one larger than `cap` is errSecDecode. */
int32_t szf_mac_keychain_read(const char *service, const char *account, uint8_t *out, size_t cap, size_t *length);
int32_t szf_mac_keychain_add(const char *service, const char *account, const uint8_t *bytes, size_t length);
int32_t szf_mac_keychain_delete(const char *service, const char *account);

/* Sleep and wake (IORegisterForSystemPower) and network path changes (nw_path_monitor), each on a serial queue of
 * its own. `event` is 0 before sleep, 1 after wake, 2 for a network change. The callback never runs once unwatch
 * returned. NULL when the watch could not be set up. */
typedef void (*szf_mac_event_fn)(void *context, int event);
void *szf_mac_power_watch(szf_mac_event_fn callback, void *context);
void szf_mac_power_unwatch(void *watch);
void *szf_mac_network_watch(szf_mac_event_fn callback, void *context);
void szf_mac_network_unwatch(void *watch);

#endif
