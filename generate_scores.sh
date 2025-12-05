#!/usr/bin/env bash
# generate_scores.sh
# Genera puntuaciones usando score.py si existe

set -euo pipefail

# Cargar configuración del entorno
if [[ -z "${RUN_DIR:-}" ]] || [[ ! -f "${RUN_DIR}/.env" ]]; then
  echo "[ERROR] No se encontró la configuración del entorno"
  echo "[ERROR] Asegúrate de ejecutar setup_environment.sh primero"
  exit 1
fi

source "${RUN_DIR}/.env"

echo "[INFO] Generando puntuaciones..."

# Buscar score.py en varios lugares posibles
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCORE_PY=""
if [[ -f "${SCRIPT_DIR}/score.py" ]]; then
  SCORE_PY="${SCRIPT_DIR}/score.py"
elif [[ -f "score.py" ]]; then
  SCORE_PY="score.py"
elif [[ -f "${ROOT_DIR}/../score.py" ]]; then
  SCORE_PY="${ROOT_DIR}/../score.py"
fi

# Buscar archivo de configuración JSON
CONFIG_JSON=""
if [[ -f "${SCRIPT_DIR}/weights_config.json" ]]; then
  CONFIG_JSON="${SCRIPT_DIR}/weights_config.json"
elif [[ -f "weights_config.json" ]]; then
  CONFIG_JSON="weights_config.json"
fi

# Buscar archivo de unificación de emails
ALIASES_JSON=""
if [[ -f "${SCRIPT_DIR}/email_aliases.json" ]]; then
  ALIASES_JSON="${SCRIPT_DIR}/email_aliases.json"
elif [[ -f "email_aliases.json" ]]; then
  ALIASES_JSON="email_aliases.json"
fi

if [[ -z "${SCORE_PY}" ]] || [[ ! -f "${SCORE_PY}" ]]; then
  echo "[WARN] No se encontró score.py - omitiendo generación de puntuaciones"
  exit 0
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "[WARN] python3 no encontrado - omitiendo generación de puntuaciones"
  exit 0
fi

echo "[INFO] Usando script de puntuaciones: ${SCORE_PY}"

# Determinar si usar configuración JSON o parámetros manuales
if [[ -n "${CONFIG_JSON}" ]] && [[ -f "${CONFIG_JSON}" ]]; then
  echo "[INFO] Usando archivo de configuración: ${CONFIG_JSON}"
  echo "[INFO] Cargando pesos y umbrales desde JSON..."
  
  # Construir comando base
  CMD_ARGS=("${RUN_DIR}" --config "${CONFIG_JSON}" --html)
  
  # Añadir archivo de aliases si existe
  if [[ -n "${ALIASES_JSON}" ]] && [[ -f "${ALIASES_JSON}" ]]; then
    echo "[INFO] Usando archivo de unificación de emails: ${ALIASES_JSON}"
    CMD_ARGS+=(--aliases "${ALIASES_JSON}")
  fi
  
  # Ejecutar score.py con configuración JSON
  if python3 "${SCORE_PY}" "${CMD_ARGS[@]}"; then
    echo "[OK] Puntuaciones generadas exitosamente usando configuración JSON"
  else
    echo "[WARN] score.py falló con configuración JSON, intentando con parámetros por defecto"
    # Fallback a parámetros manuales
    WEIGHTS="${SCORE_WEIGHTS:-0.3,0.3,0.2,0.2}"
    TARGET_DAYS="${SCORE_TARGET_DAYS:-14}"
    TARGET_MERGES="${SCORE_TARGET_MERGES:-3}"
    
    CMD_ARGS=("${RUN_DIR}" --weights "${WEIGHTS}" --target-days "${TARGET_DAYS}" --target-merges "${TARGET_MERGES}" --html)
    if [[ -n "${ALIASES_JSON}" ]] && [[ -f "${ALIASES_JSON}" ]]; then
      CMD_ARGS+=(--aliases "${ALIASES_JSON}")
    fi
    
    python3 "${SCORE_PY}" "${CMD_ARGS[@]}" || exit 0
  fi
else
  echo "[INFO] No se encontró weights_config.json, usando parámetros manuales"
  # Parámetros por defecto para score.py
  WEIGHTS="${SCORE_WEIGHTS:-0.3,0.3,0.2,0.2}"
  TARGET_DAYS="${SCORE_TARGET_DAYS:-14}"
  TARGET_MERGES="${SCORE_TARGET_MERGES:-3}"

  echo "[INFO] Parámetros:"
  echo "  - Pesos: ${WEIGHTS}"
  echo "  - Días objetivo: ${TARGET_DAYS}"
  echo "  - Merges objetivo: ${TARGET_MERGES}"

  # Construir comando
  CMD_ARGS=("${RUN_DIR}" --weights "${WEIGHTS}" --target-days "${TARGET_DAYS}" --target-merges "${TARGET_MERGES}" --html)
  
  # Añadir archivo de aliases si existe
  if [[ -n "${ALIASES_JSON}" ]] && [[ -f "${ALIASES_JSON}" ]]; then
    echo "[INFO] Usando archivo de unificación de emails: ${ALIASES_JSON}"
    CMD_ARGS+=(--aliases "${ALIASES_JSON}")
  fi

  # Ejecutar score.py
  if python3 "${SCORE_PY}" "${CMD_ARGS[@]}"; then
    echo "[OK] Puntuaciones generadas exitosamente"
  else
    echo "[WARN] score.py falló o no generó resultados"
    exit 0
  fi
fi

# Buscar el archivo HTML generado
if [[ -f "${AGG_DIR}/report.html" ]]; then
  echo "[INFO] Reporte HTML disponible: ${AGG_DIR}/report.html"
fi

if [[ -f "${AGG_DIR}/scores.csv" ]]; then
  echo "[INFO] Puntuaciones CSV disponibles: ${AGG_DIR}/scores.csv"
fi

if [[ -f "${AGG_DIR}/scores_by_repo.csv" ]]; then
  echo "[INFO] Puntuaciones por repo disponibles: ${AGG_DIR}/scores_by_repo.csv"
fi

echo "[DONE] Generación de puntuaciones completada"
