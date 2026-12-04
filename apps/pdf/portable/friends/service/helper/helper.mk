# Shenzhen Friends helper bundle (owner: helper area). Included by friends/friends.mk; make runs with cwd portable/,
# so every path is relative to portable/.
#
# Output: $(FRIENDS_BUILD)/Shenzhen Friends.app, background-only, ad-hoc signed unless an identity is given, around
# the Rust helper (core-rs's szfriends-helper, ADR 0028; rust-bundle.mk builds it). The Objective-C helper that
# lived beside this file was deleted at ADR 0028 stage 1d; the interop checks build it from a frozen tree
# (core-rs/tools/objc-frozen.sh). Embedding the bundle in an app's Contents/Helpers/ and signing it there is each
# app's packaging.

FRIENDS_HELPER_DIR := friends/service/helper
FRIENDS_HELPER_BUILD := $(FRIENDS_BUILD)/helper
FRIENDS_HELPER_APP_NAME := Shenzhen Friends

# Version. The build number orders helpers for handover (PROTOCOL.md § Lifecycle): YYMMDDBB from the app's
# "YY.M.DD" version and build, so it increases with every release. Override all three for other hosts. It is also
# CFBundleVersion, which the views read from the embedded helper's bundle for hello.embedded_helper.build_number.
FRIENDS_HELPER_SHORT_VERSION ?= $(if $(MAC_VERSION),$(MAC_VERSION),0.0.0)
FRIENDS_HELPER_BUNDLE_VERSION ?= $(if $(MAC_BUILD),$(MAC_BUILD),0)
FRIENDS_HELPER_BUILD_NUMBER ?= $(shell echo "$(FRIENDS_HELPER_SHORT_VERSION) $(FRIENDS_HELPER_BUNDLE_VERSION)" | \
	awk '{ split($$1, v, "."); printf "%02d%02d%02d%02d", v[1] % 100, v[2], v[3], $$2 }')

# Signing: like the Collection companion, ad hoc by default; a real identity adds the hardened runtime.
FRIENDS_HELPER_SIGN_IDENTITY ?= $(if $(MAC_SIGN_IDENTITY),$(MAC_SIGN_IDENTITY),-)

# What the helper reads from its bundle at start (ADR 0002 § Bundle replacement): `source` or
# `source=destination`, the destination relative to Contents/Resources (default: the source's own name);
# directories are copied whole. Areas may append to FRIENDS_HELPER_RESOURCES. The animal set goes where
# SZFriendsAnimalSet looks in a standalone helper, and only what the app ships of it (manifest.json, svg/,
# pdf/*.pdf), not the generator's checksums or .gitignore; the host list files are the host area's
# FRIENDS_HOST_RESOURCES. Recursive '=' because host.mk sorts after this file. The word list needs nothing here: the
# identity area compiles it into the helper. Files are listed one by one, never as a directory, because the bundle
# stamp depends on each source: a directory's time changes only when a file is added or removed, so an animal edited
# in place would otherwise leave the bundle stale.
FRIENDS_HELPER_ANIMALS := friends/avatars/animals
FRIENDS_HELPER_ANIMAL_RESOURCES = $(if $(wildcard $(FRIENDS_HELPER_ANIMALS)/manifest.json), \
	$(FRIENDS_HELPER_ANIMALS)/manifest.json=Friends/animals/manifest.json \
	$(foreach svg,$(wildcard $(FRIENDS_HELPER_ANIMALS)/svg/*.svg),$(svg)=Friends/animals/svg/$(notdir $(svg))) \
	$(foreach pdf,$(wildcard $(FRIENDS_HELPER_ANIMALS)/pdf/*.pdf),$(pdf)=Friends/animals/pdf/$(notdir $(pdf))))
FRIENDS_HELPER_BUNDLE_RESOURCES = $(FRIENDS_HELPER_ANIMAL_RESOURCES) $(FRIENDS_HOST_RESOURCES) \
	$(FRIENDS_HELPER_RESOURCES)
FRIENDS_HELPER_RESOURCE_SOURCES = $(foreach r,$(FRIENDS_HELPER_BUNDLE_RESOURCES),$(firstword $(subst =, ,$(r))))

# Stamps stand in for the bundle as a make target: make cannot name a path with a space in it.
FRIENDS_HELPER_APP := $(FRIENDS_BUILD)/$(FRIENDS_HELPER_APP_NAME).app

# What the apps embed (ShenzhenPDF's MAC_FRIENDS_EMBED, Shenzhen Files' and Shenzhen 3D's setup-friends.sh, which
# build friends-helper-bundle and copy that path): the Rust helper's bundle (rust-bundle.mk). FRIENDS_HELPER_BUNDLE_STAMP
# is its stamp.
FRIENDS_HELPER_RUST_SHIPPED_STAMP := $(FRIENDS_HELPER_BUILD)/rust-shipped.stamp
FRIENDS_HELPER_BUNDLE_STAMP := $(FRIENDS_HELPER_RUST_SHIPPED_STAMP)
# Licences of what the executable links, as Contents/Resources/Licenses/<name>.txt: libsodium and cJSON, the
# online transport's stack (ADR 0009 § Licences), and miniupnpc for the NAT techniques' UPnP. Mbed TLS's LICENSE
# holds both of its licences (Apache-2.0, which Friends uses, and GPL-2.0-or-later), and goes whole.
FRIENDS_HELPER_LICENSES := ../ext/libsodium/LICENSE=libsodium ../ext/cjson/LICENSE=cJSON \
	../ext/libdatachannel/LICENSE=libdatachannel ../ext/libjuice/LICENSE=libjuice ../ext/usrsctp/LICENSE.md=usrsctp \
	../ext/plog/LICENSE=plog ../ext/mbedtls/LICENSE=mbedtls ../ext/miniupnpc/LICENSE=miniupnpc
# The icon notification banners show beside "Shenzhen Friends" (CFBundleIconFile), made from AppIcon.svg.
FRIENDS_HELPER_ICON := $(FRIENDS_HELPER_DIR)/AppIcon.icns
# The bundle around an executable, in $(1) from $(2) (rust-bundle.mk calls it): the identifier, keys, icon,
# licences, resources and signature the Objective-C helper's bundle had, so the apps' spawn, the client's signature
# check and the Keychain item's access list see the same helper. $(3): more licences, as FRIENDS_HELPER_LICENSES lists
# them (the Rust helper's crates).
define friends_helper_assemble
rm -rf "$(1)"
mkdir -p "$(1)/Contents/MacOS" "$(1)/Contents/Resources/Licenses"
cp "$(FRIENDS_HELPER_DIR)/Info.plist" "$(1)/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(FRIENDS_HELPER_SHORT_VERSION)" "$(1)/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(FRIENDS_HELPER_BUILD_NUMBER)" "$(1)/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :SZFriendsBuildNumber $(FRIENDS_HELPER_BUILD_NUMBER)" "$(1)/Contents/Info.plist"
plutil -lint -s "$(1)/Contents/Info.plist"
cp "$(2)" "$(1)/Contents/MacOS/$(FRIENDS_HELPER_APP_NAME)"
cp "$(FRIENDS_HELPER_ICON)" "$(1)/Contents/Resources/AppIcon.icns"
@for entry in $(FRIENDS_HELPER_LICENSES) $(3); do \
	echo "cp $${entry%%=*} Licenses/$${entry#*=}.txt"; \
	cp "$${entry%%=*}" "$(1)/Contents/Resources/Licenses/$${entry#*=}.txt" || exit 1; \
done
@for entry in $(FRIENDS_HELPER_BUNDLE_RESOURCES); do \
	source=$${entry%%=*}; destination=$${entry#*=}; \
	[ "$$destination" = "$$entry" ] && destination=$$(basename "$$source"); \
	mkdir -p "$$(dirname "$(1)/Contents/Resources/$$destination")"; \
	echo "cp -R $$source Resources/$$destination"; \
	cp -R "$$source" "$(1)/Contents/Resources/$$destination" || exit 1; \
done
xattr -cr "$(1)"
@if [ "$(FRIENDS_HELPER_SIGN_IDENTITY)" = "-" ]; then \
	echo 'codesign --force --sign - "$(1)"'; codesign --force --sign - "$(1)"; \
else \
	codesign --force --timestamp --options runtime --sign "$(FRIENDS_HELPER_SIGN_IDENTITY)" "$(1)"; \
fi
endef

.PHONY: friends-helper-bundle
friends-helper-bundle: $(FRIENDS_HELPER_BUNDLE_STAMP)
