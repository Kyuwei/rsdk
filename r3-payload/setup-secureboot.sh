#!/usr/bin/env bash
# ============================================================================
# setup-secureboot.sh — Secure Boot turnkey pour Radxa Dragon Q6A (QCS6490)
# ============================================================================
# À LANCER SUR LA BOARD, en SetupMode (état usine : PK absent).
#   sudo bash /opt/radxa-r3/setup-secureboot.sh [--with-ms]
#
# Ce que fait ce script :
#   1. Génère une hiérarchie PK/KEK/db PAR APPAREIL (clés créées localement,
#      jamais distribuées) dans /etc/secureboot/keys (root only).
#   2. Optionnel (--with-ms) : ajoute les certificats Microsoft en KEK/db
#      (nécessaire pour le dual-boot Windows 11 ARM).
#   3. Enrôle db → KEK → PK (le PK en dernier ferme le SetupMode).
#   4. Signe le bootloader (systemd-boot / BOOTAA64) et le(s) kernel(s) avec
#      la clé db, et installe un hook kernel postinst pour re-signer aux MAJ.
#
# Limite connue (cf. SECURITY_AUDIT_wp_260120) : l'ancre matérielle Qualcomm
# Test Root (QFPROM) ne peut pas être changée. Ce script sécurise la couche
# UEFI (posture PKfail corrigée), pas la chaîne signée Qualcomm en dessous.
# ============================================================================
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Lance avec sudo : sudo bash $0"; exit 1; }

WITH_MS=0
[ "${1:-}" = "--with-ms" ] && WITH_MS=1

KEYDIR=/etc/secureboot/keys
EFIVARS=/sys/firmware/efi/efivars
say(){ printf '\n===== %s =====\n' "$*"; }

for tool in openssl cert-to-efi-sig-list sign-efi-sig-list efi-updatevar sbsign uuidgen; do
    command -v "$tool" >/dev/null || { echo "Outil manquant : $tool (apt install efitools sbsigntool uuid-runtime)"; exit 1; }
done

say "Vérification de l'état Secure Boot"
[ -d "$EFIVARS" ] || { echo "Pas de firmware UEFI (efivars absent) — abandon."; exit 1; }
SETUPMODE=$(od -An -tu1 -j4 -N1 "$EFIVARS"/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | tr -d ' ' || echo "?")
SECUREBOOT=$(od -An -tu1 -j4 -N1 "$EFIVARS"/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | tr -d ' ' || echo "?")
echo "  SetupMode=$SETUPMODE  SecureBoot=$SECUREBOOT"
if [ "$SETUPMODE" != "1" ]; then
    echo "  ⚠️ La board n'est PAS en SetupMode. Si un PK est déjà enrôlé, efface-le"
    echo "     dans le Setup UEFI (Secure Boot → Reset to Setup Mode) puis relance."
    exit 1
fi

say "1/4 Génération des clés par-appareil ($KEYDIR)"
umask 077
mkdir -p "$KEYDIR"; cd "$KEYDIR"
SERIAL="$(cat /sys/firmware/devicetree/base/serial-number 2>/dev/null | tr -d '\0' || hostname)"
GUID_FILE=owner.guid
[ -f "$GUID_FILE" ] || uuidgen > "$GUID_FILE"
GUID=$(cat "$GUID_FILE")
for pair in "PK:Platform Key" "KEK:Key Exchange Key" "db:Signature Database"; do
    name="${pair%%:*}"; label="${pair#*:}"
    if [ ! -f "$name.key" ]; then
        openssl req -newkey rsa:2048 -nodes -keyout "$name.key" -new -x509 -sha256 \
            -days 5475 -subj "/CN=Radxa Q6A $SERIAL $label/" -out "$name.crt"
        echo "  $name : généré"
    else
        echo "  $name : déjà présent (réutilisé)"
    fi
    cert-to-efi-sig-list -g "$GUID" "$name.crt" "$name.esl"
done

if [ "$WITH_MS" = 1 ]; then
    say "1b Certificats Microsoft (dual-boot Windows 11 ARM)"
    MS_GUID=77fa9abd-0359-4d32-bd60-28f4e78f784b
    dl(){ curl -fsSL -o "$1" "$2" && echo "  OK: $1" || { echo "  ÉCHEC download $1 — vérifie le réseau"; exit 1; }; }
    dl MicWinProPCA2011.crt   "https://go.microsoft.com/fwlink/p/?linkid=321192"
    dl MicWinUEFCA2011.crt    "https://go.microsoft.com/fwlink/p/?linkid=321194"
    dl MicCorKEKCA2011.crt    "https://go.microsoft.com/fwlink/p/?linkid=321185"
    dl MicWinProPCA2023.crt   "https://go.microsoft.com/fwlink/?linkid=2239776"
    dl MicWinUEFCA2023.crt    "https://go.microsoft.com/fwlink/?linkid=2239872"
    dl MicCorKEKCA2023.crt    "https://go.microsoft.com/fwlink/?linkid=2239775"
    for c in Mic*.crt; do
        openssl x509 -in "$c" -inform DER -out "${c%.crt}.pem" 2>/dev/null || cp "$c" "${c%.crt}.pem"
        cert-to-efi-sig-list -g "$MS_GUID" "${c%.crt}.pem" "${c%.crt}.esl"
    done
    cat MicCorKEKCA2011.esl MicCorKEKCA2023.esl >> KEK.esl
    cat MicWinProPCA2011.esl MicWinUEFCA2011.esl MicWinProPCA2023.esl MicWinUEFCA2023.esl >> db.esl
fi

say "2/4 Signature des listes"
sign-efi-sig-list -g "$GUID" -k PK.key  -c PK.crt  PK  PK.esl  PK.auth
sign-efi-sig-list -g "$GUID" -k PK.key  -c PK.crt  KEK KEK.esl KEK.auth
sign-efi-sig-list -g "$GUID" -k KEK.key -c KEK.crt db  db.esl  db.auth

say "3/4 Enrôlement (db → KEK → PK)"
chattr -i "$EFIVARS"/{PK,KEK,db}-* 2>/dev/null || true
efi-updatevar -f db.auth  db
efi-updatevar -f KEK.auth KEK
efi-updatevar -f PK.auth  PK
echo "  Enrôlé. SetupMode devrait être fermé au prochain boot."

say "4/4 Signature bootloader + kernel(s)"
ESP=$(findmnt -no TARGET /boot/efi 2>/dev/null || echo /boot/efi)
sign_one(){ # signe en place si pas déjà signé par notre db
    local f="$1"
    [ -f "$f" ] || return 0
    if sbverify --cert "$KEYDIR/db.crt" "$f" >/dev/null 2>&1; then
        echo "  déjà signé : $f"
    else
        sbsign --key "$KEYDIR/db.key" --cert "$KEYDIR/db.crt" --output "$f" "$f" \
            && echo "  signé : $f" || echo "  [!!] échec : $f"
    fi
}
for f in "$ESP"/EFI/systemd/systemd-boot*.efi "$ESP"/EFI/BOOT/BOOT*.EFI "$ESP"/EFI/Linux/*.efi; do sign_one "$f"; done
# Kernels de type vmlinuz sur l'ESP (boot systemd-boot type 1)
for f in "$ESP"/*/linux "$ESP"/vmlinuz*; do sign_one "$f"; done

# Hook de re-signature aux mises à jour kernel/bootloader
cat > /etc/kernel/postinst.d/zz-secureboot-sign <<'HOOK'
#!/bin/sh
# Re-signe bootloader + kernels après MAJ (Secure Boot owner keys)
KEYDIR=/etc/secureboot/keys
[ -f "$KEYDIR/db.key" ] || exit 0
ESP=$(findmnt -no TARGET /boot/efi 2>/dev/null || echo /boot/efi)
for f in "$ESP"/EFI/systemd/systemd-boot*.efi "$ESP"/EFI/BOOT/BOOT*.EFI "$ESP"/EFI/Linux/*.efi "$ESP"/*/linux "$ESP"/vmlinuz*; do
    [ -f "$f" ] || continue
    sbverify --cert "$KEYDIR/db.crt" "$f" >/dev/null 2>&1 && continue
    sbsign --key "$KEYDIR/db.key" --cert "$KEYDIR/db.crt" --output "$f" "$f" || true
done
exit 0
HOOK
chmod +x /etc/kernel/postinst.d/zz-secureboot-sign

say "TERMINÉ"
echo "1. Reboote et active Secure Boot dans le Setup UEFI si pas déjà actif."
echo "2. Vérifie ensuite : mokutil --sb-state  (ou od de SecureBoot efivar)."
echo "3. Clés dans $KEYDIR — SAUVEGARDE-LES hors de la board (elles sont uniques)."
[ "$WITH_MS" = 1 ] && echo "4. Certs Microsoft enrôlés : le dual-boot Windows doit continuer à booter."
exit 0
