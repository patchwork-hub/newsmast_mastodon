# Mobile signup approval on moderated instances

NM-2159 · Local implementation and rollout notes for NM-2117

Keep immediate approval disabled until the tenant owner approves the client inventory and the residual risk. With the flag off, a new mobile user on an approval-required server confirms their email and then waits for a moderator. Existing sessions and approvals are unchanged. Configure approved tenants before upgrading to avoid interrupting signup.

1. Identify the target tenant and the OAuth client used to obtain the signup token by each supported iOS and Android build. Confirm each local Doorkeeper application row with the tenant operator. Do not use an application name, a public OAuth UID or the ID from a different database. A dynamically registered client should remain pending.
2. On an authorized staging instance, set MOBILE_SIGNUP_TRUSTED_APPLICATION_IDS to the verified comma-separated local row IDs and MOBILE_SIGNUP_AUTO_APPROVAL_ENABLED to true. Keep all processes on the same configuration. Restart web processes after changing the environment.
3. Using synthetic accounts, check that verify_credentials returns 403 before OTP. After a valid single-use OTP, only the trusted registering client with no individual moderation hold should get 200. Check that web registration, unlisted or mismatched clients and moderated users stay pending. Test an expired code and a replay. Confirm the decision log contains only the outcome. Retain redacted build and tenant evidence.
4. For rollback, disable MOBILE_SIGNUP_AUTO_APPROVAL_ENABLED on every web process, restart, and confirm a new moderated registration remains pending after OTP. Review any prior approvals separately. The switch does not revoke them.

OAuth client identifiers and embedded secrets cannot authenticate an official binary. The mobile signup flow reviewed locally uses a configured client for client_credentials and also offers dynamic app registration for other flows. A published binary and its tenant mapping still require verification. Until NM-2110 provides proof validation, setting MOBILE_SIGNUP_REQUIRE_ATTESTATION to true blocks the exception. Test missing, unavailable, invalid and replayed proofs before permitting attestation-based approval.
