# Newsmast Mastodon custom features

Use this list to check what a gem revision must preserve. It includes upstream
behavior that our customizations depend on. A listed feature may be disabled on
a tenant. The list records expectations, not a passing result.

[Feature index](#feature-index) · [History checklist](#history-and-regression-checklist) ·
[Reviewed decisions](#reviewed-decisions-for-pr-136) · [PR history](#pr-impact-history)

## Check a revision

1. Record the gem SHA, host version and relevant settings. Find the area in
   the [index](#feature-index) and follow its definitions link to the exact
   examples. Check the [API list](docs/newsmast-api-list.md) and
   [configuration guide](docs/configuration/environment-variables.md) as needed.
2. Run `ruby script/ci/feature_catalog.rb` to check this snapshot. Run
   `bundle exec rspec spec/compatibility/features_spec.rb` for local inventory
   checks. Neither command exercises a running host.
3. Compare scenario IDs with the same revision's CI **feature-report** artifact.
   Record the SHA, scenario, result and evidence link in the review. Investigate
   missing behavior, skipped suites and gaps separately. A green CI run can
   include unexpired gaps. Verify tenant behavior on the intended host.

## Maintaining this list

- For new, changed or retired behavior, update [the registry](config/features)
  and tests using the [coverage guide](docs/ci/features.md). Keep scenario IDs
  stable. Explain reduced coverage in `config/feature_changes.yml`.
- Run `ruby script/ci/feature_catalog.rb --write` to rebuild the index and
  scenarios. Edit the operational notes below when relevant.
- **Every PR** adds a unique bullet under [PR impact history](#pr-impact-history).
  Use `- [login, registration] Describe the specific change.` with area IDs
  including any retired area. Name an area for runtime edits even if behavior
  stays the same. For changes outside runtime code with no feature impact use
  `- [none] Fix spelling in the installation guide.` Include a ticket or PR
  reference when available. Keep previous entries. Reviewers check the explanation
  against the diff, especially for changes outside registered controllers, services and workers.

## History and regression checklist

This section covers details that the scenario summaries below do not spell out.
Keep it when regenerating the index. Each row names a source commit and something
to verify on a matching host. Use `git show <commit>` for the change and
`git log -S '<setting or method>' -- app lib config` to trace later edits.
A reference to a scenario identifies related coverage. It does not certify every
detail in this checklist.

The initial audit covered 260 commits through `cbb845b` (4.7.7.2) and compared
older release branches from 4.5.11 onward. It included the original
merged components, changed routes, removed files and methods, configuration
keys, the 18 application files changed by #124, and subsequent fixes.
For each upgrade compare both enabled and disabled behavior, including the
response clients receive. Record any replacement or intentional retirement here.

### Onboarding and account management

| Check | Behavior to preserve | History |
| --- | --- | --- |
| Channel invitations | Choose UserAdmin or HubAdmin from the channel or hub invitation, check waitlist eligibility and mark a used invitation at signup confirmation. Validate channel and non-channel signup separately. | `88cc0a0`, `7cd5f1f` |
| App signup | Preserve the supplied signup reason or supply the app default. Record sign-in timestamps so follows populate the home feed. Create the channel admin record where applicable. | `ccc4204`, `b376742` |
| New user defaults | Check dashboard search opt-out, indexing, discoverability and automatic Bluesky bridging. On approval check auto-follow, timeline bootstrap, activity recording, welcome mail policy and the approval webhook. | `12f959f`, `54ac39a` |
| Auto-follow | An instance-specific dashboard configuration takes precedence, including when disabled. Fall back to the environment list when no entry exists. | `54ac39a` |
| CiviCRM | Check the membership allowlist, group and Fellows relationship mapping, role assignment worker, retries, existing roles and the role assignment API. Separate the removable Pending status field from CSID group badges. | `cf1e9b9`, `4e5c33d`, `f456bbe`, `09aa0f7`, `e2bd16a` |
| Profiles | Return credential source settings, sync channel names on profile updates and distribute updates. Preserve dashboard privacy for group channels. Check brand name and owner creation, updates and rollback together. | `80df40d`, `94446eb`, `5c218f9`, `749a1b2` |
| Account lifecycle | Test both deletion flows. Password-confirmed deletion queues work and reserves the username. The separate self-deletion API releases the username and email. Check authorized suspension and unsuspension separately. | `bbd717e`, `e2bd16a`, `7cd5f1f` |
| CAMFED | Check Cognito web sign-in, app exchange, provisioning, username rules, Pending role transitions, logout and placeholder mail suppression. Validate the configured CAMA signup exception. | `c04b532`, `b89fe70`, `76bade8` |

### Posts, discovery and federation

| Check | Behavior to preserve | History |
| --- | --- | --- |
| Composer | The server limit reaches both instance serializers, validation and the live composer. Verify the default fallback, scheduling, attached draft media, duplicate submissions and recovery from rejected edits and publishes. | `67ba427`, `71d184e`, `9d679c0` |
| Reactions | Check the configurable emoji set and limit. Verify single posts, thread ancestors and descendants, account posts, search, bookmarks, lists, trends, hashtags and timelines return reaction data. | `375bb2d`, `6c30a78`, `e387cfb` |
| Link previews and descriptions | Check cached preview cards, refresh, oEmbed and Open Graph fallback. Check supported image types, author descriptions and the optional user preference for generated alt text. | `7117311`, `600a6fd`, `22cfe53` |
| Account feeds | Test boosts only, excluding originals or direct posts, replies, media, tags and pins. Check no-boost channels against the custom feed and grouped channel posts and boosts against dashboard membership. | `0220c5a`, `12f959f` |
| Starter packs | Check list and detail, source selection for TWT, The Bristol Cable, Find Out and Leicester Gazette, default source and file cache refresh. | `bbd717e`, `6b73270` |
| Channels | Check hashtag, author, keyword and post-type matching, exclusions, signed boost service requests, custom bot insert/remove, remote reblog requests and web-domain-aware post links. | `58b9bfd`, `749a1b2`, `7cd5f1f` |
| Feed lifecycle | Check follows, unfollows, removal and custom feed fan-out. Verify For You channel selection, multi-domain feeds, video URL prefixes, image-only selection, page shuffling, cursors and feed rebuilds. | `a0fea0c`, `7bf7487`, `12d63b5`, `48ff24f` |
| Filtering | Check content and spam independently and together, banned accounts and tags, keyword boundaries, edits received locally and remotely, and public-feed exclusions for Threads and Bluesky. | `c3a28c3`, `8735a13`, `76bade8` |
| Search | Verify local-only account search without remote resolution, following-only results, banned and deleted account exclusion, index imports, usable hashtag rules and long multilingual tags. | `2fc486f`, `d9450a1`, `6fec7f2`, `05f697c` |
| Local-only posts | Verify composer choice, API and admin indicators, replies, quotes, redrafts, media, polls, pins and collection visibility. Check that deleted legacy copies are handled without new remote distribution. | `a3b966f`, `8bcbb17`, `7cd5f1f` |
| Relays | Check configured author domains and delivery via an enabled relay independently, per-domain feeds, unknown domain handling, sync and backfill. | `a0fea0c`, `c3a28c3`, `b376742` |

### Messaging and host integration

| Check | Behavior to preserve | History |
| --- | --- | --- |
| Push | Check Firebase device registration, mute, revoke, platform reset, invalid device handling, optional iOS unread badge, signup suppression and signed cross-instance delivery. | `87d54e5`, `670a795`, `d0b6fd2`, `37c056b` |
| Conversations | Check direct-mention filtering, participant lookup, pagination and marking all read. Check conversation requests, localized attachment messages, sender display name with username fallback, previews and app title. | `11da02f`, `8c76fbf`, `a6b7830` |
| Newsrooms | Verify per-app Leicester and article preferences, Ghost subscription and publication events, WordPress article delivery and sender branding. | `025ad41`, `7cd5f1f`, `a6b7830` |
| Mail and language | Check locale changes, Swahili registration and fallback, translations after eager loading, email defaults including moderator mail, header and footer logos, color, privacy and terms links. | `120502f`, `19c5c09`, `a4bf6de`, `a6b7830` |
| Mobile links | Verify Apple association paths and Android asset links with the host's app identifiers and store settings. | `2fc486f` |
| Host setup | Verify installed indexes and frontend files, startup guard, schema-load migrations, materialized view ownership and preservation of account and user references during URI deduplication. | `aab76d5`, `be15cad`, `0f0e217`, `e77bf25` |

## Feature history and compatibility decisions

### Security changes and client compatibility

The comparison from `749a1b2` through `cbb845b` found no deleted API route.
The image timeline was added. Retaining a route does not guarantee the same
permissions, side effects or client experience.

| Outcome | Change | Review or regression check |
| --- | --- | --- |
| Restored with restrictions | #124 (`7cd5f1f`) stopped automatic approval at app signup OTP. #134 (`136e6a0`) restored immediate approval for eligible API signups using the registering app. | Check LOGIN-012, including web signup, individual moderation rules and previously pending users. Keep those exceptions. |
| Client check | #124 moved mailed codes into separate purpose-specific storage. Two-factor accounts and exhausted attempts receive a web reset link. Completing a reset retires other sessions and device registrations. | Check the app handles the link, keeps the new session and registers for push again on reopen. Preserve the second factor. |
| Client check | #124 sends confirmation to the new email and changes the channel admin email only after verification. A reset cancels a pending address change. | Compare the old address, new address and dashboard after confirmation and cancellation. |
| Permission change | #124 requires appropriate write or push scopes for mutations, restricts Ghost subscriptions and deletion to the current user, and requires a curator-owned app for boost bot edits. | Verify client grants and bot ownership. Use the authorized admin workflow for moderation. |
| Login restriction | Bristol Cable provisioning checks membership on its own server. Inactive channel accounts are refused in app and web flows (`dce5f5d`, `7cd5f1f`, `ec70fa2`). | Check eligible member login and active channel roles with the configured integration. |
| Privacy change | #98 and #124 restrict remote access and distribution of local-only content. | Keep local access and verify federation behavior using the local-only scenarios. |

### Reviewed decisions for PR #136

All three decisions are closed. Preserve the following behavior during upgrades.

- **CSID profile badges — reviewed.** Keep automatic CiviCRM group badges off
  at signup (`fb1b809`). The [maintenance tasks](lib/tasks/newsmast_mastodon/csid_membership_fields.rake)
  remain available to backfill or remove badges.
- **Alt text for remote replies — reviewed.** Keep remote replies excluded
  from automatic alt text generation for media with a remote URL. The
  [eligibility check](app/models/newsmast_mastodon/concerns/media_attachment_concern.rb)
  requires a local parent status (`22cfe53`).
- **Signup discoverability — reviewed.** Keep discoverability off after
  [app signup OTP confirmation](app/controllers/newsmast_mastodon/api/v1/custom_passwords_controller.rb)
  even when the [dashboard default](app/models/newsmast_mastodon/concerns/user_concern.rb)
  enables it (`bbd717e`).

### Replacements that preserve a feature

- `7117311` replaced the LinkThumbnailer initializer with native preview fetching.
  `600a6fd` added database caching.
- `d9450a1` removed the obsolete tag-search override that prevented partial
  matches. Check moderation and search results using the search suite.
- `e387cfb` moved thread reactions to the contexts controller.
  `48ff24f` moved shared video paging and access checks into the local media
  controller. Verify both video and image endpoints after future moves.
- `87d54e5` retained the Firebase class method when introducing authorization
  caching. The locale parameter helper still reads the scalar language code,
  and `c04b532` moved Pending badge matching into a shared class method.

### Mastodon 4.7.10 forward port

**FED-004 — reviewed and accepted (NM-2132).** Keep the 4.7.7 relay behavior.
The gem does not schedule [relay sync](app/workers/newsmast_mastodon/relay_env_sync_worker.rb).
A host can schedule the worker or run it manually. The
[sync service](app/services/newsmast_mastodon/sync_custom_relays_service.rb)
adds missing configured relays. Removing a domain from `CUSTOM_RELAY_DOMAINS`
leaves its relay and Redis timeline in place. The [worker tests](spec/workers/newsmast_mastodon/relay_env_sync_worker_spec.rb) cover scheduling, retention and repeat runs.

The comparison through `7d81e61` includes the eligible signup approval fix
from #134. Check these changes against the host when upgrading from 4.7.7.2.

- The host supplies the hashtag length validation and index scope. The gem
  skips invalid tags while keeping valid tags on the same post. Verify long
  and multilingual tags, moderation and continued indexing.
- Grouped feeds share one dashboard lookup. With either optional table missing,
  ordinary feed entries should still appear. With both present, check group boosts.
- WordPress rejects missing configuration with 401 and malformed article data
  with 422. Check authorized delivery as well.
- The account deletion and password update tests now cover additional outcomes.
  The former ACCT-003 host request gap is closed in this registry.

## Operational features to check separately

These [maintenance tasks](lib/tasks/newsmast_mastodon) can change host data.
Review their implementation and test on isolated fixtures before use.

| Area | Additional behavior |
| --- | --- |
| Installation | Install or remove host overrides, install search indexes and repair migrations after a schema load. |
| Registration | Import dashboard auto-follow settings, assign CiviCRM roles, backfill membership fields and remove obsolete badges. |
| Administration | Import blocked domains and usernames, apply keyword bans to tags and accounts, configure email logos and color. |
| Cognito | [Prepare the CAMA application and Pending role](lib/tasks/camfed.rake). |
| Notifications | Manage Ghost publication webhooks and backfill email defaults without overwriting saved preferences. Check Firebase sender names and WordPress article delivery. |
| Feeds and federation | Rebuild local image and video feeds and backfill custom relay feeds. |

<!-- Generated by script/ci/feature_catalog.rb -->
## Feature index

16 areas · 111 scenarios · 558 test cases · 8 known gaps

| Area | Scope | Priority | Scenarios |
| --- | --- | --- | ---: |
| [accounts](#accounts) | Profiles, settings and deletion | high | 6 |
| [admin](#admin) | Administration and moderation | high | 3 |
| [brand-ownership](#brand-ownership) | Owners of brand accounts | critical | 4 |
| [channels](#channels) | Channels and boosts to them | high | 7 |
| [cognito](#cognito) | Sign-in with Cognito for CAMFED | critical | 9 |
| [content-filters](#content-filters) | Content filters | critical | 5 |
| [drafts](#drafts) | Drafts | critical | 8 |
| [federation](#federation) | Federation, relays and other servers | high | 6 |
| [feeds](#feeds) | Home, public and custom feeds | critical | 9 |
| [installation](#installation) | Installation and app links | high | 4 |
| [local-only-posts](#local-only-posts) | Local-only posts | critical | 7 |
| [login](#login) | Sign-in and passwords | critical | 12 |
| [notifications](#notifications) | Notifications and private messages | high | 9 |
| [posting](#posting) | Writing and reading posts | critical | 8 |
| [registration](#registration) | Registration | critical | 8 |
| [search](#search) | Search | high | 6 |

### accounts

[Profiles, settings and deletion — definitions and tests](config/features/accounts.yml)

- **Routes** `accounts`, `user_locales`, `accounts/patchwork_settings`, `patchwork/account_deletion`
- **Modules** `Api::V1::Accounts::CredentialsController < NonChannelHelper`, `User < PatchworkHelper`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| ACCT-001 | The profile can be changed, and its owner gets the settings with it. | `host_request` |
| ACCT-002 | People can delete their own account through the API, and nobody else's. | `host_request` |
| ACCT-003 | A user can ask for the own account to be deleted. | `host_request` |
| ACCT-004 | A user can choose the language of notifications. | `host_request`, `live_api` |
| ACCT-005 | A user can turn the news of a newsroom on and off. | `host_request`, `live_api` |
| ACCT-006 | Without a token, nobody can send the requests of a user. | `live_api` |

### admin

[Administration and moderation — definitions and tests](config/features/admin.yml)

- **Routes** `patchwork/account_suspensions`
- **Services** `account_suspension_service`
- **Modules** `ActionMailer::Base::HelperMethods < BrandColorHelper`, `ActionMailer::Base::HelperMethods < LogoHelper`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| ADMIN-001 | The admin pages open for administrators only, and send visitors to the sign-in page. | `host_browser`, `staging_rehearsal` |
| ADMIN-002 | An app whose owner may do so can suspend and unsuspend an account, and no other app can. | `host_request`, `live_api` |
| ADMIN-003 | Mails can have the server's own logos and color. | `standalone_spec`, `host_spec` |

**Gap for ADMIN-003** in `host_spec` until 2027-03-31. No test looks at a mail with the logos and the color.

### brand-ownership

[Owners of brand accounts — definitions and tests](config/features/brand-ownership.yml)

- **Services** `account_ownership_service`
- **Flags** `BRAND_ACCOUNT_OWNERSHIP_ENABLED`
- **Modules** `REST::AccountSerializer < Overrides::AccountOwnerSerializerExtension`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| BRAND-001 | Someone can sign up a brand account with its authenticated owner. An incomplete owner creates nothing. | `host_request` |
| BRAND-002 | The owner can be changed with the profile. An invalid owner changes neither. | `host_request` |
| BRAND-003 | Apps get the owner with every local account that has one, and never for a remote or suspended account. | `host_request` |
| BRAND-004 | Without BRAND\_ACCOUNT\_OWNERSHIP\_ENABLED, no owner is recorded or shown. | `host_request`, `host_spec` |

### channels

[Channels and boosts to them — definitions and tests](config/features/channels.yml)

- **Routes** `channels`, `custom_statuses/custom_boost_bot_status`
- **Services** `boost_lamda_newsmast_service`, `boost_post_service`, `custom_boost_bot_service`, `reblog_channels_service`, `reblog_post_service`, `reblog_request_service`, `search_post_service`, `update_channel_name_services`
- **Workers** `boost_post_worker`, `reblog_channels_worker`, `reblog_post_worker`
- **Flags** `BOOST_BOT_ENABLED`, `BOOST_POST_ENABLED`, `REBLOG_ENABLED`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| CHAN-001 | Signed-in users get the starter packs and the channels in each. | `host_request`, `live_api` |
| CHAN-002 | A post that matches a channel's filters is boosted to the channel, unless it is filtered out. | `host_spec`, `host_request` |
| CHAN-003 | With BOOST\_POST\_ENABLED, a post is sent to the boost service with a signature. | `host_spec` |
| CHAN-004 | A boost bot's posts can be added to and removed from its feed. | `host_request`, `host_spec`, `live_api` |
| CHAN-005 | With REBLOG\_ENABLED, a public post with a hashtag is handed to the server with the channels, which boosts it (CHAN-002). | `host_spec`, `host_request` |
| CHAN-006 | Posts and boosts of a group channel's account use the default visibility that the dashboard sets for the channel. | `host_request` |
| CHAN-007 | Only an app of an active user who may review what is trending can change a boost bot's feed. | `host_request` |

### cognito

[Sign-in with Cognito for CAMFED — definitions and tests](config/features/cognito.yml)

- **Routes** `camfed/sessions`, `camfed/provisions`, `camfed/usernames`, `camfed/members`, `auth/cognito_logouts`
- **Services** `camfed/account_provisioner`, `camfed/cognito_token_verifier`, `camfed/config`, `camfed/omniauthable_extension`, `camfed/placeholder_email_interceptor`, `camfed/username_policy`
- **Flags** `OIDC_ENABLED`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| COG-001 | Only a valid, current ID token of the configured pool and client is accepted. | `standalone_spec`, `host_request` |
| COG-002 | An account can be provisioned only with a fresh signature over the exact request. | `host_request`, `host_spec`, `live_api` |
| COG-003 | Each Cognito user gets one account, with the Pending role and an address of its own. | `host_spec`, `host_request` |
| COG-004 | Approving a member removes only the Pending role. | `host_request`, `live_api` |
| COG-005 | An app whose owner may do so can suspend and delete a member, and no other app can. | `host_request`, `live_api` |
| COG-006 | Signing in on the web with Cognito brings a member back to the sign-in page after a known problem. | `host_spec`, `host_browser` |
| COG-007 | Signing out of Mastodon signs out of Cognito too, when that is turned on. | `host_spec`, `host_request` |
| COG-008 | No mail is sent to the placeholder addresses of members. | `host_spec` |
| COG-009 | Without its settings, Cognito signs nobody in and creates no account. Members who are signed in stay signed in. | `host_request` |

**Gap for COG-006** in `host_browser` until 2027-03-31. No job starts Mastodon with Cognito configured, so nobody signs in this way in a browser.

### content-filters

[Content filters — definitions and tests](config/features/content-filters.yml)

- **Services** `ban_status_service`
- **Workers** `account_banned_worker`, `ban_status_worker`, `ban_tag_worker`, `status_banned_worker`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| FILTER-001 | A post with a filtered word or hashtag isn't shown in the feeds. | `host_browser`, `host_spec` |
| FILTER-002 | An edit that adds a filtered word or hashtag hides the post, also one from another server. | `host_spec` |
| FILTER-003 | Filtered accounts and posts aren't found by a search. | `host_browser`, `host_spec`, `search_index` |
| FILTER-004 | A keyword matches as a word of its own. | `standalone_spec` |
| FILTER-005 | The content filters and the spam filters each hide posts from the feeds only while they are on, whatever the other one is. | `host_request` |

### drafts

[Drafts — definitions and tests](config/features/drafts.yml)

- **Routes** `drafted_statuses`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| DRAFT-001 | Publishing a valid draft creates exactly one post and removes the draft. | `host_request`, `staging_rehearsal` |
| DRAFT-002 | A rejected publish preserves the draft, its text and its attachments. | `host_request` |
| DRAFT-003 | A draft can be saved, listed, read, changed and deleted. | `host_request`, `live_api` |
| DRAFT-004 | A rejected edit preserves the draft. | `host_request` |
| DRAFT-005 | The limits on the number of drafts stop new drafts, not edits of existing ones. | `host_request` |
| DRAFT-006 | A draft with a time becomes a scheduled post. | `host_request` |
| DRAFT-007 | Nobody can publish the draft of another account. | `host_request`, `live_api` |
| DRAFT-008 | Saving a draft or a post twice with the same idempotency key creates it once. | `host_spec`, `staging_rehearsal` |

### federation

[Federation, relays and other servers — definitions and tests](config/features/federation.yml)

- **Routes** `relays`, `cross_instance_push`
- **Services** `cross_instance_push_client`, `cross_instance_push_service`, `sync_custom_relays_service`
- **Workers** `cross_instance_push_delivery_worker`, `cross_instance_push_worker`, `relay_env_sync_worker`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| FED-001 | A signed request with an ambiguous JSON-LD document is rejected. | `host_spec` |
| FED-002 | Posts from a custom relay appear in the feeds of the relay. | `host_spec`, `host_request` |
| FED-003 | Only an administrator can add and remove relays through the API. | `host_request`, `live_api` |
| FED-004 | The gem leaves relay sync unscheduled. When invoked, the worker adds missing configured relays and leaves previously configured relays in place. | `host_spec` |
| FED-005 | A push notification from another server is delivered only with a valid, recent signature. | `host_request`, `host_spec` |
| FED-006 | Followers on another server get public posts with their pictures, replies, edits and deletions, and their server can fetch posts it wasn't sent. | `federation` |

**Gap for FED-002** in `host_request` until 2027-03-31. The tests check that the feed is called, not that a post appears in it.

### feeds

[Home, public and custom feeds — definitions and tests](config/features/feeds.yml)

- **Routes** `timelines/feeds`, `timelines/for_you_custom_timeline`, `timelines/instances_timeline`, `timelines/video_local_timeline`, `timelines/image_local_timeline`
- **Services** `feed_service`, `custom_timeline_service`, `video_local_timeline_service`, `local_media_timeline_service`, `image_local_timeline_service`
- **Workers** `custom_feed_insert_worker`
- **Flags** `FOR_YOU_TIMELINE_ENABLED`, `VIDEO_LOCAL_TIMELINE_ENABLED`, `IMAGE_LOCAL_TIMELINE_ENABLED`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| FEED-001 | The home feed shows new posts and boosts of followed accounts, and leaves out what the reader turned off. | `host_browser`, `host_request`, `staging_rehearsal` |
| FEED-002 | The public feeds show public posts, and answers and boosts only when asked. | `host_browser`, `host_request`, `staging_rehearsal` |
| FEED-003 | Lists, hashtags, bookmarks, popular posts and profiles show their posts. | `host_browser`, `host_request`, `staging_rehearsal` |
| FEED-004 | The feed of a channel shows its posts, newest first, page by page, and only for a channel. | `host_request` |
| FEED-005 | A removed post leaves the custom feeds of the followers. | `host_request` |
| FEED-006 | The For You feed shows a signed-in user the posts chosen for them. | `host_request`, `live_api` |
| FEED-007 | With VIDEO\_LOCAL\_TIMELINE\_ENABLED, the video feed shows local public posts that link to the video host, without filtered ones. | `host_request`, `host_spec`, `live_api` |
| FEED-008 | The feed of several servers shows the posts of these servers. | `host_request`, `live_api` |
| FEED-009 | The image feed shuffles each page of public local image posts and stays off until enabled. | `host_request`, `host_spec` |

**Gap for FEED-008** in `host_request` until 2027-03-31. The live check has only the reader's own posts and an unknown server. No test shows a post of another server.

### installation

[Installation and app links — definitions and tests](config/features/installation.yml)

- **Routes** `well_known/deep_links`
- **Modules** `ActiveRecord::Migration::Current < NewsmastMastodon::MigrationCompatibility`, `ActiveRecord::Tasks::DatabaseTasks.singleton_class < NewsmastMastodon::SchemaLoadMigrations`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| INST-001 | Mastodon starts only when the gem's files are installed. | `standalone_spec` |
| INST-002 | A new Mastodon gets all of the gem's migrations. | `host_spec` |
| INST-003 | The gem's changes are added to methods that Mastodon still has. | `host_spec` |
| INST-004 | Phones open the server's links in the mobile apps. | `host_request` |

**Gap for INST-004** in `host_request` until 2027-03-31. No test calls this yet.

### local-only-posts

[Local-only posts — definitions and tests](config/features/local-only-posts.yml)

- **Routes** `local_only_posts`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| LOCAL-001 | Only people signed in on this server can read a local-only post. Visitors, other servers and remote accounts can't, on any of its addresses. | `host_request`, `federation` |
| LOCAL-002 | Lists, feeds and collections that visitors or other servers can read leave local-only posts out. | `host_request` |
| LOCAL-003 | A local-only post, its edits and its poll results are never sent to another server. | `host_request`, `host_spec`, `host_browser`, `federation` |
| LOCAL-004 | A post stays local-only when it is edited, redrafted, boosted or answered. | `host_browser`, `host_spec`, `host_request`, `staging_rehearsal` |
| LOCAL-005 | The composer offers the choice only while the server allows local-only posts, and sends what the author chose. | `host_browser`, `host_request`, `web_component`, `live_api` |
| LOCAL-006 | Apps and moderators can see whether a post, also a quoted one, is local-only. | `host_spec`, `host_browser`, `staging_rehearsal` |
| LOCAL-007 | The address of a local-only post isn't sent to other servers when the post is pinned, unpinned, unboosted or deleted. Only servers that already have a copy are told to delete it. | `host_request` |

### login

[Sign-in and passwords — definitions and tests](config/features/login.yml)

- **Flags** `MOBILE_SIGNUP_AUTO_APPROVAL_ENABLED`
- **Routes** `custom_passwords`
- **Services** `login_service`, `bristolcable_login_service`, `authenticate_user_service`, `fetch_admin_access_token_service`, `otp_guard`
- **Modules** `Auth::SessionsController < NonChannelHelper`, `OAuth::TokensController < NonChannelHelper`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| LOGIN-001 | The right password signs in on the web and in the apps, and a wrong one doesn't. | `host_browser`, `staging_rehearsal` |
| LOGIN-002 | An app can't sign in with a password alone, or with the code of a password reset, when the user has two-factor authentication. | `host_request` |
| LOGIN-003 | An app gets a token for a user's authorization code, and one of its own. | `host_request` |
| LOGIN-004 | A forgotten password can be changed only after the code from the mail was accepted, and the code can't be guessed. | `host_request`, `host_spec` |
| LOGIN-005 | Asking for a code doesn't mail anyone for an unknown address or token. | `host_request` |
| LOGIN-006 | A signed-in user can change the password and the email address, with the current password. The new address counts once its owner entered the code that was sent there. | `host_request`, `host_browser` |
| LOGIN-007 | Members of the Bristol Cable can sign in through its API, and nobody else, on its own server only. | `host_request`, `host_spec` |
| LOGIN-008 | A sign-in uses the rules of the server: a channel server, another one, or the Bristol Cable. | `host_spec`, `host_request` |
| LOGIN-009 | On a channel server, the account of an active channel can sign in, and one with a wrong role or a deleted channel can't. | `host_request` |
| LOGIN-010 | An app that was signed out, or may only read, changes nothing. | `host_request` |
| LOGIN-011 | Resetting a password never approves an account that waits for a moderator. | `host_request` |
| LOGIN-012 | On approval-required servers only an opted-in, trusted registering application may skip the queue after signup OTP. Web signups and individual moderation holds stay pending. | `host_request` |

### notifications

[Notifications and private messages — definitions and tests](config/features/notifications.yml)

- **Routes** `notification_tokens`, `patchwork/email_settings`, `patchwork/conversations`, `webhooks`, `accounts/ghost_subscriptions`
- **Services** `article_notification_service`, `custom_notification_service`, `firebase_notification_service`, `ghost_notification_service`, `unread_notification_count_service`
- **Workers** `article_notification_worker`, `ghost_notification_worker`
- **Flags** `DEFAULT_EMAIL_NOTIFICATIONS_ENABLED`, `IOS_NOTIFICATION_BADGE_ENABLED`
- **Modules** `User < NewsmastMastodon::Concerns::EmailNotificationAttributesConcern`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| NOTE-001 | Mentions, follows and favourites are in the notifications, with or without private mentions. | `host_browser`, `host_request`, `host_spec` |
| NOTE-002 | A phone can be registered, muted and removed. | `host_request`, `live_api` |
| NOTE-003 | All phones of one kind can be removed at once. | `live_api` |
| NOTE-004 | A notification is sent to the user's phones, with the number of unread ones when IOS\_NOTIFICATION\_BADGE\_ENABLED is set. | `host_spec` |
| NOTE-005 | A newsroom's new article is announced only for a request with the right signature or token. | `host_request`, `live_api` |
| NOTE-009 | The announcement goes to the phones of the accounts that asked for it. | `host_spec`, `host_request` |
| NOTE-006 | A user can choose which mails to get. | `host_request`, `live_api` |
| NOTE-007 | A user can find the private messages and mark them all as read. | `host_request`, `live_api` |
| NOTE-008 | A user can subscribe to a newsroom's mails and unsubscribe, with their own address only. | `host_request` |

**Gap for NOTE-009** in `host_request` until 2027-03-31. The tests use stubs for the accounts and their phones.

### posting

[Writing and reading posts — definitions and tests](config/features/posting.yml)

- **Routes** `utilities`, `patchwork/alttext_settings`, `patchwork/status_reactions`
- **Services** `after_upload_image_service`, `alt_text_ai_api_service`, `fetch_link_metadata_service`
- **Workers** `generate_alt_text_worker`
- **Flags** `ALT_TEXT_ENABLED`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| POST-001 | A post can be written, edited and deleted, and others can read it. | `host_browser`, `staging_rehearsal` |
| POST-002 | The composer accepts posts up to the length that the server allows, also after that changes. | `host_browser`, `standalone_spec`, `web_script` |
| POST-003 | A post can have pictures. | `host_browser` |
| POST-008 | Pictures get a description when that is turned on. | `host_request`, `host_spec`, `live_api` |
| POST-004 | A post with a hashtag that the moderators turned off is refused. | `host_browser`, `host_spec` |
| POST-005 | A scheduled post can get a new text and a new time. | `host_request` |
| POST-006 | Posts come with their reactions, and a user can add and remove one. | `host_request`, `live_api` |
| POST-007 | The composer can show a preview of a link. | `host_request` |

**Gap for POST-008** in `host_request` until 2027-03-31. No test shows a post whose picture got a description.

**Gap for POST-007** in `host_request` until 2027-03-31. The service that reads the link is stubbed.

### registration

[Registration — definitions and tests](config/features/registration.yml)

- **Routes** `civicrm_role_assignments`, `accounts/badges`
- **Services** `civicrm_membership_check_service`, `civicrm_role_check_service`, `auto_follow_default_accounts_service`, `remove_pending_badge_service`
- **Workers** `civicrm_role_assignment_worker`
- **Flags** `ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED`, `AUTO_FOLLOW_ENABLED`, `CSID_MEMBERSHIP_CHECK_ENABLED`, `CSID_ROLE_ASSIGNMENT_ENABLED`, `WELCOME_EMAIL_DISABLED`
- **Modules** `Api::V1::AccountsController < MoMeHelper`, `Api::V1::AccountsController < NonChannelHelper`, `Api::V1::AccountsController < PatchworkHelper`

| ID | Expected behavior | Required suites |
| --- | --- | --- |
| REG-001 | Someone can sign up, confirm the address and reach the home feed. | `host_browser`, `host_spec` |
| REG-002 | With ALLOWED\_SIGNUP\_EMAIL\_DOMAIN, only addresses of these domains can sign up. | `host_spec`, `host_request` |
| REG-003 | With CSID\_MEMBERSHIP\_CHECK\_ENABLED, only members and allowed addresses can sign up. | `host_request`, `host_spec` |
| REG-004 | With CSID\_ROLE\_ASSIGNMENT\_ENABLED, a new member gets the role of the CiviCRM group, and keeps an existing role. | `host_spec`, `host_request` |
| REG-005 | With ACCOUNT\_SIGNUP\_PENDING\_STATUS\_FIELD\_ENABLED, a new account shows that it is pending until the badge is removed. | `host_spec`, `host_request`, `live_api` |
| REG-006 | A new account follows the server's default accounts. | `host_spec` |
| REG-007 | With WELCOME\_EMAIL\_DISABLED, a new user gets no welcome mail. | `host_spec` |
| REG-008 | The settings for an owner, the pending status and a CiviCRM role each do the same in every combination. | `host_request` |

### search

[Search — definitions and tests](config/features/search.yml)


| ID | Expected behavior | Required suites |
| --- | --- | --- |
| SEARCH-001 | A search finds accounts, posts and hashtags with a search server. | `search_index`, `staging_rehearsal` |
| SEARCH-002 | A search without a search server finds accounts. | `host_browser`, `host_spec` |
| SEARCH-003 | A search can be limited to the accounts of this server. | `host_request` |
| SEARCH-004 | Filtered accounts and posts are never put into the search indexes. | `host_spec` |
| SEARCH-005 | Hashtags in other writing systems and of the longest accepted length are found with a search server, and posts by such a hashtag. | `search_index` |
| SEARCH-006 | A hashtag that is too long for a search server stops no other record from being indexed, and its post is found without it. | `search_index`, `host_spec` |

## PR impact history

- [registration, posting, accounts] Record the decision to retain current badge, alt text and signup discoverability behavior in PR #136.
- [none] Introduce the feature catalog and require a review of feature impact on every PR.
- [none] Document historical feature behavior, replacements and client compatibility checks for PR #136.
- [accounts, login, notifications, feeds, search, local-only-posts] NM-2132 updates account deletion and password tests, rejects unconfigured WordPress webhooks, keeps grouped feeds available without dashboard tables, adopts Mastodon 4.7.10 hashtag handling and adjusts composer checks.
- [posting, local-only-posts] NM-2132 scopes composer checks to the signed-in author and verifies that editing and deleting a post leaves another author’s post intact.
- [federation, search] NM-2132 records the FED-004 review and explains why the hashtag test now checks that valid tags survive alongside invalid ones.
- [none] NM-2154 makes the dummy app CSRF policy explicit and checks session writes with and without a form token.
- [login] NM-2155 enforces CSRF protection on the engine HTML controller. Cognito logout stays GET-only and bearer API controllers keep their host policy.
- [login, registration] NM-2159 restricts signup OTP approval to an opted-in tenant and the original trusted application.
- [federation] NM-2132 documents host-managed relay scheduling and tests FED-004 subscription and timeline retention across configuration changes.
