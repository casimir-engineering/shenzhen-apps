# The Rust helper (core-rs's szfriends-helper, ADR 0028) packaged as the apps embed a helper: "Shenzhen Friends.app"
# with the Objective-C helper's identifier, Info.plist keys, icon, licences, resources and signing (helper.mk's
# friends_helper_assemble), so the apps' spawn, the client's signature check and the Keychain item's access list see
# the same helper; plus Licenses/rust-crates.txt, the licences of the crates it links. Included by friends/friends.mk's
# wildcard, after helper.mk.
#
#   friends-helper-rust-bundle   $(FRIENDS_HELPER_RUST_APP): the release build for each of FRIENDS_HELPER_RUST_ARCHS
#                                (default the app's MAC_ARCH, arm64; "arm64 x86_64" joins the two with lipo, which
#                                needs a toolchain with both standard libraries: FRIENDS_HELPER_RUST_CARGO="rustup run
#                                stable cargo"), for the app's macOS floor (MACOSX_DEPLOYMENT_TARGET, 12.0), with the
#                                build stamp the bundle's CFBundleVersion names; then checked: the stamp, the floor,
#                                the architectures, system libraries only, the signature.
#
# helper.mk's friends-helper-bundle puts this bundle at $(FRIENDS_HELPER_APP), which every app's packaging copies.
#
# The stamp (core-rs/crates/szfriends-helper/build.rs) is the helper's version and build number compiled in: the Rust
# helper reads its own build from it, where the Objective-C one reads SZFriendsBuildNumber from its Info.plist, so the
# two must be the same number. cargo rebuilds when the numbers change; the bundle is made again when they, the
# architectures, the floor, the signing identity or the test switches change (a record rewritten as make reads this
# file). cargo runs every time and decides itself what to rebuild; the executable it gives is copied only when its
# bytes changed, so an app that depends on the bundle relinks only then.

FRIENDS_HELPER_RUST_DIR := $(FRIENDS_BUILD)/rust-helper
FRIENDS_HELPER_RUST_APP := $(FRIENDS_HELPER_RUST_DIR)/$(FRIENDS_HELPER_APP_NAME).app
FRIENDS_HELPER_RUST_STAMP := $(FRIENDS_HELPER_RUST_DIR)/bundle.stamp
FRIENDS_HELPER_RUST_EXE := $(FRIENDS_HELPER_RUST_DIR)/szfriends-helper
FRIENDS_HELPER_RUST_ARCHS ?= $(MAC_ARCH)
FRIENDS_HELPER_RUST_CARGO ?= cargo
FRIENDS_HELPER_RUST_TARGET = $(abspath $(FRIENDS_BUILD))/core-rs/helper-target

FRIENDS_HELPER_RUST_CONFIG := $(FRIENDS_HELPER_RUST_DIR)/config
FRIENDS_HELPER_RUST_CONFIG_TEXT = $(FRIENDS_HELPER_SHORT_VERSION) $(FRIENDS_HELPER_BUILD_NUMBER) \
	$(FRIENDS_HELPER_RUST_ARCHS) $(MACOSX_DEPLOYMENT_TARGET) $(FRIENDS_HELPER_SIGN_IDENTITY) \
	$(FRIENDS_TEST_BUILD_FLAGS)
FRIENDS_HELPER_RUST_CONFIG_NOW := $(shell mkdir -p "$(FRIENDS_HELPER_RUST_DIR)" && \
	printf '%s\n' '$(strip $(FRIENDS_HELPER_RUST_CONFIG_TEXT))' | cmp -s - "$(FRIENDS_HELPER_RUST_CONFIG)" || \
	printf '%s\n' '$(strip $(FRIENDS_HELPER_RUST_CONFIG_TEXT))' > "$(FRIENDS_HELPER_RUST_CONFIG)")

.PHONY: friends-helper-rust-cargo
friends-helper-rust-cargo:

$(FRIENDS_HELPER_RUST_EXE): friends-helper-rust-cargo $(FRIENDS_HELPER_RUST_CONFIG)
	@mkdir -p "$(@D)"
	@set -e; slices=; \
	for arch in $(FRIENDS_HELPER_RUST_ARCHS); do \
		triple=$$(echo "$$arch" | sed 's/^arm64$$/aarch64/')-apple-darwin; \
		echo "cargo build --release --target $$triple -p szfriends-helper" \
			"(version $(FRIENDS_HELPER_SHORT_VERSION), build $(FRIENDS_HELPER_BUILD_NUMBER), macOS $(MACOSX_DEPLOYMENT_TARGET))"; \
		env MACOSX_DEPLOYMENT_TARGET="$(MACOSX_DEPLOYMENT_TARGET)" \
			SZFRIENDS_HELPER_VERSION="$(FRIENDS_HELPER_SHORT_VERSION)" \
			SZFRIENDS_HELPER_BUILD="$(FRIENDS_HELPER_BUILD_NUMBER)" \
			FRIENDS_TEST_BUILD_FLAGS="$(FRIENDS_TEST_BUILD_FLAGS)" \
			CARGO_TARGET_DIR="$(FRIENDS_HELPER_RUST_TARGET)" \
			$(FRIENDS_HELPER_RUST_CARGO) build $(FRIENDS_CORE_RS_MANIFEST) --locked --release --quiet \
			-p szfriends-helper --bin szfriends-helper --target "$$triple"; \
		slices="$$slices $(FRIENDS_HELPER_RUST_TARGET)/$$triple/release/szfriends-helper"; \
	done; \
	set -- $$slices; \
	if [ $$# -eq 1 ]; then cp "$$1" "$@.new"; else lipo -create "$$@" -output "$@.new"; fi; \
	if cmp -s "$@.new" "$@"; then rm -f "$@.new"; else mv -f "$@.new" "$@"; echo "new $@"; fi

# The licences of every third-party crate the executable links (core-rs/tools/crate-licences.py, from cargo tree and
# cargo metadata), as Contents/Resources/Licenses/rust-crates.txt beside the C libraries' own. Made after the cargo
# build, which has fetched every crate's sources; again when Cargo.lock or the helper's manifest changes.
FRIENDS_HELPER_RUST_LICENCES := $(FRIENDS_HELPER_RUST_DIR)/rust-crates.txt
$(FRIENDS_HELPER_RUST_LICENCES): $(FRIENDS_CORE_RS_DIR)/Cargo.lock $(FRIENDS_CORE_RS_DIR)/tools/crate-licences.py \
		$(FRIENDS_CORE_RS_DIR)/crates/szfriends-helper/Cargo.toml | $(FRIENDS_HELPER_RUST_EXE)
	python3 -I $(FRIENDS_CORE_RS_DIR)/tools/crate-licences.py $(FRIENDS_CORE_RS_DIR)/Cargo.toml \
		$(subst arm64,aarch64,$(firstword $(FRIENDS_HELPER_RUST_ARCHS)))-apple-darwin "$@" $(FRIENDS_HELPER_RUST_CARGO)

$(FRIENDS_HELPER_RUST_STAMP): $(FRIENDS_HELPER_RUST_EXE) $(FRIENDS_HELPER_RUST_CONFIG) $(FRIENDS_HELPER_RUST_LICENCES) \
		$(FRIENDS_HELPER_DIR)/Info.plist $(FRIENDS_HELPER_DIR)/helper.mk $(FRIENDS_HELPER_DIR)/rust-bundle.mk \
		$(FRIENDS_HELPER_ICON) $(foreach license,$(FRIENDS_HELPER_LICENSES),$(firstword $(subst =, ,$(license)))) \
		$$(FRIENDS_HELPER_RESOURCE_SOURCES)
	$(call friends_helper_assemble,$(FRIENDS_HELPER_RUST_APP),$(FRIENDS_HELPER_RUST_EXE),\
		$(FRIENDS_HELPER_RUST_LICENCES)=rust-crates)
	$(call friends_helper_rust_check,$(FRIENDS_HELPER_RUST_APP))
	@touch "$@"

# What a Rust helper bundle must be before an app embeds it ($(1)): the build its stamp carries is its CFBundleVersion
# and SZFriendsBuildNumber, each slice runs on the app's macOS floor and links only the system, and the signature holds.
# The executable is run with --version, which prints its stamp and does nothing else (in a test home of its own all
# the same, so a helper that did more could never reach the person's).
define friends_helper_rust_check
@exe="$(1)/Contents/MacOS/$(FRIENDS_HELPER_APP_NAME)"; plist="$(1)/Contents/Info.plist"; \
	build=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$$plist"); \
	test "$$build" = "$$(/usr/libexec/PlistBuddy -c 'Print :SZFriendsBuildNumber' "$$plist")" || \
		{ echo "$$plist: CFBundleVersion and SZFriendsBuildNumber differ" >&2; exit 1; }; \
	stamp=$$(SZFRIENDS_STATE_DIR="$(abspath $(FRIENDS_HELPER_RUST_DIR))/version-check" "$$exe" --version) || \
		{ echo "$$exe --version failed" >&2; exit 1; }; \
	case "$$stamp" in *" build $$build "*) ;; \
		*) echo "the Rust helper's stamp ($$stamp) is not CFBundleVersion $$build" >&2; exit 1;; esac; \
	for arch in $$(lipo -archs "$$exe"); do \
		vtool -arch $$arch -show-build "$$exe" | grep -q "minos $(MACOSX_DEPLOYMENT_TARGET)$$" || \
			{ echo "$$exe ($$arch) is not built for macOS $(MACOSX_DEPLOYMENT_TARGET)" >&2; exit 1; }; \
		extra=$$(otool -arch $$arch -L "$$exe" | sed -n 's/^[[:space:]]*\([^ ]*\) (compatibility.*/\1/p' | \
			grep -v -e '^/usr/lib/' -e '^/System/Library/'); \
		test -z "$$extra" || { echo "$$exe ($$arch) links outside the system: $$extra" >&2; exit 1; }; \
	done; \
	codesign --verify --strict "$(1)"; \
	echo "$(FRIENDS_HELPER_APP_NAME).app (Rust): $$stamp; $$(lipo -archs "$$exe"); $$(stat -f %z "$$exe") bytes"
endef

# The bundle the apps embed (helper.mk's FRIENDS_HELPER_BUNDLE_STAMP). Its stamp's folder, $(FRIENDS_HELPER_BUILD), is
# made here: the Objective-C helper's build made it before, and a fresh tree has nothing else that does.
$(FRIENDS_HELPER_RUST_SHIPPED_STAMP): $(FRIENDS_HELPER_RUST_STAMP)
	rm -rf "$(FRIENDS_HELPER_APP)"
	cp -R "$(FRIENDS_HELPER_RUST_APP)" "$(FRIENDS_HELPER_APP)"
	codesign --verify --strict "$(FRIENDS_HELPER_APP)"
	@mkdir -p "$(@D)"
	@touch "$@"

.PHONY: friends-helper-rust-bundle
friends-helper-rust-bundle: $(FRIENDS_HELPER_RUST_STAMP)
