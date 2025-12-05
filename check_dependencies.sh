#!/usr/bin/env bash
# check_dependencies.sh
# Valida que todas las dependencias necesarias estén instaladas

set -euo pipefail

# Colores para output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

ALL_OK=0

check_command() {
  local cmd="$1"
  local install_msg="${2:-Instala con tu gestor de paquetes}"
  
  if command -v "$cmd" >/dev/null 2>&1; then
    echo -e "${GREEN}✓${NC} $cmd encontrado"
    return 0
  else
    echo -e "${RED}✗${NC} $cmd no encontrado - $install_msg"
    ALL_OK=1
    return 1
  fi
}

echo "=== Verificando dependencias ==="
echo

# Dependencias críticas
check_command "bash" "Requiere bash >= 4"
check_command "git" "apt install git / brew install git"
check_command "jq" "apt install jq / brew install jq"
check_command "python3" "apt install python3 / brew install python3"

# Herramientas de análisis
check_command "gitinspector" "pipx install gitinspector / pip install gitinspector"
check_command "git-quick-stats" "apt install git-quick-stats / brew install git-quick-stats"
check_command "git-fame" "pipx install git-fame / pip install git-fame"

# Opcional
echo
echo "=== Dependencias opcionales ==="
if command -v parallel >/dev/null 2>&1; then
  echo -e "${GREEN}✓${NC} GNU parallel encontrado (permite procesamiento paralelo)"
else
  echo -e "${YELLOW}○${NC} GNU parallel no encontrado (procesamiento será secuencial)"
fi

echo
if [[ $ALL_OK -eq 0 ]]; then
  echo -e "${GREEN}✓ Todas las dependencias críticas están instaladas${NC}"
  exit 0
else
  echo -e "${RED}✗ Faltan dependencias críticas. Instálalas antes de continuar.${NC}"
  exit 1
fi
