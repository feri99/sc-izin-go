#!/bin/bash
case "$(uname -m)" in
  x86_64)  ARCH=amd64 ;;
  aarch64) ARCH=arm64 ;;
  *) echo "Arsitektur tidak didukung: $(uname -m)"; exit 1 ;;
esac
URL="https://raw.githubusercontent.com/feri99/sc-izin-go/main/installer/install-fst-$ARCH"
curl -sL "$URL" -o /tmp/install-fst || { echo "Gagal mengunduh installer."; exit 1; }
chmod +x /tmp/install-fst
exec /tmp/install-fst "$@"
