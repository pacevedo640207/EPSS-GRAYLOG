# epss-graylog-updater

Scripts para mantener actualizada la **Lookup Table de EPSS** en Graylog desplegado con Docker Compose.

El dataset [EPSS](https://www.first.org/epss/) (*Exploit Prediction Scoring System*) puntúa la probabilidad de que un CVE sea explotado en los próximos 30 días. Tenerlo como Lookup Table local en Graylog permite enriquecer los logs en tiempo real sin depender de la red en cada consulta.

---

## Estructura del repositorio

```
epss-graylog-updater/
├── epss_prepare.py          # Descarga y transforma el CSV de EPSS
├── epss_update_graylog.sh   # Orquestador: instala el CSV y reinicia Graylog
├── .gitignore
└── README.md
```

El CSV generado (`epss_scores.csv`) **no se versiona** — se genera en cada ejecución y puede pesar 30+ MB. Ver `.gitignore`.

---

## Requisitos del servidor

- Python 3.8+ (sin dependencias externas, solo stdlib)
- `bash`, `curl`, `docker` con acceso a `docker compose`
- El usuario que ejecute el script debe pertenecer al grupo `docker` o tener `sudo` para `docker compose`

---

## Integración con docker-compose.yml

El script asume que en tu `docker-compose.yml` tienes este volumen definido para el servicio Graylog:

```yaml
volumes:
  - ./graylog/epss/epss_scores.csv:/etc/graylog/epss_scores.csv
```

El script escribe el CSV en el host en `./graylog/epss/epss_scores.csv` y Docker lo expone dentro del contenedor en `/etc/graylog/epss_scores.csv`.

---

## Instalación

### 1. Clonar el repositorio en el servidor

```bash
cd /opt/OSSIEM
git clone https://TU-GITLAB/epss-graylog-updater.git
cd epss-graylog-updater
chmod +x epss_update_graylog.sh
```

### 2. Crear el directorio del CSV si no existe

```bash
mkdir -p /opt/OSSIEM/graylog/epss
```

### 3. Primera ejecución manual

```bash
# Dry-run: descarga el CSV y lo instala, pero NO reinicia Graylog
./epss_update_graylog.sh --dry-run

# Ejecución real
./epss_update_graylog.sh
```

Salida esperada:

```
[2025-04-16T10:00:00Z] === Iniciando actualización EPSS ===
[2025-04-16T10:00:01Z] Ejecutando epss_prepare.py → /tmp/epss_scores_new.csv ...
[2025-04-16T10:00:45Z] CSV generado: 231842 CVEs.
[2025-04-16T10:00:46Z] Instalando CSV en /opt/OSSIEM/graylog/epss/epss_scores.csv ...
[2025-04-16T10:00:47Z] Fichero instalado: /opt/OSSIEM/graylog/epss/epss_scores.csv (28 MB) — permisos: 644
[2025-04-16T10:00:47Z] Reiniciando contenedor 'graylog' ...
[2025-04-16T10:01:20Z] Graylog disponible tras 35s.
[2025-04-16T10:01:20Z] === Actualización EPSS completada con éxito ===
```

### 4. Automatizar con cron

```bash
crontab -e
```

Añadir (actualización diaria a las 02:00 UTC):

```cron
0 2 * * * /opt/OSSIEM/epss-graylog-updater/epss_update_graylog.sh >> /var/log/epss_update.log 2>&1
```

Rotación de logs:

```bash
sudo tee /etc/logrotate.d/epss_update << 'EOF'
/var/log/epss_update.log {
    daily
    rotate 14
    compress
    missingok
    notifempty
}
EOF
```

---

## Configuración en Graylog

### Data Adapter

| Campo | Valor |
|---|---|
| Tipo | CSV File |
| File path | `/etc/graylog/epss_scores.csv` |
| Key column | `cve` |
| Value column | `epss` |
| Separator | `,` |
| Case insensitive lookup | ✅ |

### Lookup Cache

| Campo | Valor |
|---|---|
| Tipo | Node-local, in-memory |
| Maximum entries | `300000` |
| TTL | `24h` |

### Pipeline Rule de ejemplo

```
rule "enrich_with_epss"
when
    has_field("cve_id")
then
    let result = lookup("epss-scores", to_string($message.cve_id));

    set_field("epss_score",      to_double(result["epss"]));
    set_field("epss_percentile", to_double(result["percentile"]));
    set_field("epss_date",       to_string(result["epss_date"]));

    let score = to_double(result["epss"]);
    set_field("epss_risk", if(score >= 0.9, "critical",
                           if(score >= 0.7, "high",
                           if(score >= 0.4, "medium",
                           if(score >= 0.1, "low", "informational")))));
end
```

---

## Uso manual de los scripts

```bash
# Solo descargar y preparar el CSV (sin tocar Graylog)
python3 epss_prepare.py

# Especificar ruta de salida
python3 epss_prepare.py --output /ruta/epss_scores.csv

# Usar un .gz ya descargado
python3 epss_prepare.py --no-download --input epss_scores-current.csv.gz

# Dry-run del orquestador (prepara e instala el CSV, no reinicia Graylog)
./epss_update_graylog.sh --dry-run
```

---

## Formato del CSV generado

El fichero fuente tiene un comentario de cabecera con metadatos que este script elimina y transforma:

```
# Fichero fuente (epss_scores-current.csv.gz)
#model_version:v2023.03.01,score_date:2025-04-14T00:00:00+0000
cve,epss,percentile
CVE-2024-12345,0.97531,0.99500

# CSV de salida para Graylog (epss_scores.csv)
cve,epss,percentile,epss_date
CVE-2024-12345,0.97531,0.99500,2025-04-14
```

La columna `epss_date` se extrae del comentario `score_date` y se añade a cada fila.

---

## Solución de problemas

| Síntoma | Causa | Solución |
|---|---|---|
| `docker: command not found` | El usuario del cron no tiene docker en PATH | Usar ruta absoluta: `/usr/bin/docker` o añadir al PATH del crontab |
| Graylog no lee el fichero | Permisos insuficientes en el contenedor | El script aplica `chmod a+r` automáticamente; verificar con `ls -la graylog/epss/` |
| CSV con menos de 100.000 filas | Descarga incompleta o error de red | El script aborta automáticamente; revisar conectividad con `curl -I https://epss.empiricalsecurity.com/epss_scores-current.csv.gz` |
| Graylog no arranca tras restart | Problema ajeno al CSV | Revisar con `docker compose logs graylog` |
| Timeout en healthcheck | Graylog tarda más de 120s | Aumentar `STARTUP_TIMEOUT` en el script |

---

## Referencias

- [EPSS — FIRST.org](https://www.first.org/epss/)
- [Dataset EPSS](https://epss.empiricalsecurity.com/)
- [Graylog Lookup Tables](https://go2docs.graylog.org/current/making_sense_of_your_log_data/lookup_tables.html)
