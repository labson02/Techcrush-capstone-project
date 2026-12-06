#!/usr/bin/env bash
# remote-deploy.sh - runs ON THE VM (copied to /opt/formflow by the pipeline).
#   ./remote-deploy.sh <tag>    deploy (or roll back to) an image tag, health-gated
#   ./remote-deploy.sh status   what exact version is running right now?
# Rolling back is simply deploying an older tag: same command, same checks.
set -euo pipefail
cd /opt/formflow

LOG=/opt/formflow/deployments.log
CMD="${1:-status}"

current_tag() { grep -E '^IMAGE_TAG=' .env | cut -d= -f2; }
set_tag()     { sed -i "s|^IMAGE_TAG=.*|IMAGE_TAG=$1|" .env; }
log()         { echo "$(date -u +%FT%TZ) | $*" | tee -a "$LOG"; }

# Healthy = whole path works (nginx -> backend -> database) AND both tiers report the wanted version.
healthy() {
  local want="$1" i
  for i in $(seq 1 30); do
    if curl -fsS --max-time 4 http://localhost/api/health 2>/dev/null | grep -q "\"version\":\"$want\"" &&
       curl -fsS --max-time 4 http://localhost/version.json 2>/dev/null | grep -q "\"version\":\"$want\""; then
      return 0
    fi
    sleep 3
  done
  return 1
}

if [[ "$CMD" == "status" ]]; then
  echo "== Configured tag (.env):  $(current_tag)"
  echo "== Running containers:"
  docker compose ps --format 'table {{.Service}}\t{{.Image}}\t{{.Status}}'
  echo "== Live endpoints:"
  echo -n "  backend:  "; curl -fsS --max-time 4 http://localhost/api/version || echo "UNREACHABLE"
  echo -n "  frontend: "; curl -fsS --max-time 4 http://localhost/version.json || echo "UNREACHABLE"
  echo "== Last deployments:"
  tail -n 8 "$LOG" 2>/dev/null || echo "  (none yet)"
  exit 0
fi

TAG="$CMD"
[[ "$TAG" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || { echo "Invalid tag: $TAG"; exit 2; }
[[ "$TAG" != "latest" ]] || { echo "Refusing to deploy 'latest' - use a specific version tag"; exit 2; }

PREV="$(current_tag)"
log "START  from=$PREV to=$TAG"
set_tag "$TAG"

if ! docker compose pull; then
  set_tag "$PREV"
  log "FAILED to=$TAG reason=image-pull-failed (tag missing on Docker Hub?) still-running=$PREV"
  exit 1
fi

UP_OK=1
docker compose up -d --remove-orphans || UP_OK=0   # fails if a container is unhealthy at startup

if [[ $UP_OK -eq 1 ]] && healthy "$TAG"; then
  log "OK     now-running=$TAG previous=$PREV"
  # Remove unused images older than 7 days; the previous version stays on disk for an instant rollback.
  docker image prune -af --filter "until=168h" >/dev/null 2>&1 || true
  exit 0
fi

if [[ $UP_OK -eq 1 ]]; then REASON="health-check-failed"; else REASON="container-unhealthy-at-startup"; fi
log "FAILED to=$TAG reason=$REASON"
docker compose ps || true
docker compose logs --tail 40 backend || true
if [[ "$PREV" != "none" && "$PREV" != "$TAG" ]]; then
  log "AUTO-ROLLBACK to=$PREV"
  set_tag "$PREV"
  docker compose up -d --remove-orphans || true
  if healthy "$PREV"; then log "OK     auto-rollback complete now-running=$PREV"; else log "CRITICAL rollback to $PREV is also unhealthy"; fi
else
  log "NO-ROLLBACK no earlier good version to return to (first deploy or same tag)"
fi
exit 1
