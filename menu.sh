#!/bin/bash

red='\e[1;31m'
green='\e[0;32m'
purple='\e[0;35m'
orange='\e[0;33m'
NC='\e[0m'
clear

echo -e "${blue}══════════════════════════════════════════════════════════════════════${neutral}"
echo -e "${green}                               Install package            ${neutral}"
echo -e "${blue}══════════════════════════════════════════════════════════════════════${neutral}"

cd /usr/bin
case "$(uname -m)" in
    x86_64) FST_ARCH=amd64 ;;
    aarch64) FST_ARCH=arm64 ;;
    *) FST_ARCH=amd64 ;;
esac
wget -q -O addshadowsocks "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/addshadowsocks"
wget -q -O addssh "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/addssh"
wget -q -O addtrojan "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/addtrojan"
wget -q -O addvless "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/addvless"
wget -q -O addvmess "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/addvmess"
wget -q -O autokill "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/autokill"
wget -q -O autofix "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/autofix"
wget -q -O backuprestore "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/backuprestore"
wget -q -O backuprestore.js "https://raw.githubusercontent.com/feri99/sc-izin-go/main/helpers/backuprestore.js"

wget -q -O checkshadowsocks "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/checkshadowsocks"
wget -q -O checkssh "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/checkssh"
wget -q -O fst "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/fst"
wget -q -O checktrojan "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/checktrojan"
wget -q -O checkvless "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/checkvless"
wget -q -O checkvmess "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/checkvmess"
wget -q -O fst-ipcheck "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/fst-ipcheck"
wget -q -O /etc/fst-api-url "https://raw.githubusercontent.com/feri99/sc-izin-go/main/domain-api"

wget -q -O dellshadowsocks  "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/dellshadowsocks"
wget -q -O dellssh "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/dellssh"
wget -q -O delltrojan "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/delltrojan"
wget -q -O dellvless "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/dellvless"
wget -q -O dellvmess "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/dellvmess"

wget -q -O exp "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/exp"
wget -q -O features "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/features"
wget -q -O limitip "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/limitip"
wget -q -O logclear "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/logclear"

wget -q -O menu "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/menu"
wget -q -O menushadowsocks "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/menushadowsocks"
wget -q -O menussh "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/menussh"
wget -q -O menutrojan "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/menutrojan"
wget -q -O menuvless "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/menuvless"
wget -q -O menuvmess "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/menuvmess"

wget -q -O quota "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/quota"

wget -q -O renewssh  "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/renewssh"
wget -q -O renewtrojan  "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/renewtrojan"
wget -q -O renewvmess  "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/renewvmess"
wget -q -O renewvless  "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/renewvless"

wget -q -O trialtrojan "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/trialtrojan"
wget -q -O trialvmess "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/trialvmess"
wget -q -O trialvless "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/trialvless"
wget -q -O trialssh "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/trialssh"
wget -q -O trialshadowsocks "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/trialshadowsocks"

wget -q -O exp-warning "https://raw.githubusercontent.com/feri99/sc-izin-go/main/bin/$FST_ARCH/exp-warning"

chmod +x addshadowsocks
chmod +x addssh
chmod +x addtrojan
chmod +x addvless
chmod +x addvmess

chmod +x autokill
chmod +x autofix
chmod +x backuprestore
chmod +x backuprestore.js

chmod +x checkssh
chmod +x fst
chmod +x checktrojan
chmod +x checkvless
chmod +x checkvmess
chmod +x checkshadowsocks
chmod +x fst-ipcheck

chmod +x dellshadowsocks
chmod +x dellssh
chmod +x delltrojan
chmod +x dellvless
chmod +x dellvmess

chmod +x exp
chmod +x features
chmod +x limitip
chmod +x logclear

chmod +x menu
chmod +x menussh
chmod +x menuvless
chmod +x menuvmess
chmod +x menutrojan
chmod +x menushadowsocks

chmod +x quota
chmod +x renewssh
chmod +x renewvless
chmod +x renewtrojan
chmod +x renewvmess

chmod +x trialtrojan
chmod +x trialvmess
chmod +x trialvless
chmod +x trialssh
chmod +x trialshadowsocks
chmod +x exp-warning

echo -e "${blue}══════════════════════════════════════════════════════════════════════${neutral}"
echo -e "${green}                               Install package            ${neutral}"
echo -e "${blue}══════════════════════════════════════════════════════════════════════${neutral}"
cd 
