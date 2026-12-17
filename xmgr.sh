#!/usr/bin/env bash
# ==============================================================================
# VLESS (XHTTP+Reality+XMUX) + Hysteria2 + TUIC v5 一键安装与管理脚本
# 支持内核: Xray (VLESS+XHTTP+Reality+XMUX) / sing-box (VLESS+Reality+Vision)
# QUIC协议: Hysteria2 + TUIC v5 (自签名证书免域名，由 sing-box 独立承载)
# 适用系统: Debian / Ubuntu / CentOS / Rocky / AlmaLinux (systemd)
# ==============================================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;36m'
PLAIN='\033[0m'

WORK_DIR="/etc/vless-mgr"
META_FILE="${WORK_DIR}/meta.env"
SUB_DIR="${WORK_DIR}/sub"
CERT_FILE="${WORK_DIR}/cert.pem"
KEY_FILE="${WORK_DIR}/key.pem"
XRAY_BIN="/usr/local/bin/xray"
XRAY_CONF="${WORK_DIR}/xray_config.json"
SINGBOX_BIN="/usr/local/bin/sing-box"
SINGBOX_CONF="${WORK_DIR}/singbox_config.json"
QUIC_CONF="${WORK_DIR}/quic_config.json"
SHORTCUT="/usr/local/bin/xmgr"

DEFAULT_SNI_LIST=(
    "www.microsoft.com"
    "www.apple.com"
    "www.amazon.com"
    "learn.microsoft.com"
    "itunes.apple.com"
    "dl.google.com"
    "www.cloudflare.com"
    "www.yahoo.com"
)

# ======================== 基础检查与工具函数 ========================

check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}错误：请使用 root 用户运行此脚本！${PLAIN}"
        exit 1
    fi
}

install_shortcut() {
    if [[ "$(realpath "$0" 2>/dev/null)" != "$SHORTCUT" ]]; then
        cp -f "$0" "$SHORTCUT" 2>/dev/null || true
        chmod +x "$SHORTCUT" 2>/dev/null || true
    fi
}

get_arch() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64) echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        *)
            echo -e "${RED}不支持的 CPU 架构: $arch${PLAIN}"
            exit 1
            ;;
    esac
}

install_deps() {
    echo -e "${BLUE}正在检查并安装基础依赖...${PLAIN}"
    if command -v apt-get &>/dev/null; then
        apt-get update -y >/dev/null 2>&1
        apt-get install -y curl wget jq openssl unzip tar qrencode ca-certificates python3 >/dev/null 2>&1
    elif command -v dnf &>/dev/null; then
        dnf install -y curl wget jq openssl unzip tar qrencode ca-certificates python3 >/dev/null 2>&1
    elif command -v yum &>/dev/null; then
        yum install -y epel-release >/dev/null 2>&1
        yum install -y curl wget jq openssl unzip tar qrencode ca-certificates python3 >/dev/null 2>&1
    else
        echo -e "${RED}未识别的包管理器，请手动安装 curl, jq, openssl, unzip, tar, qrencode, python3。${PLAIN}"
        exit 1
    fi
}

get_public_ip() {
    local ip
    ip=$(curl -s4m 5 https://api.ipify.org || curl -s4m 5 https://ifconfig.me || curl -s4m 5 https://ip.sb)
    if [[ -z "$ip" ]]; then
        ip=$(curl -s6m 5 https://api64.ipify.org || curl -s6m 5 https://ifconfig.me)
    fi
    echo "$ip"
}

url_encode() {
    printf '%s' "$1" | jq -sRr @uri
}

open_firewall_port() {
    local port="$1"
    local proto="${2:-tcp}"
    if command -v ufw &>/dev/null && ufw status | grep -q "Status: active"; then
        ufw allow "${port}/${proto}" >/dev/null 2>&1
        echo -e "${GREEN}已自动在 UFW 放行 ${proto^^} 端口: ${port}${PLAIN}"
    elif command -v firewall-cmd &>/dev/null && systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --add-port="${port}/${proto}" >/dev/null 2>&1
        firewall-cmd --reload >/dev/null 2>&1
        echo -e "${GREEN}已自动在 Firewalld 放行 ${proto^^} 端口: ${port}${PLAIN}"
    fi
}

generate_self_signed_cert() {
    mkdir -p "$WORK_DIR"
    openssl ecparam -genkey -name prime256v1 -out "$KEY_FILE" >/dev/null 2>&1
    openssl req -new -x509 -days 3650 -key "$KEY_FILE" -out "$CERT_FILE" -subj "/CN=${SNI}" >/dev/null 2>&1
    chmod 600 "$KEY_FILE"
}

ensure_quic_service() {
    if [[ ! -f /etc/systemd/system/vless-quic.service ]]; then
        cat << QUIC_SVC_EOF > /etc/systemd/system/vless-quic.service
[Unit]
Description=Hysteria2 & TUIC v5 Service (sing-box)
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
ExecStart=${SINGBOX_BIN} run -c ${QUIC_CONF}
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
QUIC_SVC_EOF
        systemctl daemon-reload
    fi
}

load_meta() {
    if [[ -f "$META_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$META_FILE"
        QUIC_ENABLED=${QUIC_ENABLED:-false}
        HY2_PORT=${HY2_PORT:-8443}
        TUIC_PORT=${TUIC_PORT:-9443}
        SUB_ENABLED=${SUB_ENABLED:-false}
        SUB_PORT=${SUB_PORT:-8888}
        SUB_TOKEN=${SUB_TOKEN:-""}
        return 0
    fi
    return 1
}

save_meta() {
    mkdir -p "$WORK_DIR"
    cat << META_EOF > "$META_FILE"
CORE="${CORE}"
PORT="${PORT}"
SNI="${SNI}"
PRIVATE_KEY="${PRIVATE_KEY}"
PUBLIC_KEY="${PUBLIC_KEY}"
SHORT_ID="${SHORT_ID}"
XHTTP_PATH="${XHTTP_PATH}"
XHTTP_MODE="${XHTTP_MODE}"
XMUX_ENABLED="${XMUX_ENABLED}"
SERVER_IP="${SERVER_IP}"
QUIC_ENABLED="${QUIC_ENABLED:-false}"
HY2_PORT="${HY2_PORT:-8443}"
TUIC_PORT="${TUIC_PORT:-9443}"
SUB_ENABLED="${SUB_ENABLED:-false}"
SUB_PORT="${SUB_PORT:-8888}"
SUB_TOKEN="${SUB_TOKEN:-}"
META_EOF
    chmod 600 "$META_FILE"
}

# ======================== SNI 伪装域名检测 ========================

test_single_sni() {
    local domain="$1"
    local start_ms end_ms latency tls_info tls13_ok x25519_ok h2_ok http_code

    start_ms=$(date +%s%3N 2>/dev/null || echo 0)
    tls_info=$(timeout 5 openssl s_client -connect "${domain}:443" -servername "$domain" -tls1_3 -alpn h2 </dev/null 2>&1)
    end_ms=$(date +%s%3N 2>/dev/null || echo 0)

    if [[ "$start_ms" -gt 0 && "$end_ms" -ge "$start_ms" ]]; then
        latency="$((end_ms - start_ms))ms"
    else
        latency="N/A"
    fi

    tls13_ok=$(echo "$tls_info" | grep -qi "TLSv1.3" && echo "YES" || echo "NO")
    x25519_ok=$(echo "$tls_info" | grep -Eqi "X25519" && echo "YES" || echo "NO")
    h2_ok=$(echo "$tls_info" | grep -qi "ALPN protocol: h2" && echo "YES" || echo "NO")
    http_code=$(curl -sI -o /dev/null -w "%{http_code}" --max-time 4 "https://${domain}" 2>/dev/null || echo "000")

    if [[ "$tls13_ok" == "YES" && "$x25519_ok" == "YES" && "$h2_ok" == "YES" ]]; then
        echo -e "  ${GREEN}[合格]${PLAIN} ${domain} | 延迟: ${latency} | TLS1.3:✔ X25519:✔ H2:✔ | HTTP:${http_code}"
        return 0
    else
        echo -e "  ${RED}[不合格]${PLAIN} ${domain} | 延迟: ${latency} | TLS1.3:${tls13_ok} X25519:${x25519_ok} H2:${h2_ok} | HTTP:${http_code}"
        return 1
    fi
}

select_sni_domain() {
    echo -e "\n${BLUE}================ 伪装域名 (SNI) 检测与选择 ================${PLAIN}"
    echo -e "1. 批量检测内置推荐域名并选择"
    echo -e "2. 手动输入伪装域名并立即检测"
    echo -e "3. 直接使用默认域名 (www.microsoft.com)"
    read -rp "请选择 [1-3] (默认 1): " sni_choice
    sni_choice=${sni_choice:-1}

    case "$sni_choice" in
        1)
            echo -e "${YELLOW}正在从当前 VPS 检测候选域名，请稍候...${PLAIN}"
            local valid_domains=()
            for d in "${DEFAULT_SNI_LIST[@]}"; do
                if test_single_sni "$d"; then
                    valid_domains+=("$d")
                fi
            done
            if [[ ${#valid_domains[@]} -eq 0 ]]; then
                echo -e "${YELLOW}未检测到全部合格的默认域名，将回退使用 www.microsoft.com${PLAIN}"
                SNI="www.microsoft.com"
            else
                echo -e "\n可用的合格域名列表："
                for i in "${!valid_domains[@]}"; do
                    echo -e "  $((i+1)). ${valid_domains[$i]}"
                done
                read -rp "请输入序号选择，或直接输入自定义域名 [默认 1]: " pick
                pick=${pick:-1}
                if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= ${#valid_domains[@]} )); then
                    SNI="${valid_domains[$((pick-1))]}"
                else
                    SNI="$pick"
                fi
            fi
            ;;
        2)
            while true; do
                read -rp "请输入伪装域名 (不含 https://，如 www.apple.com): " custom_sni
                custom_sni=$(echo "$custom_sni" | sed -E 's|^https?://||; s|/.*||; s|[[:space:]]||g')
                if [[ -z "$custom_sni" ]]; then
                    echo -e "${RED}域名不能为空！${PLAIN}"
                    continue
                fi
                echo -e "${YELLOW}正在检测 ${custom_sni} ...${PLAIN}"
                if test_single_sni "$custom_sni"; then
                    SNI="$custom_sni"
                    break
                else
                    read -rp "该域名未完全通过 Reality 推荐检测，是否仍强制使用？[y/N]: " force_use
                    if [[ "$force_use" =~ ^[Yy]$ ]]; then
                        SNI="$custom_sni"
                        break
                    fi
                fi
            done
            ;;
        *)
            SNI="www.microsoft.com"
            ;;
    esac
    echo -e "${GREEN}已选定伪装域名 (SNI): ${SNI}${PLAIN}"
}

# ======================== 内核安装 ========================

install_xray_core() {
    local arch xray_arch tag url tmp_dir
    arch=$(get_arch)
    [[ "$arch" == "amd64" ]] && xray_arch="64" || xray_arch="arm64-v8a"

    echo -e "${BLUE}正在获取最新 Xray-core 版本...${PLAIN}"
    tag=$(curl -s https://api.github.com/repos/XTLS/Xray-core/releases/latest | jq -r '.tag_name')
    if [[ -z "$tag" || "$tag" == "null" ]]; then
        echo -e "${RED}获取 Xray 最新版本失败，请检查网络连接！${PLAIN}"
        return 1
    fi

    url="https://github.com/XTLS/Xray-core/releases/download/${tag}/Xray-linux-${xray_arch}.zip"
    tmp_dir=$(mktemp -d)
    echo -e "${BLUE}正在下载 Xray ${tag} (${xray_arch})...${PLAIN}"
    if ! curl -fSL "$url" -o "${tmp_dir}/xray.zip"; then
        echo -e "${RED}下载 Xray 失败！${PLAIN}"
        rm -rf "$tmp_dir"
        return 1
    fi

    unzip -qo "${tmp_dir}/xray.zip" -d "$tmp_dir"
    systemctl stop vless-xray 2>/dev/null || true
    install -m 755 "${tmp_dir}/xray" "$XRAY_BIN"
    mkdir -p /usr/local/share/xray
    [[ -f "${tmp_dir}/geoip.dat" ]] && cp -f "${tmp_dir}/geoip.dat" /usr/local/share/xray/
    [[ -f "${tmp_dir}/geosite.dat" ]] && cp -f "${tmp_dir}/geosite.dat" /usr/local/share/xray/
    rm -rf "$tmp_dir"

    cat << XRAY_SVC_EOF > /etc/systemd/system/vless-xray.service
[Unit]
Description=VLESS XHTTP Reality Service (Xray-core)
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
ExecStart=${XRAY_BIN} run -config ${XRAY_CONF}
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
XRAY_SVC_EOF
    systemctl daemon-reload
    echo -e "${GREEN}Xray-core ${tag} 安装成功！${PLAIN}"
}

install_singbox_core() {
    local arch tag ver url tmp_dir
    arch=$(get_arch)

    echo -e "${BLUE}正在获取最新 sing-box 版本...${PLAIN}"
    tag=$(curl -s https://api.github.com/repos/SagerNet/sing-box/releases/latest | jq -r '.tag_name')
    if [[ -z "$tag" || "$tag" == "null" ]]; then
        echo -e "${RED}获取 sing-box 最新版本失败，请检查网络连接！${PLAIN}"
        return 1
    fi
    ver="${tag#v}"
    url="https://github.com/SagerNet/sing-box/releases/download/${tag}/sing-box-${ver}-linux-${arch}.tar.gz"
    tmp_dir=$(mktemp -d)
    echo -e "${BLUE}正在下载 sing-box ${tag} (${arch})...${PLAIN}"
    if ! curl -fSL "$url" -o "${tmp_dir}/sing-box.tar.gz"; then
        echo -e "${RED}下载 sing-box 失败！${PLAIN}"
        rm -rf "$tmp_dir"
        return 1
    fi

    tar -xzf "${tmp_dir}/sing-box.tar.gz" -C "$tmp_dir"
    systemctl stop vless-singbox vless-quic 2>/dev/null || true
    install -m 755 "${tmp_dir}/sing-box-${ver}-linux-${arch}/sing-box" "$SINGBOX_BIN"
    rm -rf "$tmp_dir"

    cat << SB_SVC_EOF > /etc/systemd/system/vless-singbox.service
[Unit]
Description=VLESS Reality Service (sing-box)
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
ExecStart=${SINGBOX_BIN} run -c ${SINGBOX_CONF}
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
SB_SVC_EOF

    ensure_quic_service
    systemctl daemon-reload
    echo -e "${GREEN}sing-box ${tag} 安装成功！${PLAIN}"
}

# ======================== 配置生成与部署 ========================

generate_keys() {
    local key_out
    if [[ "$CORE" == "xray" ]]; then
        key_out=$("$XRAY_BIN" x25519)
    else
        key_out=$("$SINGBOX_BIN" generate reality-keypair)
    fi

    PRIVATE_KEY=$(echo "$key_out" | awk -F':' '/Private/ {gsub(/^[ \t]+|[ \t\r\n]+$/, "", $2); print $2; exit}')
    PUBLIC_KEY=$(echo "$key_out" | awk -F':' '/Public|Password/ {gsub(/^[ \t]+|[ \t\r\n]+$/, "", $2); print $2; exit}')
    SHORT_ID=$(openssl rand -hex 8)
}

generate_uuid() {
    if [[ "$CORE" == "xray" && -x "$XRAY_BIN" ]]; then
        "$XRAY_BIN" uuid
    elif [[ -x "$SINGBOX_BIN" ]]; then
        "$SINGBOX_BIN" generate uuid
    else
        cat /proc/sys/kernel/random/uuid
    fi
}

generate_username() {
    echo "u_$(openssl rand -hex 4)"
}

write_xray_config() {
    local init_uuid="$1"
    local init_name="$2"
    mkdir -p "$WORK_DIR"
    cat << XRAY_CONF_EOF > "$XRAY_CONF"
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "vless-xhttp-reality",
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${init_uuid}",
            "email": "${init_name}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${XHTTP_PATH}",
          "mode": "${XHTTP_MODE}"
        },
        "security": "reality",
        "realitySettings": {
          "show": false,
          "target": "${SNI}:443",
          "xver": 0,
          "serverNames": [
            "${SNI}"
          ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [
            "${SHORT_ID}"
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "blackhole",
      "tag": "block"
    }
  ]
}
XRAY_CONF_EOF
}

write_singbox_config() {
    local init_uuid="$1"
    local init_name="$2"
    mkdir -p "$WORK_DIR"
    cat << SB_CONF_EOF > "$SINGBOX_CONF"
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-reality-in",
      "listen": "0.0.0.0",
      "listen_port": ${PORT},
      "users": [
        {
          "name": "${init_name}",
          "uuid": "${init_uuid}",
          "flow": "xtls-rprx-vision"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "reality": {
          "enabled": true,
          "handshake": {
            "server": "${SNI}",
            "server_port": 443
          },
          "private_key": "${PRIVATE_KEY}",
          "short_id": [
            "${SHORT_ID}"
          ]
        }
      }
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "rules": [
      {
        "ip_cidr": ["0.0.0.0/8"],
        "action": "reject"
      }
    ]
  }
}
SB_CONF_EOF
}

write_quic_config() {
    if [[ "$QUIC_ENABLED" != "true" ]]; then
        return 0
    fi
    local hy2_users="[]"
    local tuic_users="[]"
    while IFS='|' read -r uname uuid; do
        [[ -z "$uname" || -z "$uuid" ]] && continue
        hy2_users=$(echo "$hy2_users" | jq --arg n "$uname" --arg p "$uuid" '. += [{"name": $n, "password": $p}]')
        tuic_users=$(echo "$tuic_users" | jq --arg n "$uname" --arg u "$uuid" '. += [{"name": $n, "uuid": $u, "password": $u}]')
    done < <(list_users_raw)

    cat << QUIC_CONF_EOF > "$QUIC_CONF"
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "inbounds": [
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "0.0.0.0",
      "listen_port": ${HY2_PORT},
      "users": ${hy2_users},
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "${CERT_FILE}",
        "key_path": "${KEY_FILE}"
      }
    },
    {
      "type": "tuic",
      "tag": "tuic-in",
      "listen": "0.0.0.0",
      "listen_port": ${TUIC_PORT},
      "users": ${tuic_users},
      "congestion_control": "bbr",
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "${CERT_FILE}",
        "key_path": "${KEY_FILE}"
      }
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ]
}
QUIC_CONF_EOF
}

get_service_name() {
    if [[ "$CORE" == "xray" ]]; then
        echo "vless-xray"
    else
        echo "vless-singbox"
    fi
}

restart_service() {
    local svc
    svc=$(get_service_name)
    systemctl enable "$svc" >/dev/null 2>&1
    systemctl restart "$svc"
    sleep 1
    if systemctl is-active --quiet "$svc"; then
        echo -e "${GREEN}主服务 ${svc} 启动成功！${PLAIN}"
    else
        echo -e "${RED}主服务 ${svc} 启动失败，请查看日志: journalctl -u ${svc} -n 30${PLAIN}"
    fi

    if [[ "$QUIC_ENABLED" == "true" ]]; then
        ensure_quic_service
        write_quic_config
        systemctl enable vless-quic >/dev/null 2>&1
        systemctl restart vless-quic
        sleep 1
        if systemctl is-active --quiet vless-quic; then
            echo -e "${GREEN}QUIC 服务 (Hy2/TUIC) 启动成功！${PLAIN}"
        else
            echo -e "${RED}QUIC 服务启动失败，请查看日志: journalctl -u vless-quic -n 30${PLAIN}"
        fi
    fi
}

# ======================== 订阅服务与精简规则生成 ========================

generate_user_clash_yaml() {
    local uname="$1"
    local uuid="$2"
    local out_file="$3"
    local vless_name="VLESS-${uname}"
    local hy2_name="Hy2-${uname}"
    local tuic_name="TUIC-${uname}"
    local proxy_block group_proxies

    if [[ "$CORE" == "xray" ]]; then
        if [[ "$XMUX_ENABLED" == "true" ]]; then
            proxy_block=$(cat << PROXY_XRAY_XMUX_EOF
  - name: "${vless_name}"
    type: vless
    server: ${SERVER_IP}
    port: ${PORT}
    uuid: ${uuid}
    network: xhttp
    tls: true
    udp: true
    servername: ${SNI}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: ${SHORT_ID}
    xhttp-opts:
      path: "${XHTTP_PATH}"
      mode: "${XHTTP_MODE}"
      reuse-settings:
        max-concurrency: "16-32"
        c-max-reuse-times: "0"
        h-max-request-times: "600-900"
        h-max-reusable-secs: "1800-3000"
        h-keep-alive-period: 0
PROXY_XRAY_XMUX_EOF
)
        else
            proxy_block=$(cat << PROXY_XRAY_EOF
  - name: "${vless_name}"
    type: vless
    server: ${SERVER_IP}
    port: ${PORT}
    uuid: ${uuid}
    network: xhttp
    tls: true
    udp: true
    servername: ${SNI}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: ${SHORT_ID}
    xhttp-opts:
      path: "${XHTTP_PATH}"
      mode: "${XHTTP_MODE}"
PROXY_XRAY_EOF
)
        fi
    else
        proxy_block=$(cat << PROXY_SB_EOF
  - name: "${vless_name}"
    type: vless
    server: ${SERVER_IP}
    port: ${PORT}
    uuid: ${uuid}
    flow: xtls-rprx-vision
    network: tcp
    tls: true
    udp: true
    servername: ${SNI}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: ${SHORT_ID}
PROXY_SB_EOF
)
    fi

    group_proxies="      - \"${vless_name}\""

    if [[ "$QUIC_ENABLED" == "true" ]]; then
        proxy_block="${proxy_block}
  - name: \"${hy2_name}\"
    type: hysteria2
    server: ${SERVER_IP}
    port: ${HY2_PORT}
    password: ${uuid}
    sni: ${SNI}
    skip-cert-verify: true
    alpn:
      - h3
  - name: \"${tuic_name}\"
    type: tuic
    server: ${SERVER_IP}
    port: ${TUIC_PORT}
    uuid: ${uuid}
    password: ${uuid}
    sni: ${SNI}
    skip-cert-verify: true
    congestion-controller: bbr
    udp-relay-mode: native
    alpn:
      - h3"
        group_proxies="${group_proxies}
      - \"${hy2_name}\"
      - \"${tuic_name}\""
    fi

    cat << CLASH_YAML_EOF > "$out_file"
mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
ipv6: false

dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://doh.pub/dns-query
    - https://dns.alidns.com/dns-query
  fallback:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
  fallback-filter:
    geoip: true
    geoip-code: CN

proxies:
${proxy_block}

proxy-groups:
  - name: "🚀 节点选择"
    type: select
    proxies:
${group_proxies}
      - DIRECT

rules:
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - DOMAIN-SUFFIX,cn,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,🚀 节点选择
CLASH_YAML_EOF
}

sync_subscriptions() {
    if [[ "$SUB_ENABLED" != "true" || -z "$SUB_TOKEN" ]]; then
        return 0
    fi
    local token_dir="${SUB_DIR}/${SUB_TOKEN}"
    rm -rf "$SUB_DIR"
    mkdir -p "$token_dir"
    touch "${SUB_DIR}/index.html" "${token_dir}/index.html"

    while IFS='|' read -r uname uuid; do
        [[ -z "$uname" || -z "$uuid" ]] && continue
        local all_links
        all_links=$(build_vless_link "$uname" "$uuid")
        if [[ "$QUIC_ENABLED" == "true" ]]; then
            all_links="${all_links}"$'\n'"$(build_hy2_link "$uname" "$uuid")"
            all_links="${all_links}"$'\n'"$(build_tuic_link "$uname" "$uuid")"
        fi
        printf '%s' "$all_links" | base64 -w 0 > "${token_dir}/${uname}_base64.txt"
        generate_user_clash_yaml "$uname" "$uuid" "${token_dir}/${uname}_clash.yaml"
    done < <(list_users_raw)
}

setup_sub_service() {
    if ! command -v python3 &>/dev/null; then
        install_deps
    fi
    cat << SUB_SVC_EOF > /etc/systemd/system/vless-sub.service
[Unit]
Description=VLESS Subscription HTTP Server
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=${SUB_DIR}
ExecStart=/usr/bin/python3 -m http.server ${SUB_PORT} --bind 0.0.0.0
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
SUB_SVC_EOF
    systemctl daemon-reload
    systemctl enable vless-sub >/dev/null 2>&1
    systemctl restart vless-sub
}

print_user_subs() {
    local uname="$1"
    if [[ "$SUB_ENABLED" != "true" || -z "$SUB_TOKEN" ]]; then
        return
    fi
    local host="$SERVER_IP"
    [[ "$host" == *:* ]] && host="[${host}]"
    local base_url="http://${host}:${SUB_PORT}/${SUB_TOKEN}"
    echo -e "${GREEN}订阅地址 (精简分流规则):${PLAIN}"
    echo -e "  Clash/Mihomo: ${YELLOW}${base_url}/${uname}_clash.yaml${PLAIN}"
    echo -e "  通用 Base64 : ${YELLOW}${base_url}/${uname}_base64.txt${PLAIN}"
}

sub_management_menu() {
    if ! load_meta; then
        echo -e "${RED}尚未安装配置，请先执行安装！${PLAIN}"
        return
    fi

    while true; do
        local sub_status="${RED}未开启${PLAIN}"
        if [[ "$SUB_ENABLED" == "true" ]] && systemctl is-active --quiet vless-sub; then
            sub_status="${GREEN}运行中${PLAIN} (端口: ${SUB_PORT})"
        fi

        echo -e "\n${BLUE}================ 订阅服务管理 (精简规则) ================${PLAIN}"
        echo -e "当前状态: ${sub_status}"
        echo "1. 开启 / 重置订阅服务 (设置端口并生成安全 Token)"
        echo "2. 查看所有用户的订阅链接"
        echo "3. 立即刷新所有用户的订阅文件"
        echo "4. 关闭订阅服务"
        echo "0. 返回主菜单"
        read -rp "请选择 [0-4] (默认 0): " s_opt
        s_opt=${s_opt:-0}

        case "$s_opt" in
            1)
                read -rp "请输入订阅服务监听端口 [1024-65535] (默认 ${SUB_PORT}): " input_sub_port
                SUB_PORT=${input_sub_port:-$SUB_PORT}
                SUB_TOKEN=$(openssl rand -hex 8)
                SUB_ENABLED="true"
                save_meta
                sync_subscriptions
                open_firewall_port "$SUB_PORT" "tcp"
                setup_sub_service
                sleep 1
                if systemctl is-active --quiet vless-sub; then
                    echo -e "${GREEN}订阅服务启动成功！如云厂商有外部安全组，请放行 TCP ${SUB_PORT} 端口。${PLAIN}\n"
                    while IFS='|' read -r uname uuid; do
                        echo -e "${BLUE}用户: ${GREEN}${uname}${PLAIN}"
                        print_user_subs "$uname"
                    done < <(list_users_raw)
                else
                    echo -e "${RED}订阅服务启动失败，请检查端口 ${SUB_PORT} 是否被占用！${PLAIN}"
                fi
                ;;
            2)
                if [[ "$SUB_ENABLED" != "true" ]]; then
                    echo -e "${YELLOW}订阅服务尚未开启，请先选择 1 开启。${PLAIN}"
                else
                    while IFS='|' read -r uname uuid; do
                        echo -e "\n${BLUE}用户: ${GREEN}${uname}${PLAIN}"
                        print_user_subs "$uname"
                    done < <(list_users_raw)
                fi
                ;;
            3)
                sync_subscriptions
                echo -e "${GREEN}已重新生成所有用户的订阅文件！${PLAIN}"
                ;;
            4)
                SUB_ENABLED="false"
                save_meta
                systemctl stop vless-sub 2>/dev/null || true
                systemctl disable vless-sub 2>/dev/null || true
                rm -rf "$SUB_DIR"
                echo -e "${YELLOW}订阅服务已关闭并清理。${PLAIN}"
                ;;
            0) break ;;
            *) echo -e "${RED}无效选项${PLAIN}" ;;
        esac
    done
}

# ======================== 安装主流程 ========================

install_flow() {
    install_deps
    echo -e "\n${BLUE}================ 选择部署内核 ================${PLAIN}"
    echo -e "1. ${GREEN}Xray-core${PLAIN}  (推荐：完整支持 VLESS + XHTTP + Reality + XMUX)"
    echo -e "2. ${YELLOW}sing-box${PLAIN}   (VLESS + Reality + Vision)"
    read -rp "请选择内核 [1-2] (默认 1): " core_choice
    core_choice=${core_choice:-1}

    systemctl stop vless-xray vless-singbox vless-quic 2>/dev/null || true
    systemctl disable vless-xray vless-singbox vless-quic 2>/dev/null || true

    if [[ "$core_choice" == "2" ]]; then
        CORE="sing-box"
        install_singbox_core || return 1
    else
        CORE="xray"
        install_xray_core || return 1
    fi

    read -rp "请输入 VLESS 监听端口 (TCP) [1-65535] (默认 443): " input_port
    PORT=${input_port:-443}

    select_sni_domain

    if [[ "$CORE" == "xray" ]]; then
        XHTTP_PATH="/$(openssl rand -hex 8)"
        XHTTP_MODE="auto"
        read -rp "是否在分享链接及订阅中开启 XMUX 参数？[Y/n] (默认 Y): " xmux_ans
        if [[ "$xmux_ans" =~ ^[Nn]$ ]]; then
            XMUX_ENABLED="false"
        else
            XMUX_ENABLED="true"
        fi
    else
        XHTTP_PATH=""
        XHTTP_MODE=""
        XMUX_ENABLED="false"
    fi

    read -rp "是否同时部署 Hysteria2 与 TUIC v5 (UDP 免域名自签证书)？[Y/n] (默认 Y): " quic_ans
    if [[ "$quic_ans" =~ ^[Nn]$ ]]; then
        QUIC_ENABLED="false"
    else
        QUIC_ENABLED="true"
        [[ ! -x "$SINGBOX_BIN" ]] && { install_singbox_core || return 1; }
        ensure_quic_service
        read -rp "请输入 Hysteria2 监听端口 (UDP) (默认 8443): " in_hy2
        HY2_PORT=${in_hy2:-8443}
        read -rp "请输入 TUIC v5 监听端口 (UDP) (默认 9443): " in_tuic
        TUIC_PORT=${in_tuic:-9443}
        generate_self_signed_cert
    fi

    generate_keys
    SERVER_IP=$(get_public_ip)
    read -rp "检测到本机公网 IP 为 [${SERVER_IP}]，直接回车确认或手动输入: " manual_ip
    [[ -n "$manual_ip" ]] && SERVER_IP="$manual_ip"

    local init_uuid init_name default_name
    init_uuid=$(generate_uuid)
    default_name=$(generate_username)
    read -rp "请输入首个用户名称 (回车默认随机: ${default_name}): " init_name
    init_name=$(echo "$init_name" | tr -d '[:space:]')
    init_name=${init_name:-$default_name}

    if [[ "$CORE" == "xray" ]]; then
        write_xray_config "$init_uuid" "$init_name"
    else
        write_singbox_config "$init_uuid" "$init_name"
    fi

    save_meta
    open_firewall_port "$PORT" "tcp"
    if [[ "$QUIC_ENABLED" == "true" ]]; then
        open_firewall_port "$HY2_PORT" "udp"
        open_firewall_port "$TUIC_PORT" "udp"
    fi
    restart_service
    sync_subscriptions

    echo -e "\n${GREEN}================ 部署完成 ================${PLAIN}"
    print_user_link "$init_name" "$init_uuid" "show_qr"
}

# ======================== 链接与二维码生成 ========================

build_vless_link() {
    local uname="$1"
    local uuid="$2"
    local host="$SERVER_IP"
    [[ "$host" == *:* ]] && host="[${host}]"

    local enc_remark
    enc_remark=$(url_encode "VLESS-${uname}")

    if [[ "$CORE" == "xray" ]]; then
        local enc_path link
        enc_path=$(url_encode "$XHTTP_PATH")
        link="vless://${uuid}@${host}:${PORT}?encryption=none&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=xhttp&path=${enc_path}&mode=${XHTTP_MODE}"
        if [[ "$XMUX_ENABLED" == "true" ]]; then
            local xmux_json enc_extra
            xmux_json='{"xmux":{"maxConcurrency":"16-32","maxConnections":0,"cMaxReuseTimes":0,"hMaxRequestTimes":"600-900","hMaxReusableSecs":"1800-3000","hKeepAlivePeriod":0}}'
            enc_extra=$(url_encode "$xmux_json")
            link="${link}&extra=${enc_extra}"
        fi
        echo "${link}#${enc_remark}"
    else
        echo "vless://${uuid}@${host}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp#${enc_remark}"
    fi
}

build_hy2_link() {
    local uname="$1"
    local uuid="$2"
    local host="$SERVER_IP"
    [[ "$host" == *:* ]] && host="[${host}]"
    local enc_remark
    enc_remark=$(url_encode "Hy2-${uname}")
    echo "hysteria2://${uuid}@${host}:${HY2_PORT}?sni=${SNI}&insecure=1#${enc_remark}"
}

build_tuic_link() {
    local uname="$1"
    local uuid="$2"
    local host="$SERVER_IP"
    [[ "$host" == *:* ]] && host="[${host}]"
    local enc_remark
    enc_remark=$(url_encode "TUIC-${uname}")
    echo "tuic://${uuid}:${uuid}@${host}:${TUIC_PORT}?congestion_control=bbr&alpn=h3&sni=${SNI}&udp_relay_mode=native&allow_insecure=1#${enc_remark}"
}

print_user_link() {
    local uname="$1"
    local uuid="$2"
    local show_qr="$3"
    local vless_link hy2_link tuic_link
    vless_link=$(build_vless_link "$uname" "$uuid")

    echo -e "${BLUE}--------------------------------------------------${PLAIN}"
    echo -e "用户名称: ${GREEN}${uname}${PLAIN} | UUID: ${YELLOW}${uuid}${PLAIN}"
    echo -e "VLESS   : ${CORE} | TCP ${PORT} | SNI: ${SNI}"
    [[ "$QUIC_ENABLED" == "true" ]] && echo -e "QUIC    : Hysteria2 (UDP ${HY2_PORT}) | TUIC v5 (UDP ${TUIC_PORT})"

    echo -e "\n${GREEN}[VLESS 链接]${PLAIN}"
    echo -e "${vless_link}"

    if [[ "$QUIC_ENABLED" == "true" ]]; then
        hy2_link=$(build_hy2_link "$uname" "$uuid")
        tuic_link=$(build_tuic_link "$uname" "$uuid")
        echo -e "\n${GREEN}[Hysteria2 链接]${PLAIN}"
        echo -e "${hy2_link}"
        echo -e "\n${GREEN}[TUIC v5 链接]${PLAIN}"
        echo -e "${tuic_link}"
    fi
    echo ""

    print_user_subs "$uname"

    if [[ "$show_qr" == "show_qr" ]] && command -v qrencode &>/dev/null; then
        echo -e "\n${GREEN}================ VLESS 二维码 ================${PLAIN}"
        qrencode -t ANSIUTF8 "$vless_link"

        if [[ "$QUIC_ENABLED" == "true" ]]; then
            echo -e "\n${GREEN}============== Hysteria2 二维码 ==============${PLAIN}"
            qrencode -t ANSIUTF8 "$hy2_link"
            echo -e "\n${GREEN}=============== TUIC v5 二维码 ===============${PLAIN}"
            qrencode -t ANSIUTF8 "$tuic_link"
        fi

        if [[ "$SUB_ENABLED" == "true" && -n "$SUB_TOKEN" ]]; then
            local host="$SERVER_IP"
            [[ "$host" == *:* ]] && host="[${host}]"
            local clash_url="http://${host}:${SUB_PORT}/${SUB_TOKEN}/${uname}_clash.yaml"
            echo -e "\n${GREEN}=========== Clash/Mihomo 订阅二维码 ===========${PLAIN}"
            qrencode -t ANSIUTF8 "$clash_url"
        fi
    fi
}

# ======================== 多用户管理 ========================

list_users_raw() {
    if [[ "$CORE" == "xray" ]]; then
        jq -r '.inbounds[0].settings.clients[] | "\(.email // "unnamed")|\(.id)"' "$XRAY_CONF"
    else
        jq -r '.inbounds[0].users[] | "\(.name // "unnamed")|\(.uuid)"' "$SINGBOX_CONF"
    fi
}

user_management_menu() {
    if ! load_meta; then
        echo -e "${RED}尚未安装配置，请先执行安装！${PLAIN}"
        return
    fi

    while true; do
        echo -e "\n${BLUE}================ 用户管理 (${CORE}) ================${PLAIN}"
        echo "1. 查看所有用户及分享/订阅链接"
        echo "2. 添加新用户"
        echo "3. 删除用户"
        echo "4. 查看指定用户二维码 (含所有已配置协议)"
        echo "0. 返回主菜单"
        read -rp "请选择 [0-4] (默认 0): " u_opt
        u_opt=${u_opt:-0}

        case "$u_opt" in
            1)
                local idx=1
                while IFS='|' read -r uname uuid; do
                    echo -e "\n${YELLOW}[#${idx}]${PLAIN}"
                    print_user_link "$uname" "$uuid" "no_qr"
                    ((idx++))
                done < <(list_users_raw)
                ;;
            2)
                local default_name new_name
                default_name=$(generate_username)
                read -rp "请输入新用户名称 (回车默认随机: ${default_name}): " new_name
                new_name=$(echo "$new_name" | tr -d '[:space:]')
                new_name=${new_name:-$default_name}

                local new_uuid
                new_uuid=$(generate_uuid)
                read -rp "自动生成 UUID [${new_uuid}]，回车确认或手动输入: " custom_uuid
                [[ -n "$custom_uuid" ]] && new_uuid="$custom_uuid"

                if [[ "$CORE" == "xray" ]]; then
                    jq --arg id "$new_uuid" --arg email "$new_name" \
                        '.inbounds[0].settings.clients += [{"id": $id, "email": $email}]' \
                        "$XRAY_CONF" > "${XRAY_CONF}.tmp" && mv "${XRAY_CONF}.tmp" "$XRAY_CONF"
                else
                    jq --arg uuid "$new_uuid" --arg name "$new_name" \
                        '.inbounds[0].users += [{"name": $name, "uuid": $uuid, "flow": "xtls-rprx-vision"}]' \
                        "$SINGBOX_CONF" > "${SINGBOX_CONF}.tmp" && mv "${SINGBOX_CONF}.tmp" "$SINGBOX_CONF"
                fi
                restart_service
                sync_subscriptions
                print_user_link "$new_name" "$new_uuid" "show_qr"
                ;;
            3)
                local users=()
                while IFS= read -r line; do
                    users+=("$line")
                done < <(list_users_raw)

                if [[ ${#users[@]} -le 1 ]]; then
                    echo -e "${YELLOW}当前仅剩 1 个用户，不允许删除最后一个用户。${PLAIN}"
                    continue
                fi

                echo -e "\n当前用户列表："
                for i in "${!users[@]}"; do
                    IFS='|' read -r uname uuid <<< "${users[$i]}"
                    echo -e "  $((i+1)). ${GREEN}${uname}${PLAIN} (${uuid})"
                done
                read -rp "请输入要删除的用户序号 [1-${#users[@]}] (输入 0 取消): " del_idx
                del_idx=${del_idx:-0}
                if [[ "$del_idx" =~ ^[0-9]+$ ]] && (( del_idx >= 1 && del_idx <= ${#users[@]} )); then
                    IFS='|' read -r del_name del_uuid <<< "${users[$((del_idx-1))]}"
                    if [[ "$CORE" == "xray" ]]; then
                        jq --arg id "$del_uuid" \
                            '.inbounds[0].settings.clients |= map(select(.id != $id))' \
                            "$XRAY_CONF" > "${XRAY_CONF}.tmp" && mv "${XRAY_CONF}.tmp" "$XRAY_CONF"
                    else
                        jq --arg uuid "$del_uuid" \
                            '.inbounds[0].users |= map(select(.uuid != $uuid))' \
                            "$SINGBOX_CONF" > "${SINGBOX_CONF}.tmp" && mv "${SINGBOX_CONF}.tmp" "$SINGBOX_CONF"
                    fi
                    echo -e "${GREEN}已删除用户: ${del_name}${PLAIN}"
                    restart_service
                    sync_subscriptions
                fi
                ;;
            4)
                local users=()
                while IFS= read -r line; do
                    users+=("$line")
                done < <(list_users_raw)

                for i in "${!users[@]}"; do
                    IFS='|' read -r uname uuid <<< "${users[$i]}"
                    echo -e "  $((i+1)). ${GREEN}${uname}${PLAIN} (${uuid})"
                done
                read -rp "请选择要展示二维码的用户序号 (默认 0 返回): " q_idx
                q_idx=${q_idx:-0}
                if [[ "$q_idx" =~ ^[0-9]+$ ]] && (( q_idx >= 1 && q_idx <= ${#users[@]} )); then
                    IFS='|' read -r uname uuid <<< "${users[$((q_idx-1))]}"
                    print_user_link "$uname" "$uuid" "show_qr"
                fi
                ;;
            0) break ;;
            *) echo -e "${RED}无效选项${PLAIN}" ;;
        esac
    done
}

# ======================== BBR 加速管理 ========================

bbr_management() {
    local cur_cc cur_qdisc kernel_ver
    cur_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "未知")
    cur_qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "未知")
    kernel_ver=$(uname -r)

    echo -e "\n${BLUE}================ BBR 加速管理 ================${PLAIN}"
    echo -e "当前内核版本: ${YELLOW}${kernel_ver}${PLAIN}"
    echo -e "当前拥塞控制: ${GREEN}${cur_cc}${PLAIN}"
    echo -e "当前队列算法: ${GREEN}${cur_qdisc}${PLAIN}"
    echo "----------------------------------------------"
    echo "1. 一键开启 BBR + FQ 加速"
    echo "0. 返回主菜单"
    read -rp "请选择 [0-1] (默认 0): " bbr_opt
    bbr_opt=${bbr_opt:-0}

    if [[ "$bbr_opt" == "1" ]]; then
        modprobe tcp_bbr 2>/dev/null || true
        cat << BBR_EOF > /etc/sysctl.d/99-vless-bbr.conf
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
BBR_EOF
        sysctl --system >/dev/null 2>&1
        cur_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
        cur_qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null)
        if [[ "$cur_cc" == "bbr" ]]; then
            echo -e "${GREEN}BBR + FQ 开启成功！(当前: ${cur_cc} / ${cur_qdisc})${PLAIN}"
        else
            echo -e "${RED}BBR 开启失败，可能是当前 VPS 内核版本低于 4.9 或为 OpenVZ/LXC 虚拟化。${PLAIN}"
        fi
    fi
}

# ======================== 修改配置 / 更新 / 卸载 ========================

change_sni_or_port() {
    if ! load_meta; then
        echo -e "${RED}尚未安装配置！${PLAIN}"
        return
    fi

    echo -e "\n${BLUE}================ 修改配置 ================${PLAIN}"
    echo "1. 重新检测并更换伪装域名 (SNI)"
    echo "2. 修改 VLESS 监听端口 (当前: ${PORT})"
    [[ "$CORE" == "xray" ]] && echo "3. 切换 XMUX 开关 (当前: ${XMUX_ENABLED})"
    echo "0. 返回主菜单"
    read -rp "请选择 (默认 0): " mod_opt
    mod_opt=${mod_opt:-0}

    case "$mod_opt" in
        1)
            select_sni_domain
            if [[ "$CORE" == "xray" ]]; then
                jq --arg sni "$SNI" --arg target "${SNI}:443" \
                    '.inbounds[0].streamSettings.realitySettings.target = $target | .inbounds[0].streamSettings.realitySettings.serverNames = [$sni]' \
                    "$XRAY_CONF" > "${XRAY_CONF}.tmp" && mv "${XRAY_CONF}.tmp" "$XRAY_CONF"
            else
                jq --arg sni "$SNI" \
                    '.inbounds[0].tls.server_name = $sni | .inbounds[0].tls.reality.handshake.server = $sni' \
                    "$SINGBOX_CONF" > "${SINGBOX_CONF}.tmp" && mv "${SINGBOX_CONF}.tmp" "$SINGBOX_CONF"
            fi
            [[ "$QUIC_ENABLED" == "true" ]] && generate_self_signed_cert
            save_meta
            restart_service
            sync_subscriptions
            ;;
        2)
            read -rp "请输入新的 VLESS 监听端口 (当前 ${PORT}): " new_port
            if [[ "$new_port" =~ ^[0-9]+$ ]] && (( new_port >= 1 && new_port <= 65535 )); then
                PORT="$new_port"
                if [[ "$CORE" == "xray" ]]; then
                    jq --argjson p "$PORT" '.inbounds[0].port = $p' "$XRAY_CONF" > "${XRAY_CONF}.tmp" && mv "${XRAY_CONF}.tmp" "$XRAY_CONF"
                else
                    jq --argjson p "$PORT" '.inbounds[0].listen_port = $p' "$SINGBOX_CONF" > "${SINGBOX_CONF}.tmp" && mv "${SINGBOX_CONF}.tmp" "$SINGBOX_CONF"
                fi
                save_meta
                open_firewall_port "$PORT" "tcp"
                restart_service
                sync_subscriptions
            else
                echo -e "${RED}端口无效！${PLAIN}"
            fi
            ;;
        3)
            if [[ "$CORE" == "xray" ]]; then
                [[ "$XMUX_ENABLED" == "true" ]] && XMUX_ENABLED="false" || XMUX_ENABLED="true"
                save_meta
                sync_subscriptions
                echo -e "${GREEN}已切换 XMUX 状态为: ${XMUX_ENABLED}（已同步更新订阅）${PLAIN}"
            fi
            ;;
        0) return ;;
    esac
}

update_core() {
    if ! load_meta; then
        echo -e "${RED}尚未安装配置！${PLAIN}"
        return
    fi
    [[ "$CORE" == "xray" ]] && install_xray_core
    [[ "$CORE" == "sing-box" || "$QUIC_ENABLED" == "true" ]] && install_singbox_core
    restart_service
}

uninstall_all() {
    echo -e "\n${RED}警告：此操作将停止并删除所有代理服务、订阅服务、内核文件及用户配置！${PLAIN}"
    read -rp "确定要彻底卸载吗？[y/N]: " confirm
    [[ ! "$confirm" =~ ^[Yy]$ ]] && return
    systemctl stop vless-xray vless-singbox vless-quic vless-sub 2>/dev/null || true
    systemctl disable vless-xray vless-singbox vless-quic vless-sub 2>/dev/null || true
    rm -f /etc/systemd/system/vless-xray.service /etc/systemd/system/vless-singbox.service /etc/systemd/system/vless-quic.service /etc/systemd/system/vless-sub.service
    systemctl daemon-reload
    rm -rf "$WORK_DIR" "$XRAY_BIN" "$SINGBOX_BIN" /usr/local/share/xray "$SHORTCUT"
    echo -e "${GREEN}已彻底卸载完成！${PLAIN}"
    exit 0
}

# ======================== 主菜单 ========================

show_status_banner() {
    local status_str="${RED}未安装${PLAIN}"
    local quic_str="${YELLOW}未开启${PLAIN}"
    local sub_str="${YELLOW}未开启${PLAIN}"
    local bbr_str
    bbr_str=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "未知")

    if load_meta; then
        local svc
        svc=$(get_service_name)
        if systemctl is-active --quiet "$svc"; then
            status_str="${GREEN}运行中${PLAIN} (${CORE} | TCP:${PORT} | SNI:${SNI})"
        else
            status_str="${YELLOW}已停止${PLAIN} (${CORE})"
        fi
        if [[ "$QUIC_ENABLED" == "true" ]]; then
            if systemctl is-active --quiet vless-quic; then
                quic_str="${GREEN}运行中${PLAIN} (Hy2:${HY2_PORT} / TUIC:${TUIC_PORT} UDP)"
            else
                quic_str="${RED}已停止${PLAIN}"
            fi
        fi
        if [[ "$SUB_ENABLED" == "true" ]] && systemctl is-active --quiet vless-sub; then
            sub_str="${GREEN}运行中${PLAIN} (TCP:${SUB_PORT})"
        fi
    fi

    echo -e "\n${BLUE}======================================================${PLAIN}"
    echo -e "   VLESS + Hy2 + TUIC 管理脚本 (快捷命令: ${GREEN}xmgr${PLAIN})"
    echo -e "${BLUE}======================================================${PLAIN}"
    echo -e " VLESS 服务: ${status_str}"
    echo -e " QUIC  服务: ${quic_str}"
    echo -e " 订阅  服务: ${sub_str}"
    echo -e " 加速  状态: ${GREEN}${bbr_str}${PLAIN}"
    echo -e "${BLUE}------------------------------------------------------${PLAIN}"
}

main_menu() {
    check_root
    install_shortcut

    while true; do
        show_status_banner
        echo " 1. 安装 / 切换内核 (VLESS + Hy2 + TUIC)"
        echo " 2. 用户管理 (查看链接 / 添加 / 删除 / 二维码)"
        echo " 3. 订阅管理 (开启精简规则订阅 / 查看订阅地址)"
        echo " 4. 修改伪装域名 (SNI) / 端口 / XMUX 开关"
        echo " 5. 开启 / 查看 BBR 加速"
        echo " 6. 重启服务"
        echo " 7. 停止服务"
        echo " 8. 查看实时运行日志"
        echo " 9. 更新内核到最新版"
        echo "10. 彻底卸载"
        echo " 0. 退出脚本"
        echo -e "${BLUE}------------------------------------------------------${PLAIN}"
        read -rp "请输入选项 [0-10] (默认 0): " choice
        choice=${choice:-0}

        case "$choice" in
            1) install_flow ;;
            2) user_management_menu ;;
            3) sub_management_menu ;;
            4) change_sni_or_port ;;
            5) bbr_management ;;
            6) load_meta && restart_service || echo -e "${RED}尚未安装${PLAIN}" ;;
            7) load_meta && systemctl stop "$(get_service_name)" vless-quic 2>/dev/null && echo -e "${YELLOW}服务已停止${PLAIN}" || echo -e "${RED}尚未安装${PLAIN}" ;;
            8) load_meta && journalctl -u "$(get_service_name)" -u vless-quic -n 50 --no-pager || echo -e "${RED}尚未安装${PLAIN}" ;;
            9) update_core ;;
            10) uninstall_all ;;
            0) exit 0 ;;
            *) echo -e "${RED}无效输入，请输入 0-10${PLAIN}" ;;
        esac
    done
}

main_menu