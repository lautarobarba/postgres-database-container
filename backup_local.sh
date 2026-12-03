#!/usr/bin/env bash
# Backup local diario de TODAS las bases de PostgreSQL + usuarios/roles (sin envío remoto).
# Deja <db>-AAAAMMDD-HHMM.sql.gz y pg_globals-AAAAMMDD-HHMM.sql.gz en ./backups
# y borra los backups de este script con más de RETENTION_DAYS días.
# Programado en /etc/cron.d/desarrollosur-backups. Ver BACKUPS.md.

#========== CONFIG ==========
# Servicio definido en compose.yaml
SERVICE_NAME=postgres_db
# Días que se conservan los backups locales
RETENTION_DAYS=14
#======== END CONFIG ========

set -o pipefail
umask 077
export PATH=/usr/local/bin:/usr/bin:/bin:${PATH}
SCRIPT_PATH=$(realpath "$0")
WORKDIR=$(dirname "${SCRIPT_PATH}")
LOG_FILE=${WORKDIR}/backup.log
LOCAL_DIR=${WORKDIR}/backups
FECHA=$(date +%Y%m%d-%H%M)

log() {
    echo "[$(date)] $*" >>"${LOG_FILE}"
}
fail() {
    log "STATUS: ERROR - $*"
    log "STATUS: BACKUP INCOMPLETO"
    log "------------------------------------"
    exit 1
}

cd "${WORKDIR}" || exit 1
mkdir -p "${LOCAL_DIR}"
log "========== Comenzando script Backup (local) - POSTGRESQL =========="

DATABASES=$(docker compose exec -T "${SERVICE_NAME}" \
    psql -U postgres -d postgres -Atc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1" \
    2>>"${LOG_FILE}") || fail "no se pudo listar las bases de datos"
[ -n "${DATABASES}" ] || fail "no hay bases de datos para respaldar"

ERRORES=0
for DB_NAME in ${DATABASES}; do
    FILE=${LOCAL_DIR}/${DB_NAME}-${FECHA}.sql.gz
    log ">> Volcando ${DB_NAME} a ${FILE}"
    docker compose exec -T "${SERVICE_NAME}" \
        pg_dump -U postgres --clean --if-exists "${DB_NAME}" \
        2>>"${LOG_FILE}" | gzip >"${FILE}"
    if [ $? -ne 0 ] || ! gzip -t "${FILE}" || ! zcat "${FILE}" | tail -n 5 | grep -q "PostgreSQL database dump complete"; then
        log "STATUS: ERROR al volcar ${DB_NAME}"
        rm -f "${FILE}"
        ERRORES=$((ERRORES + 1))
        continue
    fi
    log "STATUS: OK ($(du -h "${FILE}" | cut -f1))"
done

# Usuarios (roles) y sus contraseñas: no están incluidos en los backups de cada base.
# Se excluye el superusuario postgres para no pisar su contraseña al restaurar.
GLOBALS_FILE=${LOCAL_DIR}/pg_globals-${FECHA}.sql.gz
log ">> Volcando usuarios (roles) a ${GLOBALS_FILE}"
docker compose exec -T "${SERVICE_NAME}" \
    pg_dumpall -U postgres --globals-only \
    2>>"${LOG_FILE}" | grep -v -E '^(CREATE|ALTER) ROLE postgres( |;)' | gzip >"${GLOBALS_FILE}"
if [ $? -ne 0 ] || ! gzip -t "${GLOBALS_FILE}"; then
    log "STATUS: ERROR al volcar los usuarios"
    rm -f "${GLOBALS_FILE}"
    ERRORES=$((ERRORES + 1))
else
    log "STATUS: OK"
fi

log ">> Eliminando backups con más de ${RETENTION_DAYS} días"
find "${LOCAL_DIR}" -maxdepth 1 -type f -regextype posix-extended \
    -regex '.*-[0-9]{8}-[0-9]{4}\.sql\.gz' -mtime +$((RETENTION_DAYS - 1)) -print -delete >>"${LOG_FILE}" 2>&1
log "STATUS: OK"

if [ ${ERRORES} -ne 0 ]; then
    fail "${ERRORES} backup(s) no se pudieron generar"
fi
log "STATUS: BACKUP FINALIZADO CORRECTAMENTE"
log "------------------------------------"
exit 0
