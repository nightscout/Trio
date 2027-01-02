#!/bin/sh
# Xcode Cloud runs this right after it clones the repository (ci_scripts/ci_post_clone.sh).
#
# The GitHub build hands the team ID to Fastlane as the TEAMID secret. Xcode Cloud doesn't use Fastlane: it gives
# every script the team ID as CI_TEAM_ID, so nothing has to be set by hand. The ID goes into ConfigOverride.xcconfig,
# which Config.xcconfig includes and git ignores; nothing with the team ID is committed.
set -e
cd "$CI_PRIMARY_REPOSITORY_PATH"

# With automatic updates on (workflow environment variable AUTO_UPDATE = true), every build first brings in what is
# new in nightscout/Trio's branch of the same name, so nobody has to sync their fork. This changes only the copy being
# built, never the fork. If the update can't be added, the build stops: the fork may be much older than the Trio people
# are running, and they would go back to old code.
auto_update=$(echo "$AUTO_UPDATE" | tr "[:upper:]" "[:lower:]")
if { [ "$auto_update" = true ] || [ "$auto_update" = 1 ]; } && [ -z "$AUTO_UPDATED" ]; then
    if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
        # Not the submodules: some of their old commits no longer exist, and git would report that as a failure.
        git fetch --unshallow --no-recurse-submodules origin
    fi
    if ! git fetch --no-recurse-submodules https://github.com/nightscout/Trio.git "refs/heads/$CI_BRANCH"; then
        echo "error: Automatic updates are on, but Trio's branch '$CI_BRANCH' could not be downloaded. Try again later. If it keeps failing, check that the branch is main or dev."
        exit 1
    fi
    if ! git -c user.name="Xcode Cloud" -c user.email=xcode-cloud@localhost merge --no-edit FETCH_HEAD; then
        echo "error: Automatic updates are on, but your fork's own changes conflict with Trio's $CI_BRANCH branch. Sync your fork on GitHub and fix the conflicts, or turn automatic updates off."
        exit 1
    fi
    echo "Building with the latest Trio $CI_BRANCH: $(git rev-parse --short FETCH_HEAD)"
    # TestFlight's "What to Test" names the commit that was built, not the fork's (ci_post_xcodebuild.sh)
    git rev-parse FETCH_HEAD > .git/auto-update-commit
    # The update may have changed this script, so continue with the new one.
    export AUTO_UPDATED=1
    exec sh ci_scripts/ci_post_clone.sh
fi

if [ -z "$CI_TEAM_ID" ]; then
    echo "error: no team ID: Xcode Cloud gave no CI_TEAM_ID"
    exit 1
fi
echo "DEVELOPER_TEAM = $CI_TEAM_ID" > ConfigOverride.xcconfig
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
git submodule sync --recursive
git submodule update --init --recursive

# Customize Trio, as the GitHub build does: the patches saved in patches/ (after the submodules, since patches can
# touch those too). A patch that doesn't apply stops the build, so it can't quietly be left out.
if ls ./patches/* > /dev/null 2>&1; then
    git apply ./patches/* --allow-empty -v --whitespace=fix
fi
