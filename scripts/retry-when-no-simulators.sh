#!/bin/bash
#
# Runs an xcodebuild command, and runs it again if it stopped because the
# machine listed no simulators.
#
# Now and then a CI runner comes up without its simulators. xcodebuild waits a
# minute for them, then stops with "Unable to find a device matching the
# provided destination specifier" and lists only placeholder destinations. It
# stops before building anything, so running it again can't hide a failing
# test. Any other failure is passed straight through.
#
# Before each new attempt the simulator service is restarted and the
# simulators it can see are printed, so the log shows what the runner had.
#
# Used by tests.yml and docs.yml.
#
# Usage: scripts/retry-when-no-simulators.sh xcodebuild -scheme SuperwallKit ... test

set -uo pipefail

if [ "$#" -eq 0 ]; then
  echo "Usage: scripts/retry-when-no-simulators.sh <command> [arguments]" >&2
  exit 2
fi

attempts=3
no_simulators="Unable to find a device matching the provided destination specifier"

log=$(mktemp)
trap 'rm -f "$log"' EXIT

for attempt in $(seq 1 "$attempts"); do
  "$@" 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}

  if [ "$status" -eq 0 ]; then
    exit 0
  fi
  if ! grep -qF "$no_simulators" "$log"; then
    exit "$status"
  fi
  if [ "$attempt" -eq "$attempts" ]; then
    break
  fi

  echo "::warning::This runner listed no simulators (attempt $attempt of $attempts). Restarting the simulator service and trying again."
  killall -9 com.apple.CoreSimulator.CoreSimulatorService 2> /dev/null || true
  xcrun simctl list devices available || true
done

echo "::error::This runner still lists no simulators after $attempts attempts."
exit "$status"
