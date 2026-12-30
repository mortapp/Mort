This is MORT SECURITY & TEEN SAFETY ENGINEER. This register lists blockers that remain after the engineering fixes on this branch.

# Security blocker register

| Blocker | Owner | Why engineering cannot close it here |
|---|---|---|
| Apply pending production SQL to `jxbnrkasktbhtiujkhay` | Owner / backend operations | Remote migration apply is forbidden in this task |
| Live production catalog, grants, and Auth dashboard | Owner | No production database password or dashboard access was used |
| Hosted Auth email confirmation and leaked-password protection | Owner | Dashboard setting, not a repository toggle |
| mort-web `guardian_setup_status` UPDATE grant | mort-web change plus owner review | The grant lives in the other repository |
| QA Supabase credentials for signed-in web and device tests | Owner | Preview dashboards refuse the production project |
| Stripe live mode and hosted sandbox E2E | Owner, Stripe, counsel | Payments stay disabled; skipped hosted jobs are not passes |
| Designated child-safety contact, adult reviewer attestation, NCMEC path | Operations and legal | Not a code patch |
| Google Play RTDN Pub/Sub identity | Payments operations | Needs the production Pub/Sub audience and service identity |
| Independent penetration test | Owner | Not performed |
| Dual schema unification | Product / platform decision | Generic and production catalogs still differ |
| iOS device and signed store builds | Owner | Linux environment; no store submission |

Engineering readiness is not launch readiness. These blockers stay outside any completion percentage.
