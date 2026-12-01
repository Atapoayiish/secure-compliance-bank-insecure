# secure-compliance-bank - Phase 1 INSECURE
Phase 1 is the bank BEFORE fix. Prowler 40 critical.
All Terraform files are terraform fmt style: one argument per line, no single-line blocks.
Phase 2 fixes this SAME architecture in place.
Faults: S3 public, RDS no encryption + public, secrets in tfvars, Admin no MFA, no WAF, no GuardDuty/SecurityHub/Config, pods run as root + hostPath + hostNetwork.
