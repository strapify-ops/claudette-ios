#!/bin/sh
# Xcode Cloud: the .xcodeproj is not in git (XcodeGen), so generate it after the clone.
set -e
brew install xcodegen
cd "$CI_PRIMARY_REPOSITORY_PATH"
xcodegen generate
