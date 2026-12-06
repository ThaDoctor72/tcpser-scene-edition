#!/bin/bash
#
# TCPSER Secure Script Example: Simple Connection Logger
#
# Minimal script that just logs connections to a file.
# Good for basic monitoring without external dependencies.

# Configuration. Not in /tmp: a world-writable directory lets another local
# user plant a symlink under a predictable name.
LOG_DIR="${TCPSER_LOG_DIR:-/var/log/tcpser}"
mkdir -p "${LOG_DIR}" 2>/dev/null || LOG_DIR="$(cd "$(dirname "$0")" && pwd)"
LOG_FILE="${LOG_DIR}/tcpser-connections.log"

# Get connection info
CLIENT_IP="${TCPSER_PEER_IP:-unknown}"
DATE_TIME=$(date '+%Y-%m-%d %H:%M:%S')

# Create simple log entry
echo "${DATE_TIME} - Connection from ${CLIENT_IP}" >> "${LOG_FILE}"

# Optional: limit log file size (keep last 1000 lines)
TMP_FILE="$(mktemp "${LOG_FILE}.XXXXXX")" || exit 0
tail -n 1000 "${LOG_FILE}" > "${TMP_FILE}" 2>/dev/null && mv "${TMP_FILE}" "${LOG_FILE}" || rm -f "${TMP_FILE}"

exit 0