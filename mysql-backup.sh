#!/bin/bash
# =============================================================================
#  mysql-backup.sh
#  Respaldo automatizado de bases de datos MySQL/MariaDB hacia almacenamiento
#  en red (NAS). Genera logs, maneja errores y aplica retención automática.
#
#  Uso: ./mysql-backup.sh
#  Recomendado: ejecutar vía cron, ej: 0 2 * * * /opt/scripts/mysql-backup.sh
# =============================================================================

# ── Configuración ─────────────────────────────────────────────────────────────

# Credenciales: nunca hardcodeadas aquí.
# Crea /etc/mysql/backup.cnf con permisos 600 y contenido:
#   [client]
#   user=backup_user
#   password=tu_password
MYSQL_DEFAULTS_FILE="/etc/mysql/backup.cnf"

# Destino base de los respaldos (NAS u otro mount point)
BACKUP_ROOT="/mnt/backup_server/databases"

# Días de retención — respaldos más antiguos se eliminan automáticamente
RETENTION_DAYS=7

# Lista de bases de datos a respaldar
DATABASES=(
    "db_app1"
    "db_app2"
    "db_moodle"
    "db_cms"
    "db_tickets"
)

# ── Variables internas ────────────────────────────────────────────────────────

TIMESTAMP=$(date +'%Y-%m-%d_%H-%M')
BACKUP_DIR="$BACKUP_ROOT/$TIMESTAMP"
LOG_FILE="$BACKUP_ROOT/backup_$TIMESTAMP.log"
ERRORS=0

# ── Funciones ─────────────────────────────────────────────────────────────────

log() {
    local level="$1"
    local msg="$2"
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] [$level] $msg" | tee -a "$LOG_FILE"
}

# ── Validaciones previas ──────────────────────────────────────────────────────

# Verificar que el archivo de credenciales existe y tiene permisos correctos
if [[ ! -f "$MYSQL_DEFAULTS_FILE" ]]; then
    echo "ERROR: No se encontró $MYSQL_DEFAULTS_FILE"
    echo "Crea el archivo con: [client] user=... password=..."
    echo "Y asigna permisos: chmod 600 $MYSQL_DEFAULTS_FILE"
    exit 1
fi

if [[ "$(stat -c %a "$MYSQL_DEFAULTS_FILE")" != "600" ]]; then
    echo "ERROR: $MYSQL_DEFAULTS_FILE debe tener permisos 600"
    echo "Corrige con: chmod 600 $MYSQL_DEFAULTS_FILE"
    exit 1
fi

# Verificar que el destino de respaldo está montado y accesible
if [[ ! -d "$BACKUP_ROOT" ]]; then
    echo "ERROR: El destino de respaldo no está disponible: $BACKUP_ROOT"
    exit 1
fi

# Crear carpeta del respaldo actual
mkdir -p "$BACKUP_DIR" || { echo "ERROR: No se pudo crear $BACKUP_DIR"; exit 1; }

# ── Inicio ────────────────────────────────────────────────────────────────────

log "INFO" "════════════════════════════════════════"
log "INFO" "Inicio de respaldo — $TIMESTAMP"
log "INFO" "Destino: $BACKUP_DIR"
log "INFO" "Bases de datos: ${#DATABASES[@]}"
log "INFO" "════════════════════════════════════════"

# ── Respaldo ──────────────────────────────────────────────────────────────────

for DB in "${DATABASES[@]}"; do
    log "INFO" "Respaldando: $DB"

    mysqldump --defaults-extra-file="$MYSQL_DEFAULTS_FILE" \
              --single-transaction \
              --routines \
              --triggers \
              "$DB" > "$BACKUP_DIR/$DB.sql" 2>>"$LOG_FILE"

    if [[ $? -eq 0 ]]; then
        gzip "$BACKUP_DIR/$DB.sql"
        SIZE=$(du -h "$BACKUP_DIR/$DB.sql.gz" | cut -f1)
        log "OK " "  $DB respaldado — $SIZE"
    else
        rm -f "$BACKUP_DIR/$DB.sql"
        log "ERR" "  FALLÓ el respaldo de: $DB"
        (( ERRORS++ ))
    fi
done

# ── Retención ─────────────────────────────────────────────────────────────────

log "INFO" "Aplicando retención ($RETENTION_DAYS días)..."

find "$BACKUP_ROOT" -maxdepth 1 -type d -mtime +$RETENTION_DAYS | while read -r old_dir; do
    log "INFO" "  Eliminando: $old_dir"
    rm -rf "$old_dir"
done

find "$BACKUP_ROOT" -maxdepth 1 -name "backup_*.log" -mtime +$RETENTION_DAYS -delete

# ── Resumen ───────────────────────────────────────────────────────────────────

log "INFO" "════════════════════════════════════════"
log "INFO" "Fin de respaldo"
log "INFO" "Total bases: ${#DATABASES[@]} | Errores: $ERRORS"
log "INFO" "Log: $LOG_FILE"
log "INFO" "════════════════════════════════════════"

exit $ERRORS
