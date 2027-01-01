#!/bin/bash
# =============================================================================
#  publica-dev.sh — Copia la web a la VM de control y la pone en marcha (pruebas).
#
#  Uso, desde cualquier sitio:  bash publica-dev.sh
#  Copia a /opt/controlWeb-dev de la VM y ejecuta «docker compose up -d --build».
#  No toca /opt/IAC-IESMHP. En Windows, lanzarlo con Git Bash.
# =============================================================================
set -euo pipefail
VM="${CW_VM:-root@10.0.32.252}"
DESTINO=/opt/controlWeb-dev
cd "$(dirname "${BASH_SOURCE[0]}")"

tar -cz --exclude=node_modules --exclude=dist --exclude=__pycache__ api web compose.yaml controlweb.env |
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$VM" "set -e
        install -d -m 0750 $DESTINO && cd $DESTINO
        rm -rf api web
        tar -xz --no-same-owner
        docker compose up -d --build --remove-orphans </dev/null
        docker image prune -f >/dev/null
        docker compose ps"
