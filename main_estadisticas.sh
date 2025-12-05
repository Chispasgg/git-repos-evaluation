#!/usr/bin/env bash
# main_estadisticas.sh
# Script principal que orquesta todo el proceso de análisis de repositorios git

set -euo pipefail

# Directorio donde están los scripts auxiliares
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Colores para output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Banner
echo -e "${BLUE}╔═══════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║    Análisis de Estadísticas Git - Modo Modular      ║${NC}"
echo -e "${BLUE}╚═══════════════════════════════════════════════════════╝${NC}"
echo

# Función para mostrar progreso
show_step() {
  echo
  echo -e "${BLUE}▶ PASO $1: $2${NC}"
  echo -e "${BLUE}────────────────────────────────────────────────────────${NC}"
}

# Función para manejar errores
handle_error() {
  echo
  echo -e "${RED}✗ ERROR en el paso: $1${NC}"
  echo -e "${RED}El proceso se detuvo debido a un error.${NC}"
  exit 1
}

# Función para éxito
show_success() {
  echo
  echo -e "${GREEN}✓ $1${NC}"
}

# ============================================================================
# PASO 1: Verificar dependencias
# ============================================================================
show_step "1/6" "Verificando dependencias"
if bash "${SCRIPT_DIR}/check_dependencies.sh"; then
  show_success "Todas las dependencias están disponibles"
else
  handle_error "Verificación de dependencias"
fi

# ============================================================================
# PASO 2: Configurar entorno
# ============================================================================
show_step "2/6" "Configurando entorno y parseando argumentos"

# Pasar todos los argumentos al script de setup
if bash "${SCRIPT_DIR}/setup_environment.sh" "$@"; then
  show_success "Entorno configurado correctamente"
else
  handle_error "Configuración del entorno"
fi

# Cargar variables de entorno generadas
RUN_DIR_ENV=""
for arg in "$@"; do
  if [[ "$arg" == --out ]]; then
    shift
    OUT_DIR_CUSTOM="$1"
  fi
done

# Buscar el último directorio de ejecución
LATEST_RUN=$(ls -td "${OUT_DIR:-out}"/*/ 2>/dev/null | head -1)
if [[ -n "${LATEST_RUN}" ]] && [[ -f "${LATEST_RUN}/.env" ]]; then
  source "${LATEST_RUN}/.env"
  echo -e "${GREEN}[INFO] Variables de entorno cargadas desde ${LATEST_RUN}/.env${NC}"
else
  echo -e "${RED}[ERROR] No se pudo cargar la configuración del entorno${NC}"
  exit 1
fi

# ============================================================================
# PASO 3: Descubrir y analizar repositorios
# ============================================================================
show_step "3/6" "Analizando repositorios Git"

# Descubrir repositorios
mapfile -t ALL_REPOS < <(find "${ROOT_DIR}" -mindepth 1 -maxdepth 1 -type d | sort)

if [[ ${#ALL_REPOS[@]} -eq 0 ]]; then
  echo -e "${YELLOW}[WARN] No se encontraron directorios en ${ROOT_DIR}${NC}"
  exit 0
fi

# Filtrar repositorios según groups_to_analyze.json
GROUPS_CONFIG="${SCRIPT_DIR}/groups_to_analyze.json"
if [[ -f "${GROUPS_CONFIG}" ]]; then
  echo "[INFO] Aplicando filtro de grupos desde ${GROUPS_CONFIG}"
  
  # Obtener lista de grupos permitidos
  ALLOWED_GROUPS=$(python3 -c "
import json
import sys

try:
    with open('${GROUPS_CONFIG}', 'r') as f:
        config = json.load(f)
    groups = config.get('groups_to_check', [])
    for group in groups:
        print(group)
except Exception as e:
    print('ERROR: ' + str(e), file=sys.stderr)
    sys.exit(1)
" 2>/dev/null)
  
  if [[ -z "${ALLOWED_GROUPS}" ]]; then
    echo -e "${YELLOW}[WARN] No se pudieron leer los grupos permitidos, procesando todos${NC}"
    REPOS=("${ALL_REPOS[@]}")
  else
    # Filtrar repositorios
    REPOS=()
    for repo in "${ALL_REPOS[@]}"; do
      repo_name=$(basename "$repo")
      if echo "${ALLOWED_GROUPS}" | grep -q "^${repo_name}$"; then
        REPOS+=("$repo")
        echo "  ✓ Grupo incluido: ${repo_name}"
      else
        echo "  ✗ Grupo excluido: ${repo_name}"
      fi
    done
  fi
else
  echo "[INFO] No se encontró ${GROUPS_CONFIG}, procesando todos los grupos"
  REPOS=("${ALL_REPOS[@]}")
fi

if [[ ${#REPOS[@]} -eq 0 ]]; then
  echo -e "${YELLOW}[WARN] Ningún grupo cumple con el filtro de groups_to_analyze.json${NC}"
  exit 0
fi

echo "[INFO] Total de grupos a procesar: ${#REPOS[@]} de ${#ALL_REPOS[@]} encontrados"

# Función para procesar un repo (se exporta para uso con parallel)
process_repo() {
  local repo="$1"
  if [[ ! -d "${repo}/.git" ]]; then
    echo -e "${YELLOW}[SKIP] $(basename "$repo"): no es un repositorio git${NC}"
    return 0
  fi
  bash "${SCRIPT_DIR}/analyze_repo.sh" "$repo"
}
export -f process_repo
export SCRIPT_DIR
export RUN_DIR
export AGG_DIR
export SINCE
export UNTIL
export EMAIL_MAP_JQ

# Procesar repos (paralelo o secuencial)
if [[ "${PARALLEL}" -eq 1 ]] && command -v parallel >/dev/null 2>&1; then
  echo "[INFO] Procesamiento en paralelo activado"
  printf '%s\n' "${REPOS[@]}" | parallel --will-cite -j"$(nproc)" process_repo
else
  echo "[INFO] Procesamiento secuencial"
  for repo in "${REPOS[@]}"; do
    if [[ -d "${repo}/.git" ]]; then
      process_repo "$repo"
    else
      echo -e "${YELLOW}[SKIP] $(basename "$repo"): no es un repositorio git${NC}"
    fi
  done
fi

show_success "Análisis de repositorios completado"

# ============================================================================
# PASO 4: Consolidar resultados
# ============================================================================
show_step "4/6" "Consolidando resultados globales"

if bash "${SCRIPT_DIR}/consolidate_results.sh"; then
  show_success "Resultados consolidados exitosamente"
else
  handle_error "Consolidación de resultados"
fi

# ============================================================================
# PASO 5: Generar puntuaciones (opcional)
# ============================================================================
show_step "5/6" "Generando puntuaciones"

if bash "${SCRIPT_DIR}/generate_scores.sh"; then
  show_success "Puntuaciones generadas"
else
  echo -e "${YELLOW}[WARN] No se pudieron generar puntuaciones (puede ser normal si score.py no existe)${NC}"
fi

# ============================================================================
# PASO 6: Resumen final
# ============================================================================
show_step "6/6" "Generando resumen final"

echo
echo -e "${GREEN}╔═══════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║              PROCESO COMPLETADO EXITOSAMENTE          ║${NC}"
echo -e "${GREEN}╚═══════════════════════════════════════════════════════╝${NC}"
echo
echo -e "${BLUE}📁 Resultados guardados en:${NC} ${RUN_DIR}"
echo
echo -e "${BLUE}📊 Archivos principales:${NC}"
echo "   • ${RUN_DIR}/SUMMARY.md - Resumen general"
echo "   • ${RUN_DIR}/_aggregate/contributors.csv - Todos los contribuidores"
echo "   • ${RUN_DIR}/_aggregate/summary_by_student.csv - Por estudiante"
echo "   • ${RUN_DIR}/_aggregate/summary_by_repo.csv - Por repositorio"

if [[ -f "${RUN_DIR}/scores.html" ]]; then
  echo "   • ${RUN_DIR}/scores.html - Reporte de puntuaciones"
fi

echo
echo -e "${BLUE}💡 Para ver el resumen:${NC}"
echo "   cat ${RUN_DIR}/SUMMARY.md"
echo
echo -e "${BLUE}💡 Para abrir el reporte HTML (si existe):${NC}"
echo "   xdg-open ${RUN_DIR}/scores.html 2>/dev/null || open ${RUN_DIR}/scores.html 2>/dev/null"
echo

# Mostrar estadísticas rápidas si están disponibles
if [[ -f "${AGG_DIR}/summary_by_student.json" ]]; then
  TOTAL_STUDENTS=$(jq 'length' "${AGG_DIR}/summary_by_student.json" 2>/dev/null || echo "?")
  echo -e "${GREEN}✓ Estudiantes analizados: ${TOTAL_STUDENTS}${NC}"
fi

if [[ -f "${AGG_DIR}/summary_by_repo.json" ]]; then
  TOTAL_REPOS=$(jq 'length' "${AGG_DIR}/summary_by_repo.json" 2>/dev/null || echo "?")
  TOTAL_COMMITS=$(jq '[.[].total_commits] | add' "${AGG_DIR}/summary_by_repo.json" 2>/dev/null || echo "?")
  echo -e "${GREEN}✓ Repositorios procesados: ${TOTAL_REPOS}${NC}"
  echo -e "${GREEN}✓ Commits totales: ${TOTAL_COMMITS}${NC}"
fi

echo
echo -e "${BLUE}════════════════════════════════════════════════════════${NC}"
