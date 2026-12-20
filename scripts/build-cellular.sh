#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Builds the read-only cellular compatibility daemon (guest/cellular, arm64e, iOS SDK)
# into build/guest-cellular/idroid-cellular, ad hoc signed with its entitlements.
set -eu
cd "$(dirname "$0")/.."
O=build/guest-cellular
mkdir -p "$O"
T="$O/idroid-cellular.new"
rm -f "$T"
trap 'rm -f "$T"' EXIT
xcrun -sdk iphoneos clang -arch arm64e -miphoneos-version-min=27.0 -O1 -Wall -fobjc-arc \
  -framework Foundation guest/cellular/idroid-cellular.m -o "$T"
codesign -f -s - --entitlements guest/cellular/entitlements.plist "$T"
mv "$T" "$O/idroid-cellular"
ls -l "$O/idroid-cellular"

D="$O/idroid-cellular-compat.dylib.new"
rm -f "$D"
xcrun -sdk iphoneos clang -arch arm64e -miphoneos-version-min=27.0 -Os -fobjc-arc -Wall \
  -dynamiclib -install_name /usr/libexec/idroid-cellular-compat.dylib \
  -Wl,-undefined,dynamic_lookup -framework Foundation \
  guest/cellular/CellularCompat.m -o "$D"
codesign -f -s - "$D"
mv "$D" "$O/idroid-cellular-compat.dylib"
ls -l "$O/idroid-cellular-compat.dylib"
