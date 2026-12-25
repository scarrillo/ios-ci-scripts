#!/bin/sh
#
# firebase_upload_symbols.sh - Upload dSYM files to Firebase Crashlytics
#
# SPDX-License-Identifier: MIT
# Copyright (c) 2024-2025 Shawn Carrillo
#
# Bash Reference: https://tldp.org/LDP/abs/html/comparison-ops.html
# Shell options:
#   set -e : Exit immediately if a command exits with a non-zero status
# Test operators:
#   -n STRING : True if string is not empty
#   -z STRING : True if string is empty
#   -d PATH   : True if path exists and is a directory
#   -f PATH   : True if path exists and is a regular file
#

set -e

# CI_WORKSPACE_PATH is Xcode Cloud's own variable — generic $CI is exported by
# every CI system (GitHub Actions, etc.), where the Xcode Cloud branch's
# CI_* paths are unset and set -e fails the build.
#
# This branch is for Xcode Cloud's POST-XCODEBUILD ci_scripts context only:
# CI_ARCHIVE_PATH exists after the archive completes. Invoking this script as
# a build phase ON Xcode Cloud would land here mid-archive with an empty
# CI_ARCHIVE_PATH — run it from ci_post_xcodebuild.sh instead.
if [ -n "$CI_WORKSPACE_PATH" ]; then
	# Honor a caller-provided GOOGLE_PLIST; default preserves existing behavior.
	GOOGLE_PLIST="${GOOGLE_PLIST:-$CI_WORKSPACE_PATH/repository/$CI_PRODUCT/GoogleService-Info.plist}"

	if [ ! -f "$GOOGLE_PLIST" ]; then
		echo "note: Firebase Crashlytics: skipping - GoogleService-Info.plist not found at $GOOGLE_PLIST"
		exit 0
	fi

	UPLOAD_SYMBOLS="$CI_DERIVED_DATA_PATH/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/upload-symbols"
	DSYM_DIR="$CI_ARCHIVE_PATH/dSYMs/"

	if [ ! -x "$UPLOAD_SYMBOLS" ]; then
		echo "error: Firebase Crashlytics: upload-symbols binary not found at $UPLOAD_SYMBOLS"
		exit 1
	fi

	# upload-symbols 3.21+ (firebase-ios-sdk >= 12.12.1) resolves CoreSymbolication
	# via DEVELOPER_DIR rather than LaunchServices, which avoids a deterministic
	# SIGSEGV (exit 139) on CI runners with non-default Xcode paths
	# (see firebase/firebase-ios-sdk#15896).
	if [ -z "$DEVELOPER_DIR" ] && command -v xcode-select >/dev/null 2>&1; then
		DEVELOPER_DIR=$(xcode-select -p 2>/dev/null || true)
	fi
	if [ -n "$DEVELOPER_DIR" ]; then
		export DEVELOPER_DIR
	fi

	UPLOAD_SYMBOLS_VERSION=$("$UPLOAD_SYMBOLS" --version 2>&1 | head -n 1 || true)
	echo "note: Firebase Crashlytics: upload-symbols: cloud: Product: $CI_PRODUCT (${UPLOAD_SYMBOLS_VERSION:-unknown}, DEVELOPER_DIR=${DEVELOPER_DIR:-unset})"

	# Retry transient crashes or network failures (e.g. intermittent SIGSEGV /
	# exit 139 from the countingQueue race in firebase/firebase-ios-sdk#17136).
	MAX_ATTEMPTS=3
	ATTEMPT=1
	EXIT_CODE=0
	while [ "$ATTEMPT" -le "$MAX_ATTEMPTS" ]; do
		if "$UPLOAD_SYMBOLS" -gsp "$GOOGLE_PLIST" -p ios "$DSYM_DIR"; then
			EXIT_CODE=0
			break
		else
			EXIT_CODE=$?
		fi

		if [ "$ATTEMPT" -lt "$MAX_ATTEMPTS" ]; then
			echo "warning: Firebase Crashlytics: upload-symbols exited with code $EXIT_CODE (attempt $ATTEMPT/$MAX_ATTEMPTS); retrying in 2s..."
			sleep 2
		fi
		ATTEMPT=$((ATTEMPT + 1))
	done

	if [ "$EXIT_CODE" -ne 0 ]; then
		echo "error: Firebase Crashlytics: upload-symbols failed after $MAX_ATTEMPTS attempts (exit code $EXIT_CODE)"
		exit "$EXIT_CODE"
	fi
else
	# Skip dSYM upload for Debug builds (faster iteration, no crash symbolication needed)
	if [ "$CONFIGURATION" = "Debug" ]; then
		echo "note: Firebase Crashlytics: skipping dSYM upload for Debug build"
		exit 0
	fi

	# Honor a caller-provided GOOGLE_PLIST; default preserves existing behavior.
	GOOGLE_PLIST="${GOOGLE_PLIST:-${SRCROOT}/${PRODUCT_NAME}/GoogleService-Info.plist}"

	if [ ! -f "$GOOGLE_PLIST" ]; then
		echo "note: Firebase Crashlytics: skipping - GoogleService-Info.plist not found at $GOOGLE_PLIST"
		exit 0
	fi

	export PATH="$PATH:/opt/homebrew/bin"
	echo "note: Firebase Crashlytics: run"

	LOCAL_BUILD_DIR_PATH="${BUILD_DIR%/Build/*}/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics"

	# Reference: https://github.com/firebase/firebase-ios-sdk/blob/main/Crashlytics/run
	# The /run script forwards its arguments to upload-symbols — pass the
	# resolved plist explicitly so a GOOGLE_PLIST override is actually honored
	# (the existence check above guarantees the path is valid).
	"${LOCAL_BUILD_DIR_PATH}/run" -gsp "$GOOGLE_PLIST"
fi
