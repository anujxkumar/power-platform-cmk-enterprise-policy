# Operations and risks

## Key expiry and alerts
- Prefer no expiry plus a scheduled rotation, **or** an expiry with an alert months ahead. An expired or disabled key disables every environment that uses it.
- Alert on Key Vault events: key near expiry, key disabled, role assignment removed.

## Rotation / changing the key
New key (or new version) → new enterprise policy → move the environment: remove from old policy, add to new policy. Keep the old key and permissions for 30 days.

## Separation of duties
| Role | Does | Doesn't |
|---|---|---|
| Key Vault admin | Vault, key, policy, IAM on the vault | Add environments in PPAC |
| Power Platform admin | Reader on the policy; adds/removes environments | Change the key or vault IAM |
Reason: someone with both can lock every environment by revoking key access.

## Locking (intentional)
Revoking the policy's access to the key disables the environments: this is the "kill switch". Document who can approve it.

## Monitoring checklist (monthly)
- [ ] `Test-CmkKeyVault.ps1` passes for every policy.
- [ ] Key expiry > 90 days away (or no expiry with a rotation plan).
- [ ] Environments per policy match the register.
- [ ] No unexpected role assignments on the vault.
