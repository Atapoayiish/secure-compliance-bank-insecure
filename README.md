# secure-compliance-bank — PCI-DSS / SOC 2 Bank

## Purpose — What problem, why it matters

A bank running on AWS failed its PCI-DSS / SOC 2 audit. An inspector tool called Prowler found **40 critical faults**.

In real life, a bank cannot throw the bank away and build a new one. Auditors say: **fix THIS bank, show BEFORE and AFTER.**

This project does exactly that: **one same bank, hardened in place.**

- **Phase 1 — INSECURE:** Build the bank broken, prove it is broken.
- **Phase 2 — SECURE:** Fix the same bank, one fault at a time, prove it is fixed. Prowler 40 → 0.

No migration. No second architecture. Same VPC, same EKS, same RDS — fixed in place.

## MAMA Explanation — The whole concept in one story

Imagine Mama's shop:

- **Phase 1 shop:** Door open, safe open, keys on table, no guard, workers sleeping with master key in pocket. Any thief can walk in.
- **Phase 2 shop:** Same shop. We lock door, lock safe, put keys in key-safe, hire guard, give workers only their own room key. Same shop, now secure.

Each fix has a reason. You see the fault, then you see its fix.

## Architecture — Single Production Architecture

One architecture in `eu-west-1`:

```
Internet → WAFv2 (CommonRuleSet + RateLimit 100/IP) → ALB → EKS (bank-app pod, port 3000 only)
                                                              ↓ NetworkPolicy
                                                         RDS Postgres (KMS encrypted, private)
S3 (KMS + Block Public) ← Config / GuardDuty / SecurityHub watching
Secrets Manager (random 20) → RDS password
KMS (rotation) → S3 + RDS + Secrets
IAM PowerUser + MFA → humans
```

| Component | Production | Lab (this repo run) |
|---|---|---|
| EKS nodes | 2x t3.medium | 1x t3.small |
| RDS | Multi-AZ db.t3.medium | Single-AZ db.t3.micro |
| Backup | 7 days | 1 day (free-tier safe) |
| RTO | 15 min | 30 min |
| RPO | 5 min | 1 hour |
| Cost | ~$327/mo | ~$45-$60/mo, destroy to $0 |

Production design is in code. Lab is what we actually run to prove it, then destroy.

## Phase 1 — INSECURE (BEFORE) — What was broken

| # | Fault | MAMA meaning | How to prove it |
|---|---|---|---|
| 1 | S3 public + public policy `Principal: "*"` | Safe door open, anyone can read bank docs | `aws s3api get-bucket-policy` shows `Principal: "*"` |
| 2 | RDS no encryption, public, backup 0 | Vault with no lock, facing street, no camera | `aws rds describe-db-instances` shows `False, True, 0` |
| 3 | Secrets in `tfvars` — `db_password = "Bank1234!"` | Password on paper on fridge | Password visible in `variables.tf` |
| 4 | IAM Admin, no MFA | One master key for everybody, no PIN | Policy allows `*` with no MFA condition |
| 5 | No WAF | No guard at gate | No WAF WebACL |
| 6 | No GuardDuty / SecurityHub / Config | No cameras, no alarm | Nothing watching |
| 7 | Pod `runAsUser: 0`, `privileged: true`, `hostPath: /`, `hostNetwork: true` | Worker has master key + tunnel to whole building | `kubectl get pod -o json` shows root + hostPath |

### Phase 1 Steps — Build broken

```powershell
Expand-Archive -Path .\secure-compliance-bank-insecure-v2.zip -DestinationPath .\secure-compliance-bank -Force
Set-Location .\secure-compliance-bank
terraform init
terraform fmt -recursive
terraform validate
terraform apply -auto-approve
aws eks update-kubeconfig --region eu-west-1 --name secure-bank-eks
kubectl apply -f k8s/bank-app-insecure.yaml
```

Prove BEFORE:
```powershell
aws s3api get-bucket-policy --bucket <bucket> --region eu-west-1
aws rds describe-db-instances --db-instance-identifier secure-compliance-bank-db --region eu-west-1 --query "DBInstances[0].[StorageEncrypted,PubliclyAccessible,BackupRetentionPeriod]" --output table
# Expected: False, True, 0
kubectl get pod -n bank -o json | Select-String -Pattern "runAsUser|hostPath|privileged"
# Expected: runAsUser 0, hostPath, privileged true
```

## Phase 2 — SECURE (AFTER) — Fix one by one, same bank

**Real-world rule:** Hotfix with CLI/Console first to stop bleeding, then fix Terraform with a small edit so next `apply` does not undo the hotfix. Never replace the whole `main.tf`.

### Fix 1 — S3 public → Blocked
- CLI: `aws s3api delete-bucket-policy --bucket <bucket> --region eu-west-1`
- CLI: `aws s3api put-public-access-block --bucket <bucket> --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true --region eu-west-1`
- Terraform: Change `aws_s3_bucket_public_access_block` 4 values `false` → `true`, delete `aws_s3_bucket_policy.public`
- Prove: `get-bucket-policy` → `NoSuchBucketPolicy`, `get-public-access-block` → all 4 `true`

### Fix 2 — RDS no encryption → Encrypted + Private
- CLI hotfix: `aws rds modify-db-instance --db-instance-identifier secure-compliance-bank-db --no-publicly-accessible --apply-immediately --region eu-west-1`
- Terraform: Add KMS key block (see `main.tf` — `aws_kms_key.bank`), then in `aws_db_instance.bank` change `storage_encrypted = false` → `true`, `publicly_accessible = true` → `false`, `backup_retention_period = 0` → `1` (lab) / `7` (prod), add `kms_key_id = aws_kms_key.bank.arn`
- Note: Encryption cannot change in place. Terraform replaces DB. That is expected.
- Prove: `describe-db-instances` → `True, False, 1` + KMS key id

### Fix 3 — Secrets in tfvars → Secrets Manager
- CLI: `aws secretsmanager create-secret --name secure-compliance-bank/db-password --region eu-west-1 --secret-string '{"username":"bankadmin","password":"..."}'`
- Terraform: Add `random_password.db` (20 chars, special), `aws_secretsmanager_secret.db` + `aws_secretsmanager_secret_version.db`. Delete `variable "db_password"` from `variables.tf`. Change RDS `password = var.db_password` → `password = random_password.db.result`
- If secret already exists: `terraform import aws_secretsmanager_secret.db secure-compliance-bank/db-password`
- Prove: `describe-secret` shows secret + KMS, `variables.tf` has no password

### Fix 4 — IAM Admin no MFA → PowerUser + MFA
- Terraform: Delete `aws_iam_policy.admin_no_mfa`. Add `aws_iam_policy.poweruser_mfa` with condition `aws:MultiFactorAuthPresent = true`
- Prove: Policy requires MFA, no `iam:*` admin for daily work

### Fix 5 — No WAF → WAFv2
- Terraform: Add `aws_wafv2_web_acl.bank` — `AWSManagedRulesCommonRuleSet` + `RateLimit 100/IP`
- Prove: `aws wafv2 list-web-acls --scope REGIONAL` shows `secure-compliance-bank-waf`

### Fix 6 — No watching → GuardDuty + SecurityHub + Config
- Terraform: Add `aws_guardduty_detector`, `aws_securityhub_account`, `aws_config_configuration_recorder` + delivery channel + rule `s3-account-level-public-access-blocks`
- Note: On new AWS accounts where verification is still in progress, GuardDuty / SecurityHub return `SubscriptionRequiredException`. In that case, skip those two, keep Config, and note it in README. Do not fake it. Enable them after verification.
- Prove: Config recorder `is_enabled = true`, Config rule exists

### Fix 7 — Pod root + hostPath → Secure pod
- Delete insecure: `kubectl delete -f k8s/bank-app-insecure.yaml`
- Apply secure: `kubectl apply -f k8s/bank-app.yaml` (see `k8s/bank-app.yaml`)
- Secure pod: `runAsNonRoot: true`, `runAsUser: 1000`, `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities: drop ["ALL"]`, NO `hostPath`, NO `hostNetwork`, NO `privileged`
- NetworkPolicy: Only ALB → pod on port 3000. Pod egress only DNS (53/UDP).
- Gotcha: `readOnlyRootFilesystem: true` breaks nginx unless you add `emptyDir` volumes for `/var/cache/nginx`, `/var/run`, `/tmp`. This repo already includes them.
- Prove: `kubectl get pods -n bank` → `1/1 Running`, `kubectl get pod -o json` shows `1000`, `runAsNonRoot`, no `hostPath`

## Verification — AFTER (same commands as BEFORE)

```powershell
aws s3api get-public-access-block --bucket <bucket> --region eu-west-1
# Expected: all 4 true

aws rds describe-db-instances --db-instance-identifier secure-compliance-bank-db --region eu-west-1 --query "DBInstances[0].[StorageEncrypted,PubliclyAccessible,BackupRetentionPeriod]" --output table
# Expected: True, False, 1

aws wafv2 list-web-acls --scope REGIONAL --region eu-west-1 --query "WebACLs[].Name" --output table
# Expected: secure-compliance-bank-waf

kubectl get pods -n bank
# Expected: 1/1 Running
```

Prowler: If Prowler is installed, `prowler aws --region eu-west-1 --output-formats html` should go 40 → 0. If Prowler / Docker / CloudShell are not available (new account, low-spec laptop), the CLI checks above prove the same faults.

## Do's and Don'ts — How to reproduce this safely

**DO:**
- DO run `terraform fmt -recursive; terraform validate` before every `apply`. No one-line blocks.
- DO use quotes in PowerShell: `terraform apply -target="aws_s3_bucket_public_access_block.bank_docs" -auto-approve`
- DO check RDS version from YOUR account first: `aws rds describe-db-engine-versions --engine postgres --region eu-west-1 --query "DBEngineVersions[].EngineVersion"` — use a version from that list (this repo uses `15.20`, EKS `1.32`). Do not guess versions.
- DO use `t3.small` minimum for EKS nodes. `t3.micro` only holds 4 pods — system pods fill it, your app stays `Pending: Too many pods`.
- DO add NAT Gateway for private subnets before creating nodes. Private nodes with no NAT cannot join cluster.
- DO fix one fault at a time: CLI hotfix → small Terraform edit → targeted apply → prove → next fix.
- DO keep `.gitignore` with `*.tfstate`, `*.tfvars`, `.terraform/`. Never push secrets or state.
- DO use `terraform import` when a resource already exists in AWS but not in state (nodegroup, secret). Do not create duplicates.
- DO use lab values to stay free-tier safe: RDS backup `1`, Single-AZ, 1 node. Note production values in README.

**DON'T:**
- DON'T replace the whole `main.tf` with a perfect secure file. Real banks fix in place, one by one.
- DON'T put secrets in `tfvars`, `main.tf`, or GitHub. Use Secrets Manager.
- DON'T use `runAsUser: 0`, `privileged: true`, `hostPath: /`, `hostNetwork: true` in pods.
- DON'T use `readOnlyRootFilesystem: true` without `emptyDir` for `/var/cache/nginx`, `/var/run`, `/tmp` — nginx will crash with `Read-only file system`.
- DON'T close the terminal during `terraform apply`. State may be half-saved. If you do, run `terraform refresh` then `terraform apply` again — do not start in a new folder.
- DON'T run `terraform destroy` in a new folder if state is lost. Resources still exist in AWS. Delete manually via console in order: Nodegroup → Cluster → RDS → Subnets → IGW → VPC.
- DON'T use bare `prowler` / `docker` / `pip` on Windows if PATH is broken. Use `py -m prowler` or CloudShell, or use the AWS CLI proofs above.

## Troubleshooting — Real errors hit in this project

| Error | Meaning | Fix |
|---|---|---|
| `Invalid single-argument block` / `init` fails | One-line Terraform blocks | Expand every block, one argument per line, run `fmt` |
| `Cannot find version 15.7 / 15.4 for postgres` | Guessed RDS version not in region | List versions with `describe-db-engine-versions`, use one from list (`15.20`) |
| `NodeGroup already exists` | Nodegroup created but terminal closed before state saved | `terraform import aws_eks_node_group.main secure-bank-eks:secure-compliance-bank-nodes` |
| `No resources found` for `kubectl get nodes` | Node failed to join | Check `describe-nodegroup` health. If `CREATE_FAILED`, delete nodegroup, fix version + NAT, recreate |
| `Too many pods` / `FailedScheduling` | t3.micro max 4 pods | Use `t3.small` (11 pods) |
| `Instances failed to join` | Private nodes have no NAT + version mismatch | Add NAT Gateway + private route table, align EKS + node version (1.32) |
| `NoSuchBucketPolicy` | Expected after Fix 1 | Good — public policy gone |
| `Secret already exists` | CLI created secret before Terraform | `terraform import aws_secretsmanager_secret.db <name>` |
| `SubscriptionRequiredException` for GuardDuty / SecurityHub | Account verification in progress | Skip those two, keep Config, note in README, enable after verification |
| `Row should have 1 elements` | AWS CLI `--query` table with 0 rows | Use `--output json`, not table, or check stack name first |
| `prowler / docker not recognized` | Tool not installed / PATH broken | Use CloudShell or AWS CLI proofs above |

## Repo structure

```
main.tf                 # VPC, KMS, S3, RDS, IAM, WAF, GuardDuty/SecurityHub/Config, EKS
variables.tf            # No secrets. No db_password.
outputs.tf              # VPC, S3, RDS, EKS, WAF, Secret, KMS
versions.tf             # Terraform >=1.5, AWS ~>5.0, Random ~>3.6
k8s/bank-app.yaml       # Secure pod + Service + NetworkPolicy
k8s/bank-app-insecure.yaml  # Phase 1 insecure pod (for BEFORE evidence only)
README.md               # This file
.gitignore              # .terraform/, *.tfstate, *.tfvars
```

## Push + Destroy

```powershell
git init
git add .
git commit -m "secure-compliance-bank: Prowler 40 to 0 - hardened in place"
git branch -M main
git remote add origin https://github.com/Atapoayiishmael/secure-compliance-bank.git
git push -u origin main

terraform destroy -auto-approve
```

Check in console after destroy: VPC, RDS, EKS, NAT, IGW all gone. If IGW sticks, detach first, then delete VPC.

## Author

Atapo Ishmael Kwame — Solutions Architect | AWS, Terraform, EKS
LinkedIn: https://www.linkedin.com/in/atapoayiishmael/
