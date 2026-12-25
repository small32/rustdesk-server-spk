#!/bin/sh
set -u

PKG_VAR="${PKG_VAR:-${SYNOPKG_PKGVAR:-/var/packages/rustdesk-server/var}}"
PKG_DEST="${PKG_DEST:-${SYNOPKG_PKGDEST:-/var/packages/rustdesk-server/target}}"
CONF="${PKG_VAR}/rustdesk-server.conf"
PUB_KEY="${PKG_VAR}/id_ed25519.pub"
OUT="${PKG_DEST}/ui/status.html"

get_conf() {
    [ -f "${CONF}" ] || return 0
    sed -n "s/^$1=//p" "${CONF}" | head -1 | tr -d '\r'
}

html_escape() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

DOMAIN=$(get_conf DOMAIN | html_escape)
HBBS_PORT=$(get_conf HBBS_PORT)
HBBR_PORT=$(get_conf HBBR_PORT)
BIND=$(get_conf BIND | html_escape)
KEY=$(get_conf KEY)
ENCRYPTED_ONLY=$(get_conf ENCRYPTED_ONLY)

case "${HBBS_PORT}" in ''|*[!0-9]*) HBBS_PORT=21116 ;; esac
case "${HBBR_PORT}" in ''|*[!0-9]*) HBBR_PORT=21117 ;; esac
HBBS_NAT_PORT=$((HBBS_PORT - 1))
HBBS_WS_PORT=$((HBBS_PORT + 2))
HBBR_WS_PORT=$((HBBR_PORT + 2))

PUBLIC_KEY=""
if [ -f "${PUB_KEY}" ]; then
    PUBLIC_KEY=$(cat "${PUB_KEY}" | tr -d '\r\n' | html_escape)
fi

DERIVED_PUB=""
if [ -n "${KEY}" ]; then
    tmp_key=$(mktemp)
    if printf '%s' "${KEY}" | base64 -d > "${tmp_key}" 2>/dev/null || \
       printf '%s' "${KEY}" | base64 -D > "${tmp_key}" 2>/dev/null; then
        if [ "$(wc -c < "${tmp_key}" | tr -d ' ')" -eq 64 ]; then
            DERIVED_PUB=$(tail -c 32 "${tmp_key}" | base64 | tr -d '\r\n' | html_escape)
        fi
    fi
    rm -f "${tmp_key}"
fi

if [ -n "${KEY}" ]; then
    CLIENT_KEY=$(printf '%s' "${KEY}" | html_escape)
    KEY_DESC="已启用安装时填入的自定义 KEY（hbbs 与 hbbr 使用相同密钥）"
else
    CLIENT_KEY="${PUBLIC_KEY}"
    if [ "${ENCRYPTED_ONLY}" = "1" ]; then
        KEY_DESC="已启用密钥校验（首次启动时自动生成共享密钥对）"
    else
        KEY_DESC="开源默认模式：hbbs 自动生成密钥，hbbr 不校验密钥"
    fi
fi

CLIENT_ID="${DOMAIN:-NAS_IP}"
CLIENT_RELAY="${DOMAIN:-NAS_IP}:${HBBR_PORT}"
if [ "${HBBS_PORT}" != "21116" ]; then
    CLIENT_ID="${CLIENT_ID}:${HBBS_PORT}"
fi
CLIENT_ID=$(printf '%s' "${CLIENT_ID}" | html_escape)
CLIENT_RELAY=$(printf '%s' "${CLIENT_RELAY}" | html_escape)

mkdir -p "${PKG_DEST}/ui"
cat > "${OUT}" <<EOF
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>RustDesk Server 状态</title>
<style>
* { box-sizing: border-box; }
body { margin: 0; padding: 18px; background: linear-gradient(180deg,#d6ecff,#bcdfff); color:#1d3a52; font:13px/1.5 "PingFang SC","Microsoft YaHei",-apple-system,sans-serif; }
.wrap { max-width:760px; margin:0 auto; }
h1 { text-align:center; font-size:18px; margin:0 0 14px; color:#21415b; }
.grid { display:grid; grid-template-columns:1fr 1fr; gap:12px; }
.panel { background:rgba(255,255,255,.45); border:1px solid #9ec8e8; border-radius:8px; padding:10px 14px; margin-bottom:12px; }
.title { text-align:center; font-size:14px; font-weight:700; margin:0 0 8px; color:#21415b; }
.row { display:flex; justify-content:space-between; gap:10px; padding:4px 0; border-bottom:1px solid rgba(158,200,232,.5); }
.row:last-child { border-bottom:none; }
.label { color:#4d708a; }
.value { font-family:ui-monospace,SFMono-Regular,Menlo,monospace; font-weight:600; text-align:right; word-break:break-all; }
.note { font-size:12px; color:#4d708a; margin:6px 0 0; }
.code { background:#fff; border:1px solid #b7d6ec; border-radius:5px; padding:8px 10px; font-family:ui-monospace,SFMono-Regular,Menlo,monospace; word-break:break-all; }
@media (max-width:640px){ .grid{ grid-template-columns:1fr; } }
</style>
</head>
<body>
<div class="wrap">
<h1>RustDesk Server 只读状态</h1>

<div class="panel">
  <div class="title">客户端填写参数</div>
  <div class="row"><span class="label">ID 服务器</span><span class="value">${CLIENT_ID}</span></div>
  <div class="row"><span class="label">中继服务器</span><span class="value">${CLIENT_RELAY}</span></div>
  <div class="row"><span class="label">API 服务器</span><span class="value">留空（开源版不需要）</span></div>
  <div class="row"><span class="label">Key</span><span class="value">${CLIENT_KEY:-等待 hbbs 首次启动生成}</span></div>
  <p class="note">把上面四项填入 RustDesk 客户端「设置 → 网络 → ID/中继服务器」，保存后重启客户端。Key 填的是公钥，不是私钥。</p>
EOF
if [ -n "${DERIVED_PUB}" ]; then
    cat >> "${OUT}" <<EOF
  <p class="note">安装时填入的是 64 字节私钥，客户端请填派生公钥：<span class="value">${DERIVED_PUB}</span></p>
EOF
fi
cat >> "${OUT}" <<EOF
</div>

<div class="grid">
  <div>
    <div class="panel">
      <div class="title">ID 注册服务器（hbbs）</div>
      <div class="row"><span class="label">ID 服务端口</span><span class="value">${HBBS_PORT}</span></div>
      <div class="row"><span class="label">NAT 类型测试端口</span><span class="value">${HBBS_NAT_PORT}</span></div>
      <div class="row"><span class="label">WEB 客户端支持端口</span><span class="value">${HBBS_WS_PORT}</span></div>
    </div>
    <div class="panel">
      <div class="title">中继服务器（hbbr）</div>
      <div class="row"><span class="label">中继服务端口</span><span class="value">${HBBR_PORT}</span></div>
      <div class="row"><span class="label">WEB 客户端支持端口</span><span class="value">${HBBR_WS_PORT}</span></div>
    </div>
  </div>
  <div>
    <div class="panel">
      <div class="title">KEY 与网络</div>
      <div class="row"><span class="label">密钥模式</span><span class="value">${KEY_DESC}</span></div>
      <div class="row"><span class="label">域名或 IP</span><span class="value">${DOMAIN:-未设置（客户端自行填写 NAS 地址）}</span></div>
      <div class="row"><span class="label">绑定 IP</span><span class="value">${BIND:-所有网卡}</span></div>
    </div>
    <div class="panel">
      <div class="title">防火墙需放行</div>
      <div class="code">TCP ${HBBS_NAT_PORT}, ${HBBS_PORT}, ${HBBR_PORT}
UDP ${HBBS_PORT}
Web 客户端另需 TCP ${HBBS_WS_PORT}, ${HBBR_WS_PORT}</div>
    </div>
  </div>
</div>

<p class="note">此页面只读，由 DSM 内置界面提供，不额外开放端口。如需修改配置，请编辑 /var/packages/rustdesk-server/var/rustdesk-server.conf 后重启套件；公钥文件为 /var/packages/rustdesk-server/var/id_ed25519.pub。</p>
</div>
</body>
</html>
EOF
chmod 0644 "${OUT}"
