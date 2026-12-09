#!/usr/bin/env bash
cd "$(dirname "$0")/.."
D=$(grep ^DOMAIN= .env | cut -d= -f2)
ok(){ echo "PASS $1"; }; bad(){ echo "FAIL $1"; }

docker compose ps --format '{{.Name}} {{.Status}}'
docker compose ps --format '{{.Ports}}' | grep -q '0.0.0.0' && bad "published ports" || ok "no published ports"

[ "$(curl -s -o /dev/null -w '%{http_code}' -m 15 https://$D)" = 200 ] && ok "https 200" || bad "https"
[ "$(curl -s -o /dev/null -w '%{http_code}' -m 15 https://$D/xmlrpc.php)" = 403 ] && ok "xmlrpc blocked" || bad "xmlrpc"
curl -s -m 3 http://127.0.0.1:80 >/dev/null && bad "direct :80 open" || ok "direct :80 closed"
(exec 3<>/dev/tcp/127.0.0.1/3306) 2>/dev/null && bad "db :3306 open" || ok "db :3306 closed"

t(){ docker compose exec -T caddy wget -qSO- --header="Host: $D" --header="CF-Connecting-IP: $1" --header="CF-IPCountry: $2" http://localhost 2>&1 | grep -m1 -o 'HTTP/1.1 [0-9]*'; }
echo "country XX:   $(t 8.8.8.8 XX)   (ожидается 403)"
echo "country DE:   $(t 8.8.8.8 DE)   (ожидается 200)"
echo "blacklist ip: $(t 198.51.100.7 DE)   (ожидается 403)"
echo "whitelist ip: $(t 192.0.2.1 XX)   (ожидается 200)"
docker compose logs --tail=20 caddy | grep -o '"decision":"[^"]*"' | sort | uniq -c
