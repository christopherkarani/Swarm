#!/usr/bin/env bash
# The Telegram bot that `swarm-cli new --bot telegram` writes, with real processes, real Postgres on localhost:5432
# (user, password and database `swarm`) and real HTTP to stand-ins for Telegram and Claude. The bot is killed with
# kill -9 at random moments, updates arrive twice, and both services fail at times. Every message gets its answer.
# Use: check-bot.sh [people] [seed]
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
bot=$root/.build/check-bot/Shop
swift build --product swarm-cli
mkdir -p "$(dirname "$bot")"
# The dependencies that were built last time stay.
if [ -d "$bot" ]; then mv "$bot/.build" "$bot/../kept" 2>/dev/null || true; rm -rf "$bot"; fi
(cd "$(dirname "$bot")" && "$root/.build/debug/swarm-cli" new Shop --bot telegram --swarm "$root")
if [ -d "$bot/../kept" ]; then mv "$bot/../kept" "$bot/.build"; fi
cd "$bot"
swift build --build-tests
swift test --skip-build
exec python3 "$root/scripts/ci/check-bot.py" "$(swift build --show-bin-path)/bot" "$@"
