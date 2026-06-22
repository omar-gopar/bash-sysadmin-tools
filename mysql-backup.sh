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
#  Uso: ./mysql-backup.sh
#  Cron: 0 3 * * * /opt/scripts/mysql-backup.sh
# =============================================================================

# ── Configuración ─────────────────────────────────────────────────────────────

MYSQL_DEFAULTS_FILE="/etc/mysql/backup.cnf"
BACKUP_ROOT="/mnt/backup_server/databases/"

RETENTION_DAILY=7      # días
RETENTION_WEEKLY=5     # semanas
RETENTION_MONTHLY=12   # meses

DATABASES=(
    "db_app1"
    "db_app2"
    "db_moodle"
    "db_cms"
    "db_tickets"
)
# ── Variables internas ────────────────────────────────────────────────────────

TIMESTAMP=$(date +'%Y-%m-%d_%H-%M')
DATE=$(date +'%Y-%m-%d')
DAY_OF_WEEK=$(date +'%u')    # 1=lunes, 7=domingo
DAY_OF_MONTH=$(date +'%d')
DAYS_IN_MONTH=$(date -d "$(date +'%Y-%m-01') +1 month -1 day" +'%d')
YEAR_MONTH=$(date +'%Y-%m')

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

dump_databases() {
    local dest_dir="$1"
    local label="$2"
    local local_errors=0

    mkdir -p "$dest_dir"
    log "INFO" "Iniciando respaldo $label → $dest_dir"

    for DB in "${DATABASES[@]}"; do
        log "INFO" "  Respaldando: $DB"

        mysqldump --defaults-extra-file="$MYSQL_DEFAULTS_FILE" \
          --single-transaction \
          --routines \
          --triggers \
          "$DB" > "$dest_dir/$DB.sql" 2>>"$LOG_FILE"

        if [[ $? -eq 0 ]]; then
            gzip "$dest_dir/$DB.sql"
            SIZE=$(du -h "$dest_dir/$DB.sql.gz" | cut -f1)
            log "OK " "    $DB → $SIZE"
        else
            rm -f "$dest_dir/$DB.sql"
            log "ERR" "    FALLÓ: $DB"
            (( local_errors++ ))
            (( ERRORS++ ))
        fi
    done

    if [[ $local_errors -eq 0 ]]; then
        log "OK " "Respaldo $label completo sin errores"
    else
        log "ERR" "Respaldo $label terminó con $local_errors errores"
    fi
}

copy_as() {
    local src_dir="$1"
    local dst_dir="$2"
    local label="$3"

    local total=$(find "$src_dir" -name "*.sql.gz" | wc -l)

    if [[ $total -eq 0 ]]; then
        log "WARN" "Se omite $label — no hay archivos en el diario"
        return
    fi

    mkdir -p "$dst_dir"
    cp -r "$src_dir"/. "$dst_dir/"

    if [[ $ERRORS -gt 0 ]]; then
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

    find "$dir" -maxdepth 1 -mindepth 1 -type d | \
        sort | head -n -"$keep" | while read -r old; do
        log "INFO" "  Eliminando: $old"
        rm -rf "$old"
    done
}

# ── Validaciones ──────────────────────────────────────────────────────────────

if [[ ! -f "$MYSQL_DEFAULTS_FILE" ]]; then
    echo "ERROR: No se encontró $MYSQL_DEFAULTS_FILE"
    exit 1
fi

if [[ "$(stat -c %a "$MYSQL_DEFAULTS_FILE")" != "600" ]]; then
    echo "ERROR: $MYSQL_DEFAULTS_FILE debe tener permisos 600"
    exit 1
fi

if [[ ! -d "$BACKUP_ROOT" ]]; then
    echo "ERROR: Destino no disponible: $BACKUP_ROOT"
    exit 1
fi

mkdir -p "$BACKUP_ROOT/daily" \
         "$BACKUP_ROOT/weekly" \
         "$BACKUP_ROOT/monthly" \
         "$BACKUP_ROOT/logs"

# ── Inicio ────────────────────────────────────────────────────────────────────

log "INFO" "════════════════════════════════════════════════"
log "INFO" "Inicio GFS backup — $TIMESTAMP"
log "INFO" "Día semana: $DAY_OF_WEEK | Día mes: $DAY_OF_MONTH/$DAYS_IN_MONTH"
log "INFO" "════════════════════════════════════════════════"

# ── 1. Respaldo diario ────────────────────────────────────────────────────────

dump_databases "$DAILY_DIR" "DIARIO"

# ── 2. Semanal — si hoy es domingo ───────────────────────────────────────────

if [[ "$DAY_OF_WEEK" -eq 7 ]]; then
    log "INFO" "Hoy es domingo — promoviendo a semanal"
    copy_as "$DAILY_DIR" "$WEEKLY_DIR" "SEMANAL"
else
    log "INFO" "No es domingo — sin respaldo semanal hoy"
fi

# ── 3. Mensual — si hoy es el último día del mes ─────────────────────────────

if [[ "$DAY_OF_MONTH" -eq "$DAYS_IN_MONTH" ]]; then
    log "INFO" "Último día del mes — promoviendo a mensual"
    copy_as "$DAILY_DIR" "$MONTHLY_DIR" "MENSUAL"
else
    log "INFO" "No es fin de mes — sin respaldo mensual hoy"
fi

# ── 4. Retención ──────────────────────────────────────────────────────────────

purge_old "$BACKUP_ROOT/daily"   $RETENTION_DAILY   "días"    "diarios"
purge_old "$BACKUP_ROOT/weekly"  $RETENTION_WEEKLY  "semanas" "semanales"
purge_old "$BACKUP_ROOT/monthly" $RETENTION_MONTHLY "meses"   "mensuales"

# ── 5. Resumen ────────────────────────────────────────────────────────────────

log "INFO" "════════════════════════════════════════════════"
log "INFO" "Fin — Bases: ${#DATABASES[@]} | Errores: $ERRORS"
log "INFO" "Log: $LOG_FILE"
log "INFO" "════════════════════════════════════════════════"

exit $ERRORS
