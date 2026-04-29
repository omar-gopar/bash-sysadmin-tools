# Bash Sysadmin Tools

Colección de scripts Bash para administración de sistemas Linux, orientados
a entornos de producción con servidores Ubuntu/RHEL y almacenamiento en red.

---

## Scripts incluidos

### `mysql-backup.sh`
Respaldo automatizado de bases de datos MySQL/MariaDB hacia almacenamiento
en red (NAS u otro mount point).

**Características:**
- Credenciales externas vía `.cnf` — ninguna contraseña en el código
- Valida permisos del archivo de credenciales (requiere 600) antes de ejecutar
- Verifica disponibilidad del destino de respaldo antes de iniciar
- `--single-transaction` para dumps consistentes sin bloquear tablas InnoDB
- Manejo de errores por base de datos — un fallo no detiene el resto
- Log con timestamp por ejecución
- Retención automática configurable (por defecto 7 días)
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

**Uso:**

```bash
# Ejecución manual
./mysql-backup.sh

# Cron diario a las 2am
0 2 * * * /opt/scripts/mysql-backup.sh
```

---

## Requisitos

- Bash 4.0 o superior
- `mysqldump` / `mariadb-dump` disponible en el sistema
- Mount point del destino accesible antes de ejecutar

---

## En desarrollo

Próximos scripts planeados para este repositorio:
- Rotación y monitoreo de logs
- Auditoría de usuarios del sistema
- Verificación de integridad de respaldos

---

## Autor

[omar-gopar](https://github.com/omar-gopar) — Ingeniero de Infraestructura y Sistemas
