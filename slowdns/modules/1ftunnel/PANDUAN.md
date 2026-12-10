# Server SlowDNS untuk 1FTunnel

Server SlowDNS (dnstt) yang dipakai aplikasi **1FTunnel**. Dasarnya dnstt `v1.20260501.0`, ditambah patch 1FORCR `sc-fast22`.

Kalau VPS-mu memakai **AutoSC 1FORCR V.1FSC.156 atau lebih baru**, server ini sudah terpasang otomatis. Panduan ini untuk VPS lain.

## Isi paket

| File | Untuk |
|---|---|
| `dnstt-server-linux-amd64` | VPS x86-64 (`uname -m` menampilkan `x86_64`) |
| `dnstt-server-linux-arm64` | VPS ARM (`uname -m` menampilkan `aarch64`) |
| `SHA256SUMS` | cek keaslian file |
| `NOTICE.txt` | lisensi dnstt dan library yang dipakai |

Binary ini **tidak menyimpan rahasia apa pun**, jadi aman dibagikan. Yang rahasia hanya `server.key` milik masing-masing VPS (dibuat di langkah 3).

## Bedanya dengan dnstt biasa

- **Kunci aplikasi.** Aplikasi 1FTunnel 0.7.22 ke atas membuktikan dirinya lewat handshake khusus. Kalau `SLOWDNS_APP_LOCK=on`, server hanya menerima 1FTunnel dan menolak klien dnstt lain (lihat langkah 8).
- **Tipe record ekstra.** Dukungan tipe record yang lebih cepat lewat DNS operator, ukuran jawaban yang menyesuaikan resolver, dan perbaikan stabilitas untuk jaringan seluler.

## Kebutuhan

- VPS Linux 64-bit (amd64 atau arm64) dengan systemd dan akses root.
- Sebuah domain yang record DNS-nya bisa kamu atur.
- Port **UDP 53** terbuka dari internet (firewall VPS dan firewall penyedia).
- Server SSH yang jalan di VPS (OpenSSH atau Dropbear). Akun SSH pengguna tetap seperti biasa.

## 1. Cek keaslian file

```bash
sha256sum -c SHA256SUMS
```

Kedua binary harus `OK`. Kalau `FAILED`, jangan dipakai.

## 2. Pasang binary

```bash
# VPS ARM: ganti amd64 dengan arm64
install -m 755 dnstt-server-linux-amd64 /usr/local/bin/dnstt-1ftunnel
```

## 3. Buat kunci server (sekali saja)

```bash
mkdir -p /etc/dnstt-1ftunnel
cd /etc/dnstt-1ftunnel
dnstt-1ftunnel -gen-key -privkey-file server.key -pubkey-file server.pub
chmod 600 server.key
cat server.pub
```

Isi `server.pub` (64 karakter) adalah **public key** yang nanti dimasukkan ke aplikasi.

**Simpan cadangan `server.key`.** Kalau file ini hilang atau dibuat ulang, public key berubah dan semua config pengguna harus diperbarui. Jangan pernah membagikan `server.key`.

## 4. Atur record DNS

Contoh untuk domain `example.com` dan IP VPS `203.0.113.10`:

| Tipe | Nama | Isi |
|---|---|---|
| A | `ns.example.com` | `203.0.113.10` |
| NS | `t.example.com` | `ns.example.com` |

`t.example.com` adalah **domain tunnel (NS)** yang dimasukkan ke aplikasi. Di Cloudflare, record A harus **DNS only** (awan abu-abu), bukan proxied.

Cek setelah beberapa menit:

```bash
dig NS t.example.com +short
```

Hasilnya harus `ns.example.com.`

## 5. Arahkan UDP 53 ke server

Server mendengar di port 5300, lalu trafik UDP 53 dari luar dialihkan ke sana:

```bash
iptables -t nat -I PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300
```

Supaya tetap ada setelah reboot (Debian/Ubuntu):

```bash
apt install -y iptables-persistent
netfilter-persistent save
```

Kalau memakai `ufw`, buka port-nya: `ufw allow 53/udp`.

Aturan ini mengambil **semua** UDP 53 yang masuk ke VPS. Jangan dipakai di VPS yang juga menjalankan server DNS publik (bind, dnsmasq di `0.0.0.0:53`).

## 6. Jalankan sebagai service

Ganti `t.example.com` dengan domain tunnel-mu. Ganti `127.0.0.1:22` dengan port SSH yang dipakai akun pengguna (misalnya port Dropbear).

```bash
useradd --system --no-create-home --shell /usr/sbin/nologin dnstt
chown dnstt:dnstt /etc/dnstt-1ftunnel/server.key

cat > /etc/systemd/system/dnstt-1ftunnel.service <<'EOF'
[Unit]
Description=SlowDNS server untuk 1FTunnel
After=network-online.target
Wants=network-online.target

[Service]
User=dnstt
ExecStart=/usr/local/bin/dnstt-1ftunnel -udp :5300 -privkey-file /etc/dnstt-1ftunnel/server.key -mtu 1232 -record-queue 2048 t.example.com 127.0.0.1:22
Environment=SLOWDNS_KCP_WINDOW=2048
Environment=SLOWDNS_KCP_INTERVAL=10
Environment=SLOWDNS_KCP_ACK_NODELAY=1
Environment=GOGC=300
#Environment=SLOWDNS_APP_LOCK=on
Restart=always
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now dnstt-1ftunnel
systemctl status dnstt-1ftunnel --no-pager
```

## 7. Isi di aplikasi 1FTunnel

Buat config SSH, lalu di **Metode koneksi** pilih **SlowDNS**:

- **NS**: `t.example.com`
- **Public key**: isi `server.pub`
- **Resolver**: biarkan otomatis
- **Tipe**: Otomatis
- Host, port, username, dan password: akun SSH seperti biasa

Butuh **1FTunnel 0.7.22 atau lebih baru**.

## 8. Kunci aplikasi (opsional)

Hapus tanda `#` di baris `Environment=SLOWDNS_APP_LOCK=on`, lalu:

```bash
systemctl daemon-reload
systemctl restart dnstt-1ftunnel
journalctl -u dnstt-1ftunnel -n 20 --no-pager
```

Di log muncul `app lock on: only the 1FTunnel client is accepted`.

| `SLOWDNS_APP_LOCK` | Yang bisa tersambung |
|---|---|
| mati (bawaan) | 1FTunnel semua versi, dan klien dnstt lain |
| `on` | hanya 1FTunnel 0.7.22 ke atas |

Nyalakan setelah semua pengguna memakai 1FTunnel 0.7.22 ke atas. Versi yang lebih lama tidak bisa tersambung selama kunci menyala.

## 9. Pengaturan lanjutan

Semua opsional. Isi lewat baris `Environment=` di file service, lalu `daemon-reload` dan `restart`.

| Variabel | Nilai | Keterangan |
|---|---|---|
| `SLOWDNS_KCP_WINDOW` | 128–16384 | Lebar jendela KCP. Saran: 2048 untuk VPS kecil, 3072 untuk 2 core / 2 GB, 4096 untuk 4 core / 4 GB. |
| `SLOWDNS_KCP_INTERVAL` | 10–50 (ms) | Saran 10. |
| `SLOWDNS_KCP_ACK_NODELAY` | 0 atau 1 | Saran 1. |
| `SLOWDNS_HANDSHAKE_TIMEOUT` | 3–300 (detik) | Bawaan 30. Sesi yang tidak menyelesaikan handshake dibuang. |
| `SLOWDNS_UDP_RCVBUF` | 65536–33554432 (byte), atau 0 | Bawaan 2 MiB. 0 = bawaan sistem. Nilai besar butuh `sysctl -w net.core.rmem_max=...` yang sama besar. |
| `GOGC` | 50–1000 | Saran 300 (lebih hemat CPU). |
| `GOMEMLIMIT` | misalnya `192MiB` | Batas memori lunak, berguna di VPS RAM kecil. |

Flag di `ExecStart`:

| Flag | Keterangan |
|---|---|
| `-udp ADDR` | Alamat UDP yang didengar, boleh beberapa dipisah koma. Wajib. |
| `-privkey-file FILE` | Kunci server dari langkah 3. |
| `-mtu N` | Ukuran maksimal jawaban DNS. Bawaan 1232. |
| `-record-queue N` | Antrean jawaban (100–8192; 0 = 512). Saran 2048. |

Flag `-routes-file`, `-sc-online`, `-hc-domain`, dan `-hc-upstream` dipakai AutoSC 1FORCR dan tidak perlu untuk pemasangan biasa.

### Xray lewat SlowDNS (opsional)

Untuk VMess, VLESS, atau Trojan lewat SlowDNS:

1. Buat domain tunnel kedua dengan record NS yang sama (misalnya `x.example.com`).
2. Siapkan inbound Xray WebSocket **tanpa TLS** di port loopback, dengan path yang sama dengan rute di bawah.
3. Tambahkan dua flag ini di `ExecStart`, sebelum `t.example.com`:

```text
-xray-domain x.example.com -xray-route /vmess=127.0.0.1:10001,/vless=127.0.0.1:10002,/trojan=127.0.0.1:10003
```

## 10. Cek dan masalah umum

Lihat log secara langsung:

```bash
journalctl -u dnstt-1ftunnel -f
```

Saat aplikasi tersambung, muncul baris `begin session`.

| Gejala | Yang dicek |
|---|---|
| Tidak ada `begin session` sama sekali | Record NS (`dig NS t.example.com`), aturan iptables langkah 5, UDP 53 diblokir penyedia VPS. |
| Log `unexpected client payload` | Public key di aplikasi tidak sama dengan `server.pub`. Kalau kunci aplikasi menyala, bisa juga kliennya bukan 1FTunnel 0.7.22 ke atas. |
| Ada `begin session`, lalu `connection refused` | Port SSH di `ExecStart` salah, atau server SSH mati. |
| Service gagal start | `journalctl -u dnstt-1ftunnel -n 50`. Biasanya izin baca `server.key` untuk user `dnstt`. |

## Versi

- dnstt `v1.20260501.0` + 1FORCR `sc-fast22` (AutoSC V.1FSC.156)
- SHA-256 amd64: `4a18b7089fe00c64afdd2a946a46d9ff9955443da2135339890a494afe8afac0`
- SHA-256 arm64: `e8ff391a85c6ab52519d902ec45bd18cb7c42f56f239a166eea5484395146be1`
