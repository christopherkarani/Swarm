#!/usr/bin/env bash
# The bot that `swarm-cli new --bot telegram` (or whatsapp) writes, with real processes, real Postgres on localhost:5432
# (user, password and database `swarm`) and real HTTP to stand-ins for the service and Claude. The bot is killed with
# kill -9 at random moments, updates arrive twice, and both services fail at times. Every message gets its answer.
# Use: check-bot.sh [--whatsapp] [people] [seed]
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
service=telegram option=
if [ "${1:-}" = --whatsapp ]; then service=whatsapp option=--whatsapp; shift; fi
bot=$root/.build/check-$service/Shop
swift build --product swarm-cli
mkdir -p "$(dirname "$bot")"
# The dependencies that were built last time stay.
if [ -d "$bot" ]; then mv "$bot/.build" "$bot/../kept" 2>/dev/null || true; rm -rf "$bot"; fi
(cd "$(dirname "$bot")" && "$root/.build/debug/swarm-cli" new Shop --bot $service --swarm "$root")
if [ -d "$bot/../kept" ]; then mv "$bot/../kept" "$bot/.build"; fi
cd "$bot"
# The starter says that nothing was paid. Here the log is the payment service.
sed -i.old 's/throw Failure(problem: "No payment service.*/return Nothing()/' Sources/Shop/World.swift
# People here ask about other orders than the one in the starter.
sed -i.older '/guard refund.order == /d' Sources/Shop/World.swift
if cmp -s Sources/Shop/World.swift Sources/Shop/World.swift.old; then echo 'The starter has changed: nothing stands for the payment service'; exit 1; fi
rm Sources/Shop/World.swift.old*
swift build --build-tests
swift test --skip-build
exec python3 "$root/scripts/ci/check-bot.py" $option "$(swift build --show-bin-path)/bot" "$@"
