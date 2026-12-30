# Federation checks

The `staging-smoke / rehearse` job of `CI` starts two Mastodons with this gem,
`home.test` and `away.test`, and checks what the first sends to the second. An
account on `away.test` follows the author on `home.test`.

| What | Expected on the other server |
| --- | --- |
| Public post with a picture, reply, edit, deletion | It arrives |
| Public post that was never sent there | The server can fetch it |
| Local-only post, also one that mentions the follower; its picture, edit and boost; a local-only reply to a public post | Nothing arrives |
| Public post that is deleted and redrafted as local-only | The old post disappears, the new one doesn't arrive |
| Address of a local-only post | 404 |

## Why a pass means something

A broken connection also delivers nothing. So the checks fail, all of them, when

- a public post from before or after everything else doesn't arrive;
- Sidekiq isn't running on one of the servers, or a server still has something
  to send, now or as a retry;
- a post that should be local-only wasn't stored as one.

A local-only post is then looked for in the other server's database, and in the
log of nginx, which has the path and the body of every request between the two.
CI runs the checks a second time with the connection cut, and fails if any passes.

`script/federation/rehearse.sh` does all of this. CI runs it next to the smoke and
live API checks, which use another Mastodon with its own database, Redis and
Sidekiq. `script/ci/in_background.sh` starts it and later waits for it, prints what
it wrote, and fails the job when it failed, was killed or takes over 15 minutes.

## What isn't covered

Both servers run this gem and the same Mastodon. Polls and quotes of local-only
posts are covered by the request specs, and relays aren't part of these checks.

## Run it on your computer

You need PostgreSQL, Redis, nginx, OpenSSL, and a Mastodon checkout with the gem
installed. Port 443 must be free on every address. On Linux, `--address free`
picks an address where it is, as CI does, because GitHub's runners sometimes use
the port themselves. Give `servers.sh` the environment that this
Mastodon runs with, and two Redis databases that nothing else uses:

```bash
export RAILS_ENV=production DB_HOST=localhost DB_PORT=5432 DB_USER=postgres DB_PASS=postgres
export HOME_REDIS_URL=redis://localhost:6379/1 AWAY_REDIS_URL=redis://localhost:6379/2
script/federation/servers.sh start --host ../mastodon --dir /tmp/federation
ruby script/federation/run_federation_checks.rb --servers /tmp/federation/servers.json --out /tmp/federation/report
script/federation/servers.sh stop --dir /tmp/federation
```

It creates the databases `federation_home` and `federation_away`. Drop them, and
delete the directory, before you start again. The servers answer this machine
only and trust no certificate but their own, so they can't reach real servers.
