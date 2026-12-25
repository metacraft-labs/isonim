#!/bin/bash
set -e

cd "$(dirname "$0")"

# Build first, so that each recorded pid below is the server itself and not a
# compiler that runs it.
nim c --mm:orc --out:mock_db mock_db.nim
nim c --mm:orc --out:server server.nim

DB_PID=""
SERVER_PID=""
# stop_child PID: ends one server this script started and collects it. The pid
# of a child that has already ended may belong to another process by now, so
# only a child the shell still lists as running is signalled.
stop_child() {
  case "$1" in
    "") return 0 ;;                       # Never started.
    *[!0-9]* | 0* | 1) echo "refusing to signal pid '$1'" >&2; return 1 ;;
  esac
  if jobs -pr | grep -qx "$1"; then kill "$1" 2>/dev/null || true; fi
  wait "$1" 2>/dev/null || true
}
cleanup() {
  stop_child "$SERVER_PID" || true
  stop_child "$DB_PID" || true
  rm -f /tmp/streaming_response_*.html
}
trap cleanup EXIT

# Start mock DB
./mock_db 9876 &
DB_PID=$!
sleep 1

# Start streaming server
./server 9876 8090 &
SERVER_PID=$!
sleep 2

# Send test requests
echo "Sending 3 requests..."
REQUESTS=()
for i in 1 2 3; do
  curl -s http://localhost:8090/streaming-page > /tmp/streaming_response_$i.html &
  REQUESTS+=("$!")
done
# Only the requests: a bare `wait` would also wait for the two servers.
# A failed one is reported below.
wait "${REQUESTS[@]}" || true

# Verify responses
for i in 1 2 3; do
  if grep -q "Streaming Dashboard" /tmp/streaming_response_$i.html; then
    echo "Request $i: OK"
  else
    echo "Request $i: FAILED"
  fi
done

echo "Done."
