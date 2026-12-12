#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# bootstrap-remote.sh
# One-time prep at the keyboard of a freshly installed Lubuntu machine, so you
# can then take it over from your admin PC over SSH and RDP and run everything
# remotely.
#
# Sets up: SSH server, Tailscale (same 100.x.x.x address on Wi-Fi or remote),
# xrdp (Windows-style Remote Desktop), and a firewall that is turned ON with
# only the needed ports open (SSH anywhere on the tailnet, RDP only over Tailscale).
# Safe to re-run.
#
# Usage:
#   bash bootstrap-remote.sh                 # SSH + Tailscale + xrdp + firewall
#   bash bootstrap-remote.sh --no-xrdp       # skip Remote Desktop
#   bash bootstrap-remote.sh --no-tailscale  # SSH + xrdp on the LAN only (no Tailscale)
#
# Tailscale sign-in: by default a browser opens. To register with an auth key
# instead, set TS_AUTHKEY first (TS_AUTHKEY=tskey-... bash bootstrap-remote.sh)
# or paste it at the hidden prompt. Never hard-code or publish an auth key.
#
# Run as your normal user (it asks for sudo). Do NOT run with sudo.
# -----------------------------------------------------------------------------
set -Eeuo pipefail

WITH_TS=1
WITH_XRDP=1
for a in "$@"; do
  case "$a" in
    --no-tailscale) WITH_TS=0 ;;
    --no-xrdp)      WITH_XRDP=0 ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $a (use --help)"; exit 1 ;;
  esac
done

(( EUID != 0 )) || { echo "Run as your normal user, not root."; exit 1; }
sudo -v || { echo "sudo is required."; exit 1; }

echo "==> Installing packages"
PKGS=(openssh-server ufw curl)
(( WITH_XRDP )) && PKGS+=(xrdp xorgxrdp)
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${PKGS[@]}"

echo "==> Enabling SSH and allowing it through the firewall"
sudo ufw allow OpenSSH
sudo systemctl enable --now ssh

if (( WITH_XRDP )); then
  echo "==> Enabling Remote Desktop (xrdp)"
  sudo adduser xrdp ssl-cert 2>/dev/null || true   # lets xrdp read its TLS cert
  # xrdp's Xorg backend must be allowed to start an X server as a non-console user,
  # or sessions fail with "X server could not be started".
  printf 'allowed_users=anybody\nneeds_root_rights=yes\n' | sudo tee /etc/X11/Xwrapper.config >/dev/null
  # Remote Desktop starts the desktop via /etc/X11/Xsession without a session
  # name, so it runs plain LXQt (no /etc/xdg/xdg-Lubuntu: black wallpaper, bare
  # panel) and saves those settings. Name the session "Lubuntu" when none is set;
  # Xsession.d/60x11-common_xdg_path then adds Lubuntu's defaults.
  if [[ -f /usr/share/xsessions/Lubuntu.desktop ]]; then
    # shellcheck disable=SC2016  # literal $DESKTOP_SESSION: expanded later by Xsession, not here
    printf '%s\n' '# Added by bootstrap-remote.sh: sessions without a name (Remote Desktop) start as Lubuntu.' \
      'if [ -z "$DESKTOP_SESSION" ]; then DESKTOP_SESSION=Lubuntu; export DESKTOP_SESSION; fi' \
      | sudo tee /etc/X11/Xsession.d/55lubuntu-default-session >/dev/null
  fi
  # The login box should offer only "Xorg" (the session type that works here);
  # comment out Xvnc, vnc-any and neutrinordp-any (backup kept, safe to re-run).
  if [[ -f /etc/xrdp/xrdp.ini ]]; then
    sudo cp -p /etc/xrdp/xrdp.ini "/etc/xrdp/xrdp.ini.bak.$(date +%Y%m%d-%H%M%S)"
    sudo python3 - /etc/xrdp/xrdp.ini <<'XRDP'
import re, sys
path = sys.argv[1]
drop = {"Xvnc", "vnc-any", "neutrinordp-any"}
out, cur = [], None
for line in open(path, encoding="utf-8").read().splitlines():
    s = line.strip()
    m = re.fullmatch(r"\[([^\]]+)\]", s)
    if m: cur = m.group(1)                       # a live (uncommented) section header
    if cur in drop and s and not s.startswith(("#", ";")):
        line = "#" + line
    out.append(line)
open(path, "w", encoding="utf-8").write("\n".join(out) + "\n")
XRDP
    grep -q '^\[Xorg\]' /etc/xrdp/xrdp.ini || echo "WARNING: no [Xorg] entry in /etc/xrdp/xrdp.ini; restore the .bak next to it"
  fi
  sudo systemctl enable xrdp
  sudo systemctl restart xrdp
fi

if (( WITH_TS )); then
  echo "==> Installing Tailscale"
  curl -fsSL https://tailscale.com/install.sh -o /tmp/ts-install.sh
  echo "    (installer saved to /tmp/ts-install.sh — review it later with: less /tmp/ts-install.sh)"
  sh /tmp/ts-install.sh
  sudo systemctl enable --now tailscaled
  sudo ufw allow 41641/udp comment 'tailscale direct'       # better P2P; DERP still works without it
  if (( WITH_XRDP )); then
    echo "==> Allowing RDP ONLY over the Tailscale interface (never the open internet)"
    sudo ufw allow in on tailscale0 to any port 3389 proto tcp comment 'xrdp over tailscale'
  fi
elif (( WITH_XRDP )); then
  echo "==> NOTE: without Tailscale, RDP (3389) is NOT opened in the firewall."
  echo "    Add a rule yourself for your trusted LAN only, e.g.:"
  echo "    sudo ufw allow from 192.168.0.0/16 to any port 3389 proto tcp"
fi

echo "==> Turning the firewall ON (default: deny incoming, allow outgoing)"
sudo ufw --force enable
sudo ufw status verbose

if (( WITH_TS )); then
  echo
  echo "==> Connecting this machine to your tailnet"
  # Auth key: from the TS_AUTHKEY environment variable, else a hidden prompt.
  # Leave it blank to sign in with a browser instead. NEVER hard-code a key here
  # or publish one — it lets any machine join your tailnet.
  AUTHKEY="${TS_AUTHKEY:-}"
  if [[ -z "$AUTHKEY" ]]; then
    echo "    Paste a Tailscale auth key to register automatically (for a PERMANENT"
    echo "    machine use a single-use, NON-ephemeral key), or just press Enter to get"
    echo "    a sign-in URL you can open in your admin PC's browser."
    read -rsp "    Auth key (hidden, or Enter for URL sign-in): " AUTHKEY < /dev/tty || true; echo
  fi
  if [[ -n "$AUTHKEY" ]]; then
    sudo tailscale up --auth-key="$AUTHKEY"
  else
    echo "    A sign-in URL will appear below. Open it in a browser on your ADMIN PC"
    echo "    (already signed in to Tailscale) and approve — this machine needs no browser."
    echo "    Afterwards, 'Disable key expiry' on this device in the admin console so it"
    echo "    stays in your tailnet permanently."
    sudo tailscale up
  fi
  unset AUTHKEY TS_AUTHKEY
fi

echo
echo "================  HOW TO CONNECT FROM YOUR ADMIN PC  ================"
if (( WITH_TS )); then
  TS_IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
  TARGET="${TS_IP:-<100.x.x.x>}"
  [[ -z "$TS_IP" ]] && echo "  (run 'tailscale ip -4' once sign-in finishes to get the address)"
  echo "  SSH:  ssh ${USER}@${TARGET}"
  (( WITH_XRDP )) && echo "  RDP:  Windows Remote Desktop -> ${TARGET}   (log in as any of your users)"
  echo "  (the admin PC must have Tailscale installed and on the same account)"
else
  LAN_IP="$(hostname -I | awk '{print $1}')"
  echo "  SSH:  ssh ${USER}@${LAN_IP}"
  (( WITH_XRDP )) && echo "  RDP:  Windows Remote Desktop -> ${LAN_IP}  (after you open port 3389 for your LAN)"
fi
echo "  Log in as:   ${USER}"
echo "===================================================================="
