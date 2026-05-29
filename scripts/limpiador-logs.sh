#!/bin/bash
set -uo pipefail

# =============================================================================
#  Wazuh Log Cleanup v2.0
#  - Limpia archivos de log en /var/ossec/logs más antiguos que N días
#  - Limpia índices de OpenSearch (wazuh-alerts-*) más antiguos que N días
#  Uso: sudo bash wazuh_log_cleanup.sh
# =============================================================================

# ── Configuración ─────────────────────────────────────────────────────────────

readonly LOG_DIR="/var/ossec/logs"
readonly INDEXER_HOST="https://localhost:9200"
readonly MIN_DAYS=30        # Mínimo permitido para evitar borrar cosas recientes
readonly DEFAULT_DAYS=180
readonly BACKUP_DIR="/var/ossec/logs/backups"

# Logs activos que nunca se tocan
readonly PROTECTED_LOGS=(
    "cluster.log"
    "ossec.log"
    "api.log"
    "integrations.log"
    "wazuh-modulesd.log"
)

# Colores
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly CYAN='\033[0;36m'
readonly BOLD='\033[1m'
readonly NC='\033[0m'

# ── Funciones de utilidad ─────────────────────────────────────────────────────

log_info()    { echo -e "${CYAN}[*]${NC} $*"; }
log_ok()      { echo -e "${GREEN}[✓]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[!]${NC} $*"; }
log_error()   { echo -e "${RED}[✗]${NC} $*"; }

cleanup_credentials() {
    # Limpia la contraseña de memoria al salir
    OS_PASS=""
    unset OS_PASS
}
trap cleanup_credentials EXIT

confirm() {
    local prompt="$1"
    local answer
    read -rp "  $prompt [s/N]: " answer
    [[ "${answer,,}" == "s" ]]
}

# ── Comprobaciones previas ────────────────────────────────────────────────────

if [[ $EUID -ne 0 ]]; then
    log_error "Este script necesita ejecutarse como root (sudo)."
    exit 1
fi

if [[ ! -d "$LOG_DIR" ]]; then
    log_error "No se encuentra el directorio $LOG_DIR"
    exit 1
fi

for cmd in curl find tar du date grep python3; do
    if ! command -v "$cmd" &>/dev/null; then
        log_error "Dependencia no encontrada: $cmd"
        exit 1
    fi
done

# ── Cabecera ──────────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}╔══════════════════════════════════════════╗${NC}"
echo -e "${BOLD}║        Wazuh Log Cleanup  v2.0           ║${NC}"
echo -e "${BOLD}╚══════════════════════════════════════════╝${NC}"
echo ""

# ── Parámetros ────────────────────────────────────────────────────────────────

read -rp "  Días de retención a mantener [default: ${DEFAULT_DAYS}]: " DAYS
DAYS=${DAYS:-$DEFAULT_DAYS}

if ! [[ "$DAYS" =~ ^[0-9]+$ ]] || [[ "$DAYS" -lt "$MIN_DAYS" ]]; then
    log_error "Valor no válido. Debe ser un número >= ${MIN_DAYS} días."
    exit 1
fi

echo ""
echo -e "  ${CYAN}[1]${NC} Borrar archivos de disco directamente"
echo -e "  ${CYAN}[0]${NC} Comprimir primero en backup, luego borrar"
echo ""
read -rp "  Modo [1/0]: " MODE

if [[ "$MODE" != "1" && "$MODE" != "0" ]]; then
    log_error "Opción no válida."
    exit 1
fi

# ── Credenciales OpenSearch ───────────────────────────────────────────────────

echo ""
echo -e "${YELLOW}  Credenciales OpenSearch:${NC}"
read -rp "  Usuario [default: admin]: " OS_USER
OS_USER=${OS_USER:-admin}
read -rsp "  Contraseña: " OS_PASS
echo ""

# Verificar conectividad (la contraseña nunca se pasa por argumento de línea,
# solo viaja en la variable dentro del proceso)
echo ""
log_info "Verificando conexión con OpenSearch..."
HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" \
    -u "${OS_USER}:${OS_PASS}" \
    "${INDEXER_HOST}/_cluster/health" 2>/dev/null)

if [[ "$HTTP_CODE" != "200" ]]; then
    log_warn "No se puede conectar con OpenSearch (HTTP ${HTTP_CODE}). Se omitirá la limpieza de índices."
    SKIP_INDEXER=true
else
    log_ok "Conexión con OpenSearch OK"
    SKIP_INDEXER=false
fi

# ── Fecha de corte ────────────────────────────────────────────────────────────

CUTOFF_DATE=$(date -d "-${DAYS} days" +%Y.%m.%d)

echo ""
echo -e "  Retención : ${BOLD}${DAYS} días${NC}"
echo -e "  Corte     : ${BOLD}${CUTOFF_DATE//./-}${NC}"
echo ""

# ═══════════════════════════════════════════════════════════════════════════════
#  BLOQUE 1 — Archivos en disco
# ═══════════════════════════════════════════════════════════════════════════════

echo -e "${BOLD}── Disco: $LOG_DIR ${"─"*0}───────────────────────────────────────${NC}"
echo ""
log_info "Buscando archivos con más de ${DAYS} días..."

# Construir exclusiones dinámicamente desde el array PROTECTED_LOGS
FIND_EXCLUDES=()
for logfile in "${PROTECTED_LOGS[@]}"; do
    FIND_EXCLUDES+=("!" "-name" "$logfile")
done

# Excluir también el directorio de backups para no autoborrarse
mapfile -t FILES < <(find "$LOG_DIR" -type f -mtime +"$DAYS" \
    -not -path "${BACKUP_DIR}/*" \
    "${FIND_EXCLUDES[@]}")

echo ""

if [[ ${#FILES[@]} -eq 0 ]]; then
    log_ok "No hay archivos antiguos en disco."
else
    TOTAL_SIZE=$(du -shc "${FILES[@]}" 2>/dev/null | tail -1 | awk '{print $1}')
    echo -e "  Archivos encontrados : ${BOLD}${#FILES[@]}${NC}"
    echo -e "  Espacio a liberar    : ${BOLD}${TOTAL_SIZE}${NC}"
    echo ""
    echo -e "${CYAN}  Muestra (primeros 10):${NC}"
    for f in "${FILES[@]:0:10}"; do
        echo "    - $f"
    done
    [[ ${#FILES[@]} -gt 10 ]] && echo "    ... y $((${#FILES[@]} - 10)) más."
    echo ""

    if confirm "¿Continuar con la limpieza de disco?"; then
        echo ""
        DISK_OK=true

        if [[ "$MODE" == "0" ]]; then
            mkdir -p "$BACKUP_DIR"
            TIMESTAMP=$(date +%Y%m%d_%H%M%S)
            ARCHIVE="${BACKUP_DIR}/wazuh_logs_backup_${TIMESTAMP}.tar.gz"
            log_info "Comprimiendo en: $ARCHIVE"

            if tar -czf "$ARCHIVE" "${FILES[@]}" 2>/dev/null; then
                ARCHIVE_SIZE=$(du -sh "$ARCHIVE" 2>/dev/null | awk '{print $1}')
                log_ok "Backup creado correctamente (${ARCHIVE_SIZE})"
                echo ""
            else
                log_error "Error al comprimir. Abortando limpieza de disco por seguridad."
                DISK_OK=false
            fi
        fi

        if [[ "$DISK_OK" == "true" ]]; then
            log_info "Eliminando archivos..."
            DELETED=0
            ERRORS=0
            for f in "${FILES[@]}"; do
                if rm -f "$f" 2>/dev/null; then
                    ((DELETED++))
                else
                    ((ERRORS++))
                    log_warn "No se pudo borrar: $f"
                fi
            done

            # Limpiar carpetas vacías (excepto el raíz y backups)
            find "$LOG_DIR" -type d -empty \
                -not -path "$LOG_DIR" \
                -not -path "${BACKUP_DIR}" \
                -delete 2>/dev/null

            echo ""
            log_ok "Archivos eliminados : ${DELETED}"
            [[ $ERRORS -gt 0 ]] && log_warn "Errores             : ${ERRORS}"
            [[ "$MODE" == "0" ]] && echo -e "  Backup en: ${CYAN}${ARCHIVE}${NC}"
        fi
    else
        log_warn "Limpieza de disco cancelada."
    fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
#  BLOQUE 2 — Índices OpenSearch
# ═══════════════════════════════════════════════════════════════════════════════

echo ""
echo -e "${BOLD}── OpenSearch: índices wazuh-alerts-* ───────────────────────────${NC}"
echo ""

if [[ "$SKIP_INDEXER" == "true" ]]; then
    log_warn "Bloque omitido por error de conexión."
else
    ALL_INDICES=$(curl -sk -u "${OS_USER}:${OS_PASS}" \
        "${INDEXER_HOST}/_cat/indices/wazuh-alerts-*?h=index" 2>/dev/null | sort)

    OLD_INDICES=()
    while IFS= read -r idx; do
        [[ -z "$idx" ]] && continue
        IDX_DATE=$(echo "$idx" | grep -oP '\d{4}\.\d{2}\.\d{2}$')
        [[ -z "$IDX_DATE" ]] && continue
        [[ "$IDX_DATE" < "$CUTOFF_DATE" ]] && OLD_INDICES+=("$idx")
    done <<< "$ALL_INDICES"

    if [[ ${#OLD_INDICES[@]} -eq 0 ]]; then
        log_ok "No hay índices antiguos en OpenSearch."
    else
        echo -e "  Índices a eliminar: ${BOLD}${#OLD_INDICES[@]}${NC}"
        echo ""
        echo -e "${CYAN}  Muestra (primeros 10):${NC}"
        for idx in "${OLD_INDICES[@]:0:10}"; do
            echo "    - $idx"
        done
        [[ ${#OLD_INDICES[@]} -gt 10 ]] && echo "    ... y $((${#OLD_INDICES[@]} - 10)) más."
        echo ""

        if confirm "¿Eliminar estos índices de OpenSearch?"; then
            echo ""
            log_info "Eliminando índices..."

            IDX_LIST=$(IFS=','; echo "${OLD_INDICES[*]}")
            RESPONSE=$(curl -sk -u "${OS_USER}:${OS_PASS}" \
                -X DELETE "${INDEXER_HOST}/${IDX_LIST}" 2>/dev/null)

            if echo "$RESPONSE" | grep -q '"acknowledged":true'; then
                log_ok "Índices eliminados correctamente."
            else
                log_error "Problema al eliminar índices:"
                echo "$RESPONSE" | python3 -m json.tool 2>/dev/null || echo "$RESPONSE"
            fi
        else
            log_warn "Limpieza de índices cancelada."
        fi
    fi
fi

# ── Resumen final ─────────────────────────────────────────────────────────────

echo ""
echo -e "${BOLD}╔══════════════════════════════════════════╗${NC}"
echo -e "${BOLD}║           Proceso completado             ║${NC}"
echo -e "${BOLD}╚══════════════════════════════════════════╝${NC}"
echo ""