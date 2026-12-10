#!/usr/bin/env bash
# install-slowdns-dnstt.sh - pasang module dnstt-server prebuilt dari payload
# KLMPK SlowDNS secara standalone (tanpa installer suite penuh).
#
# Binary: module/dnstt-server-linux-<arch>.gz (sha256 dipin di installer Klmpk:
#   amd64 92bc27daf9ad807decdbda7d6423375093f66d8e7827a7e94638e237915bc333
#   arm64 3d76fc0cabeb9134d64a68834f87b313622616341fed73905d6a6d6e87366a34 )
#
# Pakai:
#   SLOWDNS_NS_DOMAIN=tunnel.domain.com bash install-slowdns-dnstt.sh install
#   bash install-slowdns-dnstt.sh {install|uninstall|status|check|records|regen-key}
#   bash install-slowdns-dnstt.sh set-ns <domain-ns-baru>  (ganti NS + restart service)
#
# Env opsional:
#   SLOWDNS_TARGET_PORT=22     port SSH lokal tujuan tunnel (dropbear/sshd)
#   SLOWDNS_LISTEN_PORT=5300   port UDP dnstt-server (UDP 53 di-REDIRECT ke sini)
#   SLOWDNS_MTU=1232
set -euo pipefail

BIN_DIR="/usr/local/lib/sc-klmpk"
BIN="${BIN_DIR}/dnstt-server"
RULES="${BIN_DIR}/sc-slowdns-apply"
KEY_DIR="/etc/sc-klmpk/slowdns"
UNIT_FILE="/etc/systemd/system/sc-klmpk-slowdns.service"
STATE_FILE="/var/lib/sc-klmpk/slowdns.state"
SVC="sc-klmpk-slowdns.service"
USR="sc-klmpk-slowdns"
CHAIN="SCKLMPK_SLOWDNS"
PUBLIC_PORT="53"

LISTEN="${SLOWDNS_LISTEN_PORT:-5300}"
TARGET="${SLOWDNS_TARGET_PORT:-22}"
MTU="${SLOWDNS_MTU:-1232}"
NS="${SLOWDNS_NS_DOMAIN:-}"
# NS domain: env dulu, kalau kosong pakai yang tersimpan di /etc/xray/dns
# (sumber tunggal; dipakai records/check/status tanpa perlu env lagi).
[ -n "${NS}" ] || NS="$(tr -d '[:space:]' < /etc/xray/dns 2>/dev/null || true)"
SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
MOD_DIR="${SCRIPT_DIR}/module"

say()  { printf '%s\n' "$*"; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }

need_root() { [ "$(id -u)" = 0 ] || die "jalankan sebagai root"; }

arch_name() {
  case "$(uname -m)" in
    x86_64) echo amd64 ;;
    aarch64) echo arm64 ;;
    *) die "arsitektur $(uname -m) tidak didukung (amd64/arm64)" ;;
  esac
}

# ── aturan iptables: REDIRECT UDP 53 -> LISTEN (nat, chain khusus) ──────────
rules_apply() {
  command -v iptables >/dev/null 2>&1 || die "iptables tidak ada (apt install -y iptables)"
  iptables -t nat -nL "${CHAIN}" >/dev/null 2>&1 || iptables -t nat -N "${CHAIN}" || true
  iptables -t nat -F "${CHAIN}"
  iptables -t nat -A "${CHAIN}" -p udp --dport "${PUBLIC_PORT}" -j REDIRECT --to-ports "${LISTEN}"
  while iptables -t nat -C PREROUTING -j "${CHAIN}" 2>/dev/null; do
    iptables -t nat -D PREROUTING -j "${CHAIN}"
  done
  iptables -t nat -I PREROUTING 1 -j "${CHAIN}"
  # OUTPUT sengaja TIDAK di-redirect: redirect OUTPUT membajak DNS lokal VPS
  # (stub systemd-resolved + query upstream) ke dnstt-server -> NXDOMAIN,
  # sehingga curl/API lisensi di VPS ikut mati. Hanya PREROUTING yang perlu.
  # Bersihkan jump OUTPUT lama bila ada (dari versi sebelum perbaikan).
  iptables -t nat -D OUTPUT -j "${CHAIN}" 2>/dev/null || true
}

rules_remove() {
  iptables -t nat -D PREROUTING -j "${CHAIN}" 2>/dev/null || true
  iptables -t nat -D OUTPUT -j "${CHAIN}" 2>/dev/null || true
  iptables -t nat -F "${CHAIN}" 2>/dev/null || true
  iptables -t nat -X "${CHAIN}" 2>/dev/null || true
}

# ── unit systemd (pola sama dengan unit di installer Klmpk) ─────────────────
unit_content() {
  cat <<UNIT
[Unit]
Description=Standalone SlowDNS KLMPK (dnstt-server)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${USR}
Group=${USR}
ExecStartPre=+${RULES}
ExecStart=${BIN_DIR}/slowdns-run
Restart=always
RestartSec=3
TasksMax=64
LimitNOFILE=8192
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6

[Install]
WantedBy=multi-user.target
UNIT
}

ensure_user() {
  getent group "${USR}" >/dev/null 2>&1 || groupadd -r "${USR}"
  id -u "${USR}" >/dev/null 2>&1 || useradd -r -g "${USR}" -M -d /nonexistent -s /usr/sbin/nologin "${USR}"
}

ensure_key() {
  mkdir -p "${KEY_DIR}"
  chown root:"${USR}" "${KEY_DIR}" 2>/dev/null || true
  chmod 750 "${KEY_DIR}"
  if [ -s "${KEY_DIR}/server.key" ] && [ -s "${KEY_DIR}/server.pub" ]; then
    say "Kunci sudah ada, dipertahankan (klien tidak perlu ganti pubkey)."
    return 0
  fi
  ( umask 077; "${BIN}" -gen-key -privkey-file "${KEY_DIR}/server.key.new" \
      -pubkey-file "${KEY_DIR}/server.pub.new" )
  mv -f "${KEY_DIR}/server.key.new" "${KEY_DIR}/server.key"
  mv -f "${KEY_DIR}/server.pub.new" "${KEY_DIR}/server.pub"
  chown root:"${USR}" "${KEY_DIR}/server.key"
  chmod 640 "${KEY_DIR}/server.key"
  chmod 644 "${KEY_DIR}/server.pub"
}

cmd_install() {
  need_root
  [ -n "${NS}" ] || die "isi SLOWDNS_NS_DOMAIN, contoh: SLOWDNS_NS_DOMAIN=tunnel.domain.com bash $0 install"
  arch="$(arch_name)"
  gz="${MOD_DIR}/dnstt-server-linux-${arch}.gz"
  [ -r "${gz}" ] || die "module ${gz} tidak ada (ekstrak paket klmpk-slowdns-module dulu)"
  mkdir -p "${BIN_DIR}"
  gzip -dc "${gz}" > "${BIN}.tmp" && chmod 755 "${BIN}.tmp" && mv -f "${BIN}.tmp" "${BIN}"
  "${BIN}" -gen-key -privkey-file "/tmp/.sdns-test.$$" -pubkey-file "/tmp/.sdnsp-test.$$" >/dev/null 2>&1 \
    && rm -f "/tmp/.sdns-test.$$" "/tmp/.sdnsp-test.$$" || die "binary tidak bisa dijalankan"
  say "Binary dnstt-server terpasang: ${BIN}"
  ensure_user
  ensure_key
  cat > "${RULES}" <<RULES
#!/usr/bin/env bash
set -euo pipefail
iptables -t nat -nL "${CHAIN}" >/dev/null 2>&1 || iptables -t nat -N "${CHAIN}"
iptables -t nat -F "${CHAIN}"
iptables -t nat -A "${CHAIN}" -p udp --dport ${PUBLIC_PORT} -j REDIRECT --to-ports ${LISTEN}
while iptables -t nat -C PREROUTING -j "${CHAIN}" 2>/dev/null; do iptables -t nat -D PREROUTING -j "${CHAIN}"; done
iptables -t nat -I PREROUTING 1 -j "${CHAIN}"
# OUTPUT sengaja TIDAK di-redirect (membajak DNS lokal VPS -> NXDOMAIN).
iptables -t nat -D OUTPUT -j "${CHAIN}" 2>/dev/null || true
RULES
  chmod 755 "${RULES}"
  # Wrapper: service baca NS domain dari /etc/xray/dns saat start,
  # jadi ganti NS domain cukup tulis file + restart (tanpa edit unit).
  cat > "${BIN_DIR}/slowdns-run" <<WRAP
#!/usr/bin/env bash
# slowdns-run - jalankan dnstt-server dengan NS domain dari /etc/xray/dns.
# NS domain bisa ganti kapan saja: tulis /etc/xray/dns lalu restart service
# (atau: install-slowdns-dnstt.sh set-ns <domain>). Unit TIDAK perlu diedit.
# Dual-mode: kalau /etc/xray/dns-hc ada (domain HC), dnstt-server mendelegasikan
# query HC ke server HC di 127.0.0.1:5301 (1FTunnel + HTTP Custom jalan bareng).
set -euo pipefail
NS="\$(cat /etc/xray/dns 2>/dev/null | tr -d '[:space:]')"
if [ -z "\$NS" ]; then
  echo "NS domain kosong: isi /etc/xray/dns dulu" >&2
  exit 1
fi
HC_ARGS=()
HC_DOMAIN="\$(cat /etc/xray/dns-hc 2>/dev/null | tr -d '[:space:]' || true)"
if [ -n "\$HC_DOMAIN" ]; then
  HC_ARGS=(-hc-domain "\$HC_DOMAIN" -hc-upstream 127.0.0.1:5301 -routes-file ${KEY_DIR}/routes)
fi
exec ${BIN} -udp :${LISTEN} -privkey-file ${KEY_DIR}/server.key -mtu ${MTU} -record-queue 1024 "\${HC_ARGS[@]}" "\$NS" 127.0.0.1:${TARGET}
WRAP
  chmod 755 "${BIN_DIR}/slowdns-run"
  mkdir -p /etc/xray /etc/slowdns
  printf '%s' "${NS}" > /etc/xray/dns
  ln -sf "${KEY_DIR}/server.pub" /etc/slowdns/server.pub
  unit_content > "${UNIT_FILE}"
  mkdir -p "$(dirname "${STATE_FILE}")"
  systemctl daemon-reload
  systemctl enable --now "${SVC}"
  sleep 2
  if systemctl is-active --quiet "${SVC}"; then
    rules_apply
    say ""
    say "=== SlowDNS (dnstt-server) AKTIF ==="
    say "  NS domain   : ${NS}"
    say "  Listen      : UDP ${LISTEN} (UDP ${PUBLIC_PORT} di-REDIRECT ke sini)"
    say "  Upstream    : 127.0.0.1:${TARGET} (SSH lokal)"
    say "  Pubkey klien: $(tr -d '[:space:]' < "${KEY_DIR}/server.pub")"
    say ""
    say "Buat record DNS di pengelola domain:"
    bash "$0" records
  else
    die "service tidak aktif; cek: journalctl -u ${SVC} -n 30"
  fi
}

cmd_set_ns() {
  need_root
  new_ns="${1:-}"
  [ -n "${new_ns}" ] || die "pakai: $0 set-ns <domain-ns-baru>"
  mkdir -p /etc/xray
  printf '%s' "${new_ns}" > /etc/xray/dns
  if systemctl list-unit-files 2>/dev/null | grep -q "^${SVC}"; then
    systemctl restart "${SVC}"
    sleep 2
    systemctl is-active --quiet "${SVC}" || die "service gagal start; cek: journalctl -u ${SVC} -n 30"
    say "NS domain diubah ke ${new_ns}, service ${SVC} restart (sinkron)."
  else
    say "NS domain diubah ke ${new_ns} (service belum terpasang)."
  fi
  say "Pastikan record DNS: A ${new_ns} -> IP VPS, NS ${new_ns} -> ${new_ns}"
}

cmd_set_hc() {
  need_root
  new_hc="${1:-}"
  if [ "$new_hc" = "off" ]; then
    rm -f /etc/xray/dns-hc
    say "Mode HC dimatikan (dual-mode off)."
  else
    [ -n "${new_hc}" ] || die "pakai: $0 set-hc <domain-hc> | set-hc off"
    mkdir -p /etc/xray "${KEY_DIR}"
    printf '%s' "${new_hc}" > /etc/xray/dns-hc
    printf 'ROUTE_SSH=1\nROUTE_XRAY=0\nROUTE_HC=1\n' > "${KEY_DIR}/routes"
    say "Domain HC diubah ke ${new_hc} (dual-mode on)."
  fi
  if systemctl list-unit-files 2>/dev/null | grep -q "^${SVC}"; then
    systemctl restart "${SVC}"
    sleep 2
    systemctl is-active --quiet "${SVC}" || die "service gagal start; cek: journalctl -u ${SVC} -n 30"
    say "Service ${SVC} restart (sinkron)."
  fi
  if [ "$new_hc" != "off" ] && systemctl list-unit-files 2>/dev/null | grep -q "^slowdns.service"; then
    systemctl is-active --quiet slowdns.service || systemctl start slowdns.service
    systemctl is-active --quiet slowdns.service && say "Server HC (slowdns.service) aktif di 127.0.0.1:5301." || say "Server HC belum aktif; cek: journalctl -u slowdns -n 30"
  fi
}

cmd_uninstall() {
  need_root
  systemctl disable --now "${SVC}" 2>/dev/null || true
  rm -f "${UNIT_FILE}" "${RULES}"
  systemctl daemon-reload || true
  rules_remove
  say "SlowDNS dilepas. Kunci di ${KEY_DIR} dan binary di ${BIN} DIPERTAHANKAN."
  say "Hapus manual kalau benar-benar tidak dipakai lagi."
}

cmd_status() {
  systemctl status "${SVC}" --no-pager -l || true
  [ -s "${KEY_DIR}/server.pub" ] && say "Pubkey : $(tr -d '[:space:]' < "${KEY_DIR}/server.pub")"
  [ -f "${STATE_FILE}" ] && cat "${STATE_FILE}"
}

cmd_records() {
  say "1) A    : host NS (misal tns.domain.com)  ->  IP VPS ini"
  say "2) NS   : ${NS}  ->  host NS di atas"
  say "Klien (1FTunnel/HTTP Custom): NS = ${NS}, pubkey = isi server.pub, resolver auto/DNS 8.8.8.8"
}

cmd_check() {
  command -v curl >/dev/null 2>&1 || die "curl tidak ada"
  say "[1] NS record ${NS} (lewat DoH Google):"
  curl -4fsS "https://dns.google/resolve?name=${NS}&type=NS" | grep -o '"data":"[^"]*"' | head -5 || say "  (belum ada/propagasi)"
  host="${NS#*.}"
  say "[2] A record host NS ${host}:"
  curl -4fsS "https://dns.google/resolve?name=${host}&type=A" | grep -o '"data":"[^"]*"' | head -5 || say "  (belum ada)"
}

cmd_regen_key() {
  need_root
  systemctl stop "${SVC}" 2>/dev/null || true
  rm -f "${KEY_DIR}/server.key" "${KEY_DIR}/server.pub"
  ensure_key
  systemctl start "${SVC}" 2>/dev/null || true
  say "Kunci BARU dibuat. Semua klien WAJIB ganti pubkey:"
  say "  $(tr -d '[:space:]' < "${KEY_DIR}/server.pub")"
}

case "${1:-install}" in
  install)   cmd_install ;;
  uninstall) cmd_uninstall ;;
  status)    cmd_status ;;
  check)     cmd_check ;;
  records)   cmd_records ;;
  regen-key) cmd_regen_key ;;
  set-ns)    cmd_set_ns "${2:-}" ;;
  set-hc)    cmd_set_hc "${2:-}" ;;
  *) say "Pakai: $0 {install|uninstall|status|check|records|regen-key|set-ns <domain>|set-hc <domain>|set-hc off}"; exit 1 ;;
esac
