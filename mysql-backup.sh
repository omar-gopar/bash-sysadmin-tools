#!/bin/bash
# =============================================================================
#  mysql-backup.sh
#  Respaldo automatizado GFS (Grandfather-Father-Son) de bases de datos
#  MySQL/MariaDB hacia almacenamiento en red.
#
#  Esquema de retención:
#    - Diarios   → últimos 7 días
#    - Semanales → últimas 5 semanas (cada domingo)
#    - Mensuales → últimos 12 meses  (último día del mes)
#
#  Uso: ./mysql-backup.sh [ruta/a/config]
#  Cron: 0 3 * * * /opt/scripts/mysql-backup.sh
#
#  La configuración local (rutas reales, lista de bases) va en un archivo
#  aparte que NO se versiona. Ver mysql-backup.conf.example.
# =============================================================================

set -o pipefail

# ── Configuración por defecto (sobrescribible en el archivo de config) ────────

CONFIG_FILE="${1:-${MYSQL_BACKUP_CONF:-/etc/mysql-backup.conf}}"

MYSQL_DEFAULTS_FILE="/etc/mysql/backup.cnf"
MOUNT_POINT="/mnt/backup_server"            # se verifica con mountpoint(1)
BACKUP_ROOT="/mnt/backup_server/databases"
LOCK_FILE="/run/lock/mysql-backup.lock"

RETENTION_DAILY=7      # días
RETENTION_WEEKLY=5     # semanas
RETENTION_MONTHLY=12   # meses

# Si DATABASES queda vacío, se descubren automáticamente con SHOW DATABASES
# excluyendo las de EXCLUDE_DATABASES.
DATABASES=()
EXCLUDE_DATABASES=("information_schema" "performance_schema" "sys" "mysql")

if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

# ── Variables internas ────────────────────────────────────────────────────────

TIMESTAMP=$(date +'%Y-%m-%d_%H-%M')
DATE=$(date +'%Y-%m-%d')
DAY_OF_WEEK=$(date +'%u')    # 1=lunes, 7=domingo
DAY_OF_MONTH=$(date +'%-d')  # sin cero a la izquierda: "08" se interpretaría como octal
DAYS_IN_MONTH=$(date -d "$(date +'%Y-%m-01') +1 month -1 day" +'%-d')
YEAR_MONTH=$(date +'%Y-%m')

BACKUP_ROOT="${BACKUP_ROOT%/}"
DAILY_DIR="$BACKUP_ROOT/daily/$DATE"
WEEKLY_DIR="$BACKUP_ROOT/weekly/$DATE"
MONTHLY_DIR="$BACKUP_ROOT/monthly/$YEAR_MONTH"

LOG_FILE="$BACKUP_ROOT/logs/backup_$TIMESTAMP.log"
ERRORS=0

# ── Funciones ─────────────────────────────────────────────────────────────────

log() {
    local level="$1"
    local msg="$2"
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] [$level] $msg" | tee -a "$LOG_FILE"
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

discover_databases() {
    local db excluded skip
    while read -r db; do
        skip=0
        for excluded in "${EXCLUDE_DATABASES[@]}"; do
            [[ "$db" == "$excluded" ]] && { skip=1; break; }
        done
        (( skip )) || DATABASES+=("$db")
    done < <(mysql --defaults-extra-file="$MYSQL_DEFAULTS_FILE" -N -B -e 'SHOW DATABASES')
}

dump_databases() {
    local dest_dir="$1"
    local label="$2"
    local local_errors=0
    local db tmp final size

    mkdir -p "$dest_dir"
    log "INFO" "Iniciando respaldo $label → $dest_dir"

    for db in "${DATABASES[@]}"; do
        log "INFO" "  Respaldando: $db"
        final="$dest_dir/$db.sql.gz"
        tmp="$final.tmp"

        # Dump comprimido al vuelo; con pipefail falla si falla mysqldump o gzip.
        # Se escribe a .tmp y solo se renombra si el archivo es un gzip válido,
        # así nunca queda un respaldo truncado con el nombre definitivo.
        if mysqldump --defaults-extra-file="$MYSQL_DEFAULTS_FILE" \
                     --single-transaction \
                     --routines \
                     --triggers \
                     --events \
                     "$db" 2>>"$LOG_FILE" | gzip > "$tmp" \
           && gzip -t "$tmp" 2>>"$LOG_FILE"; then
            mv -f "$tmp" "$final"
            size=$(du -h "$final" | cut -f1)
            log "OK " "    $db → $size"
        else
            rm -f "$tmp"
            log "ERR" "    FALLÓ: $db"
            (( local_errors++ ))
            (( ERRORS++ ))
        fi
    done

    if (( local_errors == 0 )); then
        log "OK " "Respaldo $label completo sin errores"
    else
        log "ERR" "Respaldo $label terminó con $local_errors errores"
    fi
}

copy_as() {
    local src_dir="$1"
    local dst_dir="$2"
    local label="$3"
    local total

    total=$(find "$src_dir" -maxdepth 1 -name "*.sql.gz" | wc -l)

    if (( total == 0 )); then
        log "WARN" "Se omite $label — no hay archivos válidos en el diario"
        return
    fi

    mkdir -p "$dst_dir"
    if ! cp -r "$src_dir"/. "$dst_dir/"; then
        log "ERR" "Falló la copia $label → $dst_dir"
        (( ERRORS++ ))
        return
    fi

    if (( ERRORS > 0 )); then
        log "WARN" "Copia $label completada parcialmente — $ERRORS bases fallaron"
    else
        log "OK " "Copiado como $label → $dst_dir"
    fi
}

purge_old() {
    local dir="$1"
    local keep="$2"
    local unit="$3"
    local label="$4"

    log "INFO" "Aplicando retención $label ($keep $unit)..."

    # Solo carpetas con nombre de fecha (YYYY-MM-DD o YYYY-MM); cualquier otra
    # cosa que alguien deje ahí no se toca.
    find "$dir" -maxdepth 1 -mindepth 1 -type d \
         -regextype posix-extended -regex '.*/[0-9]{4}-[0-9]{2}(-[0-9]{2})?' | \
        sort | head -n -"$keep" | while read -r old; do
        log "INFO" "  Eliminando: $old"
        rm -rf "$old"
    done
}

# ── Validaciones ──────────────────────────────────────────────────────────────

[[ -f "$MYSQL_DEFAULTS_FILE" ]] || die "No se encontró $MYSQL_DEFAULTS_FILE"

# Acepta 600 o 400: lo importante es que grupo y otros no tengan ningún permiso.
perms=$(stat -c %a "$MYSQL_DEFAULTS_FILE")
if (( 8#$perms & 8#077 )); then
    die "$MYSQL_DEFAULTS_FILE tiene permisos $perms; debe ser 600 o 400"
fi

# Sin esto, si el NAS no está montado se escribiría en el disco local.
if [[ -n "$MOUNT_POINT" ]] && ! mountpoint -q "$MOUNT_POINT"; then
    die "$MOUNT_POINT no está montado"
fi

[[ -d "$BACKUP_ROOT" ]] || die "Destino no disponible: $BACKUP_ROOT"

# Evita que dos ejecuciones (p. ej. cron + manual) se pisen.
exec 9>"$LOCK_FILE" || die "No se pudo abrir el lock $LOCK_FILE"
flock -n 9 || die "Ya hay otro respaldo en ejecución (lock: $LOCK_FILE)"

mkdir -p "$BACKUP_ROOT/daily" \
         "$BACKUP_ROOT/weekly" \
         "$BACKUP_ROOT/monthly" \
         "$BACKUP_ROOT/logs" || die "No se pudieron crear carpetas en $BACKUP_ROOT"

if (( ${#DATABASES[@]} == 0 )); then
    discover_databases || die "No se pudo obtener la lista de bases (SHOW DATABASES)"
    (( ${#DATABASES[@]} > 0 )) || die "No se encontraron bases para respaldar"
fi

# ── Inicio ────────────────────────────────────────────────────────────────────

log "INFO" "════════════════════════════════════════════════"
log "INFO" "Inicio GFS backup — $TIMESTAMP"
log "INFO" "Día semana: $DAY_OF_WEEK | Día mes: $DAY_OF_MONTH/$DAYS_IN_MONTH"
log "INFO" "Bases a respaldar: ${#DATABASES[@]}"
log "INFO" "════════════════════════════════════════════════"

# ── 1. Respaldo diario ────────────────────────────────────────────────────────

dump_databases "$DAILY_DIR" "DIARIO"

# ── 2. Semanal — si hoy es domingo ───────────────────────────────────────────

if (( DAY_OF_WEEK == 7 )); then
    log "INFO" "Hoy es domingo — promoviendo a semanal"
    copy_as "$DAILY_DIR" "$WEEKLY_DIR" "SEMANAL"
else
    log "INFO" "No es domingo — sin respaldo semanal hoy"
fi

# ── 3. Mensual — si hoy es el último día del mes ─────────────────────────────

if (( DAY_OF_MONTH == DAYS_IN_MONTH )); then
    log "INFO" "Último día del mes — promoviendo a mensual"
    copy_as "$DAILY_DIR" "$MONTHLY_DIR" "MENSUAL"
else
    log "INFO" "No es fin de mes — sin respaldo mensual hoy"
fi

# ── 4. Retención ──────────────────────────────────────────────────────────────
# Solo se purga si el respaldo de hoy salió completo. Si no, una racha de
# fallos (MySQL caído, credenciales vencidas…) iría desplazando y borrando
# los últimos respaldos buenos.

if (( ERRORS == 0 )); then
    purge_old "$BACKUP_ROOT/daily"   "$RETENTION_DAILY"   "días"    "diarios"
    purge_old "$BACKUP_ROOT/weekly"  "$RETENTION_WEEKLY"  "semanas" "semanales"
    purge_old "$BACKUP_ROOT/monthly" "$RETENTION_MONTHLY" "meses"   "mensuales"
else
    log "WARN" "Hubo $ERRORS errores — se omite la retención para conservar respaldos anteriores"
fi

# ── 5. Resumen ────────────────────────────────────────────────────────────────

log "INFO" "════════════════════════════════════════════════"
log "INFO" "Fin — Bases: ${#DATABASES[@]} | Errores: $ERRORS"
log "INFO" "Log: $LOG_FILE"
log "INFO" "════════════════════════════════════════════════"

(( ERRORS > 255 )) && ERRORS=255
exit "$ERRORS"
