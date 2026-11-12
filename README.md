# Bash Sysadmin Tools

Colección de scripts Bash para administración de sistemas Linux, orientados
a entornos de producción con servidores Ubuntu/RHEL y almacenamiento en red.

---

## Scripts incluidos

### `mysql-backup.sh`
Respaldo automatizado de bases de datos MySQL/MariaDB hacia almacenamiento
en red (NAS u otro mount point).

**Características:**
- Esquema GFS: 7 diarios, 5 semanales (domingos) y 12 mensuales (fin de mes)
- Credenciales externas vía `.cnf` — ninguna contraseña en el código
- Valida permisos del archivo de credenciales (600 o 400) antes de ejecutar
- Verifica que el NAS esté realmente montado (`mountpoint`) antes de iniciar
- Lista de bases autodetectada (`SHOW DATABASES`) o fija vía archivo de config
- `--single-transaction` para dumps consistentes sin bloquear tablas InnoDB
- Dump comprimido al vuelo y verificado con `gzip -t`; nunca deja archivos truncados
- Manejo de errores por base de datos — un fallo no detiene el resto
- Si hubo errores, no aplica la retención (no borra respaldos buenos anteriores)
- Lock con `flock` para evitar ejecuciones simultáneas
- Log con timestamp por ejecución
- Código de salida igual al número de errores — compatible con alertas cron

**Configuración de credenciales:**

Crea `/etc/mysql/backup.cnf` con permisos estrictos:

```ini
[client]
user=backup_user
password=tu_password
```

```bash
sudo chmod 600 /etc/mysql/backup.cnf
```

**Configuración local:**

Copia `mysql-backup.conf.example` a `/etc/mysql-backup.conf` y ajusta rutas,
retención y (opcionalmente) la lista de bases. Ese archivo no se versiona.

**Uso:**

```bash
# Ejecución manual (usa /etc/mysql-backup.conf si existe)
./mysql-backup.sh

# Con otro archivo de configuración
./mysql-backup.sh /ruta/a/mysql-backup.conf

# Cron diario a las 3am
0 3 * * * /opt/scripts/mysql-backup.sh
```

---

## Requisitos

- Bash 4.0 o superior
- `mysqldump` / `mariadb-dump` disponible en el sistema
- Mount point del destino accesible antes de ejecutar
- `flock` y `mountpoint` (util-linux)

---

## En desarrollo

Próximos scripts planeados para este repositorio:
- Rotación y monitoreo de logs
- Auditoría de usuarios del sistema
- Verificación de integridad de respaldos

---

## Autor

[omar-gopar](https://github.com/omar-gopar) — Ingeniero de Infraestructura y Sistemas
