#!/usr/bin/env bash
# ============================================================================
# radxa-repo-switch.sh — Gestion des dépôts Radxa test/stable (image r3)
#   sudo bash radxa-repo-switch.sh status   # état actuel
#   sudo bash radxa-repo-switch.sh pin      # épingle les paquets critiques (canal test)
#   sudo bash radxa-repo-switch.sh stable   # bascule -test → stable (quand Radxa promeut)
#   sudo bash radxa-repo-switch.sh test     # retour au canal test
# ============================================================================
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "sudo requis"; exit 1; }
ACTION="${1:-status}"
DIR=/etc/apt/sources.list.d
PIN=/etc/apt/preferences.d/radxa-r3-pin

case "$ACTION" in
status)
    echo "=== Sources Radxa ==="
    grep -rh ^deb "$DIR"/*radxa* 2>/dev/null
    echo "=== Épinglage ==="
    [ -f "$PIN" ] && cat "$PIN" || echo "(aucun)"
    ;;
pin)
    cat > "$PIN" <<'EOF'
# Épinglage r3 : fige les paquets critiques du canal test sur les versions validées.
# Retirer ce fichier (ou lancer 'radxa-repo-switch.sh stable') pour libérer.
Package: linux-image-radxa-dragon-q6a linux-headers-radxa-dragon-q6a
Pin: version 7.0.11-2
Pin-Priority: 1001

Package: rsetup rsetup-config-first-boot
Pin: version 0.4.27
Pin-Priority: 1001

Package: mutter mutter-common libmutter-18-0
Pin: version 50.1-0ubuntu2.2-radxa-1
Pin-Priority: 1001
EOF
    echo "Épinglage écrit dans $PIN"
    ;;
stable)
    # Vérifier que le dépôt stable existe avant de basculer
    if ! curl -fsI https://radxa-repo.github.io/qcs6490-resolute/dists/qcs6490-resolute/Release >/dev/null 2>&1; then
        echo "Le dépôt stable qcs6490-resolute n'existe pas encore chez Radxa — abandon."; exit 1
    fi
    sed -i 's/resolute-test/resolute/g' "$DIR"/*radxa*.list
    rm -f "$PIN"
    apt-get update
    echo "Basculé sur les dépôts stables. 'apt full-upgrade' quand tu es prêt."
    ;;
test)
    sed -i 's/resolute\b/resolute-test/g; s/resolute-test-test/resolute-test/g' "$DIR"/*radxa*.list
    apt-get update
    echo "Retour au canal test."
    ;;
*) echo "Usage: $0 status|pin|stable|test"; exit 1 ;;
esac
