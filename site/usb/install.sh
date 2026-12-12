#!/bin/bash
# =============================================================================
# install.sh — guided Lubuntu install from the USB stick (ADR-0010)
#
# Lives next to site.conf in the "site" folder at the root of the USB stick.
# In "Try Lubuntu" press Ctrl+Alt+T and run:
#
#   bash /cdrom/site/install.sh --check   # look only: settings, disk, changes
#   bash /cdrom/site/install.sh           # the real install
#
# What it does:
#   1. Reads site.conf (computer name, admin user, time zone, keyboard, and
#      optionally the Wi-Fi name). No passwords are ever stored on the stick.
#   2. Asks for the Wi-Fi name (if site.conf leaves it blank: pick a number
#      from the list of networks in range), then the Wi-Fi password and the
#      admin password. Both passwords are SHOWN as
#      typed (deliberate choice, ADR-0010); the screen and scrollback are
#      cleared afterwards. They live only in root-only files in RAM (/run/site).
#   3. Finds the ONE internal disk, the person types ERASE. Every other disk
#      (including this USB stick) is made read-only at kernel level, so even a
#      wrong click in the installer cannot erase it.
#   4. Adjusts the installer (Calamares) for this session only: no user-account
#      page; the admin account, computer name, time zone and keyboard come from
#      site.conf; "Erase disk" preselected; disk encryption option hidden.
#   5. Starts the installer. The person clicks Next / Install / Restart.
#   6. On first boot of the installed system a one-time job creates the Wi-Fi
#      profile (the proven fix-wifi-autoconnect.sh method), then deletes the
#      stored password and disables itself.
# =============================================================================
set -euo pipefail
umask 077   # for our own secret files only; reset to 022 before the installer runs

SELF=$(readlink -f "${BASH_SOURCE[0]}")
SITE_DIR=$(dirname "$SELF")
CONF="$SITE_DIR/site.conf"
WORK=/run/site                       # RAM only, root-only
CAL=/etc/calamares
CAL_ORIG=/etc/calamares.site-orig    # pristine copy, restored before each run
MIN_DISK_GB=16
MODE=install

log()  { printf '\n\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\n\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }
big()  { printf '\n\033[1;37;41m %s \033[0m\n' "$*"; }

usage() { sed -n '2,30p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0; }

for a in "$@"; do
  case "$a" in
    --check) MODE=check ;;
    -h|--help) usage ;;
    *) die "Unknown option: $a  (use --check or nothing)" ;;
  esac
done

# Root is needed (disks, /etc/calamares). -E keeps DISPLAY for the installer.
if (( EUID != 0 )); then exec sudo -E bash "$SELF" "$@"; fi

# -----------------------------------------------------------------------------
# 1. Pre-flight: only ever run inside the Lubuntu live session
# -----------------------------------------------------------------------------
log "Checking this is the Lubuntu live session"
# Lubuntu 26.04 no longer puts boot=casper on the kernel line, so accept it OR
# two independent live-session signs: the root file system is the live overlay
# AND the boot medium (with its casper folder) is mounted at /cdrom.
is_live_session() {
  grep -qw 'boot=casper' /proc/cmdline && return 0
  [[ $(findmnt -no FSTYPE / 2>/dev/null) == overlay ]] || return 1
  [[ -d /cdrom/casper ]] && findmnt -n /cdrom >/dev/null 2>&1
}
if ! is_live_session; then
  info "Kernel line : $(cat /proc/cmdline)"
  info "Root fs     : $(findmnt -no SOURCE,FSTYPE / 2>/dev/null || echo '?')"
  info "/cdrom      : $(findmnt -no SOURCE,FSTYPE /cdrom 2>/dev/null || echo 'not mounted')"
  die "This is not the 'Try Lubuntu' live session. Refusing to run on an installed system."
fi
[[ -f $CAL/settings.conf || -f $CAL_ORIG/settings.conf ]] \
  || die "Installer settings ($CAL/settings.conf) not found."
command -v calamares >/dev/null || die "The installer (calamares) is not available."
command -v python3   >/dev/null || die "python3 is not available."
[[ -e $CAL/OEM_MODE_ACTIVATED ]] && die "The installer was used in OEM mode. Reboot and try again."
pgrep -x calamares >/dev/null && die "The installer window is already open. Close it first, then run this again."
ok "Live session, $(calamares --version 2>/dev/null | head -1)"

# -----------------------------------------------------------------------------
# 2. Read site.conf safely (never 'source' it)
# -----------------------------------------------------------------------------
log "Reading $CONF"
[[ -r $CONF ]] || die "site.conf not found next to install.sh ($CONF)."
declare -A C=()
n=0
while IFS= read -r line || [[ -n $line ]]; do
  n=$((n+1)); line=${line%$'\r'}                       # tolerate Windows CRLF
  [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
  if [[ $line =~ ^[[:space:]]*([A-Z_]+)[[:space:]]*=[[:space:]]*\"([^\"]*)\"[[:space:]]*$ ]] \
  || [[ $line =~ ^[[:space:]]*([A-Z_]+)[[:space:]]*=[[:space:]]*([^\"[:space:]]*)[[:space:]]*$ ]]; then
    k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
    case $k in
      WIFI_SSID|HOSTNAME|ADMIN_USER|ADMIN_FULLNAME|TIMEZONE|KEYBOARD_LAYOUT) C[$k]=$v ;;
      *) warn "site.conf line $n: unknown key $k (ignored)" ;;
    esac
  else
    die "site.conf line $n is not KEY=\"value\": $line"
  fi
done < "$CONF"

S_SSID=${C[WIFI_SSID]:-}
S_HOST=${C[HOSTNAME]:-}; S_HOST=${S_HOST,,}             # computer names are lower case
S_ADMIN=${C[ADMIN_USER]:-}
S_FULLNAME=${C[ADMIN_FULLNAME]:-$S_ADMIN}
S_TZ=${C[TIMEZONE]:-}
S_KB=${C[KEYBOARD_LAYOUT]:-us}

[[ $S_HOST =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
  || die "HOSTNAME '$S_HOST': use letters, digits and '-' only (max 63)."
[[ $S_ADMIN =~ ^[a-z][a-z0-9_-]{0,30}$ ]] \
  || die "ADMIN_USER '$S_ADMIN': lower-case letters, digits, '-' or '_', starting with a letter."
case $S_ADMIN in root|lubuntu|nobody|daemon|bin|sys) die "ADMIN_USER '$S_ADMIN' is a reserved name." ;; esac
[[ $S_FULLNAME != *[:,]* && ${#S_FULLNAME} -le 64 ]] \
  || die "ADMIN_FULLNAME must not contain ':' or ',' (max 64 characters)."
[[ $S_TZ =~ ^[A-Za-z_]+(/[A-Za-z0-9_+-]+){1,2}$ && -f /usr/share/zoneinfo/$S_TZ ]] \
  || die "TIMEZONE '$S_TZ' is not a valid time zone (example: Asia/Tokyo)."
[[ $S_KB =~ ^[a-z]{2,8}$ ]] || die "KEYBOARD_LAYOUT '$S_KB' looks wrong (example: us, jp, gb)."
(( $(printf '%s' "$S_SSID" | wc -c) <= 32 )) || die "WIFI_SSID is longer than 32 bytes."

info "Wi-Fi network : ${S_SSID:-(asked during the install)}"
info "Computer name : $S_HOST"
info "Admin account : $S_ADMIN ($S_FULLNAME)"
info "Time zone     : $S_TZ"
info "Keyboard      : $S_KB"

# -----------------------------------------------------------------------------
# 3. Find the one internal disk
# -----------------------------------------------------------------------------
log "Looking for the laptop's internal disk"
field() { local re="$1=\"([^\"]*)\""; [[ $2 =~ $re ]] && printf '%s' "${BASH_REMATCH[1]}" || true; }

live_src=$(findmnt -no SOURCE --target "$SITE_DIR" 2>/dev/null || true)
live_disk=$( [[ -n $live_src ]] && lsblk -no PKNAME "$live_src" 2>/dev/null | head -1 || true)
[[ -n $live_disk ]] || live_disk=$(lsblk -no PKNAME "$(findmnt -no SOURCE /cdrom 2>/dev/null)" 2>/dev/null | head -1 || true)
[[ -n $live_disk ]] || die "Cannot tell which disk is the USB stick (is it mounted at /cdrom?). Stopping to be safe."

TARGET=""; candidates=(); OTHER_DISKS=()
while IFS= read -r l; do
  name=$(field NAME "$l"); type=$(field TYPE "$l"); rm=$(field RM "$l"); tran=$(field TRAN "$l")
  size=$(field SIZE "$l"); ro=$(field RO "$l")
  [[ $type == disk ]] || continue
  [[ $name == loop* || $name == zram* || $name == ram* || $name == sr* ]] && continue
  if [[ $name == "$live_disk" || $rm == 1 || $tran == usb || $ro == 1 \
        || ${size:-0} -lt $((MIN_DISK_GB * 1024**3)) ]]; then
    OTHER_DISKS+=("$name"); continue
  fi
  candidates+=("$name")
done < <(lsblk -dnb -P -o NAME,TYPE,RM,TRAN,SIZE,RO)

lsblk -d -o NAME,SIZE,TYPE,TRAN,RM,MODEL | sed 's/^/    /'
info "(USB stick this script runs from: ${live_disk:-unknown})"

case ${#candidates[@]} in
  0) die "No internal disk found (need one non-USB disk of at least ${MIN_DISK_GB} GB)." ;;
  1) TARGET=${candidates[0]} ;;
  *) die "More than one internal disk (${candidates[*]}). Not guessing — install by hand instead." ;;
esac
[[ -n $live_disk && $TARGET == "$live_disk" ]] && die "Internal-disk check failed (target is the USB stick). Stopping."
T_MODEL=$(lsblk -dno MODEL "/dev/$TARGET" | sed 's/[[:space:]]*$//')
T_SIZE=$(lsblk -dno SIZE "/dev/$TARGET" | tr -d ' ')
ok "Internal disk: /dev/$TARGET  ${T_MODEL:-unknown model}  $T_SIZE"
info "Its current contents (ALL of this will be erased):"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "/dev/$TARGET" | sed 's/^/      /'

# -----------------------------------------------------------------------------
# 4. Installer (Calamares) changes — applied to a directory given as $1
# -----------------------------------------------------------------------------
REGION=${S_TZ%%/*}; ZONE=${S_TZ#*/}

patch_calamares() {   # $1 = calamares config dir to modify in place
  python3 - "$1" "$REGION" "$ZONE" <<'PY'
import os, re, sys
d, region, zone = sys.argv[1:4]
def rd(p):
    with open(p, encoding="utf-8") as f: return f.read().splitlines(keepends=True)
def wr(p, lines):
    with open(p, "w", encoding="utf-8") as f: f.write("".join(lines))
def fail(msg):
    print("PATCH-ERROR: " + msg); sys.exit(2)
TOP = re.compile(r"^[A-Za-z][\w-]*\s*:")

# ---- settings.conf: drop the users page, replace the users job -------------
p = os.path.join(d, "settings.conf"); L = rd(p)
section = phase = None; show_i = []; exec_i = []; inst_i = None
for i, l in enumerate(L):
    s = l.split("#", 1)[0].rstrip()
    if TOP.match(s):
        section = s.split(":", 1)[0].strip()
        if section == "instances":
            if s.split(":", 1)[1].strip(): fail("'instances:' is not a block list")
            inst_i = i
        continue
    m = re.match(r"^\s*-\s*(show|exec)\s*:\s*$", s)
    if section == "sequence" and m: phase = m.group(1); continue
    if section == "sequence" and re.match(r"^\s*-\s*users\s*$", s):
        (show_i if phase == "show" else exec_i).append(i)
if "siteuser" in "".join(L): fail("settings.conf already modified")
if len(show_i) != 1 or len(exec_i) != 1:
    fail("expected exactly one 'users' page and one 'users' job, found %d / %d"
         % (len(show_i), len(exec_i)))
ind = re.match(r"^(\s*)", L[exec_i[0]]).group(1)
L[exec_i[0]] = ind + "- shellprocess@siteuser\n"
del L[show_i[0]]
if inst_i is not None and inst_i > show_i[0]: inst_i -= 1
entry = ["- id: siteuser\n", "  module: shellprocess\n", "  config: shellprocess_siteuser.conf\n"]
if inst_i is None:
    seq = next(i for i, l in enumerate(L) if re.match(r"^sequence\s*:", l))
    L[seq:seq] = ["instances:\n"] + entry + ["\n"]
else:
    nxt = next((l for l in L[inst_i+1:] if l.strip() and not l.lstrip().startswith("#")), "- ")
    dash = re.match(r"^(\s*)", nxt).group(1) if nxt.lstrip().startswith("-") else "  "
    L[inst_i+1:inst_i+1] = [dash + e for e in entry]
wr(p, L)

def set_top_keys(path, remove, append, drop_blocks=()):
    if not os.path.exists(path): fail(os.path.basename(path) + " not found")
    out = []; skipping = False
    for l in rd(path):
        if skipping:
            if TOP.match(l): skipping = False
            else: continue
        key = l.split(":", 1)[0].strip() if TOP.match(l) else None
        if key in drop_blocks: skipping = True; continue
        if key in remove: continue
        out.append(l)
    if out and not out[-1].endswith("\n"): out[-1] += "\n"
    out += ["\n# --- site install (install.sh) ---\n"] + [k + ": " + v + "\n" for k, v in append]
    wr(path, out)

m = os.path.join(d, "modules")
# ---- locale.conf: fixed time zone, no GeoIP guess --------------------------
set_top_keys(os.path.join(m, "locale.conf"), {"region", "zone"},
             [("region", '"%s"' % region), ("zone", '"%s"' % zone)], drop_blocks={"geoip"})
# ---- partition.conf: Erase disk preselected, no manual, no encryption ------
#      (full-disk encryption would need a passphrase at every boot, which
#       breaks remote reboots — ADR-0004/0006)
set_top_keys(os.path.join(m, "partition.conf"),
             {"initialPartitioningChoice", "allowManualPartitioning", "enableLuksAutomatedPartitioning"},
             [("initialPartitioningChoice", "erase"), ("allowManualPartitioning", "false"),
              ("enableLuksAutomatedPartitioning", "false")])
# ---- our job: runs outside the chroot, Calamares fills in ${ROOT} ----------
wr(os.path.join(m, "shellprocess_siteuser.conf"), [
    "---\n", "dontChroot: true\n", "timeout: 300\n", "script:\n",
    '    - "/bin/bash /run/site/target-setup.sh ${ROOT}"\n'])

# ---- verify with a real YAML parser when available -------------------------
try:
    import yaml
except ImportError:
    print("YAML-CHECK: skipped (PyYAML not installed)"); sys.exit(0)
cfg = yaml.safe_load(open(p, encoding="utf-8"))
shows = [x for st in cfg["sequence"] if "show" in st for x in st["show"]]
execs = [x for st in cfg["sequence"] if "exec" in st for x in st["exec"]]
ids = [i.get("id") for i in cfg.get("instances", [])]
assert "users" not in shows and "users" not in execs, "users still present"
assert "shellprocess@siteuser" in execs and "siteuser" in ids, "siteuser missing"
assert execs.index("shellprocess@siteuser") > execs.index("unpackfs"), "job before unpackfs"
for f in ("locale.conf", "partition.conf", "shellprocess_siteuser.conf"):
    yaml.safe_load(open(os.path.join(m, f), encoding="utf-8"))
print("YAML-CHECK: ok")
PY
}

# Always start from the untouched installer settings (safe to re-run).
pristine_copy() {   # $1 = destination dir
  [[ -d $CAL_ORIG ]] || cp -a "$CAL" "$CAL_ORIG"
  rm -rf "$1"; cp -a "$CAL_ORIG" "$1"
}

if [[ $MODE == check ]]; then
  log "Installer changes (simulated on a copy — nothing is changed)"
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  src=$CAL; [[ -d $CAL_ORIG ]] && src=$CAL_ORIG
  cp -a "$src" "$tmp/orig"; cp -a "$src" "$tmp/new"
  patch_calamares "$tmp/new" || die "The installer settings are not as expected. Do not use install.sh; install by hand."
  (cd "$tmp" && diff -ru orig new | sed 's/^/    /') || true
  big "CHECK PASSED — nothing was changed. Run again without --check to install."
  exit 0
fi

# -----------------------------------------------------------------------------
# 5. Passwords (shown as typed, by design)
# -----------------------------------------------------------------------------
yesno() { local a; while true; do read -r -p "$1 [y/n] " a; case ${a,,} in y|yes) return 0;; n|no) return 1;; esac; done; }

mkdir -p "$WORK"; chmod 700 "$WORK"
cleanup_secrets() {
  local f
  for f in "$WORK/admin.pw" "$WORK/wifi.psk" "$WORK/wifi.pwfile"; do
    if [[ -e $f ]]; then shred -u "$f" 2>/dev/null || rm -f "$f"; fi
  done
}
trap cleanup_secrets EXIT

# Wi-Fi name: from site.conf, or chosen here (keeps it off the public site).
if [[ -z $S_SSID ]]; then
  log "Wi-Fi network name"
  nets_raw=$(nmcli --escape no -t -f SSID device wifi list --rescan yes 2>/dev/null || true)
  mapfile -t NETS < <(printf '%s\n' "$nets_raw" | awk 'NF && !seen[$0]++ && n++ < 15')
  if (( ${#NETS[@]} )); then
    info "Networks in range:"
    for i in "${!NETS[@]}"; do info "  $((i + 1))) ${NETS[i]}"; done
  else
    info "No Wi-Fi networks found here (fine if you are installing somewhere else)."
  fi
  while true; do
    read -r -e -p "    Wi-Fi name (a number from the list, or type the exact name; Enter = no Wi-Fi): " ans
    if [[ $ans =~ ^[0-9]{1,2}$ ]] && (( 10#$ans >= 1 && 10#$ans <= ${#NETS[@]} )); then
      S_SSID=${NETS[10#$ans - 1]}
    else
      S_SSID=$ans
    fi
    if [[ -z $S_SSID ]]; then
      yesno "    No Wi-Fi (wired network only)?" && break
      continue
    fi
    (( $(printf '%s' "$S_SSID" | wc -c) <= 32 )) || { warn "A Wi-Fi name has at most 32 characters. Try again."; continue; }
    yesno "    Wi-Fi name is \"$S_SSID\" (capital letters matter). Correct?" && break
  done
fi

WIFI_PSK=""; WIFI_TESTED=no
if [[ -n $S_SSID ]]; then
  log "Wi-Fi password for \"$S_SSID\" (it will be shown on screen as you type)"
  WIFI_IF=$(nmcli -t -f DEVICE,TYPE device 2>/dev/null | awk -F: '$2=="wifi"{print $1; exit}' || true)
  while true; do
    read -r -e -p "    Wi-Fi password: " WIFI_PSK
    if (( ${#WIFI_PSK} < 8 || ${#WIFI_PSK} > 63 )); then warn "A Wi-Fi password has 8 to 63 characters. Try again."; continue; fi
    yesno "    Is \"$WIFI_PSK\" correct?" || continue
    [[ -n $WIFI_IF ]] || { warn "No Wi-Fi adapter found in this session; the password cannot be tested now."; break; }
    info "Testing the password (up to 45 seconds)..."
    nmcli radio wifi on >/dev/null 2>&1 || true
    nmcli connection delete id site-live-wifi >/dev/null 2>&1 || true
    printf '802-11-wireless-security.psk:%s\n' "$WIFI_PSK" > "$WORK/wifi.pwfile"
    if nmcli connection add type wifi con-name site-live-wifi ifname "$WIFI_IF" ssid "$S_SSID" \
         wifi-sec.key-mgmt wpa-psk connection.autoconnect no >/dev/null 2>&1 \
       && nmcli --wait 45 connection up id site-live-wifi passwd-file "$WORK/wifi.pwfile" >/dev/null 2>&1; then
      rm -f "$WORK/wifi.pwfile"; WIFI_TESTED=yes; ok "Connected to \"$S_SSID\" — the password is right."; break
    fi
    rm -f "$WORK/wifi.pwfile"
    nmcli connection delete id site-live-wifi >/dev/null 2>&1 || true
    warn "Could not connect to \"$S_SSID\" (wrong password, or the network is not in range)."
    if nmcli -t -f SSID device wifi list --rescan yes 2>/dev/null | grep -Fxq -- "$S_SSID"; then
      info "The network IS in range, so the password is probably wrong."
    else
      info "The network is NOT in range here (fine if you are installing somewhere else)."
    fi
    yesno "    Type the password again?" && continue
    yesno "    Keep this password untested? (Wi-Fi is set up on first boot)" && break
  done
fi

log "Password for the admin account \"$S_ADMIN\" (shown on screen as you type)"
while true; do
  read -r -e -p "    Admin password: " ADMIN_PW
  (( ${#ADMIN_PW} >= 8 )) || { warn "Use at least 8 characters."; continue; }
  [[ ${ADMIN_PW,,} != *"${S_ADMIN,,}"* ]] || { warn "The password must not contain the user name."; continue; }
  yesno "    Is \"$ADMIN_PW\" correct? Write it down before you answer y." && break
done

# Passwords go to RAM-only root files; then wipe the screen and scrollback.
printf '%s' "$ADMIN_PW" > "$WORK/admin.pw"
[[ -n $WIFI_PSK ]] && printf '%s' "$WIFI_PSK" > "$WORK/wifi.psk"
unset ADMIN_PW WIFI_PSK
printf '\033[3J\033[H\033[2J'; clear 2>/dev/null || true
ok "Passwords saved for this installation only (in memory). Screen cleared."

# -----------------------------------------------------------------------------
# 6. Final confirmation — type ERASE
# -----------------------------------------------------------------------------
log "Summary"
info "Computer name : $S_HOST     Admin: $S_ADMIN     Time zone: $S_TZ     Keyboard: $S_KB"
info "Wi-Fi         : ${S_SSID:-none}$([[ -n $S_SSID ]] && echo "  (password tested: $WIFI_TESTED)")"
big "THE WHOLE INTERNAL DISK WILL BE ERASED: /dev/$TARGET  ${T_MODEL:-}  $T_SIZE"
info "Everything on it (old Lubuntu, Windows, files) will be gone. There is no undo."
read -r -p "    Type ERASE (capital letters) to continue, anything else stops: " answer
[[ $answer == ERASE ]] || die "Stopped. Nothing was changed."

# -----------------------------------------------------------------------------
# 7. Protect every other disk, prepare the installer
# -----------------------------------------------------------------------------
log "Protecting the USB stick and any other disk (read-only until reboot)"
for d in "${OTHER_DISKS[@]}"; do
  if blockdev --setro "/dev/$d" 2>/dev/null; then info "/dev/$d is now read-only"; else warn "Could not make /dev/$d read-only"; fi
  for p in $(lsblk -nro NAME "/dev/$d" | tail -n +2); do blockdev --setro "/dev/$p" 2>/dev/null || true; done
done
while read -r dev mnt; do                       # an old swap partition on the target
  if [[ $mnt == "[SWAP]" ]]; then swapoff "/dev/$dev" && info "Stopped swap on /dev/$dev"; fi
done < <(lsblk -nro NAME,MOUNTPOINTS "/dev/$TARGET")
if lsblk -nro MOUNTPOINTS "/dev/$TARGET" | grep -q '[^[:space:]]'; then
  die "A partition of /dev/$TARGET is in use (mounted). Close any file-manager windows on it and run again."
fi

log "Preparing the installer"
pristine_copy "$CAL.site-new"
patch_calamares "$CAL.site-new" || die "The installer settings are not as expected. Do not use install.sh; install by hand."
rm -rf "$CAL"; mv "$CAL.site-new" "$CAL"
ok "Installer adjusted (original kept in $CAL_ORIG)"

# Values for the job inside the installer (no secrets in this file).
{
  printf 'S_HOST=%q\nS_ADMIN=%q\nS_FULLNAME=%q\nS_TZ=%q\nS_KB=%q\nS_SSID=%q\n' \
    "$S_HOST" "$S_ADMIN" "$S_FULLNAME" "$S_TZ" "$S_KB" "$S_SSID"
} > "$WORK/site.env"
rm -f "$WORK/target-setup.ok"

cat > "$WORK/target-setup.sh" <<'TARGET'
#!/bin/bash
# Runs inside the installer (Calamares), in place of its user-account step.
# $1 = mount point of the new system. Never prints passwords.
set -euo pipefail
umask 022   # files written into the new system must be world-readable as usual
exec >>/run/site/target-setup.log 2>&1
echo "== target-setup $(date -Is)"
ROOT=${1:-}
if [[ -z $ROOT || ! -d $ROOT/etc ]]; then
  mapfile -t c < <(findmnt -rn -o TARGET | grep -E '^/tmp/calamares-root-[^/]+$' || true)
  [[ ${#c[@]} -eq 1 ]] || { echo "cannot find the new system's mount point"; exit 1; }
  ROOT=${c[0]}
fi
[[ -x $ROOT/usr/sbin/useradd && -f $ROOT/etc/os-release ]] || { echo "$ROOT is not the new system"; exit 1; }
source /run/site/site.env
if [[ -f $ROOT/etc/fstab ]] && (( (8#$(stat -c %a "$ROOT/etc/fstab") & 4) == 0 )); then
  echo "WARNING: $ROOT/etc/fstab is not world-readable (umask problem) — fixing"
  chmod 644 "$ROOT/etc/fstab"
fi
echo "root=$ROOT host=$S_HOST admin=$S_ADMIN tz=$S_TZ kb=$S_KB"

# Computer name
printf '%s\n' "$S_HOST" > "$ROOT/etc/hostname"
cat > "$ROOT/etc/hosts" <<EOF
127.0.0.1 localhost
127.0.1.1 $S_HOST

# The following lines are desirable for IPv6 capable hosts
::1     ip6-localhost ip6-loopback
fe00::0 ip6-localnet
ff00::0 ip6-mcastprefix
ff02::1 ip6-allnodes
ff02::2 ip6-allrouters
EOF

# Admin account (the same groups Lubuntu's installer gives its first user)
groups=""
for g in adm cdrom sudo dip plugdev users lpadmin sambashare; do
  if grep -q "^$g:" "$ROOT/etc/group"; then groups+="${groups:+,}$g"; fi
done
if chroot "$ROOT" id -u "$S_ADMIN" >/dev/null 2>&1; then
  chroot "$ROOT" usermod -aG "$groups" "$S_ADMIN"
else
  chroot "$ROOT" useradd -m -s /bin/bash -c "$S_FULLNAME" -G "$groups" "$S_ADMIN"
fi
{ printf '%s:' "$S_ADMIN"; cat /run/site/admin.pw; printf '\n'; } | chroot "$ROOT" chpasswd
grep -q "^$S_ADMIN:\\\$" "$ROOT/etc/shadow" || { echo "password was not set"; exit 1; }
echo "admin account ready, groups: $groups"

# Time zone and keyboard from site.conf (wins over the installer pages)
ln -sf "/usr/share/zoneinfo/$S_TZ" "$ROOT/etc/localtime"
printf '%s\n' "$S_TZ" > "$ROOT/etc/timezone"
if [[ -f $ROOT/etc/default/keyboard ]]; then
  sed -i "s/^XKBLAYOUT=.*/XKBLAYOUT=\"$S_KB\"/" "$ROOT/etc/default/keyboard"
fi

# Desktop wallpaper: Lubuntu's PCManFM-Qt defaults say PerScreenWallpaper=true,
# but a new account has no per-screen wallpaper stored, so the desktop is black.
# Start the admin's settings from Lubuntu's file with one wallpaper for all screens.
PCM_SYS="$ROOT/etc/xdg/xdg-Lubuntu/pcmanfm-qt/lxqt/settings.conf"
PCM_USR="$ROOT/home/$S_ADMIN/.config/pcmanfm-qt/lxqt/settings.conf"
if [[ -f $PCM_SYS && ! -e $PCM_USR ]]; then
  install -D -m 644 "$PCM_SYS" "$PCM_USR"
  if grep -q '^PerScreenWallpaper=' "$PCM_USR"; then
    sed -i 's/^PerScreenWallpaper=.*/PerScreenWallpaper=false/' "$PCM_USR"
  else
    sed -i 's/^\[Desktop\]$/[Desktop]\nPerScreenWallpaper=false/' "$PCM_USR"
  fi
  chroot "$ROOT" chown -R "$S_ADMIN:$S_ADMIN" "/home/$S_ADMIN/.config"
  echo "desktop: wallpaper settings prepared for $S_ADMIN"
else
  echo "WARNING: Lubuntu desktop settings not found (or already present); wallpaper not prepared"
fi

# Start menu on Ctrl+Esc instead of the bare Win key. Lubuntu binds the menu to
# Super_L, which grabs every Win+key combination, so IBus never gets Win+Space.
# This can't be changed reliably while the desktop runs (its shortcut daemon
# writes the Win key back), so give the admin a ready-made file before first login.
KS_SYS="$ROOT/etc/xdg/xdg-Lubuntu/lxqt/globalkeyshortcuts.conf"
KS_USR="$ROOT/home/$S_ADMIN/.config/lxqt/globalkeyshortcuts.conf"
if [[ -f $KS_SYS && ! -e $KS_USR ]] && grep -q '^\[Super_L\.[0-9]*\]' "$KS_SYS"; then
  install -D -m 644 "$KS_SYS" "$KS_USR"
  sed -i -E 's/^\[(Super_L|Super_R|Meta_L|Meta_R)\.([0-9]+)\]$/[Control%2BEscape.\2]/' "$KS_USR"
  chroot "$ROOT" chown -R "$S_ADMIN:$S_ADMIN" "/home/$S_ADMIN/.config"
  echo "shortcuts: Start menu on Ctrl+Esc for $S_ADMIN (Win+Space free for IBus)"
else
  echo "WARNING: Lubuntu shortcut file not as expected; menu key left as is (setup-desktop.sh fixes it while logged out)"
fi

# Login screen: preselect the Lubuntu session. Lubuntu's look (panel, wallpaper,
# theme) lives in /etc/xdg/xdg-Lubuntu, which the plain "LXQt Desktop" session
# doesn't use (black desktop, bare panel).
if [[ -f $ROOT/usr/share/xsessions/Lubuntu.desktop && -d $ROOT/var/lib/sddm ]]; then
  printf '[Last]\nSession=/usr/share/xsessions/Lubuntu.desktop\nUser=%s\n' "$S_ADMIN" > "$ROOT/var/lib/sddm/state.conf"
  chroot "$ROOT" chown sddm:sddm /var/lib/sddm/state.conf 2>/dev/null || true
  echo "login screen: Lubuntu session preselected for $S_ADMIN"
else
  echo "WARNING: Lubuntu session file or /var/lib/sddm missing; login screen default unchanged"
fi

# First-boot Wi-Fi profile (same method as fix-wifi-autoconnect.sh)
if [[ -n $S_SSID && -s /run/site/wifi.psk ]]; then
  install -d -m 700 "$ROOT/var/lib/site-firstboot"
  printf '%s' "$S_SSID" > "$ROOT/var/lib/site-firstboot/wifi.ssid"
  install -m 600 /run/site/wifi.psk "$ROOT/var/lib/site-firstboot/wifi.psk"
  cat > "$ROOT/usr/local/sbin/site-wifi-firstboot" <<'FB'
#!/bin/bash
# Create a system-wide, auto-connecting Wi-Fi profile; once connected, remove
# the stored password and disable this job (retries every boot until then). Installed by the USB install.sh.
set -u
D=/var/lib/site-firstboot
[[ -s $D/wifi.ssid && -s $D/wifi.psk ]] || exit 0
ssid=$(<"$D/wifi.ssid"); psk=$(<"$D/wifi.psk")
for _ in $(seq 1 60); do nmcli -t general status >/dev/null 2>&1 && break; sleep 1; done
nmcli -t -f UUID,TYPE connection show | awk -F: '$2=="802-11-wireless"{print $1}' |
while read -r u; do
  [[ "$(nmcli -g 802-11-wireless.ssid connection show "$u" 2>/dev/null)" == "$ssid" ]] \
    && nmcli connection delete uuid "$u" >/dev/null && echo "removed old profile $u"
done
# Proven method (same as fix-wifi-autoconnect.sh, survives reboots): let NM
# build the profile from the scanned network with "device wifi connect".
# Profiles made with "connection add" connected once but not after a reboot.
nm_set() { nmcli connection modify id "$ssid" connection.autoconnect yes \
             connection.permissions "" wifi-sec.psk-flags 0 >/dev/null 2>&1 || true; }
for _ in $(seq 1 10); do   # ~40 s max: boot (login screen) waits for this job
  if nmcli -t -f SSID device wifi list --rescan yes 2>/dev/null | grep -Fxq -- "$ssid"; then
    if nmcli --wait 45 device wifi connect "$ssid" password "$psk" >/dev/null 2>&1; then
      nm_set
      echo "Wi-Fi profile \"$ssid\" created and connected"
      shred -u "$D/wifi.psk" "$D/wifi.ssid" 2>/dev/null; rm -rf "$D"
      systemctl disable site-wifi-firstboot.service >/dev/null 2>&1 || true
      rm -f /etc/systemd/system/site-wifi-firstboot.service /usr/local/sbin/site-wifi-firstboot
      exit 0
    fi
    echo "\"$ssid\" is in range but connecting failed (wrong password?)"
    break
  fi
  sleep 2
done
# Not in range (or failed): leave a stand-in profile so it may still work, and
# keep this job so the next boot retries with the proven method.
nmcli connection add type wifi con-name "$ssid" ssid "$ssid" \
  wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$psk" wifi-sec.psk-flags 0 \
  connection.autoconnect yes connection.permissions "" >/dev/null \
  && echo "stand-in profile \"$ssid\" created; will retry next boot" \
  || echo "could not create the Wi-Fi profile; will retry next boot"
exit 1
FB
  chmod 755 "$ROOT/usr/local/sbin/site-wifi-firstboot"
  cat > "$ROOT/etc/systemd/system/site-wifi-firstboot.service" <<'UNIT'
[Unit]
Description=Create the site Wi-Fi profile (one time, from the USB installer)
After=NetworkManager.service
Wants=NetworkManager.service
ConditionPathExists=/var/lib/site-firstboot/wifi.psk

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/site-wifi-firstboot

[Install]
WantedBy=multi-user.target
UNIT
  install -d "$ROOT/etc/systemd/system/multi-user.target.wants"
  ln -sf /etc/systemd/system/site-wifi-firstboot.service \
     "$ROOT/etc/systemd/system/multi-user.target.wants/site-wifi-firstboot.service"
  echo "first-boot Wi-Fi job installed for \"$S_SSID\""
fi

shred -u /run/site/admin.pw 2>/dev/null || rm -f /run/site/admin.pw
install -d -m 755 "$ROOT/var/log/installer"
install -m 600 /run/site/target-setup.log "$ROOT/var/log/installer/site-target-setup.log" || true
touch /run/site/target-setup.ok
echo "== target-setup done"
TARGET
chmod 700 "$WORK/target-setup.sh"

setxkbmap "$S_KB" 2>/dev/null || true   # the installer's keyboard page starts from this

# -----------------------------------------------------------------------------
# 8. Start the installer
# -----------------------------------------------------------------------------
log "What to click in the installer"
info "Welcome      → choose English (or keep), Next"
info "Location     → should already show $S_TZ, Next"
info "Keyboard     → should already show '$S_KB', Next"
info "Customize    → keep the defaults, Next"
info "Partitions   → 'Select storage device' must show:"
printf '\033[1;33m                 %s  %s  (/dev/%s)\033[0m\n' "${T_MODEL:-internal disk}" "$T_SIZE" "$TARGET"
info "               'Erase disk' is already selected → Next"
info "Summary      → check it says the disk above will be erased → Install → Install now"
info "Finished     → tick 'Restart now' → Done. Remove the USB stick when the screen goes black."
info "(There is no user-account page: '$S_ADMIN' and its password are created automatically.)"
read -r -p $'\n    Press Enter to open the installer... ' _

log "Installer running (this window waits until it closes)"
# The installer must NOT inherit umask 077: it would create /etc/fstab, /etc/hosts,
# locale files etc. on the new system readable by root only (breaks snaps, Firefox).
umask 022
calamares -D6 >"$WORK/calamares.out" 2>&1 || true

if [[ -f $WORK/target-setup.ok ]]; then
  ok "Installation finished. Restart, remove the USB stick, and log in as '$S_ADMIN'."
else
  warn "The installer closed before the installation finished."
  [[ -s $WORK/target-setup.log ]] && { info "Account step log:"; sed 's/^/      /' "$WORK/target-setup.log"; }
  info "You can run this script again; it starts from the original installer settings."
fi
