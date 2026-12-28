#!/bin/sh
# Xcode Cloud runs this right after it clones the repository (ci_scripts/ci_post_clone.sh).
#
# The GitHub build hands the team ID to Fastlane as the TEAMID secret. Xcode Cloud doesn't use Fastlane: it gives
# every script the team ID as CI_TEAM_ID, so nothing has to be set by hand. A workflow's environment variable
# TRIO_TEAM_ID (App Store Connect > Xcode Cloud > Manage Workflows > Environment) still comes first, for workflows
# that set it. The ID goes into ConfigOverride.xcconfig, which Config.xcconfig includes and git ignores; nothing with
# the team ID is committed.
set -e
cd "$CI_PRIMARY_REPOSITORY_PATH"

if [ -n "$TRIO_TEAM_ID" ]; then
    echo "Xcode Cloud: team ID from the workflow's TRIO_TEAM_ID"
elif [ -n "$CI_TEAM_ID" ]; then
    TRIO_TEAM_ID="$CI_TEAM_ID"
    echo "Xcode Cloud: team ID from Xcode Cloud (CI_TEAM_ID)"
else
    echo "error: no team ID: Xcode Cloud gave no CI_TEAM_ID, and the workflow sets no TRIO_TEAM_ID"
    exit 1
fi
echo "DEVELOPER_TEAM = $TRIO_TEAM_ID" > ConfigOverride.xcconfig
echo "Xcode Cloud: ConfigOverride.xcconfig written with the team ID"

# Optional, as the GitHub build's repository variable of the same name: the workflow's environment variable
# DEV_BRANCH_WARNING_DISABLED = true silences the startup warning on builds from a branch other than main. For forks
# that always build from their own branch; if you are testing dev, leave it out and keep the warning.
if [ "$DEV_BRANCH_WARNING_DISABLED" = "true" ]; then
    echo 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) DEV_BRANCH_WARNING_DISABLED' >> ConfigOverride.xcconfig
    echo "Xcode Cloud: development branch warning disabled for this build"
fi

# Xcode Cloud may check out the commit without its branch. The app reads its branch from git (capture-build-details.sh),
# so a detached checkout would show "detached": the dev warning on main, no match for update notes naming a branch, no
# branch in logs and reports. Put the branch back.
if [ -n "$CI_BRANCH" ]; then
    git checkout -B "$CI_BRANCH"
    echo "Xcode Cloud: on branch $CI_BRANCH"
fi

# the modules Trio builds from (LoopKit, OmnipodKit, G7SensorKit, ...)
git submodule update --init --recursive

# Customize Trio, as the GitHub build does: the patches saved in patches/ (after the submodules, since patches can
# touch those too). A patch that doesn't apply stops the build, so it can't quietly be left out.
if ls ./patches/* > /dev/null 2>&1; then
    git apply ./patches/* --allow-empty -v --whitespace=fix
fi
