# sc-izin-go

Binary Go untuk FST Panel edisi lisensi.

- bin/amd64, bin/arm64: binary menu, add/trial, check/del, renew, fst-license, fst-ipcheck, fst-update
- installer: installer native Go
- menu.sh, installgo.sh, installgo-upcloud.sh, domain-api
- panel, config, helpers, fodder, slowdns: panel web, config nginx/xray/haproxy, helper, aset installer, modul slowdns

Install:

```sh
bash <(curl -sL https://raw.githubusercontent.com/feri99/sc-izin-go/main/installgo.sh)
```

UpCloud:

```sh
bash <(curl -sL https://raw.githubusercontent.com/feri99/sc-izin-go/main/installgo-upcloud.sh)
```

Argumen: domain, lalu kunci lisensi (boleh kosong kalau IP sudah terdaftar).
