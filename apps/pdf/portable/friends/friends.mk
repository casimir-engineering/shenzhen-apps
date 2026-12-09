# Shenzhen Friends build entry point, included by portable/Makefile.
#
# Make runs with cwd portable/, so every path here and in area makefiles is relative to portable/.
# portable/Makefile carries exactly two Friends lines: `include friends/friends.mk` and
# `friends-tests: friends-suite`. WHY only two: the release script discovers suites by scanning
# portable/Makefile for `*-tests:` targets, and every other Friends rule lives under portable/friends/
# so the module stays one directory that Shenzhen Files can build from as well.
#
# Each area owns one makefile (friends/<area>/<area>.mk or friends/service/<area>/<area>.mk; the exact paths are
# listed in friends/docs/ARCHITECTURE.md) that appends its suite with
# `FRIENDS_TEST_TARGETS += friends-<area>-check`, defines that target, and writes build outputs under
# $(FRIENDS_BUILD). Area makefiles create their own output directories with `@mkdir -p "$(@D)"` instead
# of sharing a directory rule, so two areas never define the same recipe.

FRIENDS_DIR := friends
FRIENDS_BUILD := $(BUILD)/friends

# Shared compiler flags, so every area builds for the app's target (arm64, macOS 12 floor) the same way.
# Recursive '=' so a later override of the app's flags (release mode) reaches Friends too.
# Headers include one another by path relative to portable/friends ("service/store/SZFriendsStore.h").
FRIENDS_INCLUDES := -Ifriends
# FRIENDS_TEST_BUILD_FLAGS: test builds only, never a release (tools/release.sh refuses to run while it or any
# SZFRIENDS_TEST_* variable is in the environment, and build-mac-release.sh leaves them out). rust-bundle.mk hands
# them to the Rust helper's build. With -DSZFRIENDS_TEST_INTERNET_ONLY=1 the helper reaches its own devices and friends
# only over the Internet's direct routes: no nearby dial to them and no relay, so a test measures the peer-to-peer
# route alone. The objects built here depend on it through FRIENDS_TEST_FLAGS_STAMP (rewritten only when the flags
# change), so switching rebuilds them.
# -DSZFRIENDS_TEST_BLUETOOTH_ONLY=1 dials its own devices and friends only over Bluetooth (no other nearby dial,
# nothing online for its own devices), so a test measures Bluetooth alone; the phones' core reads
# SZFRIENDS_TEST_BLUETOOTH_ONLY when compiled and then does not check in with the Friends host at all.
# -DSZFRIENDS_TEST_SILENT_NOTIFICATIONS=1 posts notifications without sound, for a test build on someone's own Mac; the
# phones' app reads SZFRIENDS_TEST_SILENT_NOTIFICATIONS when compiled (tauri/src/phone/notify.rs).
FRIENDS_TEST_BUILD_FLAGS ?=
FRIENDS_OBJC_FLAGS = $(MAC_TARGET_FLAGS) -fobjc-arc -Wall -Wextra -Werror $(FRIENDS_INCLUDES) $(FRIENDS_TEST_BUILD_FLAGS) \
	$(if $(strip $(FRIENDS_TEST_BUILD_FLAGS)),-DSZFRIENDS_TEST_BUILD_FLAGS_SET=1)
# The flags the objects were last built with; rewritten here, as make reads this file, only when they differ.
FRIENDS_TEST_FLAGS_STAMP := $(FRIENDS_BUILD)/test-build-flags
FRIENDS_TEST_FLAGS_NOW := $(shell mkdir -p "$(FRIENDS_BUILD)" && printf '%s\n' '$(strip $(FRIENDS_TEST_BUILD_FLAGS))' | \
	cmp -s - "$(FRIENDS_TEST_FLAGS_STAMP)" || printf '%s\n' '$(strip $(FRIENDS_TEST_BUILD_FLAGS))' > "$(FRIENDS_TEST_FLAGS_STAMP)")
FRIENDS_C_FLAGS = $(MAC_TARGET_FLAGS) -std=c99 -Wall -Wextra -Werror -pedantic $(FRIENDS_INCLUDES)

FRIENDS_TEST_TARGETS :=

# The relay scenarios (the helpers' online suites, the transport's and driver's relay cases, the NAT matrix's
# symmetric pairs) need a coturn; they skip without one. Homebrew's (`brew install coturn`) is found by itself, so on a
# Mac that has it they run in every suite and release; FRIENDS_TEST_COTURN= (empty) skips them on purpose.
export FRIENDS_TEST_COTURN ?= $(firstword $(wildcard /opt/homebrew/bin/turnserver /usr/local/bin/turnserver))

# Public headers compiled on their own by friends-containment-check. Areas append new public headers.
FRIENDS_PUBLIC_HEADERS :=

# What each area contributes to the binaries other areas link (production objects only, never tests):
#   FRIENDS_CLIENT_OBJS                          client library -> the views, the fake helper and the apps
#   FRIENDS_VIEWS_OBJS                           mac/ views -> the host adapter and the app
# WHY second expansion: prerequisites expand when make reads a rule, and an area's makefile may sort before the one
# that fills a list, so a link rule naming these lists directly would see them empty. Write them as
# $$(FRIENDS_CLIENT_OBJS) in prerequisite lists; recipes expand late anyway. Declared here, after every rule in
# portable/Makefile, so it affects Friends rules only.
FRIENDS_CLIENT_OBJS :=
FRIENDS_VIEWS_OBJS :=
.SECONDEXPANSION:

# deps first: rule prerequisites expand when make reads a rule, and friends/client/ sorts before
# friends/deps/, so an area linking cJSON or libsodium would otherwise see those variables empty.
# deps.mk guards itself, so the wildcard below including it again is harmless.
-include friends/deps/deps.mk
-include $(sort $(filter-out friends/friends.mk,$(wildcard friends/*.mk friends/*/*.mk friends/*/*/*.mk)))
# Every production object depends on the test flags it was compiled with (FRIENDS_TEST_FLAGS_STAMP above). After the
# includes, so the lists hold every area's objects.
$(FRIENDS_CLIENT_OBJS) $(FRIENDS_VIEWS_OBJS): $(FRIENDS_TEST_FLAGS_STAMP)

# The Friends ID word list (ADR 0004), compiled into the Rust core (szfriends-identity); the app's acknowledgements
# check reads its attribution (portable/Makefile).
FRIENDS_IDENTITY_WORDS := friends/service/identity/wordlist/friends-id-words-v1.txt

.PHONY: friends-suite friends-tests
# The naming check runs in the recipe, not as $(error) at parse time, so a misnamed suite fails friends-tests
# without breaking every other make goal in portable/ (mac-app, the reader's suites).
FRIENDS_MISNAMED_SUITES = $(filter-out friends-%-check,$(FRIENDS_TEST_TARGETS))
friends-suite: $(FRIENDS_TEST_TARGETS)
	@test -z "$(FRIENDS_MISNAMED_SUITES)" || \
		{ echo "Friends suites must be named friends-<area>-check: $(FRIENDS_MISNAMED_SUITES)" >&2; exit 1; }
