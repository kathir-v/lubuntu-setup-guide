#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# bootstrap-remote.sh
# One-time prep at the keyboard of a freshly installed Lubuntu machine, so you
# can then take it over from your admin PC over SSH and run everything remotely.
#
# This always sets up Tailscale, so you connect to the same 100.x.x.x address
# whether the machine is on your Wi-Fi or at a remote site.
# Safe to re-run.
#
# Usage:
#   bash bootstrap-remote.sh                 # SSH + firewall + Tailscale
#   bash bootstrap-remote.sh --no-tailscale  # SSH + firewall only (LAN IP)
#
# Run as your normal user (it asks for sudo). Do NOT run with sudo.
# -----------------------------------------------------------------------------
set -Eeuo pipefail

WITH_TS=1
for a in "$@"; do
  case "$a" in
    --no-tailscale) WITH_TS=0 ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $a (use --help)"; exit 1 ;;
  esac
done

(( EUID != 0 )) || { echo "Run as your normal user, not root."; exit 1; }
sudo -v || { echo "sudo is required."; exit 1; }

echo "==> Installing the SSH server and firewall"
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y openssh-server ufw curl

echo "==> Allowing SSH through the firewall (so a later 'ufw enable' can't lock you out)"
sudo ufw allow OpenSSH
sudo systemctl enable --now ssh

if (( WITH_TS )); then
  echo "==> Installing Tailscale"
  curl -fsSL https://tailscale.com/install.sh -o /tmp/ts-install.sh
  echo "    (installer saved to /tmp/ts-install.sh — review it later with: less /tmp/ts-install.sh)"
  sh /tmp/ts-install.sh
  sudo systemctl enable --now tailscaled

  echo
  echo "==> Connecting this machine to your tailnet"
  echo "    A sign-in URL will appear (or a browser opens). Sign in with the SAME"
  echo "    Tailscale account your admin PC uses, then come back here."
  sudo tailscale up
fi

echo
echo "================  HOW TO CONNECT FROM YOUR ADMIN PC  ================"
if (( WITH_TS )); then
  TS_IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
  if [[ -n "${TS_IP}" ]]; then
    echo "  From anywhere:  ssh ${USER}@${TS_IP}"
  else
    echo "  Run 'tailscale ip -4' once sign-in is done, then: ssh ${USER}@<100.x.x.x>"
  fi
  echo "  (the admin PC must have Tailscale installed and on the same account)"
else
  LAN_IP="$(hostname -I | awk '{print $1}')"
  echo "  Same Wi-Fi:  ssh ${USER}@${LAN_IP}"
fi
echo "  Log in as:   ${USER}"
echo "===================================================================="
