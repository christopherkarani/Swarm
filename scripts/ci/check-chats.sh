#!/usr/bin/env bash
# 100 chats with real processes, real Postgres on localhost:5432 (user, password and database `swarm`) and real HTTP
# to a stand-in for Claude that is slow and sometimes fails. Every process is killed with kill -9 at random moments.
# No message may be lost or answered twice, and every refund has to reach the owner.
set -euo pipefail
cd "$(dirname "$0")/../../Examples/Shop"
swift build --product server
exec python3 ../../scripts/ci/check-chats.py "$(swift build --show-bin-path)/server" "$@"
