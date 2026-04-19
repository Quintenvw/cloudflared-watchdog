#!/usr/bin/env bash
# cloudflared-watchdog
#
# Stops cloudflared when the local API is unhealthy, starts it again on recovery.
# Cloudflare detects the connector is gone and fails over to the other machine.
#
# SETUP
# -----
# 1. Install the script:
#      sudo install -m 755 cloudflared-watchdog.sh /usr/local/bin/cloudflared-watchdog
#
# 2. Create a cron job running as root every minute:
#      echo "* * * * * root /usr/local/bin/cloudflared-watchdog" | sudo tee /etc/cron.d/cloudflared-watchdog
#      sudo chmod 644 /etc/cron.d/cloudflared-watchdog
#
# 3. Verify it's running:
#      journalctl -t cloudflared-watchdog -f
#
# CONFIGURATION
# -------------
# Override defaults via env vars in the cron line, e.g.:
#   * * * * * root HEALTH_URL=http://localhost:8080/health/ FAIL_THRESHOLD=5 /usr/local/bin/cloudflared-watchdog
#
#   HEALTH_URL        Health endpoint to poll            (default: http://localhost:8080/health/)
#   SERVICE           systemd service to manage          (default: cloudflared)
#   FAIL_THRESHOLD    Consecutive failures before stop   (default: 3)
#   RECOVER_THRESHOLD Consecutive successes before start (default: 2)
#   TIMEOUT           HTTP request timeout in seconds    (default: 5)
#
# NOTE: Counter files are stored in /tmp and reset on reboot.

HEALTH_URL="${HEALTH_URL:-http://localhost:8080/health/}"
SERVICE="${SERVICE:-cloudflared}"
FAIL_THRESHOLD="${FAIL_THRESHOLD:-3}"
RECOVER_THRESHOLD="${RECOVER_THRESHOLD:-2}"
TIMEOUT="${TIMEOUT:-5}"

FAIL_FILE="/tmp/cloudflared-watchdog-failures"
RECOVER_FILE="/tmp/cloudflared-watchdog-recoveries"

failures=$(cat "$FAIL_FILE" 2>/dev/null || echo 0)
recoveries=$(cat "$RECOVER_FILE" 2>/dev/null || echo 0)

status=$(curl -s -o /dev/null -w "%{http_code}" --max-time "$TIMEOUT" "$HEALTH_URL" 2>/dev/null || echo 0)

if [ "$status" -eq 200 ]; then
    # Healthy
    echo 0 > "$FAIL_FILE"

    if systemctl is-active --quiet "$SERVICE"; then
        # Already running, nothing to do — reset recovery counter
        echo 0 > "$RECOVER_FILE"
        logger -t cloudflared-watchdog "Health OK, $SERVICE is running"
    else
        # Stopped by a previous failure, count recoveries
        recoveries=$((recoveries + 1))
        echo "$recoveries" > "$RECOVER_FILE"
        logger -t cloudflared-watchdog "API recovering (consecutive_successes=$recoveries/$RECOVER_THRESHOLD)"

        if [ "$recoveries" -ge "$RECOVER_THRESHOLD" ]; then
            logger -t cloudflared-watchdog "API recovered, starting $SERVICE"
            systemctl start "$SERVICE"
            echo 0 > "$RECOVER_FILE"
        fi
    fi
else
    # Unhealthy
    echo 0 > "$RECOVER_FILE"
    failures=$((failures + 1))
    echo "$failures" > "$FAIL_FILE"
    logger -t cloudflared-watchdog "Health check failed (status=$status consecutive_failures=$failures/$FAIL_THRESHOLD)"

    if [ "$failures" -ge "$FAIL_THRESHOLD" ] && systemctl is-active --quiet "$SERVICE"; then
        logger -t cloudflared-watchdog "API unhealthy for $failures consecutive checks, stopping $SERVICE"
        systemctl stop "$SERVICE"
    fi
fi