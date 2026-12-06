# FormFlow: Dockerized 3-Tier App with Full CI/CD on AWS

Frontend (nginx) + backend (Node/Express) + database (PostgreSQL), each in its own container, deployed to an EC2 VM by a GitHub Actions pipeline. Every image is tagged with the git commit SHA. Deploys are health-gated and auto-roll back; any version can be redeployed with one click.

```
formflow/
├── backend/            # Node API + Dockerfile
├── frontend/           # nginx + static UI + Dockerfile
├── docker-compose.yml  # production stack (images from Docker Hub)
├── docker-compose.dev.yml  # local build override
├── .github/workflows/deploy.yml   # CI/CD pipeline (build, push, deploy, verify, rollback)
├── deploy/
│   ├── provision-aws.sh    # create the EC2 VM, security group, key pair, Elastic IP
│   ├── remote-deploy.sh    # runs on the VM: deploy/rollback a tag, health gate, status
│   └── teardown-aws.sh
└── docs/               # PHASE0_WORKSHEET.md, INCIDENT_REPORT.md, screenshots/
```

## 1. Test locally first (clean-clone check)
```bash
cp .env.example .env            # edit DOCKERHUB_USERNAME if you like
docker compose -f docker-compose.yml -f docker-compose.dev.yml up --build
# open http://localhost, add a form, check http://localhost/api/health
cd backend && npm install       # once: commit the generated package-lock.json
```

## 2. Docker Hub
Create an account, two **public** repositories (`formflow-backend`, `formflow-frontend`), and an access token (Account Settings > Security > New Access Token, Read & Write).

## 3. Provision the AWS VM
```bash
aws sts get-caller-identity          # must work first
export DOCKERHUB_USERNAME=yourname
chmod +x deploy/*.sh
./deploy/provision-aws.sh            # ~2 minutes, prints the public IP and the secrets to add
```
Wait for first boot (installs Docker), using the command the script prints. Screenshot the EC2 console and the security group (only ports 80 and 22).

## 4. GitHub secrets and first deploy
Add the five repository secrets the script printed (`DOCKERHUB_USERNAME`, `DOCKERHUB_TOKEN`, `EC2_HOST`, `EC2_USER`, `EC2_SSH_KEY`). Push to `main`:
```bash
git add . && git commit -m "first deploy" && git push origin main
```
Watch Actions: build, push (SHA tag), deploy, "Verify from outside AWS". Then open `http://<EC2_HOST>` (no port number). Screenshot the green run, the browser, `/api/version` and the Docker Hub tags.

## 5. Rollback demo (mandatory: perform once and screenshot)
1. Note the live version (call it **A**): `curl http://<ip>/api/version`.
2. Change something visible (for example the page title in `frontend/index.html`), commit and push. Pipeline deploys version **B**. Screenshot `/api/version` showing B.
3. Roll back: GitHub > Actions > build-and-deploy > **Run workflow**, `rollback_tag` = **A**'s SHA.
4. Screenshot: the workflow run, `curl http://<ip>/api/version` showing A again, and on the VM:
   ```bash
   ssh -i formflow-key.pem ubuntu@<ip> "/opt/formflow/remote-deploy.sh status"
   ```
   which shows the `deployments.log` lines for the rollback.

## 6. Incident report (mandatory)
Inject a failure, diagnose it, and complete `docs/INCIDENT_REPORT.md` (five parts). Realistic options:
- **Database authentication failure:** SSH in, change `POSTGRES_PASSWORD` in `/opt/formflow/.env`, run `docker compose up -d`. The existing volume keeps the old password, so the backend can't log in and `/api/health` returns 503. Investigate with `docker compose ps`, `docker compose logs backend`, `/api/health`.
- **Bad release:** push a commit that breaks `server.js` startup. The pipeline's health gate fails and auto-rollback restores the previous version. Investigate from the Actions log and `deployments.log`.
- **Missing tag:** run the workflow with a `rollback_tag` that doesn't exist. Pull fails and the running version is untouched.

## Security notes
- Only port 80 is published by Docker; the backend and database have no published ports, and the DB network is `internal`.
- Port 22 is open to the internet because GitHub-hosted runners have no fixed IP; access is key-only. Use `SSH_CIDR=<your-ip>/32` if you deploy manually instead.
- Postgres reads `POSTGRES_PASSWORD` only on first start of an empty volume; the deploy scripts never regenerate `.env`.

## Cost and cleanup
t3.micro, 20 GB gp3 and an Elastic IP cost a few dollars a month (public IPv4 addresses are charged hourly). Run `./deploy/teardown-aws.sh` when finished.

## Deliverables checklist (from the brief)
- [ ] Dockerfiles, `docker-compose.yml`, GitHub Actions workflow
- [ ] Completed `docs/PHASE0_WORKSHEET.md` (tier boundaries, tagging strategy, secrets plan)
- [ ] Screenshots/logs of a successful deploy and of a completed rollback
- [ ] `docs/INCIDENT_REPORT.md`
- [ ] App reachable at `http://<public-ip>` (port 80 only)
- [ ] Clean-clone test: clone the repo to a fresh folder and run step 1
