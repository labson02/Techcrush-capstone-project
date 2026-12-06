# Phase 0 Design Worksheet: FormFlow on AWS

**The contradiction:** ship changes constantly right up to the investor demo, yet never lose track of what is running, and be able to get back to a working version fast, with no second (staging) environment to test in.
**Resolution:** every deploy is an immutable, uniquely tagged image (git commit SHA), the version is visible from the outside, every deploy is gated by a real health check that auto-rolls back, and rollback is just "deploy the previous tag" using the same pipeline.

## 2.1 Tier boundaries

```
Internet --:80--> [ frontend: nginx ] --/api--> [ backend: Node API ] ---> [ db: PostgreSQL ]
                   app_net                       app_net + data_net         data_net (internal)
                                   EC2 instance (Ubuntu 24.04, Docker Compose)
```

| Tier | Contains | Why its own container |
|---|---|---|
| Frontend | nginx serving the static UI; reverse-proxies `/api/` to the backend | The only tier exposed to the internet (port 80). Lets the UI and API be released and rolled back independently. nginx also means the browser only ever talks to port 80, as the brief requires. |
| Backend | Node/Express API, business logic, `/api/health`, `/api/version` | Has no published port, so it is unreachable from outside. Holds the logic and the DB credentials. Can be rebuilt without touching data. |
| Database | PostgreSQL 16 with a named volume (`db_data`) | Data must outlive container replacement. The database network is `internal`, so it has no route to the internet and is reachable only by the backend. |

Combining tiers would mean every UI tweak redeploys the database container and widens the attack surface. Separation also gives three independent failure domains to investigate.

## 2.2 Versioning and tagging strategy

**Tagging:** every image is tagged with the 7-character git commit SHA, for example `yourname/formflow-backend:a1b2c3d`. Both images from one commit carry the same tag. **`latest` is never pushed and never deployed** (the deploy script refuses it).

**Why SHA:** it is unique, automatic, and maps directly to the exact code in git, so no human decides version numbers during a rushed release.

**How we know what is live at any moment** (any of these answers it):
1. `curl http://<public-ip>/api/health` and `/api/version` return the backend's baked-in SHA, and `/version.json` returns the frontend's. The UI footer shows both.
2. On the VM: `/opt/formflow/remote-deploy.sh status` prints the configured tag, running images, live endpoint versions and the last deployments.
3. `/opt/formflow/deployments.log` is an append-only record of every deploy, rollback and failure with UTC timestamps.
4. The GitHub Actions run summary records the deployed tag.

**Handling "no staging environment":** the safety net is the health gate. After `docker compose up -d`, the VM waits until the full path (nginx to backend to database) answers and both tiers report the new SHA. If not, it automatically restores the previous tag. The previous images stay cached on the VM (only images older than 7 days are pruned), so rollback needs no download.

**Rollback procedure, step by step:**
1. Find the last known-good tag: `remote-deploy.sh status` (log), the GitHub Actions history, or Docker Hub tags.
2. GitHub > Actions > build-and-deploy > **Run workflow**, put the good SHA in `rollback_tag`. (Fallback if Actions is down: SSH in and run `/opt/formflow/remote-deploy.sh <good-sha>`.)
3. The pipeline skips the build, pulls the old tag, restarts, and applies the same health gate.
4. Verify: `curl http://<ip>/api/health` shows the good SHA, and the log shows `OK now-running=<good-sha>`.
5. Fix forward in git; the next push deploys normally.

## 2.3 Secrets handling plan

| Secret | Where it lives | Notes |
|---|---|---|
| Database password | `/opt/formflow/.env` on the VM only (mode 600), randomly generated at first boot by EC2 user-data | Never in the repo, Dockerfiles, images or GitHub. Compose reads it as `${POSTGRES_PASSWORD}`. The repo has only `.env.example` with a fake local value. |
| Docker Hub access token | GitHub Actions secret `DOCKERHUB_TOKEN` | Scoped token, not the account password. Repos are public so the VM needs no registry credentials. |
| Docker Hub username | GitHub secret `DOCKERHUB_USERNAME` and VM `.env` | Not sensitive, stored for convenience. |
| SSH private key for the VM | GitHub secret `EC2_SSH_KEY`; local `formflow-key.pem` (git-ignored) | Used only by the pipeline to deploy. |
| VM address and SSH user | GitHub secrets `EC2_HOST`, `EC2_USER` | Not highly sensitive, but kept out of the repo. |

**Statement:** no secret is hardcoded in any Dockerfile or committed to the repository. Images contain only the version stamp. `.env` and `*.pem` are in `.gitignore`.

## AWS design choices
- **EC2 t3.micro (or another free-tier-eligible x86 type), Ubuntu 24.04 LTS, 20 GB gp3:** cheapest option that satisfies "Linux VM + Docker Compose". IMDSv2 required. The image is found by looking up Canonical's current Ubuntu 24.04 entry, with the EC2 image catalogue as a fallback. ARM (t4g) types are avoided because the images are built for x86.
- **Security group:** inbound 80 from anywhere (the product) and 22 (SSH, key-only) for the pipeline. GitHub-hosted runners have no fixed IP range, so port 22 cannot be locked to one address. The trade-off is accepted for a time-boxed project, and `SSH_CIDR` lets you narrow it for manual-only deploys.
- **Elastic IP:** the public IP survives stop/start, so the `EC2_HOST` secret never goes stale.
- **Failure-safe provisioning:** `provision-aws.sh` does its lookups first, and if any later step fails it deletes everything it created, so a failed run never leaves a stray security group, key pair, instance or Elastic IP behind and can simply be re-run.
- **Account constraints:** the lab account sits in an AWS Organization whose policy can block regions or EC2 actions, so the region is chosen by testing which one allows EC2 (`REGION=<region> ./deploy/provision-aws.sh`). Free-plan accounts are limited to free-tier-eligible instance types.
- **Operator environment:** commands run from the VS Code terminal in WSL (recommended) or Git Bash. The scripts disable Git Bash's path rewriting so the same scripts work in both.
- **Database on the VM (not RDS):** the brief asks for three containers on one VM and the founder wants low cost. A real production system would use RDS with backups.

## Divergences from the plan during the build
Each line says what changed from the first plan and why that is normal and fine.

1. **Ubuntu 22.04 became Ubuntu 24.04 LTS.** The first plan assumed 22.04, but the image lookup for it failed during provisioning (Git Bash was also rewriting the lookup path, see the incident report appendix). 24.04 is Canonical's currently documented image, and Docker, Compose and all three containers behave identically on it, so no design decision changed.
2. **The first-boot script is passed to AWS as a string, not a temporary file.** On Windows/Git Bash the AWS CLI could not see the script's `/tmp` file. Same first-boot behaviour (install Docker, create `.env` with a random DB password), more portable delivery.
3. **Git Bash path conversion is switched off in the scripts** (`MSYS_NO_PATHCONV=1`) so arguments such as `/dev/sda1` reach AWS unchanged. It has no effect on Linux or WSL.
4. **Automatic cleanup on a failed provision was added.** A failed run had left a security group and key pair behind. Cleanup makes provisioning repeatable and does not change the architecture.
5. **Region and instance type:** [fill in the region your lab account allowed and the instance type you used]. They were chosen by testing what the account's organisation policy and free plan permit, not by preference.
