#!/usr/bin/env bash
# ============================================================================
# setup-usb-console.sh — Console de secours USB-C (gadget ACM + réseau NCM)
# Radxa Dragon Q6A / image r3. À LANCER SUR LA BOARD (opt-in, réversible) :
#   sudo bash /opt/radxa-r3/setup-usb-console.sh enable   # puis reboot
#   sudo bash /opt/radxa-r3/setup-usb-console.sh disable
#
# ⚠️ IMPORTANT : l'overlay usb-peripheral bascule le port USB-C en mode
# périphérique. SI TU BOOTES SUR LE SSD USB-C, NE L'ACTIVE PAS sur ce port —
# vérifie d'abord quel contrôleur l'overlay cible (lsusb/lsblk avant/après).
# Une fois actif : depuis le PC, le port expose une console série (COMx /
# /dev/ttyACMx) + une interface réseau USB (SSH sur 192.168.7.1).
# ============================================================================
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "sudo requis"; exit 1; }
ACTION="${1:-enable}"
ESP=$(findmnt -no TARGET /boot/efi 2>/dev/null || echo /boot/efi)
KVER=$(uname -r)
DTBO_DIR="$ESP/RadxaOS/$KVER/dtbo"
OV=qcs6490-radxa-dragon-q6a-usb-peripheral.dtbo
GADGET=/sys/kernel/config/usb_gadget/r3console

enable_overlay() {
    if [ -f "$DTBO_DIR/$OV.disabled" ]; then
        mv "$DTBO_DIR/$OV.disabled" "$DTBO_DIR/$OV"
        echo "Overlay $OV activé (reboot nécessaire)."
    elif [ -f "$DTBO_DIR/$OV" ]; then
        echo "Overlay déjà actif."
    else
        echo "Overlay introuvable dans $DTBO_DIR — vérifie le kernel/rsetup."; exit 1
    fi
}

disable_overlay() {
    [ -f "$DTBO_DIR/$OV" ] && mv "$DTBO_DIR/$OV" "$DTBO_DIR/$OV.disabled" && echo "Overlay désactivé (reboot)."
}

install_gadget_service() {
    # Service configfs : ACM (console) + NCM (réseau), à chaque boot
    cat > /usr/local/sbin/r3-usb-gadget <<'EOS'
#!/bin/bash
# Monte un gadget USB composite ACM + NCM via configfs
set -e
modprobe libcomposite
G=/sys/kernel/config/usb_gadget/r3console
[ -d "$G" ] && exit 0
UDC=$(ls /sys/class/udc | head -1)
[ -n "$UDC" ] || { echo "Pas d'UDC (overlay usb-peripheral actif ?)"; exit 1; }
mkdir -p "$G"; cd "$G"
echo 0x1d6b > idVendor   # Linux Foundation
echo 0x0104 > idProduct  # Multifunction composite
mkdir -p strings/0x409
echo "radxa-q6a-r3" > strings/0x409/serialnumber
echo "Radxa" > strings/0x409/manufacturer
echo "Dragon Q6A r3 console" > strings/0x409/product
mkdir -p configs/c.1/strings/0x409
echo "ACM+NCM" > configs/c.1/strings/0x409/configuration
mkdir -p functions/acm.GS0 functions/ncm.usb0
ln -sf functions/acm.GS0 configs/c.1/
ln -sf functions/ncm.usb0 configs/c.1/
echo "$UDC" > UDC
# Console sur le port série gadget
systemctl start serial-getty@ttyGS0.service || true
# IP fixe sur l'interface gadget
sleep 2
IFACE=$(ls /sys/class/net | grep -E '^usb' | head -1)
[ -n "$IFACE" ] && ip addr add 192.168.7.1/24 dev "$IFACE" 2>/dev/null; ip link set "$IFACE" up 2>/dev/null || true
EOS
    chmod +x /usr/local/sbin/r3-usb-gadget
    cat > /etc/systemd/system/r3-usb-gadget.service <<'EOS'
[Unit]
Description=Console de secours USB-C (gadget ACM+NCM)
After=sys-kernel-config.mount
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/r3-usb-gadget
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOS
    systemctl daemon-reload
    systemctl enable r3-usb-gadget.service serial-getty@ttyGS0.service
    echo "Service gadget installé et activé."
}

case "$ACTION" in
enable)  enable_overlay; install_gadget_service
         echo "Reboote, puis côté PC : console série sur le nouveau port COM, SSH sur 192.168.7.1." ;;
disable) disable_overlay
         systemctl disable --now r3-usb-gadget.service serial-getty@ttyGS0.service 2>/dev/null || true
         echo "Désactivé. Reboote pour rendre le port USB-C au mode hôte." ;;
*) echo "Usage: $0 enable|disable"; exit 1 ;;
esac
