#!/bin/bash
# kiosk.sh <id>  /  kiosk.sh --stop <id>
ROOT="$HOME/PortDeck"; RUN="$ROOT/run"; mkdir -p "$RUN" "$ROOT/logs"
if [ "$1" = "--stop" ]; then
  id="$2"; pid=""
  [ -f "$RUN/kiosk-$id.pid" ] && IFS= read -r pid < "$RUN/kiosk-$id.pid"
  [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -f "$RUN/kiosk-$id.pid"
  /bin/bash "$ROOT/bin/launch.sh" --kill "$id"
  exit 0
fi

id="$1"; PIDF="$RUN/kiosk-$id.pid"; KLOG="$ROOT/logs/kiosk.log"
if [ -f "$KLOG" ] && [ "$(stat -f %z "$KLOG" 2>/dev/null || echo 0)" -gt 524288 ]; then
  mv -f "$KLOG" "$KLOG.old"
fi
echo $$ > "$PIDF"
gp=""
trap '[ -n "$gp" ] && kill "$gp" 2>/dev/null; /bin/bash "$ROOT/bin/launch.sh" --kill "$id"; rm -f "$PIDF"; exit 0' TERM INT

idle_sec(){ ioreg -r -k HIDIdleTime -d 1 | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}'; }

while true; do
  limit=180
  [ -f "$ROOT/meta/$id/kiosk_idle" ] && IFS= read -r limit < "$ROOT/meta/$id/kiosk_idle"
  case "$limit" in ''|*[!0-9]*) limit=180 ;; esac
  PORTDECK_KIOSK=1 /bin/bash "$ROOT/bin/launch.sh" "$id" &
  gp=$!; started=$(date +%s)
  while kill -0 "$gp" 2>/dev/null; do
    sleep 2
    [ "$limit" -gt 0 ] || continue
    idle=$(idle_sec); now=$(date +%s); since=$(( now - started ))
    # 起動後に誰かが触って、その後 limit 秒放置されたらタイトルへ戻す
    if [ "${idle:-0}" -ge "$limit" ] && [ "${idle:-0}" -lt "$since" ]; then
      echo "$(date '+%F %T') $id idle reset (${idle}s >= ${limit}s)" >> "$KLOG"
      /bin/bash "$ROOT/bin/launch.sh" --kill "$id"
    fi
  done
  wait "$gp" 2>/dev/null
  gp=""
  [ -f "$PIDF" ] || exit 0
  sleep 2
done
