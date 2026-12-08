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
| `POST /api/v1/camfed/members/:sub/suspend` | Lambda only | HMAC headers | `200` |
| `DELETE /api/v1/camfed/members/:sub` | Lambda only | HMAC headers | `202` |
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

Treat `account.id` as a string and `created_at` as Unix seconds. `account_created` is `false` if the account was already linked. `account.role` is `pending` while the profile badge is present; otherwise it is the lowercased configured Mastodon member role if assigned, or `null`. The Pending badge is editable profile metadata, not a permission check or a sign-in block.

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
| `POST /api/v1/camfed/members/:sub/role` | `{"role":"pending"}` or `{"role":"member"}` | `200` `{"account_id":"123","role":"member"}` |
| `POST /api/v1/camfed/members/:sub/suspend` | None | `200` `{"account_id":"123","status":"suspended","tokens_revoked":2}` |
| `DELETE /api/v1/camfed/members/:sub` | None | `202` `{"account_id":"123","status":"deleting"}` |

```js
const root = "/api/v1/camfed";
const sub = "550e8400-e29b-41d4-a716-446655440000"; // Replace with the test user's Cognito sub.
const member = `${root}/members/${encodeURIComponent(sub)}`;

// Run only the call you intend to make.
// await camfedRequest("POST", `${root}/provision`, { sub, username: "cama_member" });
// await camfedRequest("POST", `${member}/role`, { role: "member" });
// await camfedRequest("POST", `${member}/suspend`);
// await camfedRequest("DELETE", member);
```

- **Provision:** `sub` and `username` are required to create an account. `email` and `display_name` are optional. Only send a verified email: the server trusts a nonblank email from this signed endpoint. If the account already exists, the response has `created: false` and leaves it unchanged; `status` is `active` or `suspended`, not a membership badge status.
- **Role:** `pending` adds `Status: Pending` without changing permissions. `member` removes the badge and assigns `CAMFED_MEMBER_ROLE` only if configured. It returns `member` if no configured role is assigned after approval; otherwise it returns the lowercase role name. Other profile fields are preserved; adding a badge to a full profile returns `422`.
- **Suspend:** suspends the Mastodon account and revokes its Mastodon tokens. `tokens_revoked` reports how many were unrevoked at the start of the request.
- **Delete:** suspends the Mastodon account and queues deletion; `202` does not mean deletion is complete. Neither suspend nor delete modifies the Cognito user.

## Error handling

CAMA JSON errors use `{"error":"invalid_token","error_description":"Cognito ID token is invalid or expired"}`. Branch on HTTP status and `error`, not the description. Do not assume that browser redirects or generic server errors use this JSON shape.

| Status / `error` | What to do |
| --- | --- |
| `401 invalid_token` | Use a current Cognito ID token from the configured pool and client. Refresh the Cognito session or sign in again before retrying. |
| `401 bad_signature` | Lambda: verify the shared secret, clock, and exact raw body bytes; regenerate the signature and timestamp. |
| `403 rejected` | The Mastodon account is suspended or unavailable. Do not retry sign-in automatically. |
| `404 not_configured` | Check the target environment and ask the backend team to verify configuration. |
| `404 not_found` | Lambda: no Mastodon account is linked to this Cognito subject. |
| `409 username_taken` | Ask the user to choose another username. For mobile, update Cognito's `preferred_username` and obtain a fresh ID token before retrying. |
| `422 username_invalid` | Check `preferred_username` on first sign-in. On Lambda calls, check the provision username and subject or the `/role` value (`pending` or `member`). |
| `422 invalid_request` | Check the `/role` body and `error_description`; the requested badge change may exceed Mastodon's profile-field limit. |
| `429 rate_limited` | Back off. Limits per IP: 10 exchanges and 30 username checks per minute. |
| `503 temporarily_unavailable` | Cognito token verification is unavailable. Retry the exchange with backoff. |

## Server setup

Configure these on staging first:

```text
COGNITO_REGION=<pool region>
COGNITO_USER_POOL_ID=<pool id>
COGNITO_APP_CLIENT_IDS=<CAMA mobile app client id>
COGNITO_APP_CLIENT_IDS_TESTING=<staging-only CLI test client id>
COMMUNITY_HMAC_SECRET=<shared Lambda signing secret>
CAMFED_PLACEHOLDER_EMAIL_DOMAIN=<CAMFED-controlled mail-dropping domain>
```

`COGNITO_APP_CLIENT_IDS_TESTING` is an additional allowlisted audience only for backend testing. Remove it from production settings. Configure production with CAMFED's own pool and mobile client ID; all pool/client values are environment settings and are not compiled into the gem.

Create the OAuth app once per host:

```sh
bundle exec rake newsmast_mastodon:camfed:setup
```

Set the printed numeric `CAMFED_OAUTH_APP_ID` on the server. Give the mobile team the CAMA Doorkeeper application's public client ID (`uid`) for revocation. `CAMFED_PENDING_ROLE` is no longer used. Set `CAMFED_MEMBER_ROLE` only if approval should assign an existing Mastodon role.

Web login uses Mastodon's native OpenID Connect provider. Configure `OIDC_ENABLED=true`, `OIDC_DISCOVERY=true`, `OIDC_ISSUER` to the pool issuer, `OIDC_UID_FIELD=sub`, `OIDC_SCOPE=openid,email,profile`, `OIDC_USE_PKCE=true`, and the separate web client's `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, and `OIDC_REDIRECT_URI`. Browser logout also requires `COGNITO_DOMAIN` and a `COGNITO_LOGOUT_URI` registered for that client.

## Provisioning behavior

- Identity and idempotency are keyed by Cognito `sub`, never email.
- Usernames are lowercased and must match `[a-z0-9_]{1,30}`; local accounts and reserved names are checked.
- A verified Cognito email is used; otherwise the configured placeholder domain is used. Placeholder email is confirmed internally, notification emails are off, and mail to that domain is suppressed.
- New accounts are external and approved. They get the profile field `Status: Pending` without a Mastodon role or permission change. A Cognito email does not auto-link to an existing local account.
- The CAMA Doorkeeper app's signups bypass `ALLOWED_SIGNUP_EMAIL_DOMAIN`; other signup flows remain subject to that restriction.
- Badge updates preserve other profile fields and are idempotent. Adding a badge to a full profile returns 422 rather than replacing a field. Approval leaves existing roles untouched when `CAMFED_MEMBER_ROLE` is unset or blank.
- The session and `/role` responses still report `role: "pending"` when the badge is present. Otherwise they only report a Mastodon role if it matches `CAMFED_MEMBER_ROLE`. The field is editable profile metadata, not an authorization check. Existing role assignments are not migrated automatically.
