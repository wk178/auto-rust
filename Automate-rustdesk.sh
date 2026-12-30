#!/usr/bin/env bash
# Automate-rustdesk.sh — RustDesk 卡密服务器傻瓜式自动配置（最终正常版 v1.1.1）
#
# 适用：全新 Ubuntu 22.04/24.04 或 Debian 12 服务器，域名 A 记录已指向本机。
# 流程：先在 Dockge 用 rustdesk-dockge.yaml 部署堆栈（域名换成你的），
#       然后 SSH 执行本脚本：  sudo bash Automate-rustdesk.sh
#       脚本会让你输入域名（或公网 IP），自动检查前面的部署，
#       差什么补什么：Docker、容器、nginx、HTTPS 证书、自动续期、防火墙，
#       最后逐项验收并给出结果表。可重复运行（幂等）。
#
# 可选参数：
#   --domain <域名或IP>   不交互直接指定
#   --email  <邮箱>       Let's Encrypt 通知邮箱（可空）
#   --check-only          只检查不修改
#   --yes                 跳过确认提示
#
# 快捷命令：脚本首次运行会自动安装 `rust` 命令到 /usr/local/bin/rust，
#           以后 SSH 里敲 `rust` 就重新拉最新版脚本运行（断网时跑本地副本）。
#
# 注意：输入公网 IP 时无法申请域名证书，只能配 HTTP 反代，不算完整正常版；
#       要 HTTPS + Web Client 正常，必须用已解析的域名（Cloudflare 须灰云）。
set -u

DOMAIN=""
EMAIL=""
CHECK_ONLY=0
ASSUME_YES=0
FAIL=0
WARN=0
RESULTS=""

while [ $# -gt 0 ]; do
  case "$1" in
    --domain) DOMAIN="${2:-}"; shift 2 ;;
    --email)  EMAIL="${2:-}";  shift 2 ;;
    --check-only) CHECK_ONLY=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $1（--help 看用法）"; exit 2 ;;
  esac
done

say()  { printf '\n== %s ==\n' "$*"; }
ok()   { printf '  [OK]   %s\n' "$*"; RESULTS="${RESULTS}OK|$*\n"; }
warn() { printf '  [提醒] %s\n' "$*"; WARN=$((WARN+1)); RESULTS="${RESULTS}WARN|$*\n"; }
bad()  { printf '  [失败] %s\n' "$*"; FAIL=$((FAIL+1)); RESULTS="${RESULTS}FAIL|$*\n"; }
info() { printf '  %s\n' "$*"; }

# ---------- 0. root ----------
if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E bash "$0" "$@"
  fi
  echo "请用 root 运行：sudo bash Automate-rustdesk.sh"; exit 1
fi

# ---------- 0.5 安装快捷命令 rust ----------
install_shortcut() {
  [ "$CHECK_ONLY" -eq 1 ] && return 0
  mkdir -p /usr/local/lib/auto-rust /usr/local/bin
  # 保存一份本地副本（断网兜底）；$0 不是文件时从 GitHub 拉
  if [ -f "$0" ]; then
    cp -f "$0" /usr/local/lib/auto-rust/Automate-rustdesk.sh 2>/dev/null || true
  fi
  if [ ! -s /usr/local/lib/auto-rust/Automate-rustdesk.sh ]; then
    curl -fsSL https://raw.githubusercontent.com/wk178/auto-rust/main/Automate-rustdesk.sh \
      -o /usr/local/lib/auto-rust/Automate-rustdesk.sh 2>/dev/null || true
  fi
  cat > /usr/local/bin/rust <<'RUST_EOF'
#!/usr/bin/env bash
# rust — 重新运行 Automate-rustdesk.sh（优先拉 GitHub 最新版，断网跑本地副本）
TMP=$(mktemp /tmp/Automate-rustdesk.XXXXXX.sh)
if curl -fsSL --max-time 20 https://raw.githubusercontent.com/wk178/auto-rust/main/Automate-rustdesk.sh -o "$TMP" && [ -s "$TMP" ]; then
  exec bash "$TMP" "$@"
fi
rm -f "$TMP"
echo "拉取最新版失败，运行本地副本 /usr/local/lib/auto-rust/Automate-rustdesk.sh"
exec bash /usr/local/lib/auto-rust/Automate-rustdesk.sh "$@"
RUST_EOF
  chmod +x /usr/local/bin/rust /usr/local/lib/auto-rust/Automate-rustdesk.sh 2>/dev/null || true
  # 清掉旧版快捷命令 at（只删我们装的，系统 /usr/bin/at 不动）
  if [ -f /usr/local/bin/at ] && grep -q 'Automate-rustdesk' /usr/local/bin/at 2>/dev/null; then
    rm -f /usr/local/bin/at
    info "旧快捷命令 at 已删除，改用 rust"
  fi
  hash -r 2>/dev/null || true
  info "快捷命令已安装：以后敲 rust 就重新运行本脚本"
}
install_shortcut

# ---------- 1. 输入域名 / IP ----------
if [ -z "$DOMAIN" ]; then
  printf '请输入域名（推荐，如 rustdesk.example.com）或公网 IP: '
  read -r DOMAIN
fi
# 去掉协议、路径、端口、空格
DOMAIN=$(printf '%s' "$DOMAIN" | sed -E 's#^[a-zA-Z]+://##; s#/.*$##; s#:[0-9]+$##; s#[[:space:]]##g')
if [ -z "$DOMAIN" ]; then echo "域名为空，退出。"; exit 2; fi

IS_IP=0
if printf '%s' "$DOMAIN" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then IS_IP=1; fi

if [ "$IS_IP" -eq 1 ]; then
  warn "你输入的是公网 IP：无法申请域名 HTTPS 证书，本次只配 HTTP 反代。"
  warn "要完整正常版（HTTPS 后台 + Web Client），请解析一个域名后用域名重跑本脚本。"
else
  if ! printf '%s' "$DOMAIN" | grep -Eq '^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$'; then
    echo "域名格式不对: $DOMAIN"; exit 2
  fi
fi

if [ "$CHECK_ONLY" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
  printf '将为 %s 自动检查并补齐配置（改 nginx/证书/防火墙，compose 不对会备份后修正）。继续？[Y/n] ' "$DOMAIN"
  read -r ans
  case "$ans" in n|N|no|NO) echo "已取消。"; exit 0 ;; esac
fi

export DEBIAN_FRONTEND=noninteractive

apt_install() {
  # apt_install pkg...
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "只检查模式：缺 $*（未安装）"; return 1; fi
  apt-get update -qq && apt-get install -y -qq "$@"
}

# ---------- 2. 基础工具 ----------
say "1/8 基础工具"
for cmd in curl ss dig; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    case "$cmd" in
      curl) apt_install curl ca-certificates ;;
      ss)   apt_install iproute2 ;;
      dig)  apt_install dnsutils ;;
    esac
  fi
done
command -v curl >/dev/null 2>&1 && ok "curl 就绪" || bad "curl 缺失"

# ---------- 3. Docker ----------
say "2/8 Docker"
if ! command -v docker >/dev/null 2>&1; then
  if [ "$CHECK_ONLY" -eq 1 ]; then
    bad "Docker 未安装"
  else
    info "未装 Docker，正在安装（官方脚本）..."
    curl -fsSL https://get.docker.com | sh
    systemctl enable --now docker
  fi
fi
if command -v docker >/dev/null 2>&1; then
  systemctl enable --now docker >/dev/null 2>&1 || true
  ok "Docker $(docker --version 2>/dev/null | awk '{print $3}' | tr -d ,)"
  docker compose version >/dev/null 2>&1 && ok "docker compose 插件就绪" || bad "docker compose 插件缺失"
else
  bad "Docker 不可用，后面无法继续"; printf '\n'; exit 1
fi

# ---------- 4. 容器检查 / 补齐 ----------
say "3/8 RustDesk 容器"

gen_compose() {
  # gen_compose <文件> <server目录> <api目录>
  cat > "$1" <<EOF
services:
  rustdesk:
    image: wecker166/rustdesk-server-card:v1.1.1
    container_name: rustdesk
    ports:
      - 127.0.0.1:21114:21114
      - 21115:21115
      - 21116:21116
      - 21116:21116/udp
      - 21117:21117
      - 127.0.0.1:21118:21118
      - 127.0.0.1:21119:21119
      - 21127:21127
      - 127.0.0.1:21129:21129
    environment:
      - RELAY=$DOMAIN:21117
      - ENCRYPTED_ONLY=1
      - MUST_LOGIN=Y
      - TZ=Asia/Shanghai
      - ADMIN_PASSWORD=admin
      - RUSTDESK_API_RUSTDESK_ID_SERVER=$DOMAIN:21116
      - RUSTDESK_API_RUSTDESK_RELAY_SERVER=$DOMAIN:21117
      - RUSTDESK_API_RUSTDESK_API_SERVER=https://$DOMAIN
      - RUSTDESK_API_RUSTDESK_WS_HOST=https://$DOMAIN
      - SINGLE_BANDWIDTH=10
      - TOTAL_BANDWIDTH=200
      - LIMIT_SPEED=3
      - DOWNGRADE_START_CHECK=900
      - DOWNGRADE_THRESHOLD=0.5
    volumes:
      - $2:/data
      - $3:/app/data
    restart: unless-stopped
    deploy:
      resources:
        limits:
          memory: 768M
EOF
}

find_compose() {
  # 从容器标签找 compose 文件；找不到再猜 Dockge 常见路径
  local wd cf
  wd=$(docker inspect rustdesk --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' 2>/dev/null)
  cf=$(docker inspect rustdesk --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}' 2>/dev/null)
  if [ -n "$cf" ] && [ -f "$cf" ]; then echo "$cf"; return; fi
  if [ -n "$wd" ] && [ -f "$wd/compose.yaml" ]; then echo "$wd/compose.yaml"; return; fi
  for p in /opt/dockge/stacks/rustdesk/compose.yaml \
           /home/docker/dockge/stacks/rustdesk/compose.yaml \
           "$HOME/dockge/stacks/rustdesk/compose.yaml" \
           /opt/rustdesk/compose.yaml; do
    [ -f "$p" ] && { echo "$p"; return; }
  done
  echo ""
}

mount_src() {
  docker inspect rustdesk --format "{{range .Mounts}}{{if eq .Destination \"$1\"}}{{.Source}}{{end}}{{end}}" 2>/dev/null
}

container_env() {
  docker inspect rustdesk --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null
}

if ! docker inspect rustdesk >/dev/null 2>&1; then
  warn "容器 rustdesk 不存在（Dockge 里还没部署或部署失败）"
  CF=$(find_compose)
  if [ -n "$CF" ]; then
    info "找到 compose 文件 $CF，直接启动..."
    [ "$CHECK_ONLY" -eq 0 ] && (cd "$(dirname "$CF")" && docker compose up -d)
  else
    info "没找到 compose，自动生成到 /opt/rustdesk/compose.yaml 并启动..."
    if [ "$CHECK_ONLY" -eq 0 ]; then
      mkdir -p /opt/rustdesk /home/ubuntu/Mydocker/rustdesk/server /home/ubuntu/Mydocker/rustdesk/api
      gen_compose /opt/rustdesk/compose.yaml /home/ubuntu/Mydocker/rustdesk/server /home/ubuntu/Mydocker/rustdesk/api
      (cd /opt/rustdesk && docker compose up -d)
    fi
  fi
fi

# 校验容器配置，不对就备份 compose 后按定版修正并重建（保留原数据目录）
check_and_fix_container() {
  docker inspect rustdesk >/dev/null 2>&1 || { bad "容器仍不存在"; return; }
  local env need_fix=0
  env=$(container_env)
  for kv in "MUST_LOGIN=Y" "ENCRYPTED_ONLY=1" "RELAY=$DOMAIN:21117" \
            "RUSTDESK_API_RUSTDESK_ID_SERVER=$DOMAIN:21116" \
            "RUSTDESK_API_RUSTDESK_RELAY_SERVER=$DOMAIN:21117" \
            "RUSTDESK_API_RUSTDESK_API_SERVER=https://$DOMAIN" \
            "RUSTDESK_API_RUSTDESK_WS_HOST=https://$DOMAIN"; do
    printf '%s\n' "$env" | grep -qx "$kv" || { warn "容器环境不对：缺 $kv"; need_fix=1; }
  done
  # 端口绑定：21114 必须只绑 127.0.0.1
  if docker port rustdesk 21114 2>/dev/null | grep -qv '^127.0.0.1:'; then
    warn "21114 不是只绑 127.0.0.1（后台本体裸奔公网）"; need_fix=1
  fi
  for p in 21115 21116 21117 21127; do
    docker port rustdesk "$p" >/dev/null 2>&1 || { warn "端口 $p 未映射"; need_fix=1; }
  done

  if [ "$need_fix" -eq 1 ]; then
    if [ "$CHECK_ONLY" -eq 1 ]; then bad "容器配置与定版不一致（只检查模式未修正）"; return; fi
    local cf srv api
    cf=$(find_compose)
    srv=$(mount_src /data);        [ -z "$srv" ] && srv=/home/ubuntu/Mydocker/rustdesk/server
    api=$(mount_src /app/data);    [ -z "$api" ] && api=/home/ubuntu/Mydocker/rustdesk/api
    if [ -z "$cf" ]; then cf=/opt/rustdesk/compose.yaml; mkdir -p /opt/rustdesk; fi
    if [ -f "$cf" ]; then cp -a "$cf" "$cf.bak-$(date +%Y%m%d-%H%M%S)"; info "原 compose 已备份"; fi
    mkdir -p "$srv" "$api"
    gen_compose "$cf" "$srv" "$api"
    info "已按定版修正 $cf（数据目录保留：$srv , $api），重建容器..."
    (cd "$(dirname "$cf")" && docker compose up -d --force-recreate)
  fi
}
check_and_fix_container

# 等 API 起来
info "等待 API 就绪（最多 90 秒）..."
VER=""
for i in $(seq 1 45); do
  VER=$(curl -s --max-time 3 http://127.0.0.1:21114/api/version 2>/dev/null)
  [ -n "$VER" ] && break
  sleep 2
done
if [ -n "$VER" ]; then ok "API 本机响应，版本 $VER"; else bad "API 127.0.0.1:21114 无响应，看 docker logs rustdesk"; fi
docker ps --filter name='^rustdesk$' --format '{{.Names}} {{.Status}}' | grep -q rustdesk \
  && ok "容器运行中" || bad "容器未运行"

# ---------- 5. DNS / 公网 IP ----------
say "4/8 域名解析"
PUBIP=$(curl -s --max-time 5 https://api.ipify.org 2>/dev/null || curl -s --max-time 5 https://ifconfig.me 2>/dev/null)
[ -n "$PUBIP" ] && info "本机公网 IP: $PUBIP" || warn "没查到本机公网 IP（出网可能受限）"
if [ "$IS_IP" -eq 0 ]; then
  DNSIP=$(dig +short "$DOMAIN" A 2>/dev/null | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' | head -n1)
  if [ -z "$DNSIP" ]; then
    bad "$DOMAIN 没有 A 记录解析结果，先去解析商加 A 记录指向 $PUBIP"
  elif [ -n "$PUBIP" ] && [ "$DNSIP" != "$PUBIP" ]; then
    warn "$DOMAIN 解析到 $DNSIP，与本机公网 IP $PUBIP 不一致"
    warn "若用了 Cloudflare，请改灰云（仅 DNS）；橙云代理会让 RustDesk 直连端口失效"
  else
    ok "$DOMAIN 解析正确（$DNSIP）"
  fi
fi

# ---------- 6. 防火墙 ----------
say "5/8 防火墙"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
  if [ "$CHECK_ONLY" -eq 0 ]; then
    for r in 80/tcp 443/tcp 21115/tcp 21116/tcp 21116/udp 21117/tcp 21127/tcp; do
      ufw allow "$r" >/dev/null 2>&1
    done
  fi
  ok "ufw 已放行 80/443/21115/21116(TCP+UDP)/21117/21127"
else
  info "ufw 未启用，跳过（云安全组仍须手动放行上述端口，脚本管不了那一层）"
fi
if command -v iptables >/dev/null 2>&1 && iptables -L DOCKER-USER -n 2>/dev/null | grep -q DROP; then
  warn "DOCKER-USER 链有 DROP 规则（多为面板「阻止外部访问」）：请在面板把 rustdesk 容器改「允许外部访问」，否则直连端口外网不通"
fi
warn "云厂商安全组请确认已放行：80/443/21115/21116(TCP+UDP)/21117/21127（脚本无法代改）"

# ---------- 7. nginx + HTTPS ----------
say "6/8 nginx + HTTPS"
if ! command -v nginx >/dev/null 2>&1; then apt_install nginx; fi
if [ "$IS_IP" -eq 0 ] && ! command -v certbot >/dev/null 2>&1; then apt_install certbot; fi
mkdir -p /var/www/html /etc/nginx/sites-available /etc/nginx/sites-enabled

SITE=/etc/nginx/sites-available/rustdesk-auto
# 处理同域名旧站点冲突：已是正确反代则保留，否则备份后移出 sites-enabled
for f in /etc/nginx/sites-enabled/*; do
  [ -e "$f" ] || continue
  [ "$(readlink -f "$f")" = "$SITE" ] && continue
  if grep -q "server_name[[:space:]]\+$DOMAIN" "$f" 2>/dev/null; then
    if grep -q '/ws/low-relay' "$f" && grep -q '127.0.0.1:21114' "$f"; then
      warn "已有同域名站点 $f 且反代正确，保留它，本脚本不覆盖"
      SITE=""
    else
      if [ "$CHECK_ONLY" -eq 0 ]; then
        cp -a "$(readlink -f "$f")" "$(readlink -f "$f").bak-$(date +%Y%m%d-%H%M%S)"
        rm -f "$f"
        warn "同域名旧站点 $f 反代不对，已备份并停用，改用本脚本配置"
      else
        warn "同域名旧站点 $f 反代不对（只检查模式未处理）"
      fi
    fi
  fi
done

write_http_site() {
  cat > "$SITE" <<EOF
# Automate-rustdesk.sh 生成，勿手改（重跑脚本会覆盖）
server {
    listen 80;
    server_name $DOMAIN;
    location /.well-known/acme-challenge/ { root /var/www/html; }
    location / { return 301 https://\$host\$request_uri; }
}
EOF
}

write_https_site() {
  cat >> "$SITE" <<EOF

server {
    listen 443 ssl;
    server_name $DOMAIN;
    ssl_certificate     /etc/letsencrypt/live/$DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$DOMAIN/privkey.pem;
    client_max_body_size 10m;

    location / {
        proxy_pass http://127.0.0.1:21114;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
    location /ws/id {
        proxy_pass http://127.0.0.1:21118;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
    }
    location /ws/relay {
        proxy_pass http://127.0.0.1:21119;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
    }
    location /ws/low-relay {
        proxy_pass http://127.0.0.1:21114;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
    }
}
EOF
}

write_ip_site() {
  cat > "$SITE" <<EOF
# Automate-rustdesk.sh 生成（IP 模式，无 HTTPS）
server {
    listen 80;
    server_name $DOMAIN;
    client_max_body_size 10m;
    location / {
        proxy_pass http://127.0.0.1:21114;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
    location /ws/id {
        proxy_pass http://127.0.0.1:21118;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
    }
    location /ws/relay {
        proxy_pass http://127.0.0.1:21119;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
    }
    location /ws/low-relay {
        proxy_pass http://127.0.0.1:21114;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 3600s;
    }
}
EOF
}

if [ -n "$SITE" ]; then
  if [ "$CHECK_ONLY" -eq 1 ]; then
    [ -f "$SITE" ] && ok "nginx 站点文件存在" || warn "nginx 站点未配置（只检查模式未写）"
  elif [ "$IS_IP" -eq 1 ]; then
    write_ip_site
    ln -sf "$SITE" /etc/nginx/sites-enabled/rustdesk-auto
    rm -f /etc/nginx/sites-enabled/default
    if nginx -t 2>/dev/null; then systemctl reload nginx || systemctl restart nginx; ok "nginx HTTP 反代已配置（IP 模式）"
    else bad "nginx 配置校验失败：nginx -t 看详情"; fi
  else
    write_http_site
    ln -sf "$SITE" /etc/nginx/sites-enabled/rustdesk-auto
    rm -f /etc/nginx/sites-enabled/default
    nginx -t 2>/dev/null && (systemctl reload nginx || systemctl restart nginx)
    if [ -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
      ok "证书已存在，跳过申请"
    else
      info "申请 Let's Encrypt 证书..."
      if [ -z "$EMAIL" ] && [ "$ASSUME_YES" -eq 0 ]; then
        printf '证书通知邮箱（可直接回车跳过）: '
        read -r EMAIL
      fi
      if [ -n "$EMAIL" ]; then
        certbot certonly --webroot -w /var/www/html -d "$DOMAIN" \
          --agree-tos -m "$EMAIL" --no-eff-email --non-interactive
      else
        certbot certonly --webroot -w /var/www/html -d "$DOMAIN" \
          --agree-tos --register-unsafely-without-email --non-interactive
      fi
    fi
    if [ -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
      write_https_site
      # 续期后自动 reload nginx
      mkdir -p /etc/letsencrypt/renewal-hooks/deploy
      printf '#!/bin/sh\nsystemctl reload nginx\n' > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
      chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
      systemctl enable --now certbot.timer >/dev/null 2>&1 || true
      if nginx -t 2>/dev/null; then
        systemctl reload nginx || systemctl restart nginx
        ok "HTTPS 已配置，证书自动续期已启用"
      else
        bad "nginx 配置校验失败：nginx -t 看详情"
      fi
    else
      bad "证书申请失败：查域名解析（灰云）、云安全组 80 是否放行，再重跑本脚本"
    fi
  fi
fi

# ---------- 8. 验收 ----------
say "7/8 验收"
SCHEME=https; [ "$IS_IP" -eq 1 ] && SCHEME=http
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null; }
wscode() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
    -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "$1" 2>/dev/null
}
# 本机经 nginx 验（绕开 DNS 缓存）：--resolve 指向 127.0.0.1
if [ "$IS_IP" -eq 0 ]; then
  R="--resolve $DOMAIN:443:127.0.0.1"
  V=$(curl -sk $R --max-time 10 "https://$DOMAIN/api/version" 2>/dev/null)
  [ -n "$V" ] && ok "https://$DOMAIN/api/version = $V" || bad "HTTPS API 无响应"
  C=$(curl -sk $R -o /dev/null -w '%{http_code}' --max-time 10 "https://$DOMAIN/_admin/" 2>/dev/null)
  [ "$C" = "200" ] && ok "后台 /_admin/ 200" || bad "后台 /_admin/ 返回 $C"
  C=$(curl -sk $R -o /dev/null -w '%{http_code}' --max-time 10 "https://$DOMAIN/webclient2/" 2>/dev/null)
  [ "$C" = "200" ] && ok "Web Client /webclient2/ 200" || bad "Web Client 返回 $C"
  for ep in /ws/relay /ws/low-relay; do
    C=$(curl -sk $R -o /dev/null -w '%{http_code}' --max-time 10 \
      -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
      -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
      "https://$DOMAIN$ep" 2>/dev/null)
    [ "$C" = "101" ] && ok "$ep WebSocket 101" || bad "$ep 返回 $C（期望 101）"
  done
else
  V=$(curl -s --max-time 10 "http://$DOMAIN/api/version" 2>/dev/null)
  [ -n "$V" ] && ok "http://$DOMAIN/api/version = $V" || bad "HTTP API 无响应"
fi
for p in 21115 21116 21117 21127; do
  ss -tln 2>/dev/null | grep -q ":$p " && ok "端口 $p 本机监听中" || bad "端口 $p 未监听"
done
ss -uln 2>/dev/null | grep -q ':21116 ' && ok "端口 21116/udp 监听中" || bad "端口 21116/udp 未监听"

# ---------- 9. 结果与后续 ----------
say "8/8 结果"
printf '%b' "$RESULTS" | while IFS='|' read -r st msg; do
  [ -n "$st" ] && printf '  %-4s %s\n' "$st" "$msg"
done
echo
if [ "$FAIL" -eq 0 ]; then
  echo "✅ 自动配置完成，服务器侧全部正常。"
else
  echo "❌ 有 $FAIL 项失败，按上面 [失败] 提示处理后重跑本脚本（可重复运行）。"
fi
cat <<EOF

还剩你手动做的（脚本代替不了）：
  1. 云安全组确认放行 80/443/21115/21116(TCP+UDP)/21117/21127
  2. 浏览器打开 $SCHEME://$DOMAIN/_admin/ ，admin/admin 登录，立刻改密码
  3. 后台「兑换中心」改文案与下载链接；「收款码」换成你自己的码（种子码别让客户扫）
  4. 生成一张测试卡注册账号，客户端登录后主动连接一次；Web Client 再连一次
  5. 备份数据目录（server + api 两个目录）并下载一份到自己电脑
  6. 以后重新运行脚本：SSH 里敲 rust
EOF
[ "$FAIL" -eq 0 ]
