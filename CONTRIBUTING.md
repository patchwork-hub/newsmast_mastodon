# Contributing to newsmast_mastodon

Thanks for your interest in improving `newsmast_mastodon`! This document
describes how to set up your environment, run the test suite, and submit
changes.

## Development setup

1. Install Ruby `>= 3.3.0`, `< 4.1.0` (CI runs against Ruby 3.3, 3.4, and 4.0).
2. Clone the repository and `cd` into it.
3. Install dependencies and prepare the dummy app:

   ```bash
   bin/setup
   ```

   If you only want to prepare dependencies/database without starting a local
   dev server, run:

   ```bash
   bin/setup --skip-server
   ```

4. Run the test suite to confirm your environment works:

   ```bash
   bundle exec rspec
   ```

5. Run the linter:

   ```bash
   bundle exec rubocop
   ```

## Making changes

Follow [`docs/release-flow.md`](docs/release-flow.md). In short:

1. Branch from the release line you are changing (`mastodon-X.Y.Z`), naming
   the branch `feat/…`, `fix/…`, `docs/…` or `chore/…` (never `mastodon-…`):

   ```bash
   git switch mastodon-4.7.9 && git pull --ff-only
   git switch -c fix/my-change
   ```

2. Make focused, signed commits with descriptive messages (see below).
3. Ensure `rspec` and `rubocop` pass locally.
4. Update `CHANGELOG.md` under the `Unreleased` section. Don't change
   `lib/newsmast_mastodon/version.rb`; only release pull requests do.
5. Open a pull request against that `mastodon-X.Y.Z` branch and fill in the
   PR template. The `release-flow` CI job checks the target branch and
   version rules.
## Coding standards

- Follow the rules in `.rubocop.yml` (inherits from `rubocop-rails-omakase`).
- Keep public APIs namespaced under `NewsmastMastodon::`.
- Prefer small, composable service objects over large controllers/models.
- Add or update specs for every behavior change.

## Configuration reference

For runtime configuration variables, see
[`docs/configuration/environment-variables.md`](docs/configuration/environment-variables.md).

## Commit message conventions

We follow [Conventional Commits](https://www.conventionalcommits.org/):

```
<type>(<optional scope>): <short summary>

<optional body>

<optional footer>
```

Common types: `feat`, `fix`, `refactor`, `perf`, `docs`, `test`, `chore`,
`build`, `ci`.

## Reporting bugs or requesting features

Please use the **Bug report** or **Feature request** issue forms (defined in
`.github/ISSUE_TEMPLATE/`). Blank issues are disabled.

Labels used by issues, CI and automation are listed in
[`.github/labels.yml`](.github/labels.yml). Maintainers can add the
`no-changelog` label to a pull request to skip the changelog check for
non-behavioral changes.
For security-sensitive issues, see [`SECURITY.md`](SECURITY.md) instead of
opening a public issue.

For support and community channels, see [`SUPPORT.md`](SUPPORT.md).

For maintainer roles and review ownership, see [`MAINTAINERS.md`](MAINTAINERS.md).

For decision and merge policy, see [`GOVERNANCE.md`](GOVERNANCE.md).

For expected conduct in community spaces, see [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md).

## Versioning and compatibility policy

This project uses compatibility-first versioning: `X.Y.Z.N`.

- `X.Y.Z` is the target Mastodon version.
- `N` is the gem patch level for that exact Mastodon line.

Examples:

- `4.5.11.0` -> first release targeting Mastodon `4.5.11`.
- `4.5.11.1` -> gem-only bugfix release targeting Mastodon `4.5.11`.
- `4.6.3.0` -> first release targeting Mastodon `4.6.3`.
- `4.6.4.0` -> first release targeting the next Mastodon compatibility line.

`newsmast_mastodon.gemspec` metadata (`mastodon_version_requirement`) must
match `X.Y.Z`, while `lib/newsmast_mastodon/version.rb` must contain `X.Y.Z.N`.

Breaking changes must:

1. Be called out under `Unreleased` in `CHANGELOG.md`.
2. Include migration guidance in the pull request description.
3. Include tests that prove both the old behavior impact and the new behavior.

## Releasing (maintainers)

A release is a signed `vX.Y.Z.N` tag on `mastodon-X.Y.Z`; the gem is not
published to RubyGems. Follow section 3 of
[`docs/release-flow.md`](docs/release-flow.md) for the release pull request and
tag, and [`docs/internal/mastodon-upgrade/release.md`](docs/internal/mastodon-upgrade/release.md)
for verification and incident handling.

To support a new Mastodon version, start with the
[upgrade and release guide](docs/internal/mastodon-upgrade/GUIDE.md).
