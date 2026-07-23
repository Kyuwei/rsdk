#!/usr/bin/env bash
# ============================================================================
# validate-q6a.sh — Smoke-test matériel Radxa Dragon Q6A (image r3)
# À LANCER SUR LA BOARD : bash /opt/radxa-r3/validate-q6a.sh
# Rapport OK/KO en ~2 min. Aucune modification du système (lecture seule).
# ============================================================================
set -u
PASS=0; FAIL=0; WARN=0
ok(){ printf '  [OK]  %s\n' "$*"; PASS=$((PASS+1)); }
ko(){ printf '  [KO]  %s\n' "$*"; FAIL=$((FAIL+1)); }
wa(){ printf '  [??]  %s\n' "$*"; WARN=$((WARN+1)); }
sec(){ printf '\n--- %s ---\n' "$*"; }

sec "Système"
. /etc/os-release
[ "${VERSION_ID:-}" = "26.04" ] && ok "Ubuntu $VERSION_ID ($VERSION_CODENAME)" || ko "os-release: ${PRETTY_NAME:-?}"
KV=$(uname -r); case "$KV" in 7.0.11*) ok "kernel $KV";; *) wa "kernel inattendu: $KV";; esac
MODEL=$(tr -d '\0' < /sys/firmware/devicetree/base/model 2>/dev/null)
case "$MODEL" in *[Dd]ragon*Q6A*|*[Qq]6[Aa]*) ok "DT model: $MODEL";; *) ko "DT model inattendu: '$MODEL' (mauvais DTB ?)";; esac

sec "Affichage / GPU"
if ls /sys/class/drm/card* >/dev/null 2>&1; then
    CONN=$(grep -l '^connected' /sys/class/drm/card*-*/status 2>/dev/null | head -1)
    [ -n "$CONN" ] && ok "sortie vidéo connectée ($(basename "$(dirname "$CONN")"))" || wa "aucun écran connecté (headless ?)"
else wa "pas de device DRM visible"; fi
lsmod | grep -q '^msm' && ok "driver msm chargé" || ko "driver msm absent"
command -v vulkaninfo >/dev/null && { vulkaninfo --summary 2>/dev/null | grep -qi adreno && ok "Vulkan: Adreno détecté (turnip)" || wa "vulkaninfo sans Adreno (lancer en session graphique)"; } || wa "vulkan-tools absent"

sec "Réseau"
IF=$(ip -o link show up 2>/dev/null | awk -F': ' '$2!~/lo/{print $2}' | head -3 | tr '\n' ' ')
[ -n "$IF" ] && ok "interfaces up: $IF" || ko "aucune interface réseau up"
lsmod | grep -q aic8800 && ok "module WiFi aic8800 chargé" || wa "aic8800 non chargé"
ping -c1 -W3 1.1.1.1 >/dev/null 2>&1 && ok "internet joignable" || wa "pas d'internet"

sec "Bluetooth"
command -v bluetoothctl >/dev/null && { timeout 5 bluetoothctl list | grep -q Controller && ok "contrôleur BT présent" || wa "pas de contrôleur BT"; } || wa "bluez absent"

sec "Audio"
if command -v aplay >/dev/null; then
    aplay -l 2>/dev/null | grep -qi 'card' && { aplay -l | grep -qi dummy && ko "Dummy Output (UCM cassé)" || ok "carte(s) son réelle(s) présente(s)"; } || ko "aucune carte son"
else wa "alsa-utils absent"; fi

sec "NPU (Hexagon)"
CD=$(grep -l cdsp /sys/class/remoteproc/remoteproc*/name 2>/dev/null | head -1)
if [ -n "$CD" ]; then
    ST=$(cat "$(dirname "$CD")/state")
    case "$ST" in running|attached) ok "cdsp: $ST" ;; *) ko "cdsp: $ST" ;; esac
else ko "remoteproc cdsp introuvable"; fi
ls /dev/fastrpc-cdsp* >/dev/null 2>&1 && ok "/dev/fastrpc-cdsp présent" || ko "fastrpc absent"
ldconfig -p | grep -q libcdsprpc && ok "libcdsprpc" || ko "libcdsprpc absente"

sec "GPIO / bus 40-pin"
NG=$(ls /dev/gpiochip* 2>/dev/null | wc -l)
[ "$NG" -gt 0 ] && ok "$NG gpiochip présents" || ko "aucun gpiochip"
command -v gpioinfo >/dev/null && ok "libgpiod installée ($(gpioinfo 2>/dev/null | grep -c 'line') lignes)" || wa "gpiod non installé (apt install gpiod)"
ls /dev/i2c-* >/dev/null 2>&1 && ok "bus i2c: $(ls /dev/i2c-* | tr '\n' ' ')" || wa "aucun /dev/i2c (overlays i2c non activés — normal par défaut)"

sec "Stockage / perf"
zramctl 2>/dev/null | grep -q zram && ok "zram actif ($(zramctl --output-all 2>/dev/null | awk 'NR==2{print $3}'))" || ko "zram inactif"
systemctl is-enabled fstrim.timer >/dev/null 2>&1 && ok "fstrim.timer" || ko "fstrim.timer non activé"

sec "Store / paquets"
flatpak remotes 2>/dev/null | grep -q flathub && ok "Flathub configuré" || ko "Flathub absent"
systemctl is-active snapd.socket >/dev/null 2>&1 && ok "snapd actif" || wa "snapd inactif"
BROKEN=$(dpkg -l 2>/dev/null | grep -cE '^i[^i]|^[^ir]i' || true)
[ "${BROKEN:-0}" = "0" ] && ok "dpkg sain" || wa "$BROKEN paquets en état bizarre (dpkg -l | grep -v '^ii')"

sec "Secure Boot / firmware"
SB=$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | tr -d ' ')
case "$SB" in 1) ok "Secure Boot ACTIF";; 0) wa "Secure Boot inactif (kit dispo: setup-secureboot.sh)";; *) wa "état SB illisible";; esac
[ -e /dev/mtd0 ] && ok "/dev/mtd0 présent (SPI accessible, KVM off)" || wa "/dev/mtd0 absent (overlay KVM actif ? normal si KVM voulu)"
[ -e /dev/watchdog0 ] && ok "watchdog matériel présent" || wa "pas de /dev/watchdog0"

sec "rsetup"
command -v rsetup >/dev/null && ok "rsetup $(dpkg-query -W -f='${Version}' rsetup 2>/dev/null)" || ko "rsetup absent"
ESP=$(findmnt -no TARGET /boot/efi 2>/dev/null | head -1)
[ -n "$ESP" ] || ESP=/boot/efi
DTBO_DIR="$ESP/RadxaOS/$(uname -r)/dtbo"
NOV=$(find "$DTBO_DIR" -maxdepth 1 -name '*.dtbo' 2>/dev/null | wc -l)
NDIS=$(find "$DTBO_DIR" -maxdepth 1 -name '*.dtbo.disabled' 2>/dev/null | wc -l)
if [ $((NOV + NDIS)) -gt 0 ]; then ok "overlays: $NOV actifs / $NDIS disponibles"; else ko "aucun overlay dans $DTBO_DIR"; fi

printf '\n================= RÉSULTAT : %d OK, %d KO, %d avertissements =================\n' "$PASS" "$FAIL" "$WARN"
[ "$FAIL" -eq 0 ] && echo "Board VALIDÉE ✔" || echo "Des points sont à corriger — envoie ce rapport à Claude."
exit "$FAIL"
