#!/usr/bin/env bash
# Builds build/Loupe.app (release, for $DEPS_ARCH: the Mac's own architecture unless set, scripts/libjxl-env.sh). Only
# the Loupe product is built. Its decoders (libjpeg-turbo, Loupe's own libjxl and their dependencies) are linked in
# statically (scripts/build-deps.sh), so the app bundles no dylibs; libheif is not linked by the app.
# Usage: scripts/make-app.sh [--install] [--distribution] [--label NAME] [--live-ui | --navigation-rc]
# Playback is declared in the installed app (--install) and in distribution bundles (--distribution).
# --label, or env LOUPE_BUILD_LABEL, names the build in Loupe › About Loupe, e.g. L7.
set -euo pipefail
cd "$(dirname "$0")/.."
install=0
distribution=0
live_ui=0
navigation_rc=0
configuration=release
label=${LOUPE_BUILD_LABEL:-}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install) install=1 ;;
        --distribution) distribution=1 ;;
        --navigation-rc) navigation_rc=1 ;;
        --live-ui) live_ui=1 ;;
        --label) label=${2:?--label needs a name}; shift ;;
        --label=*) label=${1#--label=} ;;
        *) echo "error: unknown argument $1" >&2; exit 1 ;;
    esac
    shift
done
if [[ $navigation_rc == 1 ]]; then
    [[ $live_ui == 0 && ${LOUPE_ZOOM_LAB:-0} == 0 ]] || exit 2
    LOUPE_LOGICAL_TABS=1
    label=${label:-Navigation RC}
fi
if [[ $live_ui == 1 ]]; then
    if [[ $install == 1 || $distribution == 1 ]]; then
        echo "error: --live-ui creates a development app only" >&2
        exit 1
    fi
    configuration=debug
    LOUPE_WEB_FILE_PILOT=1
    label=${label:-Live UI}
fi
. scripts/libjxl-env.sh
swift build -c "$configuration" --jobs 4 --triple "$DEPS_TRIPLE" --product Loupe
app=build/Loupe.app
if [[ ${LOUPE_LOGICAL_TABS:-0} == 1 ]]; then
    LOUPE_WEB_FILE_PILOT=1
    LOUPE_DIRECT_FOLDERS=1
fi
if [[ ${LOUPE_WEB_FILE_PILOT:-0} == 1 ]]; then
    app="build/Loupe WebKit Pilot.app"
    if [[ ${LOUPE_LOGICAL_TABS:-0} == 1 ]]; then app="build/Loupe Mission.app"; fi
fi
if [[ ${LOUPE_ZOOM_LAB:-0} == 1 ]]; then
    [[ ${LOUPE_LOGICAL_TABS:-0} == 1 && $live_ui == 0 && $install == 0 && $distribution == 0 ]] || exit 2
    app="build/Loupe Zoom Lab.app"
fi
if [[ $navigation_rc == 1 ]]; then app="build/Loupe.app"; fi
if [[ $live_ui == 1 ]]; then app="build/Loupe Live UI.app"; fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
built=$(swift build -c "$configuration" --triple "$DEPS_TRIPLE" --show-bin-path)/Loupe
cp "$built" "$app/Contents/MacOS/Loupe"
if [[ $live_ui == 1 ]]; then
    # The debug linker adds a build-local framework search path. The app links statically.
    debug_path="$(cd "$(dirname "$built")" && pwd -P)/PackageFrameworks"
    if otool -l "$built" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | grep -Fx "$debug_path" >/dev/null; then
        install_name_tool -delete_rpath "$debug_path" "$app/Contents/MacOS/Loupe"
    fi
fi
# Immutable grain pattern banks and their provenance/license accompany the render module.
grain_bundle="$(dirname "$built")/Loupe_LoupeRender.bundle"
[[ -d "$grain_bundle" ]] || { echo "error: missing grain resource bundle" >&2; exit 1; }
cp -R "$grain_bundle" "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/Licenses/libplacebo"
mkdir -p "$app/Contents/Resources/Licenses/MTTransitions"
cp third_party/MTTransitions/LICENSE third_party/MTTransitions/SOURCE "$app/Contents/Resources/Licenses/MTTransitions/"
cp third_party/libplacebo/LICENSE third_party/libplacebo/SOURCE "$app/Contents/Resources/Licenses/libplacebo/"
mkdir -p "$app/Contents/Resources/Licenses/libjxl"
cp third_party/libjxl/LICENSE third_party/libjxl/PATENTS "$app/Contents/Resources/Licenses/libjxl/"
mkdir -p "$app/Contents/Resources/Licenses/libarchive"
cp third_party/libarchive/COPYING "$app/Contents/Resources/Licenses/libarchive/"
mkdir -p "$app/Contents/Resources/Licenses/unarr"
cp third_party/unarr/{AUTHORS,COPYING,SOURCE} "$app/Contents/Resources/Licenses/unarr/"
cp LICENSE "$app/Contents/Resources/Licenses/unarr/GPL-3.0"
# The symbols go to build/Loupe.dSYM, for symbolicating crash reports, not into the app (~5 MB less).
if [[ $live_ui == 0 ]]; then
    rm -rf build/Loupe.dSYM
    dsymutil "$built" -o build/Loupe.dSYM >/dev/null 2>&1 || echo "warning: no build/Loupe.dSYM (dsymutil failed)" >&2
    strip "$app/Contents/MacOS/Loupe"
fi
[[ $(lipo -archs "$app/Contents/MacOS/Loupe") == "$DEPS_ARCH" ]] \
    || { echo "error: Loupe is $(lipo -archs "$app/Contents/MacOS/Loupe"), not $DEPS_ARCH" >&2; exit 1; }
# The bundle must run on a Mac without Homebrew: every link of the binary must be a system library (or a dylib inside
# Contents/Frameworks, should one come back), and no rpath may point outside the bundle/system.
# (Command output is captured first: with pipefail, `otool | grep -q` can fail spuriously when grep quits early.)
check_links() {
    local bad=0 file links rpaths line name
    for file in "$app/Contents/MacOS/Loupe" "$app"/Contents/Frameworks/*.dylib; do
        [[ -f "$file" ]] || continue
        links=$(otool -L "$file" | tail -n +2 | sed -E 's/^[[:space:]]+//; s/ \(compatibility.*$//')
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            case "$line" in
                */libarchive*.dylib)
                    echo "error: $file links $line instead of static libarchive" >&2; bad=1 ;;
                /usr/lib/* | /System/*) ;;
                @rpath/*)
                    name=${line#@rpath/}
                    if [[ ! -f "$app/Contents/Frameworks/$name" ]]; then
                        echo "error: $file links $line, which is not in Contents/Frameworks" >&2; bad=1
                    fi ;;
                *) echo "error: $file links $line" >&2; bad=1 ;;
            esac
        done <<<"$links"
        rpaths=$(otool -l "$file" | awk '/cmd LC_RPATH/ {r=1} r && $1 == "path" {print $2; r=0}')
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            case "$line" in
                /usr/lib/* | /System/* | @loader_path | @loader_path/* | @executable_path/*) ;;
                *) echo "error: $file has LC_RPATH $line" >&2; bad=1 ;;
            esac
        done <<<"$rpaths"
    done
    return $bad
}
if ! check_links; then
    echo "error: Loupe.app links something outside the allow-list (see above)" >&2
    exit 1
fi
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ $live_ui == 1 ]]; then
    plist="$app/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string local.loupe.liveui "$plist"
    plutil -replace CFBundleDisplayName -string "Loupe Live UI" "$plist"
    plutil -replace CFBundleName -string "Loupe Live UI" "$plist"
    plutil -insert LoupeLiveUI -bool true "$plist"
    plutil -remove CFBundleURLTypes "$plist"
    plutil -remove CFBundleDocumentTypes "$plist"
fi
# SwiftPM does not emit Xcode's extension-point registration file. Ship the declaration
# that matches AppExtensionPoint.playback in EmbeddedPlayback.swift only where playback is needed.
add_playback_extension_point() {
    mkdir -p "$1/Contents/Extensions"
    cp Resources/Loupe.appexpt "$1/Contents/Extensions/Loupe.appexpt"
}
if [[ $distribution == 1 ]]; then
    add_playback_extension_point "$app"
fi
# The build's identity for About Loupe (LoupeCore BuildInfo): commit (+dirty with uncommitted changes, the local
# Package.resolved and release.yaml aside), branch, build time with its time zone and the label. A tag checkout
# (detached HEAD) names CI's ref (GITHUB_REF_NAME), else "detached". Git is asked only when this tree is a repository's
# root: a source tree without its own .git inside another repository would take that one's commit; without git, or
# there, commit and branch read "unknown".
commit=unknown branch=unknown
top=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [[ -n $top && $(cd "$top" && pwd -P) == "$(pwd -P)" ]]; then
    commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
    branch=$(git symbolic-ref -q --short HEAD || echo "${GITHUB_REF_NAME:-detached}")
    [[ -z $(git status --porcelain -- . ':!Package.resolved' ':!release.yaml' 2>/dev/null) ]] || commit+="+dirty"
fi
for pair in "LoupeBuildCommit=$commit" "LoupeBuildBranch=$branch" "LoupeBuildDate=$(date '+%Y-%m-%d %H:%M %z')" \
    "LoupeBuildLabel=$label"; do
    plutil -replace "${pair%%=*}" -string "${pair#*=}" "$app/Contents/Info.plist"
done
if [[ ${LOUPE_WEB_FILE_PILOT:-0} == 1 ]]; then
    plutil -replace LoupeWebFilePilot -bool true "$app/Contents/Info.plist"
    if [[ ${LOUPE_LOGICAL_TABS:-0} == 1 ]]; then
        plist="$app/Contents/Info.plist"
        plutil -replace LoupeLogicalTabs -bool true "$plist"
        if [[ $live_ui != 1 && $navigation_rc == 0 ]]; then
            plutil -replace CFBundleIdentifier -string local.loupe.mission46 "$plist"
            plutil -replace CFBundleDisplayName -string "Loupe Mission" "$plist"
            plutil -replace CFBundleName -string "Loupe Mission" "$plist"
            for key in CFBundleDocumentTypes CFBundleURLTypes UTExportedTypeDeclarations UTImportedTypeDeclarations; do
                if plutil -extract "$key" xml1 -o - "$plist" >/dev/null 2>&1; then plutil -remove "$key" "$plist"; fi
            done
        fi
    fi
    if [[ ${LOUPE_DIRECT_FOLDERS:-0} == 1 ]]; then
        plutil -replace LoupeDirectFolders -bool true "$app/Contents/Info.plist"
    fi
fi
# Document icons, one per format (CFBundleTypeIconFile in Info.plist), from the image lab's doc_icons.sh.
if [[ ${LOUPE_ZOOM_LAB:-0} == 1 || $navigation_rc == 1 ]]; then
    cp Sources/Loupe/WebUI/renderer.js "$app/Contents/Resources/"
    plist="$app/Contents/Info.plist"
    plutil -replace LoupeToolbarAccessory -bool true "$plist"
    plutil -replace LoupeZoomLab -bool true "$plist"
    plutil -replace LoupeNativeFolderShell -bool true "$plist"
    plutil -replace LoupeNativeViewerCommands -bool true "$plist"
    if [[ $navigation_rc == 1 ]]; then
        plutil -replace LoupeNavigationRC -bool true "$plist"
    else
        plutil -replace CFBundleIdentifier -string local.loupe.zoom763 "$plist"
        for key in CFBundleName CFBundleDisplayName; do
            plutil -replace "$key" -string "Loupe Zoom Lab" "$plist"
        done
    fi
fi
cp Resources/DocumentIcons/*.icns "$app/Contents/Resources/"
# App icon: the Icon Composer package (art.png rendered outside this repository) is compiled by
# actool into Assets.car (Liquid Glass icon, CFBundleIconName) plus AppIcon.icns (CFBundleIconFile, for older
# readers). actool ships with Xcode, not with the Command Line Tools; without it the app builds with the generic
# icon. Absolute paths: actool runs in a long-lived helper that resolves relative paths against its own directory.
if xcrun --find actool >/dev/null 2>&1; then
    icon_tmp=$(mktemp -d)
    xcrun actool "$PWD/Resources/Icons/AppIcon.icon" --compile "$PWD/$app/Contents/Resources" --platform macosx \
        --minimum-deployment-target 26.0 --app-icon AppIcon \
        --output-partial-info-plist "$icon_tmp/partial.plist" >"$icon_tmp/actool.log" 2>&1 \
        || { cat "$icon_tmp/actool.log" >&2; echo "error: actool failed to compile the app icon" >&2; exit 1; }
    for f in Assets.car AppIcon.icns; do
        [[ -f "$app/Contents/Resources/$f" ]] || { echo "error: actool did not produce $f" >&2; exit 1; }
    done
    # The `app-icon` alternates (one full-bleed picture each; actool cuts the rounded square and adds the glass
    # edge): only their .icns is kept, as Contents/Resources/AppIcons/<name>.icns, which the app sets as its
    # Dock icon at run time. Their Assets.car goes, so the bundle's own icon stays AppIcon.
    mkdir -p "$app/Contents/Resources/AppIcons"
    for package in Resources/Icons/Alternates/*.icon; do
        name=$(basename "$package" .icon)
        mkdir -p "$icon_tmp/$name"
        xcrun actool "$PWD/$package" --compile "$icon_tmp/$name" --platform macosx \
            --minimum-deployment-target 26.0 --app-icon "$name" \
            --output-partial-info-plist "$icon_tmp/$name.plist" >"$icon_tmp/actool.log" 2>&1 \
            || { cat "$icon_tmp/actool.log" >&2; echo "error: actool failed to compile $package" >&2; exit 1; }
        [[ -f "$icon_tmp/$name/$name.icns" ]] || { echo "error: actool did not produce $name.icns" >&2; exit 1; }
        cp "$icon_tmp/$name/$name.icns" "$app/Contents/Resources/AppIcons/"
    done
    rm -rf "$icon_tmp"
else
    echo "warning: actool not found (needs Xcode); Loupe.app gets the generic icon" >&2
fi
# Signed with the local identity "Local Code Signing" (login keychain) when present: the designated requirement is then
# the bundle ID and the certificate, the same for every build, so TCC grants (network volumes, Accessibility) survive
# rebuilds; ad hoc it is the build's own hash, and every new build must be allowed again.
if security find-identity -p codesigning | grep -q '"Local Code Signing"'; then
    signing_identity="Local Code Signing"
else
    echo "warning: no \"Local Code Signing\" identity: signed ad hoc, TCC grants must be given again" >&2
    signing_identity=-
fi
sign_app() {
    codesign --force --sign "$signing_identity" --entitlements Resources/Loupe.entitlements "$1"
    codesign --verify --deep --strict "$1"
}
sign_app "$app"
echo "Built $app"
if [[ $install == 1 ]]; then
    mkdir -p "$HOME/Applications"
    install_tmp=$(mktemp -d "$HOME/Applications/.loupe-install.XXXXXX")
    staged_app="$install_tmp/Loupe.app"
    previous_app="$install_tmp/previous"
    installed_app="$HOME/Applications/Loupe.app"
    # Keep a staged previous version if restoring it fails or installation is interrupted.
    trap 'if [[ ! -e "$previous_app" && ! -L "$previous_app" ]]; then rm -rf "$install_tmp"; fi' EXIT
    cp -R "$app" "$staged_app"
    if [[ $distribution == 0 ]]; then
        add_playback_extension_point "$staged_app"
        sign_app "$staged_app"
    fi
    if [[ -e "$installed_app" || -L "$installed_app" ]]; then
        mv "$installed_app" "$previous_app"
    fi
    if ! mv "$staged_app" "$installed_app"; then
        if [[ -e "$previous_app" || -L "$previous_app" ]]; then
            mv "$previous_app" "$installed_app" || echo "Previous installation saved at $previous_app" >&2
        fi
        exit 1
    fi
    rm -rf "$install_tmp"
    echo "Installed to ~/Applications/Loupe.app"
fi
