#!/usr/bin/env bash
# install-xray.sh — личный VPN-сервер на Xray-core, без панели.
#
# Что делает на чистой Ubuntu 22.04/24.04:
#   * ставит официальный релиз Xray-core, сверяя SHA-256 архива;
#   * пишет /usr/local/etc/xray/config.json с одним каналом;
#   * регистрирует systemd-службу xray и открывает порты в ufw.
#
# Канал: VLESS + REALITY + XHTTP на 443/tcp.
#   Vision по «голому» TCP с февраля 2026 массово режут в РФ (первые ~16 КБ
#   проходят, дальше заморозка), поэтому транспорт — XHTTP: соединение выглядит
#   обычными HTTP/2-запросами. По спецификации XHTTP серверу достаточно одного
#   path, остальные параметры — дефолты спецификации (xmux-параметры не задавать:
#   при задании хотя бы одного дефолты остальных теряются).
#   Маска (REALITY target) — пока внешний сайт; при появлении домена пользователя
#   сменится на его собственный сайт на этом же сервере (self-SNI).
#
# Идемпотентен: повторный запуск обновляет бинарник и службу,
# существующий конфиг (ключи, UUID) не трогает.
#
#   bash install-xray.sh                 установить или обновить
#   bash install-xray.sh --regenerate    пересоздать ключи и UUID (клиенты перестанут работать)
#   bash install-xray.sh --print-config  напечатать пример конфига и выйти, ничего не ставя
#
# Переменные окружения: XRAY_VERSION, SERVER_IP, REALITY_TARGET.
set -euo pipefail

XRAY_VERSION="${XRAY_VERSION:-v26.11.9}"
REALITY_TARGET="${REALITY_TARGET:-www.hs.fi}"

# BIN переопределяется только для --print-config (проверка конфига на другой машине)
BIN="${XRAY_BIN:-/usr/local/bin/xray}"
CONF_DIR=/usr/local/etc/xray
CONF_PATH="${CONF_DIR}/config.json"
UNIT_PATH=/etc/systemd/system/xray.service
CLIENT_INFO=/root/vpn-client-info.txt
REGENERATE=0

log() { printf '\033[1;34m[install-xray]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[install-xray] ОШИБКА:\033[0m %s\n' "$*" >&2; exit 1; }

# SHA-256 архива для версий, сверённых с .dgst вручную; пусто — доверяем только .dgst релиза
pinned_sha256() {
    case "$XRAY_VERSION" in
        v26.11.9) echo b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82 ;;
        *)        echo "" ;;
    esac
}

# Адрес, с которым сервер выходит в интернет, — на нём клиенты и будут подключаться
detect_public_ip() {
    if [[ -n ${SERVER_IP:-} ]]; then
        echo "$SERVER_IP"
    elif command -v ip >/dev/null 2>&1; then
        ip -4 route get 1.1.1.1 | awk '{ for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1); exit }'
    else
        echo "SERVER_IP"
    fi
}

generate_config() {
    local keys private_key public_key uuid short_id xhttp_path target_host
    keys=$("$BIN" x25519)
    private_key=$(sed -n 's/^PrivateKey: *//p' <<<"$keys")
    public_key=$(sed -n 's/^Password[^:]*: *//p' <<<"$keys")
    [[ -n $private_key && -n $public_key ]] || die "Не удалось получить ключи REALITY"
    uuid=$("$BIN" uuid)
    short_id=$(openssl rand -hex 8)
    xhttp_path="/$(openssl rand -hex 6)"
    target_host=${REALITY_TARGET%%:*}

    cat <<EOF
{
  "log": { "loglevel": "info" },
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "ip": ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10", "127.0.0.0/8", "::1/128", "fc00::/7", "fe80::/10"],
        "outboundTag": "block"
      }
    ]
  },
  "inbounds": [
    {
      "tag": "vless-reality-xhttp",
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "${uuid}" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "reality",
        "realitySettings": {
          "target": "${target_host}:443",
          "serverNames": ["${target_host}"],
          "privateKey": "${private_key}",
          "shortIds": ["${short_id}"]
        },
        "xhttpSettings": { "path": "${xhttp_path}" }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls", "quic"] }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ]
}
EOF
}

# Ссылки для клиента собираются из существующего конфига, поэтому их можно
# распечатать заново в любой момент — публичный ключ выводится из приватного
print_client_info() {
    local uuid short_id xhttp_path private_key public_key server_ip target_host encoded_path
    uuid=$(sed -n 's/.*"id": *"\([^"]*\)".*/\1/p' "$CONF_PATH" | head -n 1)
    short_id=$(sed -n 's/.*"shortIds": \["\([^"]*\)"\].*/\1/p' "$CONF_PATH" | head -n 1)
    xhttp_path=$(sed -n 's/.*"path": *"\([^"]*\)".*/\1/p' "$CONF_PATH" | head -n 1)
    private_key=$(sed -n 's/.*"privateKey": *"\([^"]*\)".*/\1/p' "$CONF_PATH" | head -n 1)
    public_key=$(sed -n 's/^Password[^:]*: *//p' <<<"$("$BIN" x25519 -i "$private_key")")
    server_ip=$(detect_public_ip)
    target_host=${REALITY_TARGET%%:*}
    encoded_path=${xhttp_path//\//%2F}
    [[ -n $uuid && -n $short_id && -n $public_key ]] || die "Не удалось прочитать параметры из $CONF_PATH"

    echo "UUID:                         $uuid"
    echo "Публичный ключ REALITY (pbk): $public_key"
    echo
    echo "Канал — VLESS + XHTTP + REALITY, 443 (режим клиента: auto):"
    echo "vless://${uuid}@${server_ip}:443?encryption=none&security=reality&sni=${target_host}&fp=chrome&pbk=${public_key}&sid=${short_id}&type=xhttp&path=${encoded_path}&mode=auto#ai-vps-xhttp"
}

install_binary() {
    local zip_name url tmp expected actual pinned
    case "$(uname -m)" in
        x86_64)  zip_name="Xray-linux-64.zip" ;;
        aarch64) zip_name="Xray-linux-arm64-v8a.zip" ;;
        *) die "Архитектура $(uname -m) не поддерживается" ;;
    esac
    url="https://github.com/XTLS/Xray-core/releases/download/${XRAY_VERSION}"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    log "Скачиваю Xray-core ${XRAY_VERSION}…"
    curl -fsSL --retry 3 -o "$tmp/xray.zip"      "$url/$zip_name"
    curl -fsSL --retry 3 -o "$tmp/xray.zip.dgst" "$url/$zip_name.dgst"

    expected=$(awk -F'= *' '$1=="SHA2-256" { print $2 }' "$tmp/xray.zip.dgst")
    actual=$(sha256sum "$tmp/xray.zip" | awk '{ print $1 }')
    pinned=$(pinned_sha256)
    [[ -n $expected && $expected == "$actual" ]] || die "SHA-256 архива не сошёлся с .dgst ($zip_name)"
    [[ -z $pinned || $pinned == "$actual" ]] || die "SHA-256 архива не совпал с закреплённым"
    log "SHA-256 совпал: $actual"

    unzip -q -o "$tmp/xray.zip" -d "$tmp/xray"
    install -m 755 "$tmp/xray/xray" "$BIN"
}

setup_firewall() {
    local ssh_port
    ssh_port=$(sshd -T 2>/dev/null | awk '$1 == "port" { print $2; exit }')
    ssh_port=${ssh_port:-22}
    ufw default deny incoming >/dev/null
    ufw default allow outgoing >/dev/null
    ufw allow "$ssh_port/tcp" comment 'ssh' >/dev/null
    ufw allow 443/tcp comment 'xray vless-reality-xhttp' >/dev/null
    ufw --force enable
    log "ufw включён: ssh/${ssh_port}, 443"
}

case "${1:-}" in
    --print-config)
        [[ -n ${XRAY_BIN:-} ]] || die "Для --print-config задайте XRAY_BIN — путь к бинарнику xray"
        generate_config
        exit 0
        ;;
    --regenerate)
        REGENERATE=1
        ;;
    '')
        ;;
    *)
        die "Неизвестный аргумент: $1 (допустимы --regenerate и --print-config)"
        ;;
esac

[[ $EUID -eq 0 ]] || die "Запускать от root"
[[ -d /run/systemd/system ]] || die "Нужна система на systemd"

export DEBIAN_FRONTEND=noninteractive
log "Ставлю пакеты: curl ca-certificates unzip openssl ufw unattended-upgrades"
apt-get update -qq
apt-get install -y -qq --no-install-recommends curl ca-certificates unzip openssl ufw unattended-upgrades >/dev/null

install_binary

if [[ -f $CONF_PATH && $REGENERATE -eq 0 ]]; then
    log "Конфиг $CONF_PATH уже существует — ключи и UUID не трогаю"
else
    install -d -m 755 "$CONF_DIR"
    generate_config > "$CONF_PATH"
    log "Конфиг создан: $CONF_PATH"
fi
"$BIN" run -test -config "$CONF_PATH" >/dev/null
chown root:nogroup "$CONF_PATH"
chmod 640 "$CONF_PATH"
log "Конфиг прошёл проверку xray -test"

cat > "$UNIT_PATH" <<'EOF'
[Unit]
Description=Xray Service
Documentation=https://github.com/XTLS/Xray-core
After=network.target nss-lookup.target

[Service]
Type=simple
User=nobody
Group=nogroup
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
EOF

# BBR держит скорость стабильнее на длинном маршруте с потерями
cat > /etc/sysctl.d/90-xray.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
sysctl -q -p /etc/sysctl.d/90-xray.conf

systemctl daemon-reload
systemctl enable xray >/dev/null 2>&1
systemctl restart xray
sleep 2
systemctl is-active --quiet xray || die "Служба xray не запустилась: journalctl -u xray -n 30"
log "Служба xray запущена, слушает: $(ss -tlnH | awk '{ print $4 }' | grep -E ':443$' | sort -u | tr '\n' ' ')"

setup_firewall

# Самопроверка маскировки: обычный TLS-клиент с этого же хоста должен увидеть настоящий сайт
echo "--- маска REALITY (ожидался ответ настоящего ${REALITY_TARGET%%:*}) ---"
curl -sS -o /dev/null --max-time 15 \
    --resolve "${REALITY_TARGET%%:*}:443:127.0.0.1" "https://${REALITY_TARGET%%:*}/" \
    -w 'HTTP %{http_code}, проверка сертификата: %{ssl_verify_result} (0 — валиден)\n' \
    || echo "не удалось: сервер не достучался до сайта-маски"

print_client_info | tee "$CLIENT_INFO"
chmod 600 "$CLIENT_INFO"
echo
log "Готово. Ссылки для клиента сохранены в $CLIENT_INFO"
log "Следующий шаг — harden-ssh.sh (закрыть вход по паролю), только после проверки входа по ключу"
