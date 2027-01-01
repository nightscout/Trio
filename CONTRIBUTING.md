# Contributing to Trio

Thank you for your interest in contributing to Trio.

Trio is a community effort, and contributions of all kinds are welcome. This document outlines some guidelines, good practices, and expectations for contributing to the project, with the goal of making collaboration and review as smooth as possible.

Whether you are helping other users, improving documentation, translating the app, testing builds, reviewing code, or contributing new features and fixes, your work matters.

## Ways to contribute

There are many ways to support the Trio community:

- **Help others** by answering questions and guiding users in support communities.
- Improve the **documentation** by updating or expanding TrioDocs.
- Improve the **app** by contributing code, fixes, features, or tests.
- Help with **translation and localization** through Crowdin.
- Support **testing and feedback** by validating changes and reporting issues clearly.

### Pay it forward

If Trio has helped you manage your diabetes successfully, consider paying it forward by helping others. Answering questions in [Discord](https://discord.triodocs.org) or [Facebook](https://facebook.triodocs.org) groups can make a real difference for someone getting started.

### Translate

Trio is translated into multiple languages to make it easier to understand and use around the world. Translation is managed through [Crowdin](https://crowdin.triodocs.org/) and does not require programming experience.

If your preferred language is missing, or you would like to improve an existing translation, please sign up as a translator on [Crowdin](https://crowdin.com/project/trio).

### Develop

Do you work with Swift? UI/UX? Testing? API optimization? Data storage?

Trio is a collaborative project, and contributions of all kinds are welcome. Whether you are writing code, improving the user experience, testing builds, helping with documentation, or contributing in other ways, your help matters.

## General principles

- Start small. Smaller, focused contributions are easier to review, test, and merge.
- For larger changes or new features, open or reference an issue first so there is a clear place for discussion and progress tracking.
- Reach out early if you are planning to work on something substantial, especially if it may overlap with work already in progress.
- Keep discussions constructive, respectful, and focused on improving Trio for the community.
- Remember that Trio is part of a wider open source AID ecosystem. Collaboration and maintainability matter just as much as shipping features.

## Development guidelines

### Coding conventions

- Use Xcode and follow the existing formatting and style used throughout the codebase.
- Keep indentation and formatting consistent in every file you change.
- Format your code before committing.
- Avoid unrelated formatting-only changes in files you are not otherwise modifying.
- Prefer clear, readable code over clever or overly compact solutions.
- Follow existing naming, file organization, and architectural patterns unless there is a good reason not to.

### Strings and localization

- Add new user-facing strings in the appropriate localization mechanism used by the app.
- Provide English source strings only unless the contribution is specifically about translations.
- Translation and localization for other languages should go through [Crowdin](https://crowdin.triodocs.org/).
- Translations from shared pump managers, CGM managers and services are handled by the [Loop lokalise project](https://loopkit.github.io/loopdocs/faqs/app-translation/#code-translation).

### Logging

Users share Trio's logs when they ask for help, and logs also travel to the Trio team inside problem reports sent from Settings → Report a Problem. Every line should make sense to someone who doesn't know the code, and no line should contain anything a user would not want shared.

- Use `debug`, `info`, `warning`, `error`, or `fault`; never `print`, `debugPrint`, or `NSLog`.
  - `debug`: detail for developers.
  - `info`: something meaningful happened (loop ran, bolus delivered, pump connected, setting changed).
  - `warning`: something failed and Trio recovered or will retry.
  - `error`: something failed and the user may notice.
  - `fault`: something that should never happen.
- Pick the category by what the line is about (`loop`, `pump`, `cgm`, `nightscout`, `storage`, …), not by folder.
- Write a short plain sentence: no emoji, no decorative prefixes, no "function called" traces, units with numbers (`BG 123 mg/dL`, `IOB 1.25 U`).
- Don't log whole objects or JSON, and never log secrets, tokens, names, or emails.
- A `catch` that swallows an error logs at `warning` or higher and passes it: `warning(.nightscout, "Upload of glucose failed", error: error)`.

### Documentation

- Update docstrings when your change affects setup, configuration, behavior, workflows, or troubleshooting.
- Keep documentation changes clear and practical.
- +1: Documentation contributions are just as valuable as code contributions.

## Branches, commits, and pull requests

### Getting started

1. Fork the [Trio repository](https://github.com/nightscout/Trio) on GitHub.
1. Create a separate branch for each feature or fix with an [appropriate name](#branch-names).
1. Branch from the most recent appropriate development branch (typically `dev`).
1. Commit your changes to your fork.
1. When ready, open a pull request against the upstream repository (`nightscout/Trio`).

### Before opening a pull request

- Rebase or otherwise sync your branch with the latest target branch.
- Make sure your change is focused and does not include unrelated edits.
- Test your changes as thoroughly as you reasonably can.
- Update relevant documentation when needed.
- Double-check for debug code, commented-out code, accidental version changes, or temporary workarounds left behind.

### Pull request guidance

- Keep pull requests as small and focused as practical.
- Use a clear title and description.
- Explain **what** changed and **why**.
- Link the relevant issue when applicable.
- Mention any areas that need particular review attention.
- Be open to feedback and follow-up changes during review.
- Use AI tools, if at all, as a support for small, well-understood tasks rather than to generate large parts of a contribution
- Do not submit AI-heavy or "vibe-coded" pull requests; we welcome thoughtful use of tooling, but contributions need to be intentionally designed.

## Naming conventions

### Branch names

Use short, descriptive branch names that make the purpose of the change obvious. For example:

- `fix/watchstate-sync`
- `feature/onboarding-target-behavior`
- `refactor/therapy-editor`

### Pull request titles

Use concise, descriptive pull request titles. Good titles usually start with the type of change, for example:

- `Fix watch state sync timing issue`
- `Add onboarding step for target behavior`
- `Update build documentation`
- `Refactor therapy editor validation`

## Communication and coordination

For new ideas, larger features, or work that may affect multiple parts of the app, **discuss it with the community first** — reach out to the contributor core on [Trio Discord](https://discord.triodocs.org/). This helps reduce duplicate work, avoid merge conflicts, and improve the final design.

## Review expectations

Please remember that Trio is maintained by contributors with limited time. Reviews may take time, and some pull requests may require iteration before they are ready to merge.

To help keep reviews efficient:

- Keep the scope narrow.
- Explain your reasoning clearly.
- Respond to review comments directly.
- Avoid force-pushing large unexplained rewrites during active review unless necessary.
- AI-assisted work is welcome for limited, well-understood tasks, but contributions should remain author-driven and must be code you fully understand, and can explain.

We do not accept pull requests that are largely AI-generated or submitted without careful engineering judgment, testing, and alignment with Trio’s existing patterns.

## Licensing of contributions

Trio is licensed under the **GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)**. See [`LICENSE.txt`](LICENSE.txt) and [`NOTICE.md`](NOTICE.md).

By opening a pull request against this repository, you agree that your contribution is licensed under AGPL-3.0-or-later, and you confirm that you have the right to license it that way. Keep existing copyright and license notices intact, and do not add code to Trio under a license that is incompatible with the AGPL.

The pump drivers, CGM drivers, service integrations, and algorithm packages included as submodules are separate projects under their own licenses. Contribute to those upstream, under their terms, rather than relicensing their code here.

If you bundle any third-party material (sounds, images, fonts, data), record where it came from and the terms it is used under in [`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md) as part of the same pull request.

## Final note

Trio exists because people choose to contribute their time, knowledge, and care to a shared effort. Thank you for helping improve the project and support the broader open source AID community.
