#!/usr/bin/env python3
"""
epss_prepare.py — Descarga y prepara el dataset EPSS para Graylog Lookup Tables

Fuente: https://epss.empiricalsecurity.com/epss_scores-current.csv.gz
Formato de salida: CSV limpio compatible con Graylog (sin cabeceras de metadatos,
                  con columna 'epss_date' añadida).

Uso:
    python3 epss_prepare.py
    python3 epss_prepare.py --output /ruta/destino/epss_scores.csv
    python3 epss_prepare.py --no-download --input epss_scores-current.csv.gz
"""

import argparse
import csv
import gzip
import io
import os
import shutil
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

# ---------------------------------------------------------------------------
# Configuración
# ---------------------------------------------------------------------------
EPSS_URL        = "https://epss.empiricalsecurity.com/epss_scores-current.csv.gz"
DEFAULT_OUTPUT  = "epss_scores.csv"
TEMP_GZ_FILE    = "epss_scores-current.csv.gz"

# Columnas esperadas en el CSV fuente (tras la línea de metadatos)
EXPECTED_COLS   = ["cve", "epss", "percentile"]

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def log(msg: str) -> None:
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"[{ts}] {msg}", flush=True)


def download_file(url: str, dest: str) -> None:
    log(f"Descargando {url} ...")
    try:
        with urllib.request.urlopen(url, timeout=60) as response:
            total = response.headers.get("Content-Length")
            total_mb = f" ({int(total) / 1_048_576:.1f} MB)" if total else ""
            log(f"Tamaño del fichero{total_mb}")
            with open(dest, "wb") as out_file:
                shutil.copyfileobj(response, out_file)
        log(f"Descarga completada → {dest}")
    except Exception as exc:
        log(f"ERROR en la descarga: {exc}")
        sys.exit(1)


def parse_epss_gz(gz_path: str):
    """
    Lee el .gz y devuelve (date_str, filas_csv).

    El fichero tiene este formato:
        #model_version:v2023.03.01,score_date:2025-04-14T00:00:00+0000
        cve,epss,percentile
        CVE-2023-XXXX,0.12345,0.67890
        ...

    Devuelve:
        date_str  : '2025-04-14' extraído del encabezado
        rows      : lista de dicts con claves cve, epss, percentile, epss_date
    """
    log(f"Leyendo y descomprimiendo {gz_path} ...")
    date_str = "unknown"
    rows = []

    with gzip.open(gz_path, "rt", encoding="utf-8") as f:
        first_line = f.readline().strip()

        # Extraer score_date del comentario de cabecera
        # Ejemplo: #model_version:v2023.03.01,score_date:2025-04-14T00:00:00+0000
        if first_line.startswith("#"):
            for part in first_line.lstrip("#").split(","):
                if part.startswith("score_date:"):
                    raw_date = part.split(":", 1)[1]
                    # Tomar solo la parte de fecha (YYYY-MM-DD)
                    date_str = raw_date[:10]
                    break
            log(f"Fecha del dataset EPSS detectada: {date_str}")
        else:
            # Si no hay comentario, la primera línea es ya la cabecera CSV
            # Volvemos al inicio (no es posible con gzip abierto → reabrir)
            log("AVISO: No se encontró línea de metadatos '#'. "
                "Usando fecha actual como epss_date.")
            date_str = datetime.now(timezone.utc).strftime("%Y-%m-%d")

        # Leer el CSV desde la posición actual (segunda línea = cabecera real)
        reader = csv.DictReader(f)

        # Validar columnas esperadas
        if reader.fieldnames:
            missing = [c for c in EXPECTED_COLS if c not in reader.fieldnames]
            if missing:
                log(f"AVISO: Columnas no encontradas en el CSV fuente: {missing}")

        for row in reader:
            row["epss_date"] = date_str
            rows.append(row)

    log(f"Registros leídos: {len(rows):,}")
    return date_str, rows


def write_output(rows: list, output_path: str) -> None:
    """Escribe el CSV limpio listo para Graylog."""
    if not rows:
        log("ERROR: No hay datos para escribir.")
        sys.exit(1)

    fieldnames = ["cve", "epss", "percentile", "epss_date"]
    log(f"Escribiendo CSV de salida → {output_path}")

    with open(output_path, "w", newline="", encoding="utf-8") as out_file:
        writer = csv.DictWriter(
            out_file,
            fieldnames=fieldnames,
            extrasaction="ignore",   # Ignorar columnas extra si las hubiera
            lineterminator="\n",
        )
        writer.writeheader()
        writer.writerows(rows)

    size_mb = os.path.getsize(output_path) / 1_048_576
    log(f"Fichero escrito: {output_path} ({size_mb:.1f} MB, {len(rows):,} filas)")


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(
        description="Descarga y prepara el dataset EPSS para Graylog Lookup Tables."
    )
    parser.add_argument(
        "--output", "-o",
        default=DEFAULT_OUTPUT,
        help=f"Ruta del CSV de salida (default: {DEFAULT_OUTPUT})"
    )
    parser.add_argument(
        "--no-download",
        action="store_true",
        help="Omitir la descarga y usar un fichero .gz existente"
    )
    parser.add_argument(
        "--input", "-i",
        default=TEMP_GZ_FILE,
        help=f"Ruta del .gz de entrada cuando se usa --no-download (default: {TEMP_GZ_FILE})"
    )
    parser.add_argument(
        "--keep-gz",
        action="store_true",
        help="No borrar el fichero .gz tras el procesamiento"
    )
    args = parser.parse_args()

    gz_path = args.input if args.no_download else TEMP_GZ_FILE

    # 1. Descarga
    if not args.no_download:
        download_file(EPSS_URL, gz_path)
    else:
        if not Path(gz_path).exists():
            log(f"ERROR: No se encontró el fichero de entrada: {gz_path}")
            sys.exit(1)
        log(f"Usando fichero existente: {gz_path}")

    # 2. Parseo
    date_str, rows = parse_epss_gz(gz_path)

    # 3. Escritura
    write_output(rows, args.output)

    # 4. Limpieza opcional del .gz temporal
    if not args.keep_gz and not args.no_download and Path(gz_path).exists():
        os.remove(gz_path)
        log(f"Fichero temporal eliminado: {gz_path}")

    log("=== Proceso completado con éxito ===")
    log(f"CSV listo para Graylog: {args.output}")
    log(f"Fecha del dataset: {date_str}")


if __name__ == "__main__":
    main()
