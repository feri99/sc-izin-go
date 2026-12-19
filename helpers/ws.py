import socket, threading, select, signal, sys, time, getopt
import fcntl, hashlib, json, os, re, subprocess

# Listen
LISTENING_ADDR = '0.0.0.0'
if sys.argv[1:]:
    LISTENING_PORTS = [int(port) for port in sys.argv[1].split(',')]
else:
    LISTENING_PORTS = [10015]
# Passwd
PASS = ''

# CONST
BUFLEN = 4096 * 4
TIMEOUT = 60
DEFAULT_HOSTS = ['127.0.0.1:2222', '127.0.0.1:109', '127.0.0.1:2223', '127.0.0.1:2222', '127.0.0.1:1194']
RESPONSE = 'HTTP/1.1 101 Switching Protocol\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: foo\r\n\r\n'

class Server(threading.Thread):
    def __init__(self, host, ports):
        threading.Thread.__init__(self)
        self.running = False
        self.host = host
        self.ports = ports
        self.threads = []
        self.threadsLock = threading.Lock()
        self.logLock = threading.Lock()

    def run(self):
        self.socs = []
        for port in self.ports:
            soc = socket.socket(socket.AF_INET)
            soc.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            soc.settimeout(2)
            soc.bind((self.host, port))
            soc.listen(0)
            self.socs.append(soc)
        self.running = True

        try:
            while self.running:
                for soc in self.socs:
                    try:
                        c, addr = soc.accept()
                        c.setblocking(1)
                    except socket.timeout:
                        continue

                    conn = ConnectionHandler(c, self, addr)
                    conn.start()
                    self.addConn(conn)
        finally:
            self.running = False
            for soc in self.socs:
                soc.close()

    def printLog(self, log):
        self.logLock.acquire()
        print(log)
        self.logLock.release()

    def addConn(self, conn):
        try:
            self.threadsLock.acquire()
            if self.running:
                self.threads.append(conn)
        finally:
            self.threadsLock.release()

    def removeConn(self, conn):
        try:
            self.threadsLock.acquire()
            self.threads.remove(conn)
        finally:
            self.threadsLock.release()

    def close(self):
        try:
            self.running = False
            self.threadsLock.acquire()

            threads = list(self.threads)
            for c in threads:
                c.close()
        finally:
            self.threadsLock.release()


class ConnectionHandler(threading.Thread):
    def __init__(self, socClient, server, addr):
        threading.Thread.__init__(self)
        self.clientClosed = False
        self.targetClosed = True
        self.client = socClient
        self.client_buffer = ''
        self.server = server
        self.log = 'Connection: ' + str(addr)

    def close(self):
        try:
            if not self.clientClosed:
                self.client.shutdown(socket.SHUT_RDWR)
                self.client.close()
        except:
            pass
        finally:
            self.clientClosed = True

        try:
            if not self.targetClosed:
                self.target.shutdown(socket.SHUT_RDWR)
                self.target.close()
        except:
            pass
        finally:
            self.targetClosed = True

    def run(self):
        try:
            self.client_buffer = self.client.recv(BUFLEN).decode()

            hostPort = self.findHeader(self.client_buffer, 'X-Real-Host').strip()

            # Banner per akun cuma ada di OpenSSH (2222); Dropbear
            # banner-nya statis buat semua orang. Jadi klien tanpa
            # X-Real-Host mendarat di 2222 lewat DEFAULT_HOSTS[0], dan
            # payload lama yang masih menunjuk Dropbear 109/143
            # dialihkan ke sana juga. Host-nya tidak diperiksa karena
            # payload [host_port] mengirim domain server, bukan
            # 127.0.0.1. Port lain tidak disentuh: 1194 harus tetap
            # sampai OpenVPN, dan begitu juga tujuan lain.
            if hostPort == '':
                hostPort = DEFAULT_HOSTS[0]
            if hostPort.rsplit(":",1)[-1] in ("109","143"):
                hostPort = "127.0.0.1:2222"

            split = self.findHeader(self.client_buffer, 'X-Split')

            if split != '':
                self.client.recv(BUFLEN)

            if hostPort != '':
                self.method_CONNECT(hostPort)
            else:
                print('- No X-Real-Host!')
                self.client.send('HTTP/1.1 400 NoXRealHost!\r\n\r\n'.encode())

        except Exception as e:
            self.log += ' - error: ' + str(e)
            self.server.printLog(self.log)
            pass
        finally:
            if not self.clientClosed:
                self.client.sendall(RESPONSE.encode())
            self.close()
            self.server.removeConn(self)

    def findHeader(self, head, header):
        aux = head.find(header + ': ')

        if aux == -1:
            return ''

        aux = head.find(':', aux)
        head = head[aux+2:]
        aux = head.find('\r\n')

        if aux == -1:
            return ''

        return head[:aux]

    def connect_target(self, host):
        i = host.find(':')
        if i != -1:
            port = int(host[i+1:])
            host = host[:i]
        else:
            if self.method == 'CONNECT':
                port = 443
            else:
                port = sys.argv[1]

        (soc_family, soc_type, proto, _, address) = socket.getaddrinfo(host, port)[0]

        self.target = socket.socket(soc_family, soc_type, proto)
        self.targetClosed = False
        self.target.connect(address)

    def method_CONNECT(self, path):
        self.log += ' - CONNECT ' + path

        self.connect_target(path)
        self.client.sendall(RESPONSE.encode())
        self.client_buffer = ''

        self.server.printLog(self.log)
        self.doCONNECT()

    def doCONNECT(self):
        socs = [self.client, self.target]
        count = 0
        error = False
        while True:
            count += 1
            (recv, _, err) = select.select(socs, [], socs, 3)
            if err:
                error = True
            if recv:
                for in_ in recv:
                    try:
                        data = in_.recv(BUFLEN)
                        if data:
                            if in_ is self.target:
                                self.client.send(data)
                            else:
                                while data:
                                    byte = self.target.send(data)
                                    data = data[byte:]

                            count = 0
                        else:
                            break
                    except:
                        error = True
                        break
            if count == TIMEOUT:
                error = True
            if error:
                break


def print_usage():
    print('Usage: proxy.py -p <port1,port2,...>')
    print('       proxy.py -b <bindAddr> -p <port1,port2,...>')
    print('       proxy.py -b 0.0.0.0 -p 80,443')

def parse_args(argv):
    global LISTENING_ADDR
    global LISTENING_PORTS
    
    try:
        opts, args = getopt.getopt(argv, "hb:p:", ["bind=", "port="])
    except getopt.GetoptError:
        print_usage()
        sys.exit(2)
    for opt, arg in opts:
        if opt == '-h':
            print_usage()
            sys.exit()
        elif opt in ("-b", "--bind"):
            LISTENING_ADDR = arg
        elif opt in ("-p", "--port"):
            LISTENING_PORTS = [int(port) for port in arg.split(',')]



# ================= JEMBATAN MIGRASI BANNER (2026-12-19) =================
#
# Kenapa panel/ws.py tiba-tiba boleh menjalankan fst-update sendiri?
#
# Updater lama di VPS pelanggan belum kenal file banner/kuota. Dia
# memang mengganti /usr/bin/fst-update di tengah jalan, tapi proses
# yang sedang jalan tetap kode lama, jadi tanpa jembatan ini banner
# baru terpasang kalau pengguna update dua kali. Agus menegaskan satu
# kali update harus cukup.
#
# Panel dan ws.py satu-satunya file yang updater lama pasang DAN
# jalankan: panel di-restart sebelum binary baru diunduh, ws.py
# sesudahnya. Jadi kodenya wajib tinggal di dua file ini, bukan file
# helper baru yang updater lama tidak akan pernah unduh. Blok ini
# sengaja diduplikat persis di fst-api.py dan ws.py; kalau diubah,
# ubah dua-duanya. Panel jembatan utamanya (root penuh), ws.py
# cadangan kalau panel tidak jalan, dan ws.py menahan diri sebentar
# supaya panel dapat giliran duluan.
#
# Jalur normalnya membosankan: sesudah start, thread latar melihat
# banner sudah lengkap lalu mati. Dia cuma bekerja kalau komponennya
# belum lengkap, dan itu pun sesudah menunggu fst-update yang sedang
# jalan selesai lalu memeriksa ulang, karena updater baru yang
# sedang jalan memang akan memasangnya sendiri di langkah banner.
#
# Kenapa ini tidak bisa muter tanpa akhir:
#
#   * Percobaan dicatat ke disk SEBELUM update diluncurkan, jadi
#     restart panel/ws di tengah update (updater memang me-restart
#     dua-duanya) tidak menghapus hitungannya. Tanpa itu, banner yang
#     404 di repo jadi lingkaran update selamanya: update gagal,
#     layanan hidup lagi, banner tetap belum ada, update lagi.
#   * Jatahnya tiga percobaan per binary fst-update, dikenali dari
#     hash-nya, dengan jeda membesar. Habis itu berhenti dan cuma
#     meninggalkan baris log; update manual dari menu tetap jalan.
#     Binary yang berganti dapat jatah baru karena itu rilis baru,
#     tapi catatan binary lama tetap disimpan, jadi repo yang
#     bolak-balik menyajikan dua binary tidak bisa me-reset jatah.
#   * Dua jembatan tidak bisa jalan barengan: satu flock bersama,
#     ditambah nama unit systemd yang tetap sehingga systemd sendiri
#     menolak unit kedua dengan nama sama.
#   * Update-nya diluncurkan lewat systemd-run, bukan anak proses
#     biasa. Anak proses layanan systemd ikut mati kalau layanannya
#     di-restart, dan updater me-restart panel dan ws. Dari ws.py
#     lebih parah lagi: unitnya CapabilityBoundingSet terbatas plus
#     NoNewPrivileges, jadi anak prosesnya kehilangan CAP_CHOWN dan
#     kawan-kawannya. Unit transien dimulai PID 1, jadi dia dapat
#     capability penuh dan selamat dari restart dua-duanya.
#   * Installer tidak pernah diganggu. Dia menyalakan ws sebelum
#     langkah banner-nya, jadi ws yang baru hidup memang melihat
#     banner belum ada. Thread yang pernah melihat installer jalan
#     tidak akan memicu update sama sekali: installer yang selesai
#     meninggalkan banner lengkap, yang gagal harus dijalankan ulang
#     manusia, bukan ditambal updater di VPS setengah jadi. Unit
#     panel yang belum ada juga menghentikan jembatan, karena panel
#     dipasang sesudah banner; itu yang menjaga install gagal tetap
#     aman sesudah reboot.
#
# Sesudah banner lengkap di semua VPS, blok ini cuma satu pemeriksaan
# file pas start. Updater baru juga menjalankan dirinya ulang kalau
# binary-nya berganti, jadi masalah yang sama tidak terulang untuk
# komponen masa depan; jembatan ini khusus menyeberangkan updater
# lama yang belum punya kemampuan itu.

_MIGRASI_DIR = "/var/lib/fst"
_MIGRASI_STATE = _MIGRASI_DIR + "/banner-migrasi.json"
_MIGRASI_LOCK = _MIGRASI_DIR + "/banner-migrasi.lock"
_MIGRASI_SKRIP = ("/usr/local/bin/fst-banner", "/usr/local/bin/fst-banner-sync",
                  "/usr/local/bin/fst-ssh-quota")
_MIGRASI_UNIT = ("/etc/systemd/system/fst-banner.service",
                 "/etc/systemd/system/fst-banner.path",
                 "/etc/systemd/system/fst-banner.timer",
                 "/etc/systemd/system/fst-ssh-quota.service")
# Symlink hasil systemctl enable. Unit yang cuma ada di disk tapi
# tidak pernah dinyalakan bukan banner yang jalan.
_MIGRASI_AKTIF = ("/etc/systemd/system/multi-user.target.wants/fst-banner.path",
                  "/etc/systemd/system/timers.target.wants/fst-banner.timer",
                  "/etc/systemd/system/multi-user.target.wants/fst-ssh-quota.service")
_MIGRASI_INCLUDE = re.compile(r"(?m)^[ \t]*Include[ \t]+(/etc/ssh/)?sshd_config\.d/\*\.conf")


def _migrasi_log(sumber, pesan):
    try:
        print("[fst-migrasi/%s] %s" % (sumber, pesan), flush=True)
    except Exception:
        pass


def _migrasi_angka_env(nama, bawaan):
    try:
        return float(os.environ[nama])
    except Exception:
        return bawaan


def _migrasi_jeda():
    """Jeda sebelum percobaan ke-1, ke-2, ke-3. Panjang daftarnya
    adalah jatah percobaannya, jadi tidak ada angka kedua yang bisa
    tidak sinkron dengan yang ini. Env cuma buat sandbox, supaya tes
    404 tidak menunggu berjam-jam."""
    mentah = os.environ.get("FST_BANNER_MIGRASI_JEDA", "")
    if mentah:
        try:
            jeda = [float(x) for x in mentah.split(",") if x.strip() != ""]
            if jeda:
                return jeda
        except ValueError:
            pass
    return [0.0, 1800.0, 21600.0]  # sekarang, +30 menit, +6 jam


def _migrasi_lengkap():
    for f in _MIGRASI_SKRIP:
        if not (os.path.isfile(f) and os.access(f, os.X_OK) and os.path.getsize(f) > 0):
            return False
    for f in _MIGRASI_UNIT:
        if not (os.path.isfile(f) and os.path.getsize(f) > 0):
            return False
    for f in _MIGRASI_AKTIF:
        if not os.path.lexists(f):
            return False
    if not os.path.isfile("/etc/ssh/sshd_config.d/90-fst-banner.conf"):
        return False
    try:
        with open("/etc/ssh/sshd_config", "r", errors="replace") as fh:
            return bool(_MIGRASI_INCLUDE.search(fh.read()))
    except OSError:
        return False


def _migrasi_proses():
    """(updater_jalan, installer_jalan) dari /proc.

    Yang dilihat nama binary-nya, dari exe kalau boleh dibaca dan dari
    argv[0] kalau tidak. Proses sendiri dan anak systemd-run kita
    tidak ikut: nama mereka python3/systemd-run, sedangkan updater
    yang diluncurkan unit transien memang muncul sebagai fst-update
    dan memang harus ditunggu."""
    updater = installer = False
    try:
        daftar = os.listdir("/proc")
    except OSError:
        return False, False
    for pid in daftar:
        if not pid.isdigit() or int(pid) == os.getpid():
            continue
        nama = ""
        try:
            nama = os.path.basename(os.readlink("/proc/%s/exe" % pid))
            if nama.endswith(" (deleted)"):
                nama = nama[:-len(" (deleted)")]
        except OSError:
            nama = ""
        if not nama:
            try:
                with open("/proc/%s/cmdline" % pid, "rb") as fh:
                    argv0 = fh.read().split(b"\0")[0].decode("utf-8", "replace")
                nama = os.path.basename(argv0)
            except OSError:
                continue
        if nama == "fst-update":
            updater = True
        elif nama.startswith("install-fst"):
            installer = True
    return updater, installer


def _migrasi_hash_updater():
    h = hashlib.sha256()
    with open("/usr/bin/fst-update", "rb") as fh:
        for blok in iter(lambda: fh.read(1 << 20), b""):
            h.update(blok)
    return h.hexdigest()


def _migrasi_baca_state():
    try:
        with open(_MIGRASI_STATE, "r") as fh:
            state = json.load(fh)
        if isinstance(state, dict) and isinstance(state.get("binary"), dict):
            return state
    except Exception:
        pass
    return {"binary": {}}


def _migrasi_tulis_state(state):
    # Temp + rename, karena proses ini bisa dimatikan restart kapan
    # saja dan state setengah jadi akan terbaca kosong, yang artinya
    # jatah percobaan kembali penuh.
    os.makedirs(_MIGRASI_DIR, exist_ok=True)
    sementara = "%s.tmp.%d" % (_MIGRASI_STATE, os.getpid())
    with open(sementara, "w") as fh:
        json.dump(state, fh)
        fh.flush()
        os.fsync(fh.fileno())
    os.chmod(sementara, 0o600)
    os.replace(sementara, _MIGRASI_STATE)


def _migrasi_jalankan(sumber, tunda):
    poll = _migrasi_angka_env("FST_BANNER_MIGRASI_POLL", 5.0)
    jeda = _migrasi_jeda()
    kunci = None
    sudah_tunda = False
    while True:
        if _migrasi_lengkap():
            return
        updater, installer = _migrasi_proses()
        if installer:
            _migrasi_log(sumber, "installer sedang jalan, jembatan tidak ikut campur")
            return
        if updater:
            time.sleep(poll)
            continue
        if tunda and not sudah_tunda:
            # Cadangan memberi panel kesempatan mengambil kunci dulu.
            sudah_tunda = True
            time.sleep(tunda)
            continue
        if kunci is None:
            try:
                os.makedirs(_MIGRASI_DIR, exist_ok=True)
                kunci = open(_MIGRASI_LOCK, "a+")
                fcntl.flock(kunci, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                if kunci is not None:
                    kunci.close()
                    kunci = None
                time.sleep(poll)  # jembatan sebelah yang pegang
                continue
            # Di bawah kunci periksa ulang dua-duanya: antara cek di
            # atas dan kunci didapat, sebelah bisa saja baru selesai.
            continue

        # Kunci dipegang, tidak ada updater/installer, belum lengkap.
        try:
            sidik = _migrasi_hash_updater()
        except OSError as e:
            _migrasi_log(sumber, "/usr/bin/fst-update tidak bisa dibaca (%s), berhenti" % e)
            return
        state = _migrasi_baca_state()
        catatan = state["binary"].get(sidik) or {"percobaan": 0, "terakhir": 0}
        ke = int(catatan.get("percobaan", 0))
        if ke >= len(jeda):
            _migrasi_log(sumber, "banner belum lengkap tapi jatah %d percobaan untuk "
                         "fst-update ini sudah habis; jalankan update manual dari menu "
                         "sesudah penyebabnya beres (lihat journalctl -u fst-banner-migrasi)"
                         % len(jeda))
            return
        sisa = float(catatan.get("terakhir", 0)) + jeda[ke] - time.time() if ke else 0.0
        if sisa > 0:
            time.sleep(min(sisa, poll))
            continue

        catatan = {"percobaan": ke + 1, "terakhir": time.time(), "sumber": sumber}
        state["binary"][sidik] = catatan
        # Simpan beberapa binary terakhir saja; yang penting binary
        # yang baru saja diganti tidak langsung dilupakan.
        if len(state["binary"]) > 4:
            urut = sorted(state["binary"].items(),
                          key=lambda kv: kv[1].get("terakhir", 0), reverse=True)
            state["binary"] = dict(urut[:4])
        _migrasi_tulis_state(state)

        perintah = ["systemd-run", "--unit=fst-banner-migrasi", "--collect",
                    "--wait", "--quiet",
                    "--description=FST migrasi banner SSH (update sekali jalan)"]
        for nama in ("FST_UPDATE_BASE", "FST_UPDATE_GO_BASE"):
            if os.environ.get(nama):
                perintah.append("--setenv=%s=%s" % (nama, os.environ[nama]))
        perintah.append("/usr/bin/fst-update")
        _migrasi_log(sumber, "banner/kuota belum lengkap, menjalankan fst-update "
                     "percobaan %d dari %d lewat unit systemd sendiri"
                     % (ke + 1, len(jeda)))
        try:
            hasil = subprocess.run(perintah)
            _migrasi_log(sumber, "fst-update selesai dengan kode %d" % hasil.returncode)
        except Exception as e:
            _migrasi_log(sumber, "systemd-run gagal diluncurkan: %s" % e)
        # Putaran berikutnya menilai ulang dari disk. Proses ini
        # sendiri biasanya sudah di-restart updater di tengah jalan,
        # dan penggantinya yang menemukan banner lengkap.


def _migrasi_mulai(sumber, tunda=0.0):
    if os.geteuid() != 0:
        return
    if not os.path.isfile("/etc/systemd/system/fst-api.service"):
        return  # instalasi belum jadi; lihat komentar di atas
    if not os.access("/usr/bin/fst-update", os.X_OK):
        return
    if tunda:  # cuma cadangan yang menahan diri
        tunda = _migrasi_angka_env("FST_BANNER_MIGRASI_TUNDA", tunda)

    def aman():
        try:
            _migrasi_jalankan(sumber, tunda)
        except Exception as e:  # jembatan tidak boleh menjatuhkan layanan
            _migrasi_log(sumber, "jembatan berhenti karena error: %r" % (e,))

    threading.Thread(target=aman, name="fst-banner-migrasi", daemon=True).start()
# ======================= AKHIR JEMBATAN MIGRASI =======================

def main(host=LISTENING_ADDR, ports=LISTENING_PORTS):
    _migrasi_mulai("ws", tunda=30.0)
    print("\n:-------PythonProxy-------:\n")
    print("Listening addr: " + LISTENING_ADDR)
    print("Listening ports: " + ', '.join(map(str, LISTENING_PORTS)) + "\n")
    print(":-------------------------:\n")
    server = Server(LISTENING_ADDR, LISTENING_PORTS)
    server.start()
    while True:
        try:
            time.sleep(2)
        except KeyboardInterrupt:
            print('Stopping...')
            server.close()
            break

#######    parse_args(sys.argv[1:])
if __name__ == '__main__':
    main()
