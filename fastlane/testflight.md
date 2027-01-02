# Using Github Actions + FastLane to deploy to TestFlight: the "Browser Build" method

These instructions allow you to build Trio without having access to a Mac.

* You can install Trio on phones using TestFlight that are not connected to your computer
* You can send builds and updates to those you care for
* You can install Trio on your phone using only the TestFlight app if a phone was lost or the app is accidentally deleted
* You do not need to worry about specific Xcode/Mac versions for a given iOS

## **Building and Updating**
>
> Trio does not build on a schedule for now. GitHub kept turning off the scheduled build in forks, so the schedule was removed. Run "4. Build Trio" yourself when you want a new version, and at least once every 90 days so your TestFlight build does not expire.
>
> * Each time you run "4. Build Trio", it first updates your fork with the latest changes from nightscout/Trio, then builds and uploads to TestFlight
> * If a build fails with "The job was not acquired by Runner", nothing is wrong with your setup: GitHub had no computer free. Try again on a weekday between 8 pm and 4 am US Eastern time, or any time on the weekend
> * If a build fails with "Assign the Trio App Group ...", the identifiers named in the message are missing the Trio App Group. Follow [Add App Group to Bundle Identifiers](#add-app-group-to-bundle-identifiers) for each one, then build again. You only need to do this once
>
> The [**Optional**](#optional) section explains how to turn off the update step if you want to decide yourself when to update.

## Introduction

The setup steps are somewhat involved, but nearly all are one time steps. Subsequent builds are trivial. Your app must be updated once every 90 days, but it's a simple click to make a new build and can be done from anywhere.

Note that installing with TestFlight requires the Apple ID account holder for the phone be 13 years or older (age varies with country). This can be circumvented by logging into Media & Purchase on the child's phone with an adult's account. More details on this can be found in [LoopDocs](https://loopkit.github.io/loopdocs/gh-actions/gh-deploy/#install-testflight-loop-for-child).

This method for building without a Mac was ported from Loop. If you have used this method for Loop or one of the other DIY apps (Loop Caregiver, Loop Follow, xDrip4iOS), some of the steps can be re-used and the full set of instructions does not need to be repeated. This will be mentioned in relevant sections below.

There are more detailed instructions in LoopDocs for doing Browser Builds of Loop and other apps, including troubleshooting and build errors. Please refer to [LoopDocs](https://loopkit.github.io/loopdocs/gh-actions/gh-other-apps/) for more details.

If you build multiple apps, it is strongly recommended that you configure a free *GitHub* organization and do all your building in the organization. This means you enter items one time for the organization (6 SECRETS required to build and 1 VARIABLE required to automatically update your certificates annually). Otherwise, those 6 SECRETS must be entered for every repository. Please refer to [LoopDocs: Use a *GitHub* Organization Account](https://loopkit.github.io/loopdocs/gh-actions/gh-other-apps/#use-a-github-organization-account).

## Prerequisites

* A [github account](https://github.com/signup). The free level comes with plenty of storage and free compute time to build Trio, multiple times a day, if you wanted to.
* A paid [Apple Developer account](https://developer.apple.com).
* Some time. Set aside a couple of hours to perform the setup.
* Use the same GitHub account for all "Browser Builds" of the various DIY apps.

## Save 6 Secrets

You require 6 Secrets (alphanumeric items) to use the GitHub build method and if you use the GitHub method to build other apps, e.g., Loop Follow or xDrip4iOS, you will use the same 6 Secrets for each app you build with this method. Each secret is indentified below by `ALL_CAPITAL_LETTER_NAMES`.

* Four Secrets are from your Apple Account
* Two Secrets are from your GitHub account
* Be sure to save the 6 Secrets in a text file using a text editor
  * Do **NOT** use a smart editor, which might auto-correct and change case, because these Secrets are case sensitive

Refer to [LoopDocs: Make a Secrets Reference File](https://loopkit.github.io/loopdocs/gh-actions/gh-first-time/#make-a-secrets-reference-file) for a handy template to use when saving your Secrets.

## Generate App Store Connect API Key

This step is common for all GitHub Browser Builds; do this step only once. You will be saving 4 Secrets from your Apple Account in this step.

1. Sign in to the [Apple developer portal page](https://developer.apple.com/account/resources/certificates/list).
1. Copy the Team ID from the upper right of the screen. Record this as your `TEAMID`.
1. Go to the [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) interface, click the "Integrations" tab, and create a new key with "Admin" access. Give it the name: "FastLane API Key".
1. Record the issuer id; this will be used for `FASTLANE_ISSUER_ID`.
1. Record the key id; this will be used for `FASTLANE_KEY_ID`.
1. Download the API key itself, and open it in a text editor. The contents of this file will be used for `FASTLANE_KEY`. Copy the full text, including the "-----BEGIN PRIVATE KEY-----" and "-----END PRIVATE KEY-----" lines.

## Create GitHub Personal Access Token

If you have previously built another app using the "browser build" method, you use the same personal access token (`GH_PAT`), so skip this step. If you use a free GitHub organization to build, you still use the same personal access token. This is created using your personal GitHub username.

Log into your GitHub account to create a personal access token; this is one of two GitHub secrets needed for your build.

1. Create a [new personal access token](https://github.com/settings/tokens/new):
    * Enter a name for your token, use "FastLane Access Token".
    * Change the Expiration selection to `No expiration`.
    * Select the `workflow` permission scope \* this also selects `repo` scope.
    * Click "Generate token".
    * Copy the token and record it. It will be used below as `GH_PAT`.

## Make up a Password

This is the second one of two GitHub secrets needed for your build.

The first time you build with the GitHub Browser Build method for any DIY app, you will make up a password and record it as `MATCH_PASSWORD`. You use the same password for all DIY apps. Note, if you later lose `MATCH_PASSWORD`, you will need to delete your Match-Secrets repository (automatically created), and go through the GitHub actions again.

## GitHub Match-Secrets Repository

> A private Match-Secrets repository is automatically created under your GitHub username the first time you run a GitHub Action. Because it is a private repository - only you can see it. You will not take any direct actions with this repository; it needs to be there for GitHub to use as you progress through the steps.

## Setup Github Trio repository

1. Fork https://github.com/nightscout/Trio into your GitHub username (using your organization if you have one). If you already have a fork of Trio in that username, you should not make another one. Do not rename the repository. You can continue to work with your existing fork, or delete that from GitHub and then fork again.
1. If you are using an organization, do this step at the organization level, e.g., username-org. If you are not using an organization, do this step at the repository level, e.g., username/Trio:
    * Go to Settings -> Secrets and variables -> Actions and make sure the Secrets tab is open
1. For each of the following secrets, tap on "New organization secret" or "New repository secret", then add the name of the secret, along with the value you recorded for it:
    * `TEAMID`
    * `FASTLANE_ISSUER_ID`
    * `FASTLANE_KEY_ID`
    * `FASTLANE_KEY`
    * `GH_PAT`
    * `MATCH_PASSWORD`
1. If you are using an organization, do this step at the organization level, e.g., username-org. If you are not using an organization, do this step at the repository level, e.g., username/Trio:
    * Go to Settings -> Secrets and variables -> Actions and make sure the Variables tab is open
1. Tap on "Create new organization variable" or "Create new repository variable", then add the name below and enter the value true. Unlike secrets these variables are visible and can be edited.
    * `ENABLE_NUKE_CERTS`

## Validate repository secrets

This step validates most of your six Secrets and provides error messages if it detects an issue with one or more. In addition, if you do not have a private Match-Secrets repository it creates one for you.

1. Click on the "Actions" tab of your Trio repository and enable workflows if needed
1. On the left side, select "1. Validate Secrets".
1. On the right side, click "Run Workflow", and tap the green `Run workflow` button.
1. Wait, and within a minute or two you should see a green checkmark indicating the workflow succeeded.
1. The workflow will check if the required secrets are added and that they are correctly formatted. If errors are detected, please check the run log for details.

> There can be a delay after you start a workflow before the screen changes. Refresh your browser to see if it started. And if it seems to take a long time to finish - refresh your browser to see if it is done.

## Add Identifiers for Trio App

1. Click on the "Actions" tab of your Trio repository.
1. On the left side, select "2. Add Identifiers".
1. On the right side, click "Run Workflow", and tap the green `Run workflow` button.
1. Wait, and within a minute or two you should see a green checkmark indicating the workflow succeeded.

## Create App Group

If you previously built Trio using Mac with Xcode with this Apple ID, skip ahead to [Optional: App Group Description Modification](#optional-app-group-description-modification).

_Please note that Trio uses a Trio-specific app group, not the same as Loop. This enables other apps such as xDrip4iOS to share data with Trio. It may require some caution if transfering between Trio and Loop._

1. Go to [Register an App Group](https://developer.apple.com/account/resources/identifiers/applicationGroup/add/) on the apple developer site.
1. For Description, use "Trio App Group".
1. For Identifier, enter `group.org.nightscout.TEAMID.trio.trio-app-group`, substituting your team id for `TEAMID`.
    * If you are told that this group already exists, skip ahead to [Optional: App Group Description Modification](#optional-app-group-description-modification)
1. Click "Continue" and then "Register".

### Optional: App Group Description Modification

> This step is not required, but if you previously built using a Mac with Xcode, it is a good idea to update the **NAME** associated with the **IDENTIFIER** for the `Trio App Group`. Notice in the table below that the Xcode version of the **NAME** is the same as the **IDENTIFIER** but with the `.` replaced with a space.

_Referring to the link and table below, tap on the **IDENTIFIER** for the `Trio App Group`, edit the Description to match the **NAME**, then Save the change._

* [App Group List](https://developer.apple.com/account/resources/identifiers/list/applicationGroup)

| NAME | Xcode version | IDENTIFIER |
|:--|:--|:--|
| Trio App Group | group org nightscout TEAMID trio trio-app-group | group.org.nightscout.TEAMID.trio.trio-app-group |

## Bundle Identifiers

Open this link in a separate browser window:

* [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) on the Apple developer site
* You will select each of the Identifiers as instructed below, modify it if needed and then save it.

### Optional: Identifier Description Modification

> This step is not required, but if you previously built using a Mac with Xcode or during early Beta testing for Trio, it is a good idea to update the **NAME** associated with each **IDENTIFIER** to match the table below.

_Referring to the table below, tap on each **IDENTIFIER** that has a different **NAME**, edit the Description to match the **NAME**, then Save the change for that identifier._

### Table of Identifiers

* If you built previously using a Mac with Xcode, you may see the Xcode version in your **NAME** column - it starts with XC and then the **IDENTIFIER** is appended where the `.` is replaced with a space, the example for Trio is shown in detail
* If you built during early beta testing, you might not have `Trio` at the beginning of each **IDENTIFIER** and the full **NAME** may be slightly different
* If you built during early beta testing, you might have the Loop App Group associated with the Trio identifiers. If so, use instructions to [Create App Group](#create-app-group) for Trio. Subsequently, modify the App Group associated with the Trio Identifiers using [Add App Group to Bundle Identifiers](#add-app-group-to-bundle-identifiers).

| NAME | Xcode version | IDENTIFIER |
|:--|:--|:--|
| Trio | XC org nightscout TEAMID trio | org.nightscout.TEAMID.trio |
| Trio LiveActivity | - | org.nightscout.TEAMID.trio.LiveActivity |
| Trio Watch App | XC IDENTIFIER | org.nightscout.TEAMID.trio.watchkitapp |
| Trio Watch Complication | XC IDENTIFIER | org.nightscout.TEAMID.trio.watchkitapp.TrioWatchComplication |

## Add App Group to Bundle Identifiers

> This step is required for first-time builders using GitHub Actions (Browser Build).

> If you previously built using a Mac with Xcode you can skip ahead to [Create Trio App in App Store Connect](#create-trio-app-in-app-store-connect).

> If you have previously built Trio as a beta tester (between May 13th, 2024, and today), you will already have an app group (`Loop App Group`) created and configured for your bundle identifiers. In this case, please *do not* skip this section; you are required to create the `Trio App Group` and configure it for your identifiers, as described below.

> While you have the `Trio` identifier open in the steps below, you also need to enable the **Time Sensitive Notifications** capability before saving it - see [Enable Time Sensitive Notifications](#enable-time-sensitive-notifications) below.

1. Go to [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) on the Apple developer site.
1. Repeat this step for these three Identifier **NAMES** - refer to the [Table](#table-of-identifiers) above if your Names look different; if they do, see [Optional: Identifier Description Modification](#optional-identifier-description-modification)
    * Trio
    * Trio Watch App
    * Trio Watch Complication
1. Click on the **IDENTIFIER** row.
1. Scroll down to the "App Groups" capabilies row, click on the "Configure" (or "Edit") button.
1. Select the "Trio App Group" _(yes, "Trio App Group" is correct)_
1. Click "Continue".
1. Click "Save".
1. Click "Confirm".
1. Remember to do this for each of three identifiers listed under step 2.

There is an additional identifier, but it does not need the App Group added to it:

* Trio LiveActivity

## Enable Time Sensitive Notifications

The `Trio` identifier requires the **Time Sensitive Notifications** capability to be enabled manually. This is only required for the `Trio` identifier, not the others. You can do this at the same time you add the `Trio App Group` to the `Trio` identifier - just check the box before you Save.

1. Go to [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) on the Apple developer site.
1. Click on the `Trio` **IDENTIFIER** row (`org.nightscout.TEAMID.trio`, substituting your team id for `TEAMID`).
1. Scroll down until you see the "Time Sensitive Notifications" capability, and check its box to enable it.
1. Click "Save".

## Create Trio App in App Store Connect

If you created a Trio app in App Store Connect before, skip ahead to [Create Building Certificates](#create-building-certificates).

1. Go to the [apps list](https://appstoreconnect.apple.com/apps) on App Store Connect and click the blue "plus" icon to create a New App.
    * Select "iOS".
    * Select a name: this will have to be unique, so you may have to try a few different names here, but it will not be the name you see on your phone, so it's not that important.
    * Select your primary language.
    * Choose the bundle ID that matches the `BUNDLE_IDENTIFIER` in your `Config.xcconfig` file
    * This is typically `org.nightscout.TEAMID.trio` with `TEAMID` matching your team id
    * SKU can be anything; e.g. "123".
    * Select "Full Access".
1. Click Create

You do not need to fill out the next form. That is for submitting to the app store.

## Create Building Certificates

This step is no longer required. The Build Trio function now takes care of this for you. It does not hurt to run it but is not needed.

Once a year, you will get an email from Apple indicating your certificate will expire in 30 days. You can ignore that email. When it does expire, the next time you build, the expired certificate information will be removed (nuked) from your Match-Secrets repository and a new one created. This should happen without you needing to take any action.

## Build Trio!

1. Click on the "Actions" tab of your Trio repository.
1. On the left side, select "4. Build Trio".
1. Click "Run Workflow", select your branch, and tap the green button.
1. You have some time now. Go enjoy a coffee. The build should take about 15 minutes.
1. Your app should eventually appear on [App Store Connect](https://appstoreconnect.apple.com/apps).
1. For each phone/person you would like to support Trio on:
    * Add them in [Users and Access](https://appstoreconnect.apple.com/access/users) on App Store Connect.
    * Add them to your TestFlight Internal Testing group.

## TestFlight and Deployment Details

For more details, please refer to [LoopDocs: Set Up Users](https://loopkit.github.io/loopdocs/gh-actions/gh-first-time/#set-up-users-and-access-testflight) and [LoopDocs: Deploy](https://loopkit.github.io/loopdocs/gh-actions/gh-deploy/)

## OPTIONAL

What if you don't want your fork updated from nightscout/Trio each time you build?

1. [`GH_PAT` `workflow` permission](#gh_pat-workflow-permission)
1. [Turn off the update step](#turn-off-the-update-step)

### `GH_PAT` `workflow` permission

To update your fork before it builds, "4. Build Trio" needs the `GH_PAT` to hold the `workflow` permission scope. To verify your token holds this permission, follow these steps.

1. Go to your [FastLane Access Token](https://github.com/settings/tokens)
2. It should say `repo`, `workflow` next to the `FastLane Access Token` link
3. If it does not, click on the link to open the token detail view
4. Click to check the `workflow` box. You will see that the checked boxes for the `repo` scope become disabled (change color to dark gray and are not clickable)
5. Scroll all the way down to and click the green `Update token` button
6. Your token now holds both required permissions

If the `GH_PAT` has only the `repo` scope, "4. Build Trio" skips the update and builds your fork as it is. Without the `repo` scope you won't be able to build at all.

### Turn off the update step

If you want to decide yourself when your fork gets the latest changes, add a repository variable named `SCHEDULED_SYNC` with the value `false`. See [How to configure a variable](#how-to-configure-a-variable). "4. Build Trio" then builds your fork as it is. To update it, use the `Sync fork` button on your fork's main page on GitHub.

The `SCHEDULED_BUILD` variable has no effect while Trio does not build on a schedule.

### How to configure a variable

1. Go to the "Settings" tab of your Trio repository.
2. Click on `Secrets and Variables`.
3. Click on `Actions`
4. You will now see a page titled *Actions secrets and variables*. Click on the `Variables` tab
5. To turn off the update step, add a variable:
    * Click on the green `New repository variable` button (upper right)
    * Type `SCHEDULED_SYNC` in the "Name" field
    * Type `false` in the "Value" field
    * Click the green `Add variable` button to save

## What if I build using more than one GitHub username

This is not typical. But if you do use more than one GitHub username, follow these steps at the time of the annual certificate renewal.

1. After the certificates were removed (nuked) from username1 Match-Secrets storage, you need to switch to username2
1. Add the variable FORCE_NUKE_CERTS=true to the username2/Trio repository
1. Run the action Create Certificate (or Build, but Create is faster)
1. Immediately set FORCE_NUKE_CERTS=false or delete the variable

Now certificates for username2 have been cleared out of Match-Secrets storage for username2. Building can proceed as usual for both username1 and username2.

## Building with Xcode Cloud instead

Xcode Cloud (App Store Connect) can build and upload Trio too, without GitHub Actions or Fastlane. It uses the same App Store Connect app, identifiers and App Group as the browser build above, so set those up first. The scripts in `ci_scripts/` do what the GitHub build's own steps do:

* `ci_post_clone.sh` writes your team ID, puts the branch back on the checkout (so the app shows its branch, not "detached"), fetches the submodules and applies your patches from `patches/`, as "Customize Trio" does. A patch that doesn't apply stops the build
* `ci_post_xcodebuild.sh` writes the branch, dev version and commit into TestFlight's "What to Test", as the GitHub build does

### Set up Xcode Cloud without a Mac

Xcode Cloud is normally switched on for an app from Xcode on a Mac. If you have no Mac, follow the guide [Build Trio with Xcode Cloud](https://loopkit.github.io/xcode-cloud-setup/trio/). It works on an iPhone, or with a bookmark on a computer. It is for people who already build Trio with GitHub, so Trio is already in their TestFlight.

The guide opens a form on App Store Connect. The form connects your fork to Xcode Cloud, creates a workflow that archives the **Trio** scheme for TestFlight, and sets the Next Build Number above the highest build in TestFlight. After that, a build starts only when you start one, in the form or in App Store Connect. Build again at least once every 90 days so your TestFlight build does not expire.

Please read this before you use it:

* In TestFlight, open Trio and turn off **Automatic Updates** first, so that you choose when a new build is installed on your phone
* The form runs in your own browser while you are signed in to App Store Connect, so it acts as you on your Apple Developer account. Only open it from the link above, never from a link or file someone sent you
* It uses calls that Apple does not document and can change at any time. If it stops with an error, nothing is broken: try again later, or do the setup once in Xcode on a Mac (a borrowed or rented one is enough), as described under [Set up the workflow](#set-up-the-workflow)
* The guide and form are kept in [LoopKit/xcode-cloud-setup](https://github.com/LoopKit/xcode-cloud-setup), not in this repository, and are still in testing

### Set up the workflow

The default workflow Xcode Cloud offers only has Build actions, which make no TestFlight build. In Xcode (Product > Xcode Cloud > Create Workflow, or Manage Workflows to change one), set it up like this:

* **Start Conditions**: Branch Changes for the branch you build (main, or dev), and add a weekly **Schedule** as a second start condition, so your TestFlight build doesn't expire after 90 days. Xcode Cloud builds your fork as it is unless you turn on automatic updates (below)
* **Actions**: remove the Build actions and add an **Archive** action: scheme **Trio**, platform iOS, Deployment Preparation **TestFlight (Internal Testing Only)** or TestFlight and App Store
* **Post-Actions**: add **TestFlight Internal Testing** and choose your internal testing group, so each build is handed to your testers
* **Environment**: optional, the environment variable below

When Xcode offers **Start First Build**, close the dialog instead: set the Next Build Number first (see below), then start the build.

Xcode Cloud gives the build your team ID by itself (`CI_TEAM_ID`), so no environment variable is needed. In the workflow's Environment (App Store Connect > Xcode Cloud > Manage Workflows > your workflow > Environment) you can add:

* `DEV_BRANCH_WARNING_DISABLED` = `true`: optional, as the GitHub variable of the same name. Leave it out if you are testing dev
* `AUTO_UPDATE` = `true`: optional, automatic updates (below)

### Automatic updates

When the workflow has the environment variable `AUTO_UPDATE` set to `true`, `ci_scripts/ci_post_clone.sh` merges the latest nightscout/Trio branch of the same name (`main` or `dev`) before each build, so your build is up to date even if your fork isn't. With a weekly schedule you don't have to start builds either.

* Your fork is never changed, and patches in the `patches` folder are still applied
* This applies to every build of that workflow, including one you start by hand
* If your own changes conflict with the update, the build fails and the log says why. The Trio you have installed is not affected
* Without the variable, Xcode Cloud builds your fork as it is
* In TestFlight, turn off **Automatic Updates** for Trio, so that you choose when a new build is installed on your phone

### Build numbers: set Xcode Cloud's next build number first

TestFlight refuses a build whose number isn't higher than the highest already uploaded for that app version. Xcode Cloud counts its own build numbers from 1, while your GitHub builds may already be at, say, 57.

* **Before your first Xcode Cloud build** (close the setup dialog rather than clicking Start First Build): App Store Connect > Xcode Cloud > Settings > Build Number > Next Build Number. Set it above the newest build number you see in TestFlight. Otherwise Xcode Cloud builds the whole app and TestFlight then refuses the upload
* **Going back to Xcode Cloud after GitHub builds**: set Next Build Number again, above the highest in TestFlight. Xcode Cloud doesn't see the GitHub builds' numbers
* **Going back to GitHub (or to main) after Xcode Cloud builds**: nothing to do. The GitHub build takes the next whole number after the highest upload, Xcode Cloud's included
* Don't run a GitHub build and an Xcode Cloud build at the same time: both may pick the same number, and TestFlight refuses the second upload
