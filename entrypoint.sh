#!/bin/bash
set -e
CONFIG_ROOT=/etc/haproxy/mount
LOG_DIR=/var/log/haproxy
LOG_SOCKET_DIR=/var/lib/haproxy/dev

mkdir -p ${LOG_DIR} ${LOG_SOCKET_DIR}
chown -R haproxy:haproxy ${LOG_DIR} ${LOG_SOCKET_DIR}

# --- Initialization Logic ---

# haproxy.cfg loads this map (HTTP -> HTTPS redirect domains) and HAProxy refuses to start
# without the file. Create it empty if missing (also when /etc/haproxy/maps is mounted).
mkdir -p /etc/haproxy/maps
touch /etc/haproxy/maps/https-redirect.map

# --- Process Management Functions ---

start_acme() {
  if [[ ! -z "${REDIS_MASTER_NAME}" ]]; then
    echo "[*] Starting acme-handler"
    acme-handler -D &
  fi
}

start_dataplane() {
  RUN_API="dataplaneapi -f ${CONFIG_ROOT}/dataplaneapi.yml"
  echo "[*] ${RUN_API}"
  ${RUN_API} &
}

# --- Main Monitor Loop ---

# Start syslog-ng
syslog-ng --no-caps

# Initial Start
start_acme
start_dataplane

# HAProxy runs in the foreground as the "Master" process
RUN_HAP="exec haproxy -W -db -f ${CONFIG_ROOT}/haproxy.cfg -p /run/haproxy.pid"
echo "[*] ${RUN_HAP}"
${RUN_HAP} &
HAP_PID=$!

# Monitor Loop: Runs as long as HAProxy is alive
while kill -0 $HAP_PID 2>/dev/null; do

  # Check acme-handler (if enabled)
  if [[ ! -z "${REDIS_MASTER_NAME}" ]] && ! pgrep -f "acme-handler" > /dev/null; then
    echo "[!] acme-handler died! Restarting..."
    start_acme
  fi

  # Check dataplaneapi
  if ! pgrep -f "dataplaneapi" > /dev/null; then
    echo "[!] dataplaneapi died! Restarting..."
    start_dataplane
  fi

  # Keeps last 7 days of logs.
  find /var/log/haproxy/ -name "haproxy-*.log" -mmin +10080 -delete

  sleep 5
done

echo "[*] HAProxy has exited. Stopping container."
exit $?
