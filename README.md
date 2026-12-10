# sc-izin-go

Binary Go native (obfuscate) untuk FST Panel VPN — edisi berlisensi.

## Isi repo

- `bin/amd64/` — binary Go (menu, add/trial, check/del, renew, fst-license, fst-ipcheck, fst-update) untuk x86_64
- `bin/arm64/` — binary yang sama untuk aarch64
- `installer/` — installer native Go pengganti wrapper `install-fst-*` (`install-fst-amd64`, `install-fst-arm64`, `install-fst-upcloud-amd64`, `install-fst-upcloud-arm64`)
- `installgo.sh` / `installgo-upcloud.sh` — skrip pengunduh installer
- `domain-api` — URL API lisensi
- `menu.sh` — menu utama

Source `.go` TIDAK ada di repo ini (hanya binary).

## Install

```sh
bash <(curl -sL https://raw.githubusercontent.com/feri99/sc-izin-go/main/installgo.sh)
```

UpCloud:

```sh
bash <(curl -sL https://raw.githubusercontent.com/feri99/sc-izin-go/main/installgo-upcloud.sh)
```

Argumen opsional berurutan: domain lalu kunci lisensi (kunci boleh kosong bila IP sudah terdaftar).
