#!/bin/sh
# Xcode Cloud runs this right after it clones the repository (ci_scripts/ci_post_clone.sh).
#
# The GitHub build hands the team ID to Fastlane as the TEAMID secret. Xcode Cloud doesn't use Fastlane, so the team
# ID comes from the workflow's environment variable TRIO_TEAM_ID (App Store Connect > Xcode Cloud > Manage Workflows >
# Environment) and goes into ConfigOverride.xcconfig, which Config.xcconfig includes and git ignores; nothing with the
# team ID is committed.
set -e
cd "$CI_PRIMARY_REPOSITORY_PATH"

if [ -z "$TRIO_TEAM_ID" ]; then
    echo "error: set the environment variable TRIO_TEAM_ID in this Xcode Cloud workflow to your Apple Developer team ID"
    exit 1
fi
echo "DEVELOPER_TEAM = $TRIO_TEAM_ID" > ConfigOverride.xcconfig
echo "Xcode Cloud: ConfigOverride.xcconfig written with the workflow's team ID"

# the modules Trio builds from (LoopKit, OmnipodKit, G7SensorKit, ...)
git submodule update --init --recursive
