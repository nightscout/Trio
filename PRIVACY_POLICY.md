# Privacy Policy

## Introduction

This Privacy Policy explains how we collect, use, and share
information when you use Trio. We respect your privacy and are
committed to protecting your personal data. Please read this Privacy
Policy carefully to understand our practices regarding your personal
data.

Trio is open-source software. It is not a company or other legal entity,
and it does not collect anything on its own behalf. In this policy, "we",
"us", "the Trio developers" and "the Trio team" mean the volunteer
maintainers who run the services described below: crash reporting, the
telemetry endpoint, and the support server for problem reports.

## Information We Collect

### What Trio Does Not Collect On Its Own

Trio never sends any of the following as part of usage telemetry or
automatic crash reporting:

- Blood glucose (BG) readings
- Treatment data
- Total daily doses (TDD)
- Any health-related statistics or personal medical information
- Personal identifiable information such as name, address, or email

There is one exception, and it is always your decision: a problem report that
you write and send yourself from Settings → Report a Problem can include your
logs, your screenshots and, if you choose, your contact details. Nothing leaves
your phone through that screen unless you tap send.

Before a report is sent, Trio removes sensitive details such as passwords,
access tokens, your Nightscout address and device serial numbers from your
logs. Health data such as glucose readings and treatment data stays in the
logs, because it is needed to investigate the problem. The Trio developers do
not set out to collect this health data, and use it only to investigate the
problem you chose to report. You can turn off "Attach My Logs" to leave your
logs out. See [Problem Reports](#problem-reports-sent-only-when-you-send-one)
below.

### Crash Reporting (Enabled by default, with ability to Opt-Out)

Trio uses Google Firebase Crashlytics to collect crash reports. Crash
reporting is enabled by default. You can opt out at any time in
Settings → Features → App Diagnostics.

The following information may be sent to Crashlytics when Trio crashes:

- Time and date of the crash (example: "Trio crashed on April 6, 2025 at 2:15 PM")
- Device state at the time of the crash (example: "Trio was in the foreground" or "Battery level was 42%")
- Stack trace information (technical information showing which line of code failed)
- Device model and OS version (example: "iPhone 14 Pro running iOS 17.4.1")
- A generated unique identifier (a random code like "A7B2C9D3" that doesn't identify you personally)

### Anonymous Usage Telemetry (Enabled by default, with ability to Opt-Out)

Trio periodically sends a small anonymous usage report to a
self-hosted telemetry endpoint operated by the Trio team and hosted in
the European Union. No third-party analytics service is involved. Telemetry is enabled by
default. You can opt out at any time in Settings → Features → App
Diagnostics, and you can inspect the exact JSON that would be sent
under "What's sent" on that same screen.

Telemetry requests are authenticated with Apple App Attest. This
means Apple cryptographically vouches for the fact that the request
came from a genuine, unmodified copy of Trio running on a real
Apple device. App Attest does not transmit any personal data,
device identifiers, or location information; it produces a one-way
attestation that the server validates with Apple. Devices that do
not support App Attest (e.g. the iOS Simulator) silently skip
sending telemetry.

The diagnostics-sharing selection offers three options:

- **Enable Full Sharing** — crash reports AND anonymous usage telemetry.
- **Crash Reports Only** — crash reports, no usage telemetry.
- **Disable Sharing** — neither. A minimal daily version check is still
  sent; see [Anonymous Telemetry](#anonymous-telemetry) below.

The following information is included in the telemetry payload:

- App version, build date, branch, and commit SHA
- Whether the build is a TestFlight or App Store / sideload build
- An Apple-supplied per-vendor identifier (IDFV) and a per-install UUID
- Device hardware identifier (e.g. "iPhone15,2"), platform, and iOS version
- The paired pump model (when a pump is configured)
- The paired CGM type and model (when a CGM is configured)
- Whether Nightscout, Tidepool, and Apple Health are configured (yes/no — no URLs, tokens, or credentials)
- A small set of preference flags: units (mg/dL or mmol/L), closed-loop
  on/off, Live Activity enabled, calendar integration enabled
- A rolling 7-day count of how often the app was cold-launched
- The commit SHAs of pinned submodules (e.g. LoopKit, OmnipodKit)
- The device's system locale (e.g. "en_US") — used to help Trio
  developers understand which languages to prioritize for translation
- The device's time zone identifier (e.g. "America/New_York") — used
  to help Trio developers understand which regions of the world Trio
  is being used in

The payload sends once every 24 hours while the app is running, plus
once after a new build is installed. Sending failures simply retry on
the next launch or scheduler tick — there is no continued retry.

### What Telemetry Does NOT Include

- Glucose readings, insulin doses, carb entries, or any therapy data
- Therapy settings (basal rates, ISF, carb ratio, glucose targets, max bolus, max basal)
- Your Nightscout URL or API token
- Your Tidepool email, password, or session token
- Remote-command secrets or APNS keys
- GPS coordinates or any precise location data
- App logs — log sharing remains a separate, user-initiated flow under Settings

### Anonymous Telemetry

When Trio's additional telemetry is disabled, extremely minimal
non-invasive telemetry is still sent every 24 hours. This "anonymous
telemetry" is entirely used so that the Trio developers can track the
number of active users of each version of Trio. It contains no health,
device, pump, CGM, settings, or other pseudoanonymized data. The
contents of the telemetry payload are:

- The app version you are running
- A randomly-generated app install identifier, a UUID which cannot be
  tracked back to you which is used entirely for understanding the
  number of active users
- What triggered the request (for example: app launch, or the daily timer)
- If any prior errors have occurred attempting to send telemetry, the
  type of error occurred (no logs, error traceback, or personal
  identifiers)

### Problem Reports (Sent Only When You Send One)

Trio has a **Report a Problem** screen under Settings. It is the one part of
Trio that can transmit your health data, and it does so only when you fill the
form in and tap send. Nothing on that screen is sent in the background, and
there is nothing to opt out of, because it never runs on its own.

A report contains:

- **What you write** — the title and the description.
- **Screenshots or photos you attach** (up to 8). Trio redraws every image
  before sending it, so location, camera and other image metadata stay on your
  phone.
- **Your logs**, if "Attach My Logs" is left on. The log bundle covers the last
  3 days and **does include your health data**: glucose values, insulin doses,
  carb entries, your therapy settings and your alert history. Trio removes
  passwords, API tokens, your Nightscout address and device serial numbers
  before packing the bundle, but it does not remove the therapy data itself —
  that is what makes a log useful for finding a bug. You can turn this toggle
  off and still send the report.
- **Build and device context** — app version, build number, branch, commit SHA,
  iPhone model, iOS version, and the pump and CGM model you have paired. This
  is listed on the screen under "Also Sent" before you send.
- **Contact details, only if you turn "Stay Anonymous" off** — any of name,
  email, Discord name and GitHub username that you choose to fill in. "Stay
  Anonymous" is on by default, and with it on no name or contact detail is
  attached to the report.

Please read your description and look at your screenshots before you send, and
leave out anything about other people that you do not want to share.

#### Where reports go

Reports are sent to a support server operated by the Trio developer team and
hosted in the European Union. No third-party analytics or crash-reporting
service is involved, and reports are not sent to Crashlytics or to Google.

Requests are authenticated with Apple App Attest, the same mechanism described
under Anonymous Usage Telemetry: Apple cryptographically vouches that the
request came from a genuine, unmodified copy of Trio on a real Apple device.
App Attest transmits no personal data, device identifiers or location
information. On devices that do not support App Attest, the Report a Problem
screen cannot send and will say so.

#### Who can see a report

Members of the Trio developer team who triage reports. When fixing a bug needs
discussion in public — a GitHub issue or a Discord thread — contributors are
expected to quote only what is necessary and to remove identifying details
first. Please assume that anything you put in the description could end up
being quoted while the bug is worked on.

#### Keeping and deleting a report

Reports are kept for **90 days at most**, and deletion is automatic: the
support server removes every report and its files once it is 90 days old. You
do not need to do anything for this to happen.

You can also delete a report yourself at any time before that: Settings →
Report a Problem → Sent Reports, then delete the entry. This removes the report
and its attachments from the server right away.

So that this stays possible, Trio keeps a list of your own report IDs and send
dates on your phone for those 90 days. That list never leaves the device, and
entries older than 90 days drop off by themselves.

### Debug Symbols (dSYMs)

When we build the Trio app, we create special files called debug
symbols (dSYMs) that help us read crash reports. Think of these like a
decoder ring for crashes:

Without dSYMs, a crash might look like: "Error at memory address
0x1234ABCD" With dSYMs, we can see: "Error in function
'calculateInsulin' at line 157"

These files only contain code-related information that helps us
understand where crashes happen. They contain no personal information
about you or how you use Trio.

## How We Use Your Information

We use anonymous crash report information exclusively to:

- Identify and fix bugs and crashes
- Improve Trio's stability

We use problem reports exclusively to understand, reproduce and fix the problem
you reported, and to reply to you if you gave us a way to reach you.

We do not use any of this information for any other purpose, such as
analytics, marketing, or user profiling, and we do not sell it or pass it to
anyone outside the people described in this policy.

## Data Sharing and Third-Party Services

### Crashlytics

We use Google Firebase Crashlytics to collect and analyze crash
reports. Crashlytics' privacy practices are governed by the [Google
Privacy Policy](https://policies.google.com/privacy). Crashlytics is
the only service described in this policy that is not hosted in the
European Union: Google may process crash reports in other countries,
including the United States. For more information about how
Crashlytics processes data, please visit their documentation.

### Trio Support Server

Problem reports you send from Settings → Report a Problem go to a support
server operated by the Trio developer team, hosted in the European Union. It is
not a third-party analytics product, and the reports on it are not shared with
Google, Crashlytics or any other outside service.

### Open Source Contributors

Contributing code, documentation or translations to Trio does not give
anyone access to the data described in this policy. Access to crash
reports, telemetry and problem reports is limited to the small group of
maintainers responsible for each service. Contributors who are not part
of that group have no access to this data and no control over how it is
collected or used.

## Opting Out and Data Retention

You can opt out of crash reporting and/or anonymous usage telemetry
at any time through Settings → Features → App Diagnostics in Trio. The three
options ("Enable Full Sharing", "Crash Reports Only", "Disable
Sharing") apply to both data streams. If you opt out of crash
reporting:

- No new crash data will be collected or sent to us
- Previously collected crash data will still be retained for approximately 90 days

If you opt out of anonymous usage telemetry, no new telemetry data
will be collected or sent, apart from the "Anonymous Telemetry"
described above. Previously sent telemetry rows are retained on the
Trio team's telemetry endpoint per its own retention policy.

Problem reports work differently: there is nothing to opt out of, because a
report is only ever sent when you write one and tap send. Each report and its
files are deleted from the support server 90 days after it was sent, and you
can delete one yourself at any point before that under Settings → Report a
Problem → Sent Reports.

To avoid sending dSYMs to Crashlytics, you can delete the Trio target
Build Phase script, titled "Copy dSYMs to Crashlytics".

## Your Rights

You have certain rights regarding your information, including:

- The right to opt-out of crash reporting and anonymous usage telemetry
- The right to request deletion of your data
- The right to delete any problem report you have sent

To opt-out of crash reporting, please see the section above for
details about how to configure Trio to not record crash reports.

Crash reports and telemetry are anonymous, so we are unable to look up
information for a particular individual. However, our general data
retention policy ensures that data older than 90 days is deleted,
enabling us to accommodate data deletion requests by design despite
having anonymous data.

Problem reports are the exception, because you may have attached your logs and
your contact details to one. You can delete any report you sent directly in the
app, under Settings → Report a Problem → Sent Reports. If you can no longer
reach the app — for example after reinstalling Trio — contact us with the report
ID shown when you sent it, and we will delete it.

## Changes to This Privacy Policy

We may update this Privacy Policy from time to time. We will notify
you of any changes by posting the new Privacy Policy on this page and
updating the "Last Updated" date.

## Contact Us

If you have any questions about this Privacy Policy, please contact us
on [Discord](http://discord.triodocs.org/) or send us an email at
trio.diy.diabetes@gmail.com.

## Last Updated

December 4, 2026
