#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

TEST=$(mktemp -d /tmp/rsm-syslog.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST

sed "s|/usr/bin/logger|$TEST/logger|g" \
    "$SOURCE/syslog.sh" > "$TEST/syslog.sh"

cat > "$TEST/logger" <<'MOCK'
#!/bin/bash

set -euo pipefail

[[ ! -e "/proc/$BASHPID/fd/8" ]] || exit 75
[[ ! -e "/proc/$BASHPID/fd/9" ]] || exit 75

printf '%s\n' "$@" >> "$TEST/events"

case "${MOCK_MODE:-success}" in
    failure) exit 42 ;;
    timeout)
        trap '' TERM
        sleep 30
        ;;
esac
MOCK

chmod 700 "$TEST/logger"

source "$TEST/syslog.sh"

JOB="c6111f4e-509a-40ad-8d4f-0d2ead4e71a6"
SERVER="test-server"

echo "=== Native Syslog Regression Tests ==="

rsm_syslog info "$JOB" "$SERVER" worker_started

grep -Fxq 'remote-server-manager' "$TEST/events"
grep -Fxq 'user.info' "$TEST/events"
grep -Fxq \
    "job=$JOB server=$SERVER event=worker_started" \
    "$TEST/events"

echo "PASS 01 - Structured event and job correlation"

rsm_syslog warning "$JOB" "$SERVER" history_archive_failed
grep -Fxq 'user.warning' "$TEST/events"

echo "PASS 02 - Warning severity"

rsm_syslog err "$JOB" "$SERVER" worker_finished 42

grep -Fxq 'user.err' "$TEST/events"
grep -Fxq \
    "job=$JOB server=$SERVER event=worker_finished exit_code=42" \
    "$TEST/events"

echo "PASS 03 - Error severity and exit code"

cp "$TEST/events" "$TEST/events.before"

rsm_syslog invalid "$JOB" "$SERVER" invalid_priority
rsm_syslog info invalid "$SERVER" invalid_job
rsm_syslog info "$JOB" "invalid server" invalid_server
rsm_syslog info "$JOB" "$SERVER" "invalid event"
rsm_syslog info "$JOB" "$SERVER" invalid_code abc
rsm_syslog info "$JOB" "$SERVER" invalid_code 1234

cmp "$TEST/events" "$TEST/events.before"

echo "PASS 04 - Invalid inputs rejected"

export MOCK_MODE=failure

rsm_syslog info "$JOB" "$SERVER" logger_failure

grep -Fq 'event=logger_failure' "$TEST/events"

unset MOCK_MODE

echo "PASS 05 - Logger failure is non-fatal"

export MOCK_MODE=timeout

START=$SECONDS

rsm_syslog info "$JOB" "$SERVER" logger_timeout

ELAPSED=$(( SECONDS - START ))

unset MOCK_MODE

grep -Fq 'event=logger_timeout' "$TEST/events"
(( ELAPSED <= 5 ))

echo "PASS 06 - Logger timeout bounded (${ELAPSED}s)"

(
    exec 8>"$TEST/worker.lock"
    exec 9>"$TEST/management.lock"

    flock -n 8
    flock -n 9

    rsm_syslog info "$JOB" "$SERVER" lock_isolation

    [[ -e "/proc/$BASHPID/fd/8" ]]
    [[ -e "/proc/$BASHPID/fd/9" ]]
)

grep -Fq 'event=lock_isolation' "$TEST/events"

echo "PASS 07 - File descriptor isolation"

mv "$TEST/logger" "$TEST/logger.disabled"

cp "$TEST/events" "$TEST/events.before"

rsm_syslog info "$JOB" "$SERVER" missing_logger

cmp "$TEST/events" "$TEST/events.before"

echo "PASS 08 - Missing logger is non-fatal"

echo
echo "SUCCESS - All 8 Syslog regression tests passed"
