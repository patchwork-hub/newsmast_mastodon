# Deliberate faults

A test that passes shows that the feature works only if it would fail when the
feature is broken. The `Deliberate faults` workflow checks that for the most
important conditions of local-only posts, brand accounts, content filters and
drafts. It makes one mistake at a time, such as letting visitors read local-only
posts, runs the tests that have to notice it in Mastodon, and undoes it.

`config/deliberate_faults.yml` lists the faults: what goes wrong for people, the
text to replace, and the cases of `config/features` that have to fail.

## Results

| Result | Meaning | What to do |
| --- | --- | --- |
| `detected` | Every named test failed on an expectation. | Nothing. |
| `survived` | A named test passed. The run fails. | See below. |
| `timeout` | The tests didn't finish in five minutes. The run is blocked. | Look at the fault's log. |
| `error` | A test didn't run, or stopped for another reason, such as a lost database. The run is blocked. | Look at the fault's log. |

A time-out or an error says nothing about the tests, so it never counts as
detected. All named tests also run without a fault, before the first and after the
last one. If one fails there, the run is blocked, because the results may be wrong.

The summary page of the run has a table, and the `deliberate-faults` artifact has
`faults.json` and the log of each fault.

## When a fault survives

1. Is the changed code the same for everyone who uses it, for example because
   another check catches it? Then remove the fault, or choose one that people notice.
2. Otherwise the test is too weak. Write one that fails with the fault, add it to
   `config/features`, and name it in `cases`.

## Add a fault

Choose a condition whose loss people would notice, and change as little as
possible. `spec/script/ci/deliberate_faults_spec.rb` runs in every pull request
and fails when the text isn't in the file exactly once, so changing that code also
means updating the fault. Files that the installer copies into Mastodon (indexes,
the web app and views) can't have one.

## When it runs

Weekly, by hand, and for pull requests that change the list, the script or the
workflow. GitHub runs the schedule on the default branch only. It isn't part of
`ci-ok`: checking the methods that a pull request changes would be the next step,
once the cost and the stability of these runs are known.

## Run it on your computer

You need the services and a Mastodon with the gem installed. The script changes
files, so give it **a second clone of this repository that nobody works in**, and
point the Gemfile of Mastodon to that clone. It refuses files with changes that
aren't committed, and writes each file back.

```bash
export RAILS_ENV=test NEWSMAST_STRICT_HOST_BOOT=1 MASTODON_ROOT=/path/to/mastodon BUNDLE_GEMFILE=/path/to/mastodon/Gemfile
ruby script/ci/deliberate_faults.rb --gem /path/to/second-clone --out tmp/faults
```

`--only ID` runs one fault.
