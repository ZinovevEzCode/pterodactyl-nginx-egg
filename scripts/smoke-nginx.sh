#!/usr/bin/env bash
set -Eeuo pipefail
mkdir -p /home/container/runtime/nginx /home/container/logs/nginx
mkdir -p /home/container/tmp/nginx/{client_temp,proxy_temp,fastcgi_temp,uwsgi_temp,scgi_temp}
export APP_DIR=/home/container/www
export SERVER_PORT=8080
export ANDLINE_AGENT_GATEWAY_PORT=9443
export ANDLINE_AGENT_SITE_PATH=/ws/site

envsubst '$SERVER_PORT $APP_DIR $ANDLINE_AGENT_GATEWAY_PORT $ANDLINE_AGENT_SITE_PATH' \
  < /opt/andline/nginx/andline.conf.template \
  > /home/container/runtime/nginx/andline.conf
/usr/sbin/nginx -t -c /opt/andline/nginx/nginx.conf
grep -Fq 'location = /ws/site' /home/container/runtime/nginx/andline.conf
grep -Fq 'location ^~ /ws/' /home/container/runtime/nginx/andline.conf
if grep -Eq 'location.*(/ws/admin|/ws/player)' /home/container/runtime/nginx/andline.conf; then
  echo '[NGINX] Legacy browser WS paths must not be exposed'
  exit 33
fi
echo '[NGINX] Socket.IO endpoint and plugin deny-list OK'

# Exercise the real supervisor startup without a website, a database or credentials.
mkdir -p "$APP_DIR/public"
probe="$(mktemp --suffix=.php "$APP_DIR/public/e5-XXXXXXXX")"
cat > "$probe" <<'PHP'
<?php
$client = curl_init('http://127.0.0.1:8096/search');
curl_setopt_array($client, [
    CURLOPT_PROXY => '', CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 5,
    CURLOPT_POSTFIELDS => json_encode(['query' => 'сломал чужой дом', 'rules' => [
        ['id' => 1, 'text' => 'Спам и флуд в чате'],
        ['id' => 2, 'text' => 'Гриферство, разрушение чужих построек'],
    ]], JSON_UNESCAPED_UNICODE),
]);
$ids = json_decode((string) curl_exec($client), true);
if (($ids[0] ?? null) !== 2) { http_response_code(503); exit; }
echo 'e5-ready';
PHP
TIMESCALE_ENABLED=0 QUEUE_ENABLED=0 SCHEDULER_ENABLED=0 ANDLINE_AGENT_ENABLED=0 NEWT_ENABLED=0 \
    /usr/local/bin/andline-start &
runtime=$!
cleanup() {
  kill -TERM "$runtime" 2>/dev/null || true
  wait "$runtime" || true
  rm -f -- "$probe"
}
trap cleanup EXIT
for i in {1..60}; do
  if [[ "$(curl --noproxy '*' -fs --max-time 6 "http://127.0.0.1:$SERVER_PORT/${probe##*/}" || true)" == e5-ready ]]; then
    echo '[ANDLINE] Supervisor -> nginx -> PHP-FPM -> local E5 OK'
    exit 0
  fi
  kill -0 "$runtime" || break
  sleep 1
done
tail -n 40 /home/container/logs/{supervisord.log,laravel/rule-search.log,php/fpm-error.log} || true
exit 1
