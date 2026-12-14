#!/bin/bash
# 1-Paquetes.sh — Paquetes que necesita el monitor en la VM de control (Ubuntu/Debian).
#   python3 + python3-openpyxl  procesa.py e informe.py (Excel)
#   wakeonlan                   pasada de recuperación de las 05:10
#   openssh-client, iputils-ping, gzip, util-linux (flock), coreutils (timeout, base64)
set -u
export DEBIAN_FRONTEND=noninteractive
PAQ=(python3 python3-openpyxl wakeonlan openssh-client iputils-ping gzip util-linux coreutils procps)
faltan=()
for p in "${PAQ[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || faltan+=("$p"); done
if [[ ${#faltan[@]} -eq 0 ]]; then
    echo "Todos los paquetes ya están instalados."
    exit 0
fi
echo "Instalando: ${faltan[*]}"
apt-get update -qq </dev/null || echo "[WARN] apt-get update ha fallado (¿proxy?); se intenta igual"
apt-get install -y -qq "${faltan[@]}" </dev/null
