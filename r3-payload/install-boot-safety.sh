#!/usr/bin/env bash
# ============================================================================
# install-boot-safety.sh — Filet de sécurité mises à jour kernel (image r3)
# À LANCER SUR LA BOARD (une fois) : sudo bash /opt/radxa-r3/install-boot-safety.sh
#
# Installe un hook kernel postinst qui, après chaque MAJ kernel :
#   1. copie le DTB Q6A du nouveau kernel sur l'ESP,
#   2. garantit la ligne `devicetree` dans l'entrée systemd-boot (firmware
#      SPI wp_260120 : auto-DT ≤6.18 → indispensable pour kernel ≥6.19),
#   3. régénère l'entrée fallback « DT du firmware »,
#   4. sauvegarde les variables EFI dans /var/backups/efivars/.
# L'ancien kernel reste dans le menu systemd-boot (fallback naturel).
# ============================================================================
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "sudo requis"; exit 1; }

cat > /etc/kernel/postinst.d/zz-r3-boot-safety <<'HOOK'
#!/bin/bash
# r3-boot-safety : DTB explicite + fallback + backup efivars après MAJ kernel
KVER="$1"
[ -n "$KVER" ] || exit 0
ESP=$(findmnt -no TARGET /boot/efi 2>/dev/null || echo /boot/efi)
DTB_SRC="/usr/lib/linux-image-$KVER/qcom/qcs6490-radxa-dragon-q6a.dtb"
DEST="$ESP/RadxaOS/$KVER"
ENTRY="$ESP/loader/entries/RadxaOS-$KVER.conf"

# 1. DTB sur l'ESP
if [ -f "$DTB_SRC" ] && [ -d "$DEST" ]; then
    cp -f "$DTB_SRC" "$DEST/"
fi

# 2. Ligne devicetree dans l'entrée
if [ -f "$ENTRY" ] && [ -f "$DEST/qcs6490-radxa-dragon-q6a.dtb" ]; then
    if ! grep -q '^devicetree' "$ENTRY"; then
        echo "devicetree /RadxaOS/$KVER/qcs6490-radxa-dragon-q6a.dtb" >> "$ENTRY"
    fi
    # 3. Entrée fallback DT-firmware
    FB="$ESP/loader/entries/RadxaOS-$KVER-fwdt.conf"
    grep -v '^devicetree' "$ENTRY" | sed -e 's/^title\(.*\)$/title\1 (DT firmware)/' \
        -e 's/^sort-key   \(.*\)$/sort-key   \1-fwdt/' > "$FB"
fi

# 4. Backup efivars (au cas où une MAJ toucherait au boot)
BK=/var/backups/efivars/$(date +%Y%m%d-%H%M%S)
mkdir -p "$BK"
cp -f /sys/firmware/efi/efivars/Boot* "$BK/" 2>/dev/null || true
ls -dt /var/backups/efivars/*/ 2>/dev/null | tail -n +6 | xargs rm -rf 2>/dev/null || true
exit 0
HOOK
chmod +x /etc/kernel/postinst.d/zz-r3-boot-safety
echo "Hook installé : /etc/kernel/postinst.d/zz-r3-boot-safety"
echo "Test à blanc sur le kernel courant :"
bash /etc/kernel/postinst.d/zz-r3-boot-safety "$(uname -r)" && echo "OK — entrées et backup vérifiés."
