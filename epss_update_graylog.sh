#!/usr/bin/env bash
# =============================================================================
# epss_update_graylog.sh
# Actualiza la Lookup Table de EPSS en Graylog (despliegue Docker Compose).
#
# Flujo:
#   1. Descarga y prepara el CSV con epss_prepare.py
#   2. Copia el CSV al directorio montado en el contenedor de Graylog
#   3. Aplica permisos de lectura universales (a+r) para que el contenedor
#      pueda leer el fichero independientemente del usuario interno
#   4. Reinicia el contenedor para que cargue el fichero actualizado
#   5. Espera a que Graylog esté disponible y verifica el arranque
#
# Uso:
#   ./epss_update_graylog.sh
#   ./epss_update_graylog.sh --dry-run   # Solo prepara el CSV, no reinicia Graylog
#
# Cron recomendado (actualización diaria a las 02:00 UTC):
#   0 2 * * * /opt/OSSIEM/graylog/epss/epss_update_graylog.sh >> /var/log/epss_update.log 2>&1
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# CONFIGURACIÓN
# ---------------------------------------------------------------------------

# Directorio raíz del proyecto (donde está el docker-compose.yml)
COMPOSE_DIR="/opt/OSSIEM"

# Nombre del servicio Graylog en docker-compose.yml
GRAYLOG_SERVICE="graylog"

# Ruta DESTINO del CSV en el host.
# Mapeado en docker-compose.yml como:
#   ./graylog/epss/epss_scores.csv  →  /etc/graylog/epss_scores.csv (contenedor)
CSV_DEST="${COMPOSE_DIR}/graylog/epss/epss_scores.csv"

# Script Python de preparación (en el mismo directorio que este script)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREPARE_SCRIPT="${SCRIPT_DIR}/epss_prepare.py"
PYTHON="python3"

# Fichero CSV temporal durante la descarga
CSV_TMP="/tmp/epss_scores_new.csv"

# Tiempo máximo en segundos esperando a que Graylog arranque tras el restart
STARTUP_TIMEOUT=120

# URL de healthcheck de Graylog (no requiere autenticación)
GRAYLOG_HEALTH_URL="http://localhost:9000/api/system/lbstatus"

# Notificación por correo en caso de error (dejar vacío para deshabilitar)
ALERT_EMAIL=""

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log()  { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }
die()  { log "ERROR: $*"; notify_error "$*"; exit 1; }

notify_error() {
    [[ -n "${ALERT_EMAIL}" ]] && \
        echo "EPSS Update Error: $1" | \
        mail -s "[EPSS] Error en actualización $(hostname)" "${ALERT_EMAIL}" || true
}

DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && { DRY_RUN=true; log "MODO DRY-RUN activo"; }

# ---------------------------------------------------------------------------
# Verificaciones previas
# ---------------------------------------------------------------------------
log "=== Iniciando actualización EPSS ==="

[[ -f "${PREPARE_SCRIPT}" ]] || \
    die "No se encontró epss_prepare.py en: ${PREPARE_SCRIPT}"
[[ -f "${COMPOSE_DIR}/docker-compose.yml" ]] || \
    die "No se encontró docker-compose.yml en: ${COMPOSE_DIR}"

command -v docker  >/dev/null 2>&1 || die "docker no está disponible en PATH"
command -v python3 >/dev/null 2>&1 || die "python3 no está disponible en PATH"

# Crear el directorio destino si no existe
mkdir -p "$(dirname "${CSV_DEST}")"

# ---------------------------------------------------------------------------
# 1. Descargar y preparar el CSV
# ---------------------------------------------------------------------------
log "Ejecutando epss_prepare.py → ${CSV_TMP} ..."

"${PYTHON}" "${PREPARE_SCRIPT}" \
    --output "${CSV_TMP}" \
    || die "Falló epss_prepare.py"

[[ -f "${CSV_TMP}" ]] || die "El CSV temporal no se generó: ${CSV_TMP}"

ROW_COUNT=$(( $(wc -l < "${CSV_TMP}") - 1 ))
log "CSV generado: ${ROW_COUNT} CVEs."

# Sanity check: el dataset EPSS tiene normalmente 200k+ entradas.
# Si hay menos de 100k algo fue mal en la descarga.
if (( ROW_COUNT < 100000 )); then
    die "El CSV tiene solo ${ROW_COUNT} filas — posible descarga incompleta o corrupta."
fi

# ---------------------------------------------------------------------------
# 2. Reemplazar el CSV en el directorio montado (escritura atómica)
# ---------------------------------------------------------------------------
# cp a .tmp + mv garantiza que Graylog nunca lee el fichero a mitad de escritura.
CSV_TMP2="${CSV_DEST}.tmp"

log "Instalando CSV en ${CSV_DEST} ..."
cp "${CSV_TMP}"  "${CSV_TMP2}" || die "No se pudo copiar el CSV a ${CSV_TMP2}"
mv "${CSV_TMP2}" "${CSV_DEST}" || die "No se pudo mover ${CSV_TMP2} → ${CSV_DEST}"
rm -f "${CSV_TMP}"

# ---------------------------------------------------------------------------
# 3. Permisos: lectura universal para que el contenedor pueda acceder
# ---------------------------------------------------------------------------
chmod a+r "${CSV_DEST}" || die "No se pudo aplicar chmod a+r en: ${CSV_DEST}"

CSV_SIZE_MB=$(du -m "${CSV_DEST}" | cut -f1)
log "Fichero instalado: ${CSV_DEST} (${CSV_SIZE_MB} MB) — permisos: $(stat -c '%a' "${CSV_DEST}")"

# ---------------------------------------------------------------------------
# 4. Reiniciar el contenedor Graylog
# ---------------------------------------------------------------------------
if $DRY_RUN; then
    log "DRY-RUN: se omite el reinicio de Graylog."
    log "Para aplicar manualmente:"
    log "  cd ${COMPOSE_DIR} && docker compose restart ${GRAYLOG_SERVICE}"
    exit 0
fi

log "Reiniciando contenedor '${GRAYLOG_SERVICE}' ..."
cd "${COMPOSE_DIR}"
docker compose restart "${GRAYLOG_SERVICE}" \
    || die "Falló 'docker compose restart ${GRAYLOG_SERVICE}'"
log "Reinicio lanzado. Esperando a que Graylog esté disponible..."

# ---------------------------------------------------------------------------
# 5. Healthcheck: esperar a que Graylog responda
# ---------------------------------------------------------------------------
ELAPSED=0
INTERVAL=5

until curl -sf "${GRAYLOG_HEALTH_URL}" -o /dev/null 2>/dev/null; do
    if (( ELAPSED >= STARTUP_TIMEOUT )); then
        die "Graylog no respondió en ${STARTUP_TIMEOUT}s tras el reinicio." \
            "Revisar logs con: docker compose -f ${COMPOSE_DIR}/docker-compose.yml logs ${GRAYLOG_SERVICE}"
    fi
    log "Esperando a Graylog... (${ELAPSED}/${STARTUP_TIMEOUT}s)"
    sleep "${INTERVAL}"
    ELAPSED=$(( ELAPSED + INTERVAL ))
done

log "Graylog disponible tras ${ELAPSED}s."

# ---------------------------------------------------------------------------
# Resumen final
# ---------------------------------------------------------------------------
log "=== Actualización EPSS completada con éxito ==="
log "CVEs indexados    : ${ROW_COUNT}"
log "Fichero en host   : ${CSV_DEST}"
log "Ruta contenedor   : /etc/graylog/epss_scores.csv"
log "Servicio reiniciado: ${GRAYLOG_SERVICE}"
