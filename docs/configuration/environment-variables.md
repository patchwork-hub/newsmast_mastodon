# Environment Variables

This page lists runtime environment variables supported by newsmast_mastodon.

## Deep linking

| Variable | Required | Description |
| --- | --- | --- |
| IOS_APP_ID | Yes (for iOS) | Full iOS app identifier in TeamID.BundleID format (for example: VA45Q6RWV3.com.csidnetwork.social). AASA returns 404 if not set. |
| IOS_DEEPLINK_PATHS | No | Comma-separated URL path patterns (defaults to /@*,/@*/*). |
| ANDROID_PACKAGE_NAME | Yes (for Android) | Android app package name (for example: com.csidnetwork.social). Asset links returns 404 if not set. |
| ANDROID_SHA256_CERT_FINGERPRINTS | Yes (for Android) | Comma-separated SHA-256 certificate fingerprints for Android app verification. Asset links returns 404 if not set. |
| IOS_APP_STORE_URL | No | iOS App Store link for email footers. |
| ANDROID_APP_STORE_URL | No | Google Play Store link for email footers. |

## CiviCRM membership check

| Variable | Required | Description |
| --- | --- | --- |
| CSID_MEMBERSHIP_CHECK_ENABLED | No | Enable/disable CiviCRM membership verification (default: false). |
| CIVICRM_BASE_URL | Yes (if enabled) | Base URL for CiviCRM instance (for example: https://civicrm.example.com). |
| CIVICRM_AUTH_TOKEN | Yes (if enabled) | CiviCRM API authentication token. Include Bearer prefix or it will be added automatically. |
| CSID_MEMBERSHIP_ALLOWLIST_EMAILS | No | Comma-separated email addresses that bypass the CiviCRM membership check. |

## Account signup

| Variable | Required | Description |
| --- | --- | --- |
| ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED | No | Add the account profile metadata field `Status: Pending` for newly created accounts (`true`/`false`; default: false). |

### Phase 1 signup and recovery controls

These rules run in the gem before membership lookup, email delivery, or external Bristol authentication. They accept form and JSON requests. Counts use Redis keys derived from SHA-256 digests; logs contain only the rule, mode, client ID and email domain. Existing third-party Mastodon clients may sign up. Bristol membership sign-in remains available only on `thebristolcable.social` and still requires successful external authentication.

| Variable | Default | Window / purpose |
| --- | --- | --- |
| `SIGNUP_EMAIL_LIMIT` | `3` | Canonical email, 24 hours. |
| `SIGNUP_IP_LIMIT` | `5` | IP, 30 minutes. |
| `SIGNUP_DOMAIN_LIMIT` | unset | Email domain, 1 hour. Set only after reviewing traffic. |
| `SIGNUP_SERVER_LIMIT` | unset | All signups, 1 hour. Set only after reviewing traffic. |
| `SIGNUP_BLOCKED_USERNAME_PATTERNS` | `\Abp[0-9a-f]{16}\z` | Comma-separated Ruby regular expressions. A match is explicitly rejected in enforce mode. |
| `RESET_EMAIL_LIMIT`, `RESET_IP_LIMIT` | `3`, `20` | Reset requests, 10 minutes. |
| `OTP_RESEND_TARGET_LIMIT`, `OTP_RESEND_IP_LIMIT` | `3`, `20` | OTP resends, 10 minutes. |
| `OTP_VERIFY_TARGET_LIMIT`, `OTP_VERIFY_IP_LIMIT` | `10`, `100` | OTP verification requests, 10 minutes. The per-code and daily OTP budgets also apply. |
| `BRISTOL_SIGNIN_EMAIL_LIMIT`, `BRISTOL_SIGNIN_IP_LIMIT` | `5`, `20` | External membership sign-in attempts, 10 minutes. |

Each rule has an optional `*_MODE` setting, for example `SIGNUP_DOMAIN_MODE=report`, `SIGNUP_BOT_PATTERN_MODE=report` or `RESET_EMAIL_MODE=off`. Values are `off`, `report` and `enforce`. Domain and server rules default to `report`; other rules default to `enforce`. Report-mode domain and server rules log each count for measurement. Without a positive limit, they cannot block. Review aggregate counts and false positives before setting those limits and switching their mode to `enforce`. To roll back one rule, set its mode to `report` or `off`.

Password reset returns the same `reset_password_token` response shape for known and unknown emails. Its value is an opaque handle valid for 30 minutes, not the stored Devise token. A resend rotates the handle. The four-digit signup OTP lasts 10 minutes and allows five attempts per code; the ten-attempt daily user limit still applies. Published apps currently require four digits, so keep `OTP_CODE_LENGTH=4` until they support longer codes.

## Mailed codes

| Variable | Required | Description |
| --- | --- | --- |
| OTP_CODE_LENGTH | No | Digits of the codes that are mailed for a password reset, a sign-up and an email change in the apps (4 to 8; default: 4). Set it to 6 only when every app that people still use accepts 6 digits: the published ones send the code as soon as 4 are entered. |

## CAMA Cognito SSO and token exchange

| Variable | Required | Description |
| --- | --- | --- |
| COGNITO_REGION | Yes (if CAMA SSO enabled) | AWS region for the Cognito User Pool. |
| COGNITO_USER_POOL_ID | Yes (if CAMA SSO enabled) | User Pool ID; used to derive the issuer and JWKS URL. |
| COGNITO_APP_CLIENT_IDS | Yes (if CAMA SSO enabled) | Comma-separated production/mobile app client IDs accepted in Cognito ID-token `aud`. Configure only CAMFED's production pool/client IDs on production. |
| COGNITO_APP_CLIENT_IDS_TESTING | No; staging only | Additional comma-separated client IDs accepted for backend CLI testing. Do not configure this on production. A warning is logged when present. |
| COGNITO_IDENTITY_PROVIDER | No | Mastodon Identity provider key shared by web OIDC and mobile token exchange (default: `openid_connect`). |
| CAMFED_OAUTH_APP_ID | Yes (if CAMA SSO enabled) | Doorkeeper application ID created by `rake newsmast_mastodon:camfed:setup`. |
| CAMFED_PLACEHOLDER_EMAIL_DOMAIN | Yes (if CAMA SSO enabled) | CAMFED-controlled domain used for members without a verified Cognito email. Mail to this domain is suppressed. |
| CAMFED_PENDING_ROLE | No | Name of the Mastodon role assigned to new CAMA accounts and removed by `POST /api/v1/camfed/members/:sub/role` (default: `Pending`). Created by `rake newsmast_mastodon:camfed:setup`. |
| COMMUNITY_HMAC_SECRET | Yes (for Lambda endpoints) | Shared HMAC secret. Never commit or log it; use a different secret per environment. |
| COGNITO_DOMAIN | Yes (for Cognito web logout) | Cognito Hosted UI domain (for example `https://example.auth.us-east-1.amazoncognito.com`). |
| COGNITO_LOGOUT_URI | Yes (for Cognito web logout) | Registered HTTPS sign-out redirect URI. |
| OIDC_CLIENT_ID | Yes (for Cognito web logout) | Cognito web OIDC app client ID used in the Hosted UI logout request. Use a separate confidential client from the mobile app. |

## Brand account ownership

| Variable | Required | Description |
| --- | --- | --- |
| BRAND_ACCOUNT_OWNERSHIP_ENABLED | No | Record the human owner of brand/organization accounts (`true`/`false`; default: false). When enabled, `POST /api/v1/accounts` and `PATCH /api/v1/accounts/update_credentials` accept `first_name`, `last_name` and `authenticated_owner`, and account JSON for local accounts with an owner includes `"owner": {"first_name", "last_name", "authenticated"}`. `authenticated_owner: true` requires both names. On signup, `brand_name` sets the account's display name only when `authenticated_owner` is true. When disabled, the params are ignored and the `owner` key is omitted; stored owners are kept. |

## Firebase notifications

| Variable | Required | Description |
| --- | --- | --- |
| FIREBASE_PROJECT_ID | No | Firebase project ID for push notifications. |
| FIREBASE_KEY_FILE_NAME | No | Path to Firebase service account key JSON file. |

## Ghost integration

| Variable | Required | Description |
| --- | --- | --- |
| GHOST_URL | No | Ghost CMS instance URL (auto-added to config.hosts if set). |
| GHOST_ADMIN_API_KEY | No | Ghost Admin API key for content access. |
| GHOST_WEBHOOK_ID | No | Ghost webhook ID for updates. |
| GHOST_WEBHOOK_TARGET_URL | No | Target URL for Ghost webhook callbacks. |
| GHOST_WEBHOOK_SECRET | No | Secret token for Ghost webhook verification. |
| GHOST_NOTIFICATION_SENDER_NAME | No | Sender name for Ghost-related notifications (default: Development Patchwork). |

## Reblog and boost services

| Variable | Required | Description |
| --- | --- | --- |
| REBLOG_ENABLED | No | Enable reblog functionality (set to true to enable). |
| REBLOG_INSTANCE_URL | No | Mastodon instance URL for reblog operations. |
| REBLOG_EMAIL | No | Email account for reblog authentication. |
| REBLOG_PASSWORD | No | Password for reblog authentication. |
| REBLOG_CLIENT_ID | Yes (if reblog enabled) | OAuth client ID for reblog instance. |
| REBLOG_CLIENT_SECRET | Yes (if reblog enabled) | OAuth client secret for reblog instance. |
| BOOST_POST_ENABLED | No | Enable/disable automatic post boosting (`true`/`false`). |
| BOOST_POST_INSTANCE_URL | No | Boost instance URL for post boosting. |
| BOOST_POST_API_KEY | No | API key for Boost post service. |
| BOOST_POST_API_SECRET | No | API secret for Boost post service. |
| BOOST_POST_USERNAME | No | Username for Boost account. |
| BOOST_POST_USER_DOMAIN | No | Domain for Boost account user. |
| BOOST_BOT_ENABLED | No | Enable/disable automated community boost bot behavior. |
| BOOST_COMMUNITY_BOT_URL | No | Boost community bot instance URL. |
| BOOST_COMMUNITY_BOT_API_KEY | No | API key for Boost community bot. |

## Custom boost bot

| Variable | Required | Description |
| --- | --- | --- |
| {USERNAME}_INSTANCE_URL | No | Mastodon instance URL for custom boost bot (replace {USERNAME} with bot username in uppercase). |
| {USERNAME}_CLIENT_ID | No | OAuth client ID for custom boost bot instance. Create the application on that instance under **Preferences > Development**, as an active user whose role has the **Manage Taxonomies** permission (administrators do). Applications of other users, and those registered through the API, are refused with 403. |
| {USERNAME}_CLIENT_SECRET | No | OAuth client secret for custom boost bot instance. |

## Mail and branding

| Variable | Required | Description |
| --- | --- | --- |
| MAIL_SENDER_NAME | No | Sender name for email notifications (default: Development Patchwork). |
| MAIL_LOGO_URL | No | Logo URL for email headers. Defaults to Patchwork demo asset URL if not set. |
| PRIVACY_POLICY_URL | No | Privacy policy URL for email footers. |
| TERMS_AND_CONDITIONS_URL | No | Terms of service URL for email footers. |

## Notification services

| Variable | Required | Description |
| --- | --- | --- |
| NOTIFICATION_SENDER_NAME | No | Sender name for push notifications. Defaults to `CAMFED` for standard Mastodon notifications and `Development Patchwork` for incoming cross-instance pushes. |
| SKIP_SIGNUP_PUSH_NOTI | No | Skip sending push notifications on signup (set to true to skip). |
| IOS_NOTIFICATION_BADGE_ENABLED | No | Set to `true` to show the unread notification count as the iOS app icon badge in push notifications. Disabled when unset or any other value; incoming cross-instance badges are also dropped. |
| ARTICLE_NOTIFICATION_SENDER_NAME | No | Sender name for article-related notifications (default: Development Patchwork). |
| DEFAULT_EMAIL_NOTIFICATIONS_ENABLED | No | Controls email notification defaults for new users and the backfill task. Set `true` or `1` to enable. Unset, empty or false values disable email notifications, including moderator emails for new staff accounts. Existing saved preferences are preserved. |

## Alt text AI

The automatic alt text feature currently supports [alttext.ai](https://alttext.ai/) only.

| Variable | Required | Description |
| --- | --- | --- |
| ALT_TEXT_URL | No | Base URL for the Alt Text AI service. Only [alttext.ai](https://alttext.ai/) is currently supported. |
| ALT_TEXT_SECRET | No | API key/secret for the alttext.ai service. |
| ALT_TEXT_ENABLED | No | Enable/disable automatic alt text generation (`true`/`false`). |
| ALT_TEXT_USER_TOGGLE | No | Require user opt-in for automatic alt text generation when `true`, unless `SKIP_ALT_TEXT_USER_SETTING` is enabled. |
| SKIP_ALT_TEXT_USER_SETTING | No | Bypass the per-user alt text setting when `true`; this takes precedence over `ALT_TEXT_USER_TOGGLE`. |

## Domain and channel configuration

| Variable | Required | Description |
| --- | --- | --- |
| LOCAL_DOMAIN | No | Local domain for the Mastodon instance (for example: example.social). Used for deep links and channel detection. |
| MAIN_CHANNEL | No | Enable main channel mode (affects login behavior). |
| AUTO_FOLLOW_ENABLED | No | Enable/disable env-configured auto-follow for newly registered users (`true`/`false`). Used when no dashboard auto-follow list is configured for this instance. |
| AUTO_FOLLOW_ACCOUNTS | No | Comma-separated list of accounts to auto-follow on registration when no dashboard list is configured. An enabled dashboard list takes precedence; a disabled list turns auto-follow off. |
| WELCOME_EMAIL_DISABLED | No | Disable welcome email for newly registered users (`true` disables sending). |

## Custom relay and instances timeline

The custom relay timeline feature subscribes the host Mastodon instance to FediBuzz relay URLs,
stores delivered statuses in per-domain Redis feeds, and exposes a merged home + instance timeline endpoint.

Configured domains are converted to relay inbox URLs in this format:

```text
https://relay.fedi.buzz/instance/<domain>
```

Example:

```bash
CUSTOM_RELAY_DOMAINS=mastodon.social,mastodon.beer
```

| Variable | Required | Description |
| --- | --- | --- |
| CUSTOM_RELAY_DOMAINS | No | Comma-separated source instance domains to subscribe to via FediBuzz relay endpoints. Example: mastodon.social,mastodon.beer. |

Stored statuses use Redis sorted sets:

```text
feed:relay:<sanitized-domain>
```

Example:

```text
feed:relay:mastodon-social
```

The instances timeline endpoint always includes the authenticated user's home timeline and can include one, many, or all enabled relay domains:

```text
GET /api/v1/timelines/instances_timeline
GET /api/v1/timelines/instances_timeline?domain=mastodon.social
GET /api/v1/timelines/instances_timeline?domain=mastodon.social,mastodon.beer
GET /api/v1/timelines/instances_timeline?domain[]=mastodon.social&domain[]=mastodon.beer
```

To verify stored statuses from Rails console:

```ruby
domain = 'mastodon.social'
key = NewsmastMastodon::RelayFeed.timeline_key(domain)

RedisConnection.with do |redis|
  puts redis.zcard(key)
  puts redis.zrevrange(key, 0, 10)
end
```

## Image local timeline

Set `IMAGE_LOCAL_TIMELINE_ENABLED=true` on the instance's web and worker processes to enable
`GET /api/v1/timelines/image_local_timeline` and updates to `feed:image_local_timeline`.
The default is off (HTTP 404). The video timeline settings are independent.
`IMAGE_LOCAL_TIMELINE_MAX_ITEMS` limits the Redis feed to the newest 400 posts by default.

Authenticated readers with `read` or `read:statuses` receive public local posts with one or more
images and no other media, excluding boosts. Each request shuffles the selected page.
Use the Link headers for pagination with `limit`, `max_id`, `since_id`, `min_id` and `exclude_replies`.

To include existing posts after enabling or re-enabling the feed, preview and then run the rebuild.

```bash
DRY_RUN=true  bundle exec rake newsmast_mastodon:image_local_timeline:backfill
DRY_RUN=false bundle exec rake newsmast_mastodon:image_local_timeline:backfill
```

## Video local timeline

`GET /api/v1/timelines/video_local_timeline` returns local, public, non-boost statuses whose text
contains, or whose link preview URL starts with, one of the configured video URL prefixes
(for example a PeerTube instance). Statuses are kept in the Redis sorted set
`feed:video_local_timeline`, updated when statuses are created, edited or deleted and when a link
preview is attached. Pages are selected newest-first (`max_id`, `since_id`, `min_id`, `limit`,
`exclude_replies`) and each page is returned in a random order on every request. The endpoint
requires a signed-in user and returns 404 while the feature is disabled.

```bash
VIDEO_LOCAL_TIMELINE_ENABLED=true
VIDEO_LOCAL_TIMELINE_URL_PREFIXES=https://buehne-ptube.channel.org
```

| Variable | Required | Description |
| --- | --- | --- |
| VIDEO_LOCAL_TIMELINE_ENABLED | No | Enables the endpoint and Redis feed updates when `true`. Default `false`. Also requires at least one URL prefix. |
| VIDEO_LOCAL_TIMELINE_URL_PREFIXES | No | Comma-separated video URL prefixes. A bare host gets `https://`; trailing `/` is ignored. Example: https://buehne-ptube.channel.org. |
| VIDEO_LOCAL_TIMELINE_MAX_ITEMS | No | Maximum statuses kept in the Redis feed. Default `400`. |

After enabling the feature, or after changing the prefixes, rebuild the feed from existing statuses:

```bash
DRY_RUN=true  bundle exec rake newsmast_mastodon:video_local_timeline:backfill
DRY_RUN=false bundle exec rake newsmast_mastodon:video_local_timeline:backfill
```

## WordPress integration

| Variable | Required | Description |
| --- | --- | --- |
| WORDPRESS_URL | No | WordPress instance URL (auto-added to config.hosts if set). |
