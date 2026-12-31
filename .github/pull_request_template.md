<!--
Thanks for contributing to newsmast_mastodon!
Please fill in the sections below before requesting review.
This repository enforces squash-only merges and required status checks.
-->

## Summary

<!-- What does this PR do, in one or two sentences? -->

## Motivation / context

<!-- Why is this change needed? Link related issues, e.g. Closes #123 -->

## Changes

- [ ] …

## How to test

<!-- Steps a reviewer can take to validate this change locally. -->

## Checklist

- [ ] I have read [`CONTRIBUTING.md`](../CONTRIBUTING.md).
- [ ] `bundle exec rspec` passes locally.
- [ ] `bundle exec rubocop` passes locally.
- [ ] `bundle exec rake api:verify` passes locally (routes/controllers/Postman sync).
- [ ] I have added or updated tests for my changes.
- [ ] I added a PR impact entry to [FEATURES.md](../FEATURES.md) and ran
      `ruby script/ci/feature_catalog.rb --write` after registry changes.
- [ ] New or changed behavior has a scenario in `config/features`, with its
      failure and permission cases (see [`docs/ci/features.md`](../docs/ci/features.md)).
- [ ] I have updated `CHANGELOG.md` under the `Unreleased` section.
- [ ] I have updated documentation (`README.md`, inline YARD, etc.) where
      relevant.
- [ ] This change does not introduce new security or privacy issues (see
      [`SECURITY.md`](../SECURITY.md)).
- [ ] Security impact has been assessed and any required follow-up is documented.
- [ ] Required checks are passing: `ci-ok`, `dependency-review`, `codeql`.
- [ ] Copilot review feedback has been addressed (or explicitly acknowledged).
- [ ] All review threads are resolved.
- [ ] Merge method selected is `Squash and merge`.

## Screenshots / output (optional)

<!-- Drop screenshots, logs, or command output here if useful. -->
