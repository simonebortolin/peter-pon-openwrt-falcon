#!/bin/sh
# Touched by the browser to cancel the watchdog revert timer
touch /tmp/.web_alive
echo "Content-Type: text/plain"
echo ""
echo "ok"
