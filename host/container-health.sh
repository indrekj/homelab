#!/bin/sh
# Posts the containers that need attention to Home Assistant, which pushes the
# list to a phone once it has stayed the same for 10 minutes. A TrueNAS cron
# job runs this every 5 minutes. It posts on every run, even an empty list, so
# Home Assistant catches up after its own restart. See the README's
# "Container health alerts" section.
set -eu

env_file="$(dirname "$0")/../.env"
webhook_id=$(sed -n 's/^HA_HEALTH_WEBHOOK_ID=//p' "$env_file")
if [ -z "$webhook_id" ]; then
  echo "HA_HEALTH_WEBHOOK_ID is missing from $env_file" >&2
  exit 1
fi

# `created` is a container that never started, such as qBittorrent when
# gluetun is unhealthy during `docker compose up`.
#
# Home Assistant publishes no port, so the request starts inside its container.
# 127.0.0.1 counts as local there, so the webhook can refuse other networks.
{
  docker ps -a --filter health=unhealthy --format '{{.Names}}: unhealthy'
  for state in restarting exited dead created; do
    docker ps -a --filter status="$state" --format "{{.Names}}: $state"
  done
} | jq -Rn '{problems: [inputs]}' |
  docker exec -i home-assistant curl -fsS -m 10 -o /dev/null \
    -H 'Content-Type: application/json' --data-binary @- \
    "http://127.0.0.1:8123/api/webhook/$webhook_id"
