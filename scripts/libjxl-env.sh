# Sourced by the build scripts (test.sh, make-app.sh) from the package root. Loupe builds for $DEPS_ARCH
# ($DEPS_TRIPLE): the Mac's own architecture unless set; `DEPS_ARCH=x86_64` on Apple Silicon is a cross build for Intel
# Macs on macOS 26 (test.sh then runs the tests under Rosetta). It links its decoders statically, Loupe's own libjxl among them: scripts/deps.sh downloads the prebuilt
# ones into .deps/<arch> (or $LOUPE_DEPS) the first time, or builds them (scripts/build-deps.sh). Their pkg-config
# files come ahead of Homebrew's, and the system-library targets use them to find the pinned headers and archives.
# Homebrew's libjxl lacks JxlDecoderGetDCImage.
DEPS_ARCH=${DEPS_ARCH:-$(uname -m)}
DEPS_TRIPLE=$DEPS_ARCH-apple-macosx26.0
# Swift Build can stamp the deployment version as the link SDK even while
# compiling against a newer SDK. AppKit uses the link SDK to opt into titlebar
# layout changes. Preserve the deployment target and record the actual SDK.
DEPS_LINKER_ARGS=(-Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker "$(xcrun --sdk macosx --show-sdk-version)")
export DEPS_ARCH DEPS_TRIPLE
export LOUPE_DEPS="${LOUPE_DEPS:-$PWD/.deps/$DEPS_ARCH}"
export PKG_CONFIG_PATH="$LOUPE_DEPS/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
scripts/deps.sh fetch
