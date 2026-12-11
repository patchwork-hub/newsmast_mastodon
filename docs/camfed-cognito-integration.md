# CAMA Cognito integration

The CAMA integration is disabled unless its environment is configured. It maps Cognito `sub` to Mastodon's existing `identities` table (`provider` defaults to `openid_connect`); no database migration is needed. Never put pool credentials, HMAC secrets, or member passwords in this repository.

## Mobile handover

Point `BASE_URL` at the **Mastodon server** for the environment you're testing, not the Cognito issuer or Hosted UI. Use HTTPS outside local development.

| Method and path | Caller | Authentication | Success |
| --- | --- | --- | --- |
| `GET /api/v1/camfed/usernames/:username/availability` | Mobile | None | `200` |
| `POST /api/v1/camfed/session` | Mobile | Cognito **ID token** as a bearer token | `200` |
| `POST /api/v1/camfed/provision` | Lambda only | HMAC headers | `200` |
| `POST /api/v1/camfed/members/:sub/role` | Lambda only | HMAC headers | `200` |
| `POST /api/v1/camfed/members/:sub/suspend` | Lambda / moderation backend | `client_id` + `client_secret` | `200` |
| `DELETE /api/v1/camfed/members/:sub` | Lambda / moderation backend | `client_id` + `client_secret` | `202` |
| `GET /auth/cognito/logout` *(intended URL)* | Browser after Mastodon sign-out | Browser navigation | `302` when working; **not currently routable**, see [Browser logout](#browser-logout) |

### 1. Check username availability

During signup, URL-encode the username as one path segment. Input is lowercased before validation; the normalized username must contain 1–30 ASCII letters, digits, or underscores.

```sh
BASE_URL='https://mastodon.example'
curl -sS "$BASE_URL/api/v1/camfed/usernames/cama_member/availability"
```

**`200 OK`:** `{"available":true}` or `{"available":false,"reason":"taken"}`. Possible reasons are `invalid`, `reserved`, and `taken`. This check does not reserve the username; handle conflicts at signup too. Debounce checks in the UI: the limit is 30 requests per minute per IP.

### 2. Exchange a Cognito ID token for a Mastodon token

Sign in with Cognito, then send its **ID token**, not its access or refresh token. The ID token's audience must be an app client the Mastodon server allows. On first exchange, the server creates an account if that Cognito `sub` isn't already linked; the token must contain a valid `preferred_username` in that case. For an existing link, the same Mastodon account is returned and the username is not updated. The request needs no body; sending `username` or `device_name` in JSON does not affect the exchange.

```sh
curl -sS -X POST "$BASE_URL/api/v1/camfed/session" \
  -H "Authorization: Bearer $COGNITO_ID_TOKEN"
```

**`200 OK`:**

```json
{
  "access_token": "<mastodon-access-token>",
  "token_type": "Bearer",
  "scope": "read write follow push",
  "created_at": 1780000000,
  "account": {
    "id": "123456789012345678",
    "username": "cama_member",
    "acct": "cama_member",
    "role": "pending"
  },
  "account_created": true
}
```

Treat `account.id` as a string and `created_at` as Unix seconds. `account_created` is `false` if the account was already linked. `account.role` is `pending` while the user has the Mastodon **Pending** role (`CAMFED_PENDING_ROLE`), or `null` otherwise. The role has no permissions; it is shown as a badge on the profile and is not a permission check or a sign-in block.

### 3. Call Mastodon APIs and sign out

Use the response's `access_token` for all subsequent Mastodon API requests. Keep Cognito and Mastodon tokens separate in secure device storage; never log either. The Mastodon token has no configured expiry and this exchange does not return a refresh token. Do not re-exchange on every request.

```sh
curl -sS "$BASE_URL/api/v1/accounts/verify_credentials" \
  -H "Authorization: Bearer $MASTODON_ACCESS_TOKEN"
```

For native sign-out, revoke the Mastodon token using the public **Mastodon OAuth client ID** (not the Cognito app client ID or the numeric `CAMFED_OAUTH_APP_ID`). No client secret is needed for the CAMA public app. Sign out of Cognito separately using the app's Cognito sign-out flow and clear tokens from device storage.

```sh
curl -sS "$BASE_URL/oauth/revoke" \
  --data-urlencode "client_id=$MASTODON_OAUTH_CLIENT_ID" \
  --data-urlencode "token=$MASTODON_ACCESS_TOKEN"
```

With the correct client ID, Mastodon returns `200` for a successful revocation or an already-invalid token.

## Browser logout

**Not available in the current routing.** Mastodon's browser sign-out redirects to `/auth/cognito/logout`, but Rails currently generates `/api/v1/patchwork/auth/cognito/logout` and maps it to a controller namespace that does not contain the Cognito logout controller. Do not integrate the namespaced URL as a workaround.

Once the route is corrected, the intended flow is: sign out of Mastodon in the browser → navigate to `GET /auth/cognito/logout` → follow a `302` to Cognito's Hosted UI `/logout` → return to the configured HTTPS `COGNITO_LOGOUT_URI`. This redirect does not revoke native Mastodon tokens or replace Mastodon's own browser sign-out.

## Lambda-only endpoints

Never ship `COMMUNITY_HMAC_SECRET` in the mobile app. Do not send a Cognito or Mastodon bearer token in place of the HMAC headers. Use the Cognito `sub` UUID in the path or provision body, **not** the Mastodon account ID or email.

### Sign the exact request body

Serialize JSON once and sign the exact UTF-8 bytes sent. For a bodyless request, sign an empty string (including the dot after the timestamp).

```text
timestamp = current Unix time in seconds
signature = lowercase hex HMAC-SHA256(COMMUNITY_HMAC_SECRET, timestamp + "." + rawBody)
X-CAMA-Timestamp: <timestamp>
X-CAMA-Signature: <signature>
```

Use HTTPS and a fresh timestamp for each request. The server rejects timestamps more than 300 seconds from its clock. The existing format signs timestamp and body, not method or path.

Example for a Node.js Lambda:

```js
import { createHmac } from "node:crypto";

async function camfedRequest(method, path, payload) {
  const body = payload === undefined ? "" : JSON.stringify(payload);
  const timestamp = String(Math.floor(Date.now() / 1000));
  const signature = createHmac("sha256", process.env.COMMUNITY_HMAC_SECRET)
    .update(`${timestamp}.${body}`, "utf8")
    .digest("hex");

  return fetch(new URL(path, process.env.MASTODON_BASE_URL), {
    method,
    redirect: "error",
    headers: {
      ...(body && { "Content-Type": "application/json" }),
      "X-CAMA-Timestamp": timestamp,
      "X-CAMA-Signature": signature,
    },
    body: body || undefined,
  });
}
```

Set `MASTODON_BASE_URL` to the target Mastodon HTTPS origin and `COMMUNITY_HMAC_SECRET` in the Lambda environment. Check the returned `Response.status` before treating the operation as successful.

### Request and response examples

Set `sub` to the Cognito subject. The examples below show calls individually; do not run suspension or deletion on a real user as a smoke test.

| Endpoint | Body | Example success response |
| --- | --- | --- |
| `POST /api/v1/camfed/provision` | `{"sub":"550e8400-e29b-41d4-a716-446655440000","username":"cama_member","email":"member@example.com","display_name":"CAMA Member"}` | `200` `{"account_id":"123","username":"cama_member","created":true,"status":"active"}` |
| `POST /api/v1/camfed/members/:sub/role` | None; legacy `{"role":"member"}` still accepted | `200` `{"message":"The Pending role has been removed","data":{"role":null}}` |
| `POST /api/v1/camfed/members/:sub/suspend` | `{"client_id":"...","client_secret":"..."}`; optional `text`, `warning_preset_id`, `report_id`, `send_email_notification` | `200` `{"message":"Account suspended","data":{"id":"123","username":"cama_member","acct":"cama_member","suspended":true}}` |
| `DELETE /api/v1/camfed/members/:sub` | `{"client_id":"...","client_secret":"..."}` | `202` `{"account_id":"123","status":"deleting"}` |

```js
const root = "/api/v1/camfed";
const sub = "550e8400-e29b-41d4-a716-446655440000"; // Replace with the test user's Cognito sub.
const member = `${root}/members/${encodeURIComponent(sub)}`;

// Run only the call you intend to make.
// await camfedRequest("POST", `${root}/provision`, { sub, username: "cama_member" });
// await camfedRequest("POST", `${member}/role`);
// Suspend and delete do not use HMAC; send the moderator application's credentials instead.
// const credentials = { client_id: process.env.CAMA_CLIENT_ID, client_secret: process.env.CAMA_CLIENT_SECRET };
// await fetch(`${process.env.MASTODON_BASE_URL}${member}/suspend`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(credentials) });
// await fetch(`${process.env.MASTODON_BASE_URL}${member}`, { method: "DELETE", headers: { "Content-Type": "application/json" }, body: JSON.stringify(credentials) });
```

- **Provision:** `sub` and `username` are required to create an account. `email` and `display_name` are optional. Only send a verified email: the server trusts a nonblank email from this signed endpoint. If the account already exists, the response has `created: false` and leaves it unchanged; `status` is `active` or `suspended`, not a membership badge status.
- **Remove Pending role (`/role`):** targets the account linked by Cognito `sub` and requires HMAC. If the user's Mastodon role is the Pending role, it is removed (the user becomes a regular member with no role). Any other role, such as Moderator, is left unchanged. For accounts created while Pending was a profile field, it also removes a leftover `Status: Pending` field; other profile fields are untouched. `data.role` is the user's remaining role name, or `null`. A repeat call still returns `200` with `This user does not have the Pending role`. Send no `role` parameter; the legacy `member` value is accepted, but `pending` and other values return `422`.
- **Suspend:** works like `POST /api/v1/patchwork/accounts/:id/suspend`, but finds the account by Cognito `sub`. Authenticate with `client_id` and `client_secret` (body or query params) of a Mastodon application owned by a moderator, for example one created in **Preferences > Development** by that moderator. The application owner is the acting moderator: Mastodon's admin suspension records the strike and audit log as that user, and needs **Manage users** or **Manage reports** and a role above the target. Mastodon tokens for the member are revoked. Already suspended accounts return `422 already_suspended`.
- **Delete:** uses the same client credentials. The owner also needs **Delete user data**. It suspends the account, if needed, and queues deletion; `202` does not mean deletion is complete. Neither suspend nor delete modifies the Cognito user.

## Error handling

CAMA JSON errors use `{"error":"invalid_token","error_description":"Cognito ID token is invalid or expired"}`. Branch on HTTP status and `error`, not the description. Do not assume that browser redirects or generic server errors use this JSON shape.

| Status / `error` | What to do |
| --- | --- |
| `401 invalid_token` | Use a current Cognito ID token from the configured pool and client. Refresh the Cognito session or sign in again before retrying. |
| `401 bad_signature` | Lambda: verify the shared secret, clock, and exact raw body bytes; regenerate the signature and timestamp. |
| `403 rejected` | The Mastodon account is suspended or unavailable. Do not retry sign-in automatically. |
| `400` / `401` client credentials | Suspend or delete: `client_id` or `client_secret` is missing (`400`) or invalid (`401`). |
| `403 owner_not_permitted` / `This action is not allowed` | Suspend or delete: the application owner is not an active user, or Mastodon's moderation policy denied the action. Check the owner's permissions and role position relative to the target. Delete also requires Delete user data. |
| `404 not_configured` | Check the target environment. |
| `404 not_found` | Lambda: no Mastodon account is linked to this Cognito subject. |
| `409 username_taken` | Ask the user to choose another username. For mobile, update Cognito's `preferred_username` and obtain a fresh ID token before retrying. |
| `422 username_invalid` | Check `preferred_username` on first sign-in, or the username and subject sent to Lambda provisioning. |
| `422 already_suspended` | Suspend: the account is already suspended; no action was taken. |
| `422 invalid_request` | Omit the `/role` body or send the legacy `{"role":"member"}` body. Validation errors use the same `errors` and `details` response as `remove_badge`. |
| `429 rate_limited` | Back off. Limits per IP: 10 exchanges and 30 username checks per minute. |
| `503 temporarily_unavailable` | Cognito token verification is unavailable. Retry the exchange with backoff. |

## DevOps setup

Run this on staging first. Use the deployed Mastodon release or container that includes the `newsmast-mastodon` gem with CAMA support. Run the task from the **Mastodon application**, with its normal deployment environment and database connection, not from the gem checkout. Staging deployments can also run with `RAILS_ENV=production`; what matters is that the process points to the staging database.

### 1. Create the Mastodon OAuth application

Run once per target database:

```sh
bundle exec rake newsmast_mastodon:camfed:setup
```

For Docker Compose, run the equivalent using your deployed Rails service (here named `web`):

```sh
docker compose run --rm web bundle exec rake newsmast_mastodon:camfed:setup
```

The task creates or updates the **CAMA** Doorkeeper application as a public OAuth client with `read write follow push` scopes. Re-running it reuses the application and reapplies those settings. It also creates the Mastodon role named by `CAMFED_PENDING_ROLE` (default `Pending`) if missing: no permissions, position `1`, and **Display role badge on user profiles** enabled. An existing role with that name is left as is; the task warns if it has permissions. New CAMA accounts cannot be created until this role exists (`404 not_configured`). If you change `CAMFED_PENDING_ROLE`, set it before running the task. Copy the printed `CAMFED_OAUTH_APP_ID=<number>` from this database; do not copy the ID from another environment.

### 2. Configure the Mastodon environment

Set these through the deployment's environment configuration or secret manager. Replace all example values:

```dotenv
COGNITO_REGION=us-east-1
COGNITO_USER_POOL_ID=us-east-1_EXAMPLE
COGNITO_APP_CLIENT_IDS=<target Cognito mobile app client ID>
CAMFED_OAUTH_APP_ID=<numeric ID printed by the task>
CAMFED_PLACEHOLDER_EMAIL_DOMAIN=placeholder.example.org
```

Use the region, pool, and mobile client for the **same** environment. `COGNITO_APP_CLIENT_IDS` accepts a comma-separated list. The placeholder email value is a bare, dedicated CAMFED-controlled subdomain with no real mailboxes. Mastodon needs outbound HTTPS access to the pool's public JWKS endpoint at `https://cognito-idp.<region>.amazonaws.com/<pool-id>/.well-known/jwks.json`.

| Optional setting | When to set it |
| --- | --- |
| `COGNITO_APP_CLIENT_IDS_TESTING` | Staging only, for the separate CLI test client in that pool. **Leave unset in production.** |
| `COMMUNITY_HMAC_SECRET` | Enable signed lifecycle calls. Store the same environment-specific secret on Mastodon and the Lambda. Never give it to the mobile team. Set the Lambda's `MASTODON_BASE_URL` to that environment's Mastodon HTTPS origin if using the example signer. |

Leave `COGNITO_IDENTITY_PROVIDER` at its default (`openid_connect`) for the standard web integration. `CAMFED_PENDING_ROLE` is optional (default `Pending`); set it only if the role has a different name. Keep that role's position below your moderators' roles so they can suspend Pending members. `CAMFED_MEMBER_ROLE` is no longer used and can be removed.

**Optional browser SSO.** Mobile token exchange does not require these settings. For web sign-in, use a separate Cognito web client in the same pool and register the exact Mastodon callback URL on that client. Confirm the callback path from the target deployment's Rails routes.

```dotenv
OIDC_ENABLED=true
OIDC_DISCOVERY=true
OIDC_USE_PKCE=true
OIDC_UID_FIELD=sub
OIDC_SCOPE=openid,email,profile
OIDC_ISSUER=https://cognito-idp.us-east-1.amazonaws.com/us-east-1_EXAMPLE
OIDC_CLIENT_ID=<Cognito web client ID>
OIDC_CLIENT_SECRET=<Cognito web client secret>
OIDC_REDIRECT_URI=<registered HTTPS Mastodon OIDC callback URL>
```

Leave `COGNITO_DOMAIN` and `COGNITO_LOGOUT_URI` unset until the [browser logout routing mismatch](#browser-logout) is fixed. Once fixed and verified, set `COGNITO_DOMAIN` to the Cognito Hosted UI domain and `COGNITO_LOGOUT_URI` to the HTTPS sign-out URL registered on the web client.

### 3. Roll out and verify

Reload the environment by redeploying or restarting Mastodon web and Sidekiq. For Compose env-file changes, recreate the services with `docker compose up -d --force-recreate web sidekiq`; `docker compose restart` alone does not pick up env-file changes.

1. Call the [username availability endpoint](#1-check-username-availability). A `200` confirms the route and its configuration gate are active; `404 not_configured` means the environment is incomplete.
2. Use a dedicated test account to [exchange an ID token](#2-exchange-a-cognito-id-token-for-a-mastodon-token) and [call `verify_credentials`](#3-call-mastodon-apis-and-sign-out) with the returned Mastodon token. The first exchange can create an account in the target database.
3. If using Lambda, verify a signed provisioning request on staging. If enabling suspend or delete, verify it on a disposable staging account only.

### 4. Hand off public client settings

Give the mobile team the Mastodon HTTPS base URL, Cognito region, pool ID, Cognito mobile app client ID, and the **public Mastodon OAuth client ID** for `/oauth/revoke`. The last value is the Doorkeeper application's `uid`, not the numeric ID printed by the setup task. With the deployed environment loaded, retrieve only the public ID:

```sh
bundle exec rails runner 'puts Doorkeeper::Application.find(ENV.fetch("CAMFED_OAUTH_APP_ID")).uid'
```

Keep the Lambda HMAC secret and OIDC web client secret server-side.

## Provisioning behavior

- Identity and idempotency are keyed by Cognito `sub`, never email.
- Usernames are lowercased and must match `[a-z0-9_]{1,30}`; local accounts and reserved names are checked.
- A verified Cognito email is used; otherwise the configured placeholder domain is used. Placeholder email is confirmed internally, notification emails are off, and mail to that domain is suppressed.
- For a new Cognito subject whose verified email is already used on Mastodon, both `/session` and `/provision` use the first available `+n1`, `+n2`, etc. alias of that address, for any domain (for example `userabc+n1@gmail.com`, `member+n1@example.org`). An unused `+tag` address is kept as supplied. Aliases only receive mail if the email provider supports plus addressing. Account identity is still keyed by `sub`; each new account needs a separate Cognito subject and a unique Mastodon username. Mastodon's email blocks still apply.
- New accounts are external and approved. They are assigned the Pending Mastodon role, which grants no permissions. A Cognito email does not auto-link to an existing local account.
- The CAMA Doorkeeper app's signups bypass `ALLOWED_SIGNUP_EMAIL_DOMAIN`; other signup flows remain subject to that restriction.
- Pending-role removal is idempotent. It only removes the Pending role (and any legacy `Status: Pending` field); it never assigns a role or changes other roles.
