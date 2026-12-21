#!/bin/sh
# Ensure Docker daemon is ready and start Neko Master via docker compose.
# Prefers mounted /mnt/mmcblk1p3/neko-master when available, otherwise /opt/neko-master.

set -eu

TEMPLATE="/etc/neko-master/docker-compose.yml"
IMAGE="foru17/neko-master:latest"

command -v docker >/dev/null 2>&1 || exit 0
[ -f "$TEMPLATE" ] || exit 0

# Prefer external storage partition when mounted to preserve existing DB and save overlay space.
if grep -q '[[:space:]]/mnt/mmcblk1p3[[:space:]]' /proc/mounts 2>/dev/null; then
	WORK_DIR="/mnt/mmcblk1p3/neko-master"
else
	WORK_DIR="/opt/neko-master"
fi

mkdir -p "$WORK_DIR/data"
if [ ! -f "$WORK_DIR/docker-compose.yml" ]; then
	cp "$TEMPLATE" "$WORK_DIR/docker-compose.yml"
fi

# Wait for dockerd to accept requests (up to 60s).
ready=0
i=0
while [ "$i" -lt 30 ]; do
	if docker info >/dev/null 2>&1; then
		ready=1
		break
	fi
	i=$((i + 1))
	sleep 2
done
[ "$ready" -eq 1 ] || {
	logger -t neko-master "dockerd not ready after 60s; skipping startup"
	exit 1
}

compose_cmd() {
	if docker compose version >/dev/null 2>&1; then
		docker compose -f "$WORK_DIR/docker-compose.yml" "$@"
	elif command -v docker-compose >/dev/null 2>&1; then
		docker-compose -f "$WORK_DIR/docker-compose.yml" "$@"
	else
		logger -t neko-master "docker compose not found"
		return 1
	fi
}

# If image is already cached locally, bring up immediately without network retries.
if docker image inspect "$IMAGE" >/dev/null 2>&1; then
	compose_cmd up -d
	exit 0
fi

# First boot: wait for WAN/proxy connectivity and pull image with bounded retries.
attempt=1
while [ "$attempt" -le 12 ]; do
	logger -t neko-master "Pulling $IMAGE (attempt ${attempt}/12)..."
	if compose_cmd up -d; then
		logger -t neko-master "Started neko-master on :3000 (dir=$WORK_DIR)"
		exit 0
	fi
	attempt=$((attempt + 1))
	sleep 15
done

logger -t neko-master "Failed to pull/start $IMAGE after 12 attempts; run '/etc/init.d/neko-master start' once online"
exit 1
