# Search checks

The `upgrade-verification / search` jobs of `CI` install this gem in Mastodon,
fill the database with made-up accounts, posts and hashtags, and look at what
Elasticsearch and OpenSearch hold and what each search returns. They do that
four times:

| Stage | After |
| --- | --- |
| `deployed` | `tootctl search deploy` imported the database |
| `updated` | Posts were written and filtered, and indexed at once |
| `queued` | Changes waited in Redis and Mastodon's scheduler indexed them together, as on a running server |
| `rebuilt` | All indexes were deleted and deployed again, as after an upgrade that changes them |

`script/upgrade/search_smoke.rb` makes the records and collects the facts, and
`script/upgrade/search_check.rb` has what is expected and decides.

## The records

| Record | Expected |
| --- | --- |
| Posts and an account with a filtered word or hashtag | In no index and no result |
| A filter that is paused | The post is found |
| A followers-only post | Only its author finds it |
| Hashtags in Japanese, Korean, Arabic, Cyrillic and with accents | Found by their start, and their posts by the hashtag |
| A hashtag of the longest accepted length | Found by its start |
| A new hashtag that is one character longer | Refused |
| Old hashtags that are longer, one of them too long for a search server | Not in the index, but their posts are found |

The longest accepted length is read from the Mastodon under test, so an upgrade
that changes it needs no change here.

## Why a pass means something

- `tootctl search deploy` reports success when the search server refuses records.
  So every valid post is looked for by itself in the indexes and the results.
- Mastodon looks accounts and hashtags up in the database when the search server
  fails. The checks turn that off, and search for the start of a hashtag, because
  a whole one is always looked up there.
- The malformed records are written before the valid ones, and wait with them in
  the same queue. An error of the scheduler, or a change that still waits, fails.
- `rebuilt` counts only if the search server made every index anew.

## Run it on your computer

You need a Mastodon checkout with the gem installed, PostgreSQL, Redis, and an
empty Elasticsearch or OpenSearch. **The rebuild deletes Mastodon's indexes**, so
use databases and a search server that nothing else uses. In the checkout, with
the test environment and `ES_ENABLED=true`, `ES_HOST` and `ES_PORT`:

```bash
bin/rails db:prepare
bin/rails runner GEM/script/upgrade/search_smoke.rb seed DIR
bin/tootctl search deploy
bin/rails runner GEM/script/upgrade/search_smoke.rb query DIR
bin/tootctl search deploy --reset-chewy
bin/rails runner GEM/script/upgrade/search_smoke.rb recheck DIR
```

`DIR/search.json` then has what was found. CI runs each step through
`script/ci/record_step.rb`, which `script/ci/check_verification.rb search` needs.
