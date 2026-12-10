#!/usr/bin/env python3
"""File OpenVPN per akun SSH: ssh-<user>-{tcp,ssl,ws}.ovpn di
/var/www/html dengan user/pass tertanam (inline auth-user-pass).
Pakai: fst-ovpn.py make <user>  (password dari stdin)
       fst-ovpn.py del  <user>"""
import os, re, sys

TPL = {"tcp": "/etc/openvpn/client-tcp.ovpn",
       "ssl": "/etc/openvpn/client-ssl.ovpn",
       "ws": "/etc/openvpn/client-ws.ovpn"}
OUT = "/var/www/html/ssh-%s-%s.ovpn"

def user_ok(u):
    return bool(re.fullmatch(r"[a-zA-Z0-9_-]{3,32}", u or ""))

def build(tpl_path, user, passwd):
    with open(tpl_path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    out, done = [], False
    for ln in lines:
        if ln.strip() == "auth-user-pass" and not done:
            out += ["<auth-user-pass>", user, passwd, "</auth-user-pass>"]
            done = True
        else:
            out.append(ln)
    return ("\n".join(out) + "\n") if done else None

def make(user):
    passwd = sys.stdin.readline().rstrip("\n")
    if not user_ok(user) or not passwd or "\r" in passwd:
        return 1
    os.makedirs("/var/www/html", exist_ok=True)
    for kind, tpl in TPL.items():
        try:
            content = build(tpl, user, passwd)
        except OSError:
            content = None
        if content is None:
            continue
        path = OUT % (user, kind)
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)
        os.chmod(path, 0o644)
    return 0

def delete(user):
    if not user_ok(user):
        return 1
    for kind in TPL:
        try:
            os.remove(OUT % (user, kind))
        except FileNotFoundError:
            pass
    return 0

if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "make":
        sys.exit(make(sys.argv[2]))
    if len(sys.argv) == 3 and sys.argv[1] == "del":
        sys.exit(delete(sys.argv[2]))
    sys.exit(2)
