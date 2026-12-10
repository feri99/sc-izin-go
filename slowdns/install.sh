#!/usr/bin/env bash
# install.sh — installer SlowDNS dual-mode (DNSTT 1FTunnel + HC HTTP Custom),
# SATU script untuk keduanya.
#
# Gabungan dari dua installer lama (2026-12-10):
#   - install-slowdns-dnstt.sh (DNSTT standalone)
#   - install.sh vendor HC (sudah di-patch loopback)
# Alasan digabung: kalau mau ganti modul SlowDNS tinggal ganti isi folder
# modules/, tidak usah ubah installer.
#
# Layout di repo (sc-izin-go, folder slowdns/):
#   install.sh                  <- script ini
#   modules/1ftunnel/dnstt-server-linux-amd64 (binary mentah, tanpa kompresi)
#   modules/1ftunnel/dnstt-server-linux-arm64 (binary mentah, tanpa kompresi)
#   modules/1ftunnel/SHA256SUMS, PANDUAN.md, NOTICE.txt
#   modules/hc/slowdns          <- binary HC (hanya amd64)
#
# Jalur stabil di VPS sesudah install: /root/slowdns/install.sh
# (disalin ke sana saat install; dipakai service HC untuk hook __network
# dan untuk set-ns / set-hc sesudah install). Modul TIDAK ikut disalin —
# install ulang = jalankan installer Go lagi (atau script ini dari staging
# yang berisi modules/). Service/menu TIDAK memanggil script ini langsung:
# ganti NS domain cukup tulis /etc/xray/dns lalu restart service
# fst-slowdns (wrapper slowdns-run baca NS saat start).
#
# Pakai:
#   SLOWDNS_NS_DOMAIN=1ft.domain.com SLOWDNS_HC_DOMAIN=hc.domain.com bash install.sh install
#   bash install.sh {install|uninstall|status|check|records|regen-key|set-ns <domain>|set-hc <domain>|set-hc off}
#
# Env opsional (DNSTT):
#   SLOWDNS_TARGET_PORT=22     port SSH lokal tujuan tunnel (dropbear/sshd)
#   SLOWDNS_LISTEN_PORT=5300   port UDP dnstt-server (UDP 53 di-REDIRECT ke sini)
#   SLOWDNS_MTU=1232
# Env opsional (HC, bila slowdns.env belum ada):
#   SLOWDNS_HC_DOMAIN=hc.domain.com   domain HC (tanpa ini: tanya interaktif)
#
# Yang DIPERTAHANKAN dari kedua installer lama:
#   - patch loopback HC (listener 127.* / ::1 boleh, tolak port 53;
#     jalur :53 normal tidak diubah, NOTRACK hanya untuk listener langsung)
#   - kunci TIDAK dibuat ulang saat reinstall (kunci lama dipertahankan)
#   - aturan OUTPUT redirect TIDAK PERNAH dipasang (hanya PREROUTING UDP 53)
#   - subcommand set-ns / set-hc / set-hc off
#   - dual-mode (ROUTE_SSH=1, ROUTE_XRAY=0, ROUTE_HC=1)
#   - path install, nama service/unit, dan port tidak berubah
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
MOD_1FTUNNEL="${SCRIPT_DIR}/modules/1ftunnel"
MOD_HC="${SCRIPT_DIR}/modules/hc"

# --- rumah stabil HC di VPS (bukan SCRIPT_DIR: script jalan dari staging) ---
HC_DIR="/root/slowdns"
HC_INSTALLER="${HC_DIR}/install.sh"
HC_BIN="${HC_DIR}/slowdns"
HC_ENV="${HC_DIR}/slowdns.env"
HC_KEY="${HC_DIR}/server.key"

# --- DNSTT (dari install-slowdns-dnstt.sh, tidak berubah kecuali MOD_DIR) ---
BIN_DIR="/usr/local/lib/fst-slowdns"
BIN="${BIN_DIR}/dnstt-server"
RULES="${BIN_DIR}/sc-slowdns-apply"
KEY_DIR="/etc/fst-slowdns/slowdns"
UNIT_FILE="/etc/systemd/system/fst-slowdns.service"
STATE_FILE="/var/lib/fst-slowdns/slowdns.state"
SVC="fst-slowdns.service"
USR="fst-slowdns"
CHAIN="FST_SLOWDNS"
PUBLIC_PORT="53"

LISTEN="${SLOWDNS_LISTEN_PORT:-5300}"
TARGET="${SLOWDNS_TARGET_PORT:-22}"
MTU="${SLOWDNS_MTU:-1232}"
NS="${SLOWDNS_NS_DOMAIN:-}"
# NS domain: env dulu, kalau kosong pakai yang tersimpan di /etc/xray/dns
# (sumber tunggal; dipakai records/check/status tanpa perlu env lagi).
[ -n "${NS}" ] || NS="$(tr -d '[:space:]' < /etc/xray/dns 2>/dev/null || true)"
MOD_DIR="${MOD_1FTUNNEL}"

say()  { printf '%s\n' "$*"; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

need_root() { [ "$(id -u)" = 0 ] || die "jalankan sebagai root"; }

arch_name() {
  case "$(uname -m)" in
    x86_64) echo amd64 ;;
    aarch64) echo arm64 ;;
    *) die "arsitektur $(uname -m) tidak didukung (amd64/arm64)" ;;
  esac
}

usage() {
  cat <<EOF
SlowDNS dual-mode (DNSTT + HC) — satu installer

Pakai: bash $0 {install|uninstall|status|check|records|regen-key|set-ns <domain>|set-hc <domain>|set-hc off}
  install     Pasang DNSTT + HC (HC hanya amd64), lalu set-hc.
  uninstall   Lepas kedua service; konfigurasi, kunci, dan binary dipertahankan.
  status      Status service DNSTT (+ HC bila terpasang) dan pubkey.
  check       Cek record NS/A lewat DoH Google.
  records     Tampilkan record DNS yang harus dibuat.
  regen-key   Buat kunci DNSTT baru (semua klien wajib ganti pubkey).
  set-ns      Ganti NS domain DNSTT + restart service.
  set-hc      Ganti domain HC (dual-mode on) atau "off" (dual-mode off).

Env: SLOWDNS_NS_DOMAIN, SLOWDNS_HC_DOMAIN, SLOWDNS_TARGET_PORT,
SLOWDNS_LISTEN_PORT, SLOWDNS_MTU.
Jalur stabil di VPS: ${HC_DIR}/install.sh | modul: ${SCRIPT_DIR}/modules/
EOF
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

# ── unit systemd ─────────────────────────────────────────────────────────
unit_content() {
  cat <<UNIT
[Unit]
Description=Standalone SlowDNS FST (dnstt-server)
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

cmd_install_dnstt() {
  need_root
  [ -n "${NS}" ] || die "isi SLOWDNS_NS_DOMAIN, contoh: SLOWDNS_NS_DOMAIN=tunnel.domain.com bash $0 install"
  arch="$(arch_name)"
  mod="${MOD_DIR}/dnstt-server-linux-${arch}"
  [ -r "${mod}" ] || die "module ${mod} tidak ada (modul DNSTT tidak ikut terunduh)"
  mkdir -p "${BIN_DIR}"
  # Modul MENTAH (tanpa kompresi): salin langsung, tmp+mv (bukan cp langsung)
  # supaya reinstall tidak gagal ETXTBSY saat binary sedang jalan.
  cp "${mod}" "${BIN}.tmp" && chmod 755 "${BIN}.tmp" && mv -f "${BIN}.tmp" "${BIN}"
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
# (atau: install.sh set-ns <domain>). Unit TIDAK perlu diedit.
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

cmd_uninstall_dnstt() {
  need_root
  systemctl disable --now "${SVC}" 2>/dev/null || true
  rm -f "${UNIT_FILE}" "${RULES}"
  systemctl daemon-reload || true
  rules_remove
  say "SlowDNS DNSTT dilepas. Kunci di ${KEY_DIR} dan binary di ${BIN} DIPERTAHANKAN."
  say "Hapus manual kalau benar-benar tidak dipakai lagi."
}

cmd_status() {
  systemctl status "${SVC}" --no-pager -l || true
  [ -s "${KEY_DIR}/server.pub" ] && say "Pubkey : $(tr -d '[:space:]' < "${KEY_DIR}/server.pub")"
  [ -f "${STATE_FILE}" ] && cat "${STATE_FILE}"
  if systemctl list-unit-files 2>/dev/null | grep -q "^slowdns.service"; then
    systemctl status slowdns.service --no-pager -l || true
    [ -s "${HC_DIR}/server.pub" ] && say "Pubkey HC : $(tr -d '[:space:]' < "${HC_DIR}/server.pub")"
  fi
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

# ══════════════════════════════════════════════════════════════════════════
# HC (dari install.sh vendor HC, sudah di-patch loopback).
# WORK_DIR vendor -> HC_DIR (/root/slowdns, rumah stabil); SCRIPT_FILE
# vendor -> HC_INSTALLER (jalur stabil, dipakai hook __network di unit).
# ══════════════════════════════════════════════════════════════════════════
HC_SYSTEMD_DIR=/etc/systemd/system
HC_SERVICE=slowdns.service
HC_ENV_FILE="$HC_ENV"
HC_KEY_FILE="$HC_KEY"
HC_BINARY=""
HC_UDP_ADDR=""
HC_DOMAIN=""
HC_UPSTREAM=127.0.0.1:22
HC_EXTRA_ARGS=""
HC_DIRECT_IP=""
HC_INTERFACE=""
HC_DIRECT_BINDINGS=""
HC_LISTENER_BINDINGS=""
HC_TEMP_DIR=""

ask() {
	local answer
	read -r -p "$1 [$2]: " answer || fail "Input cancelled"
	printf -v "$3" '%s' "${answer:-$2}"
}

check_host() {
	[ "$(id -u)" = 0 ] || fail "Run with sudo bash $HC_INSTALLER"
	[ "$(uname -s)" = Linux ] || fail "This installer requires Linux with systemd"
	local command
	for command in systemctl ss ip install stat; do
		command -v "$command" >/dev/null || fail "Required command not found: $command"
	done
	[[ "$HC_INSTALLER" =~ ^/[A-Za-z0-9_./-]+$ ]] || fail "Use an installer path without spaces or special characters"
}

check_owned_files() {
	local file owner mode
	for file in "$@"; do
		[ ! -L "$file" ] || fail "Use regular files in the installation folder, not symbolic links"
		[ -e "$file" ] || continue
		read -r owner mode <<< "$(stat -Lc '%u %a' "$file")"
		[[ "$owner" = 0 && "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 022) == 0 )) ||
			fail "Keep the installation folder and files owned by root and not writable by other users"
	done
}

check_unit() {
	local fragment dropins file="$HC_SYSTEMD_DIR/$HC_SERVICE"
	fragment="$(systemctl show "$HC_SERVICE" --property=FragmentPath --value)"
	dropins="$(systemctl show "$HC_SERVICE" --property=DropInPaths --value)"
	[ -z "$dropins" ] || fail "The service has drop-ins; review them before reinstalling"
	[ -z "$fragment" ] || [ "$fragment" = "$file" ] || fail "The existing service was not created by this installer"
	[ ! -L "$file" ] || fail "The existing service is a symbolic link; review it before continuing"
	[ ! -f "$file" ] || {
		[ -f "$HC_ENV_FILE" ] || fail "The existing service configuration is missing"
		grep -Fxq "WorkingDirectory=$HC_DIR" "$file" && grep -Fxq "EnvironmentFile=$HC_ENV_FILE" "$file" ||
			fail "The existing service uses a different installation folder or configuration"
	}
}

read_config() {
	local name value seen=" "
	# Read configuration values without executing the file.
	while IFS='=' read -r name value || [ -n "$name" ]; do
		case "$name" in
			SLOWDNS_BINARY|SLOWDNS_UDP_ADDR|SLOWDNS_DOMAIN|SLOWDNS_UPSTREAM_ADDR|SLOWDNS_PRIVKEY_FILE|SLOWDNS_EXTRA_ARGS|SLOWDNS_DIRECT_IPV4|SLOWDNS_DIRECT_INTERFACE|SLOWDNS_DIRECT_BINDINGS) ;;
			*) continue ;;
		esac
		[[ "$seen" != *" $name "* ]] || fail "Duplicate setting: $name"
		seen+="$name "
		case "$value" in \"*\"|\'*\') value="${value:1:${#value}-2}" ;; esac
		case "$value" in *[\"\'\\\$\`%]*|*[[:cntrl:]]*) fail "Unsupported value for $name; configuration was not changed" ;; esac
		case "$name" in
			SLOWDNS_BINARY) HC_BINARY="$value" ;; SLOWDNS_UDP_ADDR) HC_UDP_ADDR="$value" ;;
			SLOWDNS_DOMAIN) HC_DOMAIN="$value" ;; SLOWDNS_UPSTREAM_ADDR) HC_UPSTREAM="$value" ;;
			SLOWDNS_PRIVKEY_FILE) HC_KEY_FILE="$value" ;; SLOWDNS_EXTRA_ARGS) HC_EXTRA_ARGS="$value" ;;
			SLOWDNS_DIRECT_IPV4) HC_DIRECT_IP="$value" ;; SLOWDNS_DIRECT_INTERFACE) HC_INTERFACE="$value" ;;
			SLOWDNS_DIRECT_BINDINGS) HC_DIRECT_BINDINGS="$value" ;;
		esac
	done < "$HC_ENV_FILE"
	case "$HC_KEY_FILE" in /*) ;; *) HC_KEY_FILE="$HC_DIR/$HC_KEY_FILE" ;; esac
	[ -s "$HC_KEY_FILE" ] || fail "The existing private key is missing or empty; no replacement was created"
}

new_config() {
	local address port
	# Default dual-mode: relay loopback dnstt-server (bukan :53 langsung).
	ask 'Listener IP (127.0.0.1 = relay dnstt-server; auto = semua IP)' 127.0.0.1 address
	ask 'UDP port' 5301 port
	ask 'SlowDNS domain' '' HC_DOMAIN
	ask 'SSH/upstream destination' "$HC_UPSTREAM" HC_UPSTREAM
	case "$address" in auto) address="" ;; \[*\]) ;; *:*) address="[$address]" ;; esac
	HC_UDP_ADDR="$address:$port"
}

address_bindings() {
	local host="${1%:*}" family rows query=()
	host="${host#\[}"; host="${host%\]}"
	case "$host" in ''|0.0.0.0|::) host="" ;; esac
	for family in 4 6; do
		query=(-o -"$family" address show scope global)
		if [ -n "$host" ]; then
			if [[ "$host" == *:* ]]; then
				[ "$family" = 6 ] || continue
				[[ "$host" =~ ^[A-Fa-f0-9:.]+$ ]] || return 1
				query+=(to "$host/128")
			else
				[ "$family" = 4 ] || continue
				[[ "$host" =~ ^[0-9.]+$ ]] || return 1
				query+=(to "$host/32")
			fi
		fi
		rows="$(ip "${query[@]}")" || return 1
		printf '%s\n' "$rows" | awk '
			($3=="inet" || $3=="inet6") && $0 !~ / (tentative|dadfailed) / {
				sub(/@.*/, "", $2); split($4, addr, "/"); print addr[1] "," $2
			}'
	done
}

prepare_listener() {
	local host="${HC_UDP_ADDR%:*}" address port="${HC_UDP_ADDR##*:}"
	# Mode relay/loopback (dual-mode dengan dnstt-server): listener di
	# 127.0.0.1 (atau ::1) tidak butuh IP global dan tidak pakai NOTRACK
	# (NOTRACK hanya untuk listener langsung di UDP 53); query DNS
	# diteruskan oleh dnstt-server ke port loopback ini.
	case "$host" in
		127.*|::1|'[::1]')
			[ "$port" != 53 ] || fail "Loopback listener tidak boleh pakai port 53"
			HC_LISTENER_BINDINGS="$host,lo"
			return 0 ;;
	esac
	HC_LISTENER_BINDINGS="$(address_bindings "$HC_UDP_ADDR" | sort -u)" || fail "Could not inspect listener addresses"
	[ -n "$HC_LISTENER_BINDINGS" ] || fail "Choose a VPS IP assigned to this host (not loopback or link-local)"
	HC_LISTENER_BINDINGS="${HC_LISTENER_BINDINGS//$'\n'/ }"
	[ ! -f "$HC_ENV_FILE" ] || return 0
	port="$((10#$port))"
	case "$host" in ''|0.0.0.0|'[::]') HC_UDP_ADDR=":$port" ;;
		*) address="${HC_LISTENER_BINDINGS%%,*}"
			case "$address" in *:*) HC_UDP_ADDR="[$address]:$port" ;; *) HC_UDP_ADDR="$address:$port" ;; esac ;;
	esac
	[ "$port" != 53 ] || HC_DIRECT_BINDINGS="$HC_LISTENER_BINDINGS"
}

resolve_binary() {
	local arch
	if [ -z "$HC_BINARY" ]; then
		HC_BINARY=slowdns
		if [ ! -f "$HC_DIR/$HC_BINARY" ]; then
			case "$(uname -m)" in
				x86_64) arch=amd64 ;; i?86) arch=386 ;; aarch64|arm64) arch=arm64 ;; armv7l) arch=arm ;;
				*) fail "Unsupported Linux architecture" ;;
			esac
			HC_BINARY="slowdns-$arch"
		fi
	fi
	case "$HC_BINARY" in slowdns|slowdns-386|slowdns-amd64|slowdns-arm|slowdns-arm64) ;;
		*) fail "Use a slowdns binary that matches the VPS architecture" ;;
	esac
	[ -f "$HC_DIR/$HC_BINARY" ] || fail "Place the slowdns binary for your VPS architecture beside the installer"
}

check_endpoint() {
	local host="${2%:*}" port="${2##*:}"
	[[ "$2" == *:* && "$port" =~ ^[0-9]{1,5}$ ]] || fail "$1 must use address:port format"
	(( 10#$port >= 1 && 10#$port <= 65535 )) || fail "$1 port must be between 1 and 65535"
	[[ "$host" =~ ^[A-Za-z0-9.-]*$ || "$host" =~ ^\[[A-Fa-f0-9:.]+\]$ ]] || fail "Invalid $1 address"
	[ "$1" != upstream ] || [ -n "$host" ] || fail "The upstream address is empty"
}

check_config() {
	check_endpoint UDP "$HC_UDP_ADDR"
	check_endpoint upstream "$HC_UPSTREAM"
	local label labels name="${HC_DOMAIN%.}"
	[ -n "$name" ] && [ "${#name}" -le 253 ] || fail "Invalid domain"
	case "$name" in .*|*.|*..*|t.example.com) fail "Enter your SlowDNS domain" ;; esac
	IFS=. read -r -a labels <<< "$name"
	for label in "${labels[@]}"; do
		[[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || fail "Invalid domain label"
	done
	[[ "$HC_KEY_FILE" == "$HC_DIR/"* && "$HC_KEY_FILE" =~ ^/[A-Za-z0-9_./-]+$ ]] || fail "Keep the private key in the installation folder"
	case "$HC_KEY_FILE" in */../*) fail "Invalid private key path" ;; esac
	case " $HC_EXTRA_ARGS " in *" -udp"*|*" --udp"*|*" -privkey"*|*" --privkey"*|*" -gen-key"*|*" --gen-key"*)
		fail "Set the listener and private key in their own fields, not in SLOWDNS_EXTRA_ARGS" ;;
	esac
	if [ -e "$HC_KEY_FILE" ]; then
		[ -s "$HC_KEY_FILE" ] || fail "The private key is empty; the file was not changed"
	elif [ -e "$HC_DIR/server.pub" ]; then
		fail "The public key exists without its private key; the key pair was not replaced"
	fi
}

exec_start() {
	printf 'ExecStart=%s/%s -udp ${SLOWDNS_UDP_ADDR} -privkey-file ${SLOWDNS_PRIVKEY_FILE} $SLOWDNS_EXTRA_ARGS ${SLOWDNS_DOMAIN} ${SLOWDNS_UPSTREAM_ADDR}\n' "$HC_DIR" "$HC_BINARY"
}

network_hooks() {
	if [ -n "$HC_DIRECT_BINDINGS" ]; then
		printf 'ExecStartPre=+/bin/bash %s __network start bindings ${SLOWDNS_UDP_ADDR} $SLOWDNS_DIRECT_BINDINGS\n' "$HC_INSTALLER"
		printf 'ExecStopPost=+/bin/bash %s __network stop bindings ${SLOWDNS_UDP_ADDR} $SLOWDNS_DIRECT_BINDINGS\n' "$HC_INSTALLER"
		return
	fi
	[ -n "$HC_DIRECT_IP" ] || return 0
	printf 'ExecStartPre=+/bin/bash %s __network start %s %s ${SLOWDNS_UDP_ADDR}\n' "$HC_INSTALLER" "$HC_DIRECT_IP" "$HC_INTERFACE"
	printf 'ExecStopPost=+/bin/bash %s __network stop %s %s\n' "$HC_INSTALLER" "$HC_DIRECT_IP" "$HC_INTERFACE"
}

check_runtime() {
	local file="$HC_SYSTEMD_DIR/$HC_SERVICE" actual
	if [ -f "$file" ]; then
		actual="$(grep '^ExecStart=' "$file" || true)"
		[ "$actual" = "$(exec_start)" ] || fail "The existing service arguments differ; the service was not changed"
		actual="$(grep -E '^Exec(StartPre|StopPost)=' "$file" || true)"
		[ "$actual" = "$(network_hooks)" ] || fail "The existing service hooks differ; review them before reinstalling"
	fi
	[ -n "$HC_DIRECT_IP$HC_INTERFACE$HC_DIRECT_BINDINGS" ] || return 0
	local binding targets="$HC_DIRECT_BINDINGS" bindings=() command checked=" "
	if [ -n "$HC_DIRECT_IP$HC_INTERFACE" ]; then
		[ -z "$targets" ] || fail "Do not mix old and new NOTRACK settings"
		[[ "$HC_DIRECT_IP" =~ ^[0-9.]+$ && "$HC_UDP_ADDR" = "$HC_DIRECT_IP:53" ]] || fail "Invalid direct IPv4 listener"
		targets="$HC_DIRECT_IP,$HC_INTERFACE"
	fi
	[ "${HC_UDP_ADDR##*:}" = 53 ] || fail "NOTRACK requires a direct listener on UDP 53"
	read -r -a bindings <<< "$targets"
	for binding in "${bindings[@]}"; do
		check_binding "$binding"
		[[ " $HC_LISTENER_BINDINGS " == *" $binding "* ]] || fail "The NOTRACK address is not assigned to this listener"
		command=iptables; [[ "$binding" != *:* ]] || command=ip6tables
		[[ "$checked" != *" $command "* ]] || continue
		command -v "$command" >/dev/null || fail "Direct UDP 53 requires $command"
		"$command" -w 5 -t raw -S >/dev/null || fail "Could not check the $command raw table"
		checked+="$command "
	done
}

listeners() {
	local sockets
	sockets="$(ss -H -O -lunpe "sport = :${HC_UDP_ADDR##*:}")" || return 1
	printf '%s\n' "$sockets" | awk -v host="${HC_UDP_ADDR%:*}" '
		$1=="UNCONN" {address=$4; sub(/:[^:]*$/, "", address)
		if(host=="" || host=="0.0.0.0" || host=="[::]" || address==host ||
		   address=="*" || (address=="0.0.0.0" && host !~ /:/) ||
		   (address=="[::]" && (host ~ /:/ || $0 !~ /v6only:1/))) print}'
}

check_port() {
	local sockets pid line owners
	sockets="$(listeners)" || fail "Could not check UDP listeners"
	[ -n "$sockets" ] || return 0
	pid="$(systemctl show "$HC_SERVICE" --property=MainPID --value)"
	[[ "$pid" =~ ^[1-9][0-9]*$ ]] || fail "UDP $HC_UDP_ADDR is already in use by another process"
	while IFS= read -r line; do
		owners="$(printf '%s\n' "$line" | grep -oE 'pid=[0-9]+' | sort -u)" || owners=""
		[ "$owners" = "pid=$pid" ] || fail "UDP $HC_UDP_ADDR conflicts with another service"
	done <<< "$sockets"
}

raw_rule() {
	local action="$1" chain="$2" status
	shift 2
	if "$NET_TOOL" -w 5 -t raw -C "$chain" "$@" 2>/dev/null; then
		[ "$action" = start ] || "$NET_TOOL" -w 5 -t raw -D "$chain" "$@"
	else
		status=$?
		[ "$status" -eq 1 ] || return "$status"
		[ "$action" = stop ] || "$NET_TOOL" -w 5 -t raw -I "$chain" 1 "$@"
	fi
}

network_rules() {
	local action="$1" address="$2" interface="$3" NET_TOOL=iptables marker=slowdns-direct
	[[ "$address" != *:* ]] || NET_TOOL=ip6tables
	raw_rule "$action" PREROUTING -i "$interface" -d "$address" -p udp --dport 53 \
		-m comment --comment "$marker" -j CT --notrack || return $?
	raw_rule "$action" OUTPUT -s "$address" -p udp --sport 53 \
		-m comment --comment "$marker" -j CT --notrack
}

check_binding() {
	[[ "$1" =~ ^[A-Fa-f0-9:.]+,[A-Za-z0-9_][A-Za-z0-9_.:-]*$ ]] || fail "Invalid NOTRACK address or interface"
	case "${1%%,*}" in 0.*|127.*|::|::1) fail "NOTRACK requires a non-loopback VPS IP" ;; esac
}

network_hook() {
	[ "$#" -ge 3 ] || fail "Invalid hook arguments"
	local action="$1" listener binding allowed status=0 bindings=()
	case "$action" in start|stop) ;; *) fail "Invalid hook action" ;; esac
	if [ "$2" = bindings ]; then
		[ "$#" -gt 3 ] || fail "Missing NOTRACK addresses"
		listener="$3"; shift 3; bindings=("$@")
	else
		[ "$#" -le 4 ] || fail "Invalid hook arguments"
		listener="${4:-$2:53}"; bindings=("$2,$3")
		[ "$action" != start ] || [ "$listener" = "$2:53" ] || fail "The NOTRACK listener must use the same IP on UDP 53"
	fi
	[ "${#bindings[@]}" -gt 0 ] || fail "Missing NOTRACK addresses"
	for binding in "${bindings[@]}"; do check_binding "$binding"; done
	if [ "$action" = start ]; then
		[ "${listener##*:}" = 53 ] || fail "NOTRACK requires a direct listener on UDP 53"
		allowed="$(address_bindings "$listener")" || fail "Could not inspect NOTRACK addresses"
		allowed=" ${allowed//$'\n'/ } "
		for binding in "${bindings[@]}"; do
			[[ "$allowed" == *" $binding "* ]] || fail "The NOTRACK address is not assigned to this listener"
		done
	fi
	for binding in "${bindings[@]}"; do
		if network_rules "$action" "${binding%%,*}" "${binding#*,}"; then continue; else status=$?; fi
		if [ "$action" = start ]; then
			for binding in "${bindings[@]}"; do network_rules stop "${binding%%,*}" "${binding#*,}" || true; done
			break
		fi
	done
	return "$status"
}

write_files() {
	if [ ! -f "$HC_KEY_FILE" ]; then
		"$HC_DIR/$HC_BINARY" -gen-key -privkey-file "$HC_TEMP_DIR/server.key" -pubkey-file "$HC_TEMP_DIR/server.pub"
		install -m 0600 "$HC_TEMP_DIR/server.key" "$HC_KEY_FILE"
		install -m 0644 "$HC_TEMP_DIR/server.pub" "$HC_DIR/server.pub"
	fi
	if [ ! -f "$HC_ENV_FILE" ]; then
		cat > "$HC_TEMP_DIR/environment" <<EOF
SLOWDNS_BINARY="$HC_BINARY"
SLOWDNS_UDP_ADDR="$HC_UDP_ADDR"
SLOWDNS_PRIVKEY_FILE="$HC_KEY_FILE"
SLOWDNS_DOMAIN="$HC_DOMAIN"
SLOWDNS_UPSTREAM_ADDR="$HC_UPSTREAM"
SLOWDNS_EXTRA_ARGS="$HC_EXTRA_ARGS"
SLOWDNS_DIRECT_IPV4="$HC_DIRECT_IP"
SLOWDNS_DIRECT_INTERFACE="$HC_INTERFACE"
SLOWDNS_DIRECT_BINDINGS="$HC_DIRECT_BINDINGS"
EOF
		install -m 0600 "$HC_TEMP_DIR/environment" "$HC_ENV_FILE"
	fi
	[ ! -f "$HC_SYSTEMD_DIR/$HC_SERVICE" ] || return 0
	cat > "$HC_TEMP_DIR/$HC_SERVICE" <<EOF
[Unit]
Description=SlowDNS server
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=$HC_DIR
EnvironmentFile=$HC_ENV_FILE
$(exec_start)
$(network_hooks)
Restart=on-failure
RestartSec=5s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
	install -D -m 0644 "$HC_TEMP_DIR/$HC_SERVICE" "$HC_SYSTEMD_DIR/$HC_SERVICE"
	systemctl daemon-reload
}

verify_listener() {
	local attempt pid sockets binding ready bindings=()
	read -r -a bindings <<< "$HC_LISTENER_BINDINGS"
	for attempt in 1 2 3 4 5; do
		systemctl is-active --quiet "$HC_SERVICE" || fail "The service is not active; check journalctl -u $HC_SERVICE"
		pid="$(systemctl show "$HC_SERVICE" --property=MainPID --value)"
		sockets="$(listeners)" || fail "Could not check the listener"
		if [[ "$pid" =~ ^[1-9][0-9]*$ ]]; then
			sockets="$(printf '%s\n' "$sockets" | grep -E "pid=$pid([,)])" || true)"
			ready=true
			for binding in "${bindings[@]}"; do
				family_listener "$binding" "$sockets" || ready=false
			done
			[ "$ready" = false ] || return 0
		fi
		sleep 1
	done
	fail "The service has no UDP listener verified for every selected IP family at $HC_UDP_ADDR"
}

family_listener() {
	local family=4
	[[ "$1" != *:* ]] || family=6
	printf '%s\n' "$2" | awk -v family="$family" -v ip="${1%%,*}" '
		$1=="UNCONN" {
			address=$4; sub(/:[^:]*$/, "", address)
			dual=(address=="*" || address=="[::]") && $0 ~ /v6only:0([[:space:]]|$)/
			if(family==4 && (address==ip || address=="0.0.0.0" || dual)) ok=1
			if(family==6 && (address=="[" ip "]" || address=="[::]" || dual)) ok=1
		} END {exit !ok}'
}

install_service() {
	check_owned_files "$HC_DIR" "$HC_INSTALLER" "$HC_ENV_FILE"
	check_unit
	if [ -f "$HC_ENV_FILE" ]; then read_config; else new_config; fi
	resolve_binary
	check_owned_files "$HC_DIR/$HC_BINARY" "$HC_KEY_FILE" "$HC_DIR/server.pub"
	check_config
	prepare_listener
	check_runtime
	check_port
	HC_TEMP_DIR="$(mktemp -d "$HC_DIR/.slowdns-install.XXXXXX")"
	trap 'rm -rf -- "$HC_TEMP_DIR"' EXIT
	trap 'exit 1' HUP INT TERM
	chmod 0755 "$HC_DIR/$HC_BINARY"
	write_files
	systemctl enable "$HC_SERVICE"
	systemctl restart "$HC_SERVICE"
	verify_listener
	printf 'SlowDNS is running: %s\nConfiguration: %s\nPublic key: %s/server.pub\n' "$HC_UDP_ADDR" "$HC_ENV_FILE" "$HC_DIR"
	printf '%s\n' 'Check your firewall and DNS delegation, then try connecting from HTTP Custom.'
}

uninstall_service() {
	check_unit
	[ -f "$HC_SYSTEMD_DIR/$HC_SERVICE" ] || fail "This folder does not have an installed SlowDNS service"
	systemctl stop "$HC_SERVICE"
	systemctl disable "$HC_SERVICE"
	rm -f "$HC_SYSTEMD_DIR/$HC_SERVICE"
	systemctl daemon-reload
	printf 'Service removed. The binary, configuration, and keys remain in %s\n' "$HC_DIR"
}

# --- pasang HC dari modul (dipanggil cmd_install_all, bukan langsung) --------
install_hc() {
	check_host
	mkdir -p "${HC_DIR}"
	# tmp+mv (bukan cp langsung): binary HC sedang jalan saat reinstall,
	# cp langsung gagal "Text file busy" (ETXTBSY). Sama untuk install.sh
	# yang sedang dieksekusi: rename atomik, bash tetap baca inode lama.
	cp "${MOD_HC}/slowdns" "${HC_DIR}/slowdns.tmp" && chmod 755 "${HC_DIR}/slowdns.tmp" && mv -f "${HC_DIR}/slowdns.tmp" "${HC_DIR}/slowdns"
	cp "$0" "${HC_INSTALLER}.tmp" && chmod 755 "${HC_INSTALLER}.tmp" && mv -f "${HC_INSTALLER}.tmp" "${HC_INSTALLER}"
	# Env + kunci HC: bila belum ada, buat dari env (installer Go) —
	# install_service membaca env yang ada (read_config) dan TIDAK
	# membuat ulang kunci yang sudah ada.
	if [ ! -f "$HC_ENV_FILE" ] && [ -n "${SLOWDNS_HC_DOMAIN:-}" ]; then
		cat > "$HC_ENV_FILE" <<EOF
SLOWDNS_BINARY="slowdns"
SLOWDNS_UDP_ADDR="127.0.0.1:5301"
SLOWDNS_PRIVKEY_FILE="$HC_KEY_FILE"
SLOWDNS_DOMAIN="${SLOWDNS_HC_DOMAIN}"
SLOWDNS_UPSTREAM_ADDR="127.0.0.1:22"
SLOWDNS_EXTRA_ARGS=""
SLOWDNS_DIRECT_IPV4=""
SLOWDNS_DIRECT_INTERFACE=""
SLOWDNS_DIRECT_BINDINGS=""
EOF
		chmod 600 "$HC_ENV_FILE"
	fi
	if [ ! -s "$HC_KEY_FILE" ]; then
		"$HC_DIR/slowdns" -gen-key -privkey-file "$HC_KEY_FILE" -pubkey-file "$HC_DIR/server.pub"
		chmod 600 "$HC_KEY_FILE"
		chmod 644 "$HC_DIR/server.pub"
	fi
	install_service
}

# ══════════════════════════════════════════════════════════════════════════
# Top-level gabungan
# ══════════════════════════════════════════════════════════════════════════
# Tiap langkah jalan di subshell: die/fail di satu langkah (exit) tidak
# membatalkan langkah lain — sama seperti installer Go yang memberi warning
# lalu lanjut (panel tetap jalan).
cmd_install_all() {
	need_root
	# Salinan stabil (dipakai set-ns/set-hc sesudah install). HC juga menyalin
	# di install_hc — di sini supaya arm64 tanpa HC tetap punya salinannya.
	# tmp+mv: script sedang dieksekusi, rename atomik, bash tetap baca inode lama.
	mkdir -p "${HC_DIR}"
	cp "$0" "${HC_INSTALLER}.tmp" && chmod 755 "${HC_INSTALLER}.tmp" && mv -f "${HC_INSTALLER}.tmp" "${HC_INSTALLER}"
	dnstt_ok=0; hc_ok=0
	if ( cmd_install_dnstt ); then dnstt_ok=1; else say "SlowDNS: install DNSTT gagal."; fi
	if [ -f "${MOD_HC}/slowdns" ]; then
		if ( install_hc ); then hc_ok=1; else say "SlowDNS: install HC gagal (DNSTT tetap jalan)."; fi
	else
		say "SlowDNS: modul HC tidak ada (HC hanya amd64); DNSTT saja yang dipasang."
	fi
	if [ "$hc_ok" = 1 ] && [ -n "${SLOWDNS_HC_DOMAIN:-}" ]; then
		if ! ( cmd_set_hc "${SLOWDNS_HC_DOMAIN}" ); then say "SlowDNS: set-hc gagal."; fi
	fi
	say ""
	if [ "$dnstt_ok" = 1 ] && [ "$hc_ok" = 1 ]; then
		say "=== SlowDNS dual-mode selesai (DNSTT: ${NS}, HC: ${SLOWDNS_HC_DOMAIN}) ==="
	elif [ "$dnstt_ok" = 1 ]; then
		say "=== SlowDNS selesai (DNSTT: ${NS}, HC tidak dipasang) ==="
	else
		say "=== SlowDNS GAGAL (DNSTT + HC tidak terpasang) ==="
		return 1
	fi
}

cmd_uninstall_all() {
	need_root
	( cmd_uninstall_dnstt ) || true
	( uninstall_service ) || true
	say "SlowDNS dilepas (DNSTT + HC). Kunci DIPERTAHANKAN."
}

case "${1:-install}" in
  install)   cmd_install_all ;;
  uninstall) cmd_uninstall_all ;;
  status)    cmd_status ;;
  check)     cmd_check ;;
  records)   cmd_records ;;
  regen-key) cmd_regen_key ;;
  set-ns)    cmd_set_ns "${2:-}" ;;
  set-hc)    cmd_set_hc "${2:-}" ;;
  __network) shift; network_hook "$@" ;;
  -h|-help|--help) usage; exit 0 ;;
  *) usage; exit 1 ;;
esac
