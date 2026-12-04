# Shenzhen Friends host area: the helper bundle's host list resources (friends/service/host/resources/) and the
# Node.js host service (server/friends/). Included by friends/friends.mk; make runs with cwd portable/. The Objective-C
# helper's host client and its suite went with service/ (ADR 0028 stage 1d); the Rust core's is crates/szfriends-online.
#
#   friends-host-server-check  the service's own node:test suite (npm test)
#   friends-host-release-check NOT a test suite: fails while the helper pins a test key or ships a bundled list
#                              that does not verify. Run it before a release; it fails today by design.

FRIENDS_HOST_DIR := friends/service/host
FRIENDS_HOST_SERVER_DIR := server/friends

# The helper bundle copies these into its Resources: the signed bootstrap list (the floor and the first hosts to
# try) and the pinned host-list keys. Both are TEST material today; see resources/README.md.
FRIENDS_HOST_RESOURCES := $(FRIENDS_HOST_DIR)/resources/bootstrap-hosts.json \
	$(FRIENDS_HOST_DIR)/resources/pinned-keys.json

# Node.js 22.16 is the floor (ADR 0005: node:sqlite unflagged with its busy timeout). The suites fail rather than
# skip without it, so a machine that cannot run them never reports the host as tested.
.PHONY: friends-host-node friends-host-server-check friends-host-release-check
friends-host-node:
	@command -v node >/dev/null 2>&1 || { echo "friends-host: Node.js 22.16 or later must be on PATH to test the \
	Friends host (brew install node); these suites never skip." >&2; exit 1; }
	@node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && \
	b >= 16) ? 0 : 1)' || { echo "friends-host: Node.js 22.16 or later is required; found $$(node --version)." >&2; \
	exit 1; }

# npm ci installs exactly the lockfile (ws, verified against its sha512 integrity); rerun only when it changes.
$(FRIENDS_HOST_SERVER_DIR)/node_modules/.package-lock.json: $(FRIENDS_HOST_SERVER_DIR)/package-lock.json \
		$(FRIENDS_HOST_SERVER_DIR)/package.json | friends-host-node
	cd "$(FRIENDS_HOST_SERVER_DIR)" && npm ci --no-audit --no-fund --prefer-offline
	@touch "$@"

FRIENDS_TEST_TARGETS += friends-host-server-check
friends-host-server-check: friends-host-node $(FRIENDS_HOST_SERVER_DIR)/node_modules/.package-lock.json
	cd "$(FRIENDS_HOST_SERVER_DIR)" && npm test

friends-host-release-check: friends-host-node
	node "$(FRIENDS_HOST_SERVER_DIR)/tools/friends-hostlist.js" release-check \
		--pinned-file "$(FRIENDS_HOST_DIR)/resources/pinned-keys.json" \
		--bootstrap "$(FRIENDS_HOST_DIR)/resources/bootstrap-hosts.json"
