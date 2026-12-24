#!/bin/sh
# Xcode Cloud runs this after xcodebuild (ci_scripts/ci_post_xcodebuild.sh).
#
# TestFlight's "What to Test" for an Xcode Cloud build: the branch, the dev version and the commit, as the GitHub
# build writes them. Xcode Cloud takes the notes from TestFlight/WhatToTest.<locale>.txt beside ci_scripts.
set -e
# only an archive that goes to TestFlight has a signed app
[ -d "$CI_APP_STORE_SIGNED_APP_PATH" ] || exit 0
cd "$CI_PRIMARY_REPOSITORY_PATH"

branch="${CI_BRANCH:-${CI_TAG:-pull request $CI_PULL_REQUEST_NUMBER}}"
version=$(sed -n 's/^APP_DEV_VERSION *= *//p' Config.xcconfig | tr -d ' ')
commit=$(echo "$CI_COMMIT" | cut -c1-9)

mkdir -p TestFlight
echo "$branch $version $commit" | tr -s ' ' > TestFlight/WhatToTest.en-US.txt
echo "TestFlight notes: $(cat TestFlight/WhatToTest.en-US.txt)"
