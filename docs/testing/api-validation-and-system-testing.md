# API Validation and System Testing

This repository includes API verification for consolidated gem routes and a
combined Postman collection.

## 1) Verify route/controller/doc sync

```bash
ruby script/api/verify_routes_and_docs.rb
# or
bundle exec rake api:verify
```

This checks:

- every expected route has a matching controller action
- every route appears in the combined Postman collection under `docs/`
- every Postman entry maps to a real route

## 2) Run the combined Postman collection with Newman

```bash
BASE_URL=http://localhost:3000 \
ACCESS_TOKEN=... \
bash script/api/run_newman_suite.sh

# or
BASE_URL=http://localhost:3000 ACCESS_TOKEN=... bundle exec rake api:postman
```

The runner does a setup step first (`script/api/postman_setup.rb`) to generate
`tmp/newman.generated.env.json`, including dynamic IDs such as:

- `account_id`
- `username`
- `drafted_status_id` (if draft creation succeeds)
- `relay_id` (if relay creation succeeds)

You can disable auto setup and use a custom environment file:

```bash
AUTO_SETUP=0 POSTMAN_ENV_FILE=script/api/newman.env.staging.template.json \
bash script/api/run_newman_suite.sh
```

Templates for local and staging are available in `script/api/`.

This run only shows that each request got an answer. CI uses the next step.

## 3) Check the requests against a running Mastodon

The `staging-smoke / rehearse` job of `CI` sends the collection's requests to a
production-mode Mastodon with this checkout installed, on every pull request that
changes code and on every push to a release branch. A release candidate gets the
same complete set. `script/staging/api_checks.rb` checks for each request:

- the exact status and the fields of the answer;
- what is stored afterwards, read back with another request;
- that a visitor, another account, a wrong secret or a wrong signature is refused.

Every request of the collection is in `REQUESTS`, or in `NOT_SENT` with the
reason, such as a mail or another service that it needs. A new request in the
collection fails `spec/script/staging/api_checks_spec.rb` until it is in one of
them. A check passes only when each of its requests was answered with success, so
a feature that is turned off fails.

To run it yourself, start a Mastodon on this machine with the settings of the
`rehearse` job in `.github/workflows/staging-smoke.yml`, web and Sidekiq. In the
Mastodon directory:

```bash
bin/rails runner /path/to/gem/script/staging/deployed_revision.rb revision.json
```

```bash
SMOKE_ENVIRONMENT=staging bin/rails runner /path/to/gem/script/staging/smoke_accounts.rb create accounts.json localhost:3000 live-api
```

Then, in this repository, with the same settings and a `deployment.json` such as
`{"environment": "rehearsal", "url": "http://localhost:3000", "mastodon_version": "X.Y.Z"}`:

```bash
ruby script/staging/run_api_checks.rb --deployment deployment.json --revision revision.json --accounts accounts.json --out tmp/live-api
```

Remove the accounts with `smoke_accounts.rb remove accounts.json localhost:3000`,
and create new ones for the next run. The checks refuse any other host: they
suspend and delete accounts.

## 4) Run request-spec smoke layer

```bash
bash script/api/run_rspec_smoke.sh
# or
bundle exec rake api:smoke
```

## 5) Run complete check sequence

```bash
BASE_URL=http://localhost:3000 ACCESS_TOKEN=... bundle exec rake api:full_check
```
