#!/usr/bin/env bash
# setup_environment.sh
# Prepara el entorno: directorios, configuración, parseo de argumentos

set -euo pipefail

# Función de ayuda
usage() {
  cat <<EOF
Uso:
  $(basename "$0") <carpeta_raiz> [opciones]

Opciones:
  --since YYYY-MM-DD    Fecha de inicio para filtrar commits
  --until YYYY-MM-DD    Fecha de fin para filtrar commits
  --email-map FILE      Archivo CSV con mapeo email,alumno
  --out DIRECTORY       Directorio de salida (default: out)
  --parallel            Activar procesamiento paralelo
  -h, --help            Mostrar esta ayuda

Ejemplo:
  $(basename "$0") ./2025-2026 --since 2025-09-01 --until 2025-10-29 --email-map alumnos.csv --out resultados --parallel
EOF
  exit 1
}

# Validar entrada
if [[ $# -lt 1 ]]; then 
  usage
fi

# Config por defecto
export ROOT_DIR="$1"
shift || true

export OUT_DIR="${OUT_DIR:-out}"
export SINCE="${SINCE:-}"
export UNTIL="${UNTIL:-}"
export EMAIL_MAP_FILE="${EMAIL_MAP_FILE:-}"
export PARALLEL="${PARALLEL:-0}"
export DATE_TAG="$(date +'%Y%m%d_%H%M')"

# Parseo de argumentos
while [[ $# -gt 0 ]]; do
  case "$1" in
    --since) 
      shift
      SINCE="${1:-}"
      ;;
    --until) 
      shift
      UNTIL="${1:-}"
      ;;
    --email-map) 
      shift
      EMAIL_MAP_FILE="${1:-}"
      ;;
    --out) 
      shift
      OUT_DIR="${1:-}"
      ;;
    --parallel) 
      PARALLEL=1
      ;;
    -h|--help) 
      usage
      ;;
    *) 
      echo "Flag no reconocido: $1"
      usage
      ;;
  esac
  shift || true
done

# Validar que ROOT_DIR existe
if [[ ! -d "${ROOT_DIR}" ]]; then
  echo "[ERROR] El directorio ${ROOT_DIR} no existe"
  exit 1
fi

# Preparar estructura de directorios
export RUN_DIR="${OUT_DIR}/${DATE_TAG}"
export AGG_DIR="${RUN_DIR}/_aggregate"

mkdir -p "${RUN_DIR}"
mkdir -p "${AGG_DIR}"

echo "[INFO] Configuración:"
echo "  ROOT_DIR: ${ROOT_DIR}"
echo "  OUT_DIR: ${OUT_DIR}"
echo "  RUN_DIR: ${RUN_DIR}"
echo "  AGG_DIR: ${AGG_DIR}"
echo "  SINCE: ${SINCE:-all}"
echo "  UNTIL: ${UNTIL:-now}"
echo "  EMAIL_MAP_FILE: ${EMAIL_MAP_FILE:-none}"
echo "  PARALLEL: ${PARALLEL}"

# Cargar mapeo email->alumno si existe
export EMAIL_MAP_JQ='{}'
if [[ -n "${EMAIL_MAP_FILE}" && -f "${EMAIL_MAP_FILE}" ]]; then
  EMAIL_MAP_JSON="${AGG_DIR}/email_map.json"
  echo "[INFO] Cargando mapeo de emails..."
  
  awk -F',' 'NR>1 && NF>=2 {gsub(/\r/,""); printf("{\"email\":\"%s\",\"alumno\":\"%s\"}\n",$1,$2)}' "${EMAIL_MAP_FILE}" \
    | jq -s 'map({key:.email, value:.alumno}) | from_entries' > "${EMAIL_MAP_JSON}"
  
  EMAIL_MAP_JQ="$(cat "${EMAIL_MAP_JSON}")"
  export EMAIL_MAP_JQ
  echo "[INFO] Mapeo cargado: $(jq 'length' "${EMAIL_MAP_JSON}") entradas"
fi

# Crear archivo de configuración para otros scripts
cat > "${RUN_DIR}/.env" <<ENVEOF
ROOT_DIR="${ROOT_DIR}"
OUT_DIR="${OUT_DIR}"
RUN_DIR="${RUN_DIR}"
AGG_DIR="${AGG_DIR}"
SINCE="${SINCE}"
UNTIL="${UNTIL}"
EMAIL_MAP_FILE="${EMAIL_MAP_FILE}"
EMAIL_MAP_JQ='${EMAIL_MAP_JQ}'
PARALLEL="${PARALLEL}"
DATE_TAG="${DATE_TAG}"
ENVEOF

echo "[OK] Entorno preparado: ${RUN_DIR}"
echo "[OK] Archivo de configuración: ${RUN_DIR}/.env"
