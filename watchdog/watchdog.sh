#!/bin/sh
# Website watchdog. Every minute: start allowed containers that stopped, and check each site over HTTPS.
# Fixes are gentle: never touches a container that is working.
IP=189.72.156.241
CADDY=qindiaglobal-web-1
WATCH="qindiaglobal-web-1 qindiaglobal-app-1 bhikshuk-site-1"
# site=container that serves it (- = check and alert only, no automatic fix)
SITES="qindiaglobal.com=qindiaglobal-app-1 www.qindiaglobal.com=qindiaglobal-app-1 bhikshuk.com=bhikshuk-site-1 www.bhikshuk.com=bhikshuk-site-1 myrightmyride.com=- www.myrightmyride.com=-"
S=/tmp/wd; mkdir -p $S
log() { echo "$(date -u '+%Y-%m-%d %H:%M UTC') $*"; }
alert() { log "ALERT: $*"; [ -n "$NTFY_TOPIC" ] && curl -s -m 10 -H "Title: Website watchdog" -d "$*" "https://ntfy.sh/$NTFY_TOPIC" >/dev/null; return 0; }
now() { date +%s; }
get() { cat "$S/$1" 2>/dev/null || echo 0; }
put() { echo "$2" > "$S/$1"; }
cool() { [ $(( $(now) - $(get "t_$1") )) -ge "$2" ]; }
state() { docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || echo missing; }
until command -v curl >/dev/null; do apk add --no-cache curl >/dev/null 2>&1 || sleep 30; done
log "Watchdog started. Watching: $SITES"
dns() { for p in $SITES; do d=${p%%=*}
  a=$(nslookup "$d" 1.1.1.1 2>/dev/null | awk '/^Address/ {print $2}' | grep -v ':53$' | tr '\n' ' ' | sed 's/ *$//')
  case " $a " in *" $IP "*|"  ") put "skip_$d" 0;; *) [ "$(get skip_$d)" = 1 ] || log "NOTE: $d does not point to this server (it points to $a). Not checked."; put "skip_$d" 1;; esac
done; }
i=0
while true; do
  [ $((i % 60)) -eq 0 ] && dns
  # 1. A container that should run but stopped: start it (no effect on running ones).
  for c in $WATCH; do st=$(state $c)
    case $st in running|restarting|missing) ;; *)
      if cool "start_$c" 120; then put "t_start_$c" $(now); if docker start $c >/dev/null 2>&1; then alert "$c had stopped ($st). Started it again."; else alert "$c is $st and could not be started."; fi; fi;;
    esac
  done
  # 2. Caddy must stay on the bhikshuk network (adding a network causes no downtime).
  if [ "$(state $CADDY)" = running ] && cool net 600 && ! docker inspect -f '{{json .NetworkSettings.Networks}}' $CADDY | grep -q bhikshuk_net; then
    put t_net $(now); docker network connect bhikshuk_net $CADDY 2>/dev/null && alert "Reconnected the web server to bhikshuk.com's network."
  fi
  # 3. Is the web server answering at all? If not for 3 minutes, restart it (every site is already down).
  curl -sk -o /dev/null -m 10 https://127.0.0.1/; r=$?
  if [ $r -ne 7 ] && [ $r -ne 28 ]; then put caddyfail 0
  else n=$(( $(get caddyfail) + 1 )); put caddyfail $n
    if [ $n -ge 3 ] && cool caddy 900; then put t_caddy $(now); docker restart $CADDY >/dev/null 2>&1; alert "Web server was not answering for $n min. Restarted it."; fi
  fi
  # 4. Check every site over HTTPS.
  ok=""; bad=""
  for p in $SITES; do d=${p%%=*}; c=${p#*=}; [ "$(get skip_$d)" = 1 ] && continue
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 20 --resolve "$d:443:127.0.0.1" "https://$d/"); rc=$?
    if [ $rc -eq 0 ] && [ "$code" -lt 500 ]; then
      [ "$(get f_$d)" -ge 3 ] && alert "$d is working again."
      put "f_$d" 0; ok="$ok $d"; continue
    fi
    n=$(( $(get f_$d) + 1 )); put "f_$d" $n; bad="$bad $d($code/$rc)"
    [ $n -eq 3 ] && alert "$d is not opening (code $code, curl $rc) for 3 min. Trying to fix."
    [ $n -lt 4 ] || [ "$c" = - ] && continue
    case $rc in 35|51|58|60)  # certificate problem: ask Caddy to reload and renew, without restarting
      cool reload 1800 && { put t_reload $(now); docker exec $CADDY caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile --force >/dev/null 2>&1; alert "$d has a certificate problem. Reloaded the web server gently."; } ;;
    *) # the site's own container is stuck: restart only that one
      if [ $n -ge 5 ] && cool "app_$c" 1200; then put "t_app_$c" $(now); docker restart $c >/dev/null 2>&1; alert "$d down for $n min. Restarted $c."; fi ;;
    esac
    [ $n -eq 30 ] && alert "$d still down after 30 min. Needs a person to look."
  done
  [ -n "$bad" ] && log "DOWN:$bad"
  [ $((i % 60)) -eq 0 ] && log "Hourly check. OK:$ok${bad:+ DOWN:$bad}"
  i=$((i + 1)); sleep 60
done
