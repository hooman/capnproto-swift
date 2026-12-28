#!/usr/bin/env bash
# Every place that tells a reader the current version agrees with what `capnpc-swift --version`
# prints (Sources/CapnpcSwiftCore/Driver.swift). CI runs it on each PR, and ci/check-release.sh
# before a release. SECURITY.md still named 0.3.x as supported when 0.5.0 was out.
#
# Usage: ci/check-version.sh
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(sed -n 's/^let capnpcSwiftVersion = "\(.*\)"$/\1/p' Sources/CapnpcSwiftCore/Driver.swift)"
[ -n "$version" ] || { echo "::error::no capnpcSwiftVersion in Sources/CapnpcSwiftCore/Driver.swift"; exit 1; }
minor="$(cut -d. -f1,2 <<<"$version")"
tutorial=Sources/CapnpRuntime/CapnpRuntime.docc/Tutorials/GettingStartedWithCapnProto/Resources/03-Package.swift
fail=0

expect() { # file, text it must contain
    grep -qF -- "$2" "$1" && return
    echo "::error::$1 does not say: $2"
    fail=1
}
expect README.md "The current release is \`$version\`"
expect README.md "| Tagged release | ✅ \`$version\`"
if [[ "$version" == *-* ]]; then
    # A candidate sorts before its release, so only its exact version resolves to it. The
    # supported version stays the last stable one.
    pin="$version"
else
    pin="$minor.0"
    expect SECURITY.md "(currently \`$minor.x\`)"
fi
expect README.md ".upToNextMinor(from: \"$pin\")"
expect "$tutorial" ".upToNextMinor(from: \"$pin\")"

[ "$fail" -eq 0 ] && echo "VERSION CHECK: PASS $version"
exit "$fail"
