#!/usr/bin/env bash
# analyze_repo.sh
# Analiza un repositorio git individual con todas las herramientas

set -euo pipefail

# Verificar que se pasó el repo como argumento
if [[ $# -lt 1 ]]; then
  echo "[ERROR] Uso: $0 <ruta_repo>"
  exit 1
fi

REPO_PATH="$1"

# Verificar que es un repo git
if [[ ! -d "${REPO_PATH}/.git" ]]; then
  echo "[WARN] ${REPO_PATH} no es un repositorio git válido"
  exit 0
fi

# Cargar configuración del entorno
if [[ -n "${RUN_DIR:-}" && -f "${RUN_DIR}/.env" ]]; then
  source "${RUN_DIR}/.env"
fi

REPO_NAME="$(basename "${REPO_PATH}")"
REPO_OUT="${RUN_DIR}/${REPO_NAME}"
mkdir -p "${REPO_OUT}"

echo "[INFO] Analizando repositorio: ${REPO_NAME}"

# Función auxiliar: obtener rama actual
get_current_branch() {
  (cd "$1" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
}

# Función auxiliar: actualizar repositorio desde remoto
update_repo() {
  echo "[INFO] Actualizando repositorio desde remoto..."
  if (cd "$1" && git pull --all 2>&1 | grep -v "^$"); then
    echo "[INFO] Repositorio actualizado correctamente"
  else
    echo "[WARN] No se pudo actualizar el repositorio (puede no tener remoto configurado)"
  fi
}

# Función auxiliar: obtener URL remoto
get_remote_url() {
  (cd "$1" && git remote get-url origin 2>/dev/null || echo "")
}

# Función auxiliar: verificar si una rama debe excluirse
is_branch_excluded() {
  local branch="$1"
  local repo_name="$2"
  local excluded_file="${SCRIPT_DIR}/excluded_branches.json"
  
  # Si no existe el archivo de exclusiones, no excluir nada
  if [[ ! -f "${excluded_file}" ]]; then
    return 1
  fi
  
  # Usar Python para verificar si la rama está en la lista de exclusión
  python3 -c "
import json
import sys

try:
    with open('${excluded_file}', 'r') as f:
        excluded = json.load(f)
    
    repo_excluded = excluded.get('${repo_name}', [])
    if '${branch}' in repo_excluded:
        sys.exit(0)  # La rama está excluida
    else:
        sys.exit(1)  # La rama NO está excluida
except Exception:
    sys.exit(1)  # En caso de error, no excluir
" 2>/dev/null
  
  return $?
}

# Obtener el directorio del script para localizar excluded_branches.json
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 0) Actualizar repositorio con git pull
update_repo "${REPO_PATH}"

# 1) Sincronizar ramas remotas
echo "[INFO] Sincronizando ramas remotas..."
(cd "${REPO_PATH}" && git fetch --all 2>&1 | grep -v "^From" | grep -v "^$" || true)

# 1b) Crear copias locales de todas las ramas remotas que no existan
echo "[INFO] Creando copias locales de ramas remotas..."
(cd "${REPO_PATH}" && {
  # Obtener todas las ramas remotas (sin origin/)
  git branch -r | grep -v '\->' | while read -r remote_branch; do
    # Quitar el prefijo "origin/"
    branch_name="${remote_branch#origin/}"
    branch_name="${branch_name## }" # Trim espacios
    
    # Verificar si ya existe localmente
    if ! git show-ref --verify --quiet "refs/heads/${branch_name}"; then
      echo "  Creando rama local: ${branch_name}"
      git branch --track "${branch_name}" "${remote_branch}" 2>/dev/null || true
    fi
  done
} 2>&1 | grep -v "^$" || true)

# 2) Información básica del repo
CURRENT_BRANCH="$(get_current_branch "${REPO_PATH}")"
REMOTE_URL="$(get_remote_url "${REPO_PATH}")"

# Preparar argumentos de fecha
SINCE_ARG=()
UNTIL_ARG=()
[[ -n "${SINCE:-}" ]] && SINCE_ARG+=(--since "${SINCE}")
[[ -n "${UNTIL:-}" ]] && UNTIL_ARG+=(--until "${UNTIL}")

# 3) git-fame (JSON y CSV)
echo "[INFO] Ejecutando git-fame..."
FAME_JSON="${REPO_OUT}/git_fame.json"
FAME_CSV="${REPO_OUT}/git_fame.csv"

(cd "${REPO_PATH}" && git fame -w -s -e --format json "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}") > "${FAME_JSON}" 2>/dev/null || true
(cd "${REPO_PATH}" && git fame -w -s -e --format csv "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}") > "${FAME_CSV}" 2>/dev/null || true

# Limpiar CSV (eliminar últimas 2 líneas de resumen)
if [[ -f "${FAME_CSV}" && -s "${FAME_CSV}" ]]; then
  head -n -2 "${FAME_CSV}" > "${FAME_CSV}.tmp" && mv "${FAME_CSV}.tmp" "${FAME_CSV}"
fi

# 4) gitinspector por rama + consolidación
echo "[INFO] Ejecutando gitinspector por rama..."
INSPECTOR_HTML="${REPO_OUT}/gitinspector.html"
INSPECTOR_DIR="${REPO_OUT}/gitinspector_by_branch"
INSPECTOR_CONSOLIDATED_JSON="${REPO_OUT}/gitinspector_consolidated.json"
INSPECTOR_CONSOLIDATED_CSV="${REPO_OUT}/gitinspector_consolidated.csv"

mkdir -p "${INSPECTOR_DIR}"

# Guardar rama actual para restaurarla después
ORIGINAL_BRANCH=$(cd "${REPO_PATH}" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")

# Obtener todas las ramas locales (ya sincronizadas previamente)
BRANCHES=($(cd "${REPO_PATH}" && git branch --format='%(refname:short)' | grep -v '^HEAD$'))

echo "[INFO] Analizando ${#BRANCHES[@]} ramas con gitinspector..."

# Analizar cada rama por separado
for branch in "${BRANCHES[@]}"; do
  # Verificar si la rama está excluida
  if is_branch_excluded "${branch}" "${REPO_NAME}"; then
    echo "  - [EXCLUDED] Rama excluida: ${branch}"
    continue
  fi
  
  echo "  - Analizando rama: ${branch}"
  
  # Checkout a la rama (silencioso, con timeout)
  # Usar -- para separar la rama de las opciones y evitar problemas con nombres especiales
  if ! (cd "${REPO_PATH}" && timeout 5 git checkout -q "${branch}" 2>/dev/null); then
    echo "    [SKIP] Timeout o error en checkout de ${branch}"
    continue
  fi
  
  # Ejecutar gitinspector en esta rama (con timeout)
  # Usar ruta absoluta para los archivos de salida
  BRANCH_HTML="$(realpath "${INSPECTOR_DIR}")/${branch//\//_}.html"
  BRANCH_XML="$(realpath "${INSPECTOR_DIR}")/${branch//\//_}.xml"
  
  if (cd "${REPO_PATH}" && timeout 15 gitinspector "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --format=html > "${BRANCH_HTML}" 2>/dev/null); then
    echo "    [OK] HTML generado"
  else
    echo "    [SKIP] Timeout en gitinspector HTML"
  fi
  
  if (cd "${REPO_PATH}" && timeout 15 gitinspector "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --format=xml > "${BRANCH_XML}" 2>/dev/null); then
    echo "    [OK] XML generado"
  else
    echo "    [SKIP] Timeout en gitinspector XML"
  fi
done

# Forzar checkout a main al finalizar
echo "[INFO] Restaurando repositorio a rama main..."
if (cd "${REPO_PATH}" && git checkout -q "main" 2>/dev/null); then
  echo "[INFO] Repositorio en rama: main"
elif (cd "${REPO_PATH}" && git checkout -q "master" 2>/dev/null); then
  echo "[INFO] Repositorio en rama: master"
else
  # Si no existe main ni master, restaurar rama original
  (cd "${REPO_PATH}" && git checkout -q "${ORIGINAL_BRANCH}" 2>/dev/null) || true
  echo "[WARN] No se encontró rama main/master, restaurada rama: ${ORIGINAL_BRANCH}"
fi

# Consolidar todos los XML en un JSON unificado
echo "[INFO] Consolidando resultados de gitinspector..."
INSPECTOR_DIR="${INSPECTOR_DIR}" python3 <<'PYEOF' > "${INSPECTOR_CONSOLIDATED_JSON}" 2>/dev/null || true
import os
import sys
import json
import glob
from xml.etree import ElementTree as ET

inspector_dir = os.environ.get("INSPECTOR_DIR", "")
if not inspector_dir or not os.path.exists(inspector_dir):
    print("[]")
    sys.exit(0)

xml_files = glob.glob(os.path.join(inspector_dir, "*.xml"))
all_authors = {}

for xml_file in xml_files:
    branch_name = os.path.basename(xml_file).replace(".xml", "")
    try:
        tree = ET.parse(xml_file)
        root = tree.getroot()
        
        # gitinspector tiene dos secciones de autores:
        # - <changes><authors> - commits históricos con insertions/deletions
        # - <blame><authors> - líneas supervivientes (rows)
        # Usamos la sección <changes> que tiene commits/insertions/deletions
        
        changes = root.find(".//changes")
        if changes is not None:
            authors = changes.find("authors")
            if authors is not None:
                for author in authors.findall("author"):
                    name = author.findtext("name", "").strip()
                    
                    # El email no está en el XML, así que usamos el nombre como clave
                    # En gitinspector, el email no se expone directamente en el XML
                    if not name:
                        continue
                    
                    # Extraer métricas
                    insertions = int(author.findtext("insertions", "0") or "0")
                    deletions = int(author.findtext("deletions", "0") or "0")
                    commits = int(author.findtext("commits", "0") or "0")
                    
                    # Usar nombre como clave (gitinspector no expone email en XML)
                    key = name
                    if key not in all_authors:
                        all_authors[key] = {
                            "name": name,
                            "total_insertions": 0,
                            "total_deletions": 0,
                            "total_commits": 0,
                            "branches": []
                        }
                    
                    all_authors[key]["total_insertions"] += insertions
                    all_authors[key]["total_deletions"] += deletions
                    all_authors[key]["total_commits"] += commits
                    all_authors[key]["branches"].append({
                        "branch": branch_name,
                        "insertions": insertions,
                        "deletions": deletions,
                        "commits": commits
                    })
    except Exception as e:
        print(f"[WARN] Error procesando {xml_file}: {e}", file=sys.stderr)
        continue

# Convertir a lista ordenada por commits
result = sorted(all_authors.values(), key=lambda x: x["total_commits"], reverse=True)
print(json.dumps(result, ensure_ascii=False, indent=2))
PYEOF

# Generar CSV consolidado desde el JSON
if [[ -s "${INSPECTOR_CONSOLIDATED_JSON}" ]]; then
  INSPECTOR_CONSOLIDATED_JSON="${INSPECTOR_CONSOLIDATED_JSON}" python3 <<'PYEOF' > "${INSPECTOR_CONSOLIDATED_CSV}" 2>/dev/null || true
import os
import sys
import json

json_path = os.environ.get("INSPECTOR_CONSOLIDATED_JSON", "")
if not json_path or not os.path.exists(json_path):
    sys.exit(0)

with open(json_path, "r", encoding="utf-8") as f:
    data = json.load(f)

print("name,total_insertions,total_deletions,total_commits,branches_count")
for author in data:
    name = author.get("name", "")
    insertions = author.get("total_insertions", 0)
    deletions = author.get("total_deletions", 0)
    commits = author.get("total_commits", 0)
    branches = len(author.get("branches", []))
    print(f'"{name}",{insertions},{deletions},{commits},{branches}')
PYEOF
fi

# Generar HTML consolidado (rama principal para visualización rápida)
echo "[INFO] Generando HTML consolidado de rama principal..."
(cd "${REPO_PATH}" && timeout 15 gitinspector "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --format=html 2>/dev/null) > "${INSPECTOR_HTML}" || echo "[SKIP] HTML principal con timeout"

echo "[INFO] gitinspector completado (${#BRANCHES[@]} ramas analizadas)"

# 5) git-quick-stats (solo modos no-interactivos)
echo "[INFO] Ejecutando git-quick-stats..."
GQS_TXT="${REPO_OUT}/git_quick_stats.txt"

# Exportar variables de entorno para filtrar por fecha
export _GIT_SINCE="${SINCE:-}"
export _GIT_UNTIL="${UNTIL:-}"

# Timeout en segundos (por si algún comando se cuelga)
TIMEOUT=10

{
  echo "=== git-quick-stats - Estadísticas Detalladas ==="
  echo
  
  # Estadísticas generales detalladas (el más completo)
  echo "--- Estadísticas de Contribución por Autor ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --detailed-git-stats 2>&1) || echo "[SKIP] --detailed-git-stats no disponible o timeout"
  echo
  echo
  
  # Contribuidores
  echo "--- Lista de Contribuidores ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --contributors 2>&1) || echo "[SKIP] --contributors no disponible o timeout"
  echo
  echo
  
  # Commits por autor
  echo "--- Commits por Autor ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --commits-per-author 2>&1) || echo "[SKIP] --commits-per-author no disponible o timeout"
  echo
  echo
  
  # Commits por día
  echo "--- Commits por Día ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --commits-per-day 2>&1) || echo "[SKIP] --commits-per-day no disponible o timeout"
  echo
  echo
  
  # Commits por mes
  echo "--- Commits por Mes ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --commits-by-month 2>&1) || echo "[SKIP] --commits-by-month no disponible o timeout"
  echo
  echo
  
  # Commits por año
  echo "--- Commits por Año ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --commits-by-year 2>&1) || echo "[SKIP] --commits-by-year no disponible o timeout"
  echo
  echo
  
  # Commits por día de la semana
  echo "--- Commits por Día de la Semana ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --commits-by-weekday 2>&1) || echo "[SKIP] --commits-by-weekday no disponible o timeout"
  echo
  echo
  
  # Commits por hora
  echo "--- Commits por Hora ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --commits-by-hour 2>&1) || echo "[SKIP] --commits-by-hour no disponible o timeout"
  echo
  echo
  
  # Ramas por fecha
  echo "--- Ramas por Fecha ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --branches-by-date 2>&1) || echo "[SKIP] --branches-by-date no disponible o timeout"
  echo
  echo
  
  # Árbol de ramas (representación ASCII)
  echo "--- Árbol de Ramas ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --branch-tree 2>&1) || echo "[SKIP] --branch-tree no disponible o timeout"
  echo
  echo
  
  # Sugerir revisores (personas más activas en el código)
  echo "--- Sugerencia de Revisores ---"
  (cd "${REPO_PATH}" && timeout ${TIMEOUT} git-quick-stats --suggest-reviewers 2>&1) || echo "[SKIP] --suggest-reviewers no disponible o timeout"
  echo
  
} > "${GQS_TXT}" 2>&1

# Limpiar variables de entorno
unset _GIT_SINCE _GIT_UNTIL

echo "[INFO] git-quick-stats completado"

# 6) Métricas nativas avanzadas

# 6a) Resumen por autor
echo "[INFO] Generando resumen por autor..."
AUTHORS_CSV="${REPO_OUT}/authors_summary.csv"
(cd "${REPO_PATH}" && \
  git log --all "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --pretty='%an|%ae|%ad' --date=iso-strict \
  | awk -F'|' '
    index($2, "@") > 0 { 
      cnt[$1"|" $2]++
      if (!first[$1"|" $2]) first[$1"|" $2]=$3
      last[$1"|" $2]=$3 
    }
    END {
      print "author_name,author_email,commits,first_commit,last_commit"
      for (k in cnt) {
        split(k,a,"|")
        print a[1] "," a[2] "," cnt[k] "," first[k] "," last[k]
      }
    }' | sort -t, -k3,3nr
) > "${AUTHORS_CSV}" 2>/dev/null || true

# 6b) Commits por día
echo "[INFO] Generando commits por día..."
COMMITS_BY_DAY_CSV="${REPO_OUT}/commits_by_day.csv"
(cd "${REPO_PATH}" && \
  git log --all "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --date=short --pretty='%ad' \
  | sort | uniq -c \
  | awk 'BEGIN{print "date,commits"} {print $2 "," $1}'
) > "${COMMITS_BY_DAY_CSV}" 2>/dev/null || true

# 6c) Commits por hora
echo "[INFO] Generando commits por hora..."
COMMITS_BY_HOUR_CSV="${REPO_OUT}/commits_by_hour.csv"
(cd "${REPO_PATH}" && \
  git log --all "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --date=iso-strict --pretty='%ad' \
  | awk -F'T' '{print substr($2,1,2)}' \
  | sort | uniq -c \
  | awk 'BEGIN{print "hour,commits"} {print $2 "," $1}'
) > "${COMMITS_BY_HOUR_CSV}" 2>/dev/null || true

# 6d) Ficheros "calientes" (más modificados)
echo "[INFO] Generando ficheros más modificados..."
HOT_FILES_CSV="${REPO_OUT}/hot_files.csv"
(cd "${REPO_PATH}" && \
  git log --all "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --name-only --pretty='format:' \
  | grep -v '^\s*$' \
  | sort | uniq -c | sort -nr | head -50 \
  | awk 'BEGIN{print "count,file"} {c=$1; $1=""; sub(/^ /,""); print c "," $0}'
) > "${HOT_FILES_CSV}" 2>/dev/null || true

# 6e) Commits de merge
echo "[INFO] Generando información de merges..."
MERGES_JSON="${REPO_OUT}/merge_commits.json"
(cd "${REPO_PATH}" && \
  git log --all "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --merges --pretty='format:%H%x1f%an%x1f%ae%x1f%ad%x1f%s%x1e' --date=iso-strict \
  | python3 -c 'import sys,json
data=sys.stdin.buffer.read().decode("utf-8","replace")
recs=[r for r in data.split("\x1e") if r.strip()]
out=[]
for r in recs:
    p=r.split("\x1f")
    p+=[""]*(5-len(p))
    if "@" in p[2]:
        out.append({"hash":p[0],"author":p[1],"email":p[2],"date":p[3],"subject":p[4]})
print(json.dumps(out, ensure_ascii=False, indent=2))'
) > "${MERGES_JSON}" 2>/dev/null || true

# 6f) Actividad por rama
echo "[INFO] Generando actividad por rama..."
BRANCHES_ACTIVITY_CSV="${REPO_OUT}/branches_activity.csv"
(cd "${REPO_PATH}" && {
  echo "branch,commits,type"
  git for-each-ref --format='%(refname:short)' refs/heads | while IFS= read -r b; do
    c=$(git rev-list --count "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" -- "$b" 2>/dev/null || echo "0")
    echo "$b,$c,local"
  done
  git for-each-ref --format='%(refname:short)' refs/remotes | while IFS= read -r b; do
    c=$(git rev-list --count "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" -- "$b" 2>/dev/null || echo "0")
    echo "$b,$c,remote"
  done
} | sort -t, -k2,2nr
) > "${BRANCHES_ACTIVITY_CSV}" 2>/dev/null || true

# 6g) Ramas por autor
echo "[INFO] Generando ramas por autor..."
AUTHOR_BRANCHES_JSON="${REPO_OUT}/author_branches.json"
(cd "${REPO_PATH}" && \
  git for-each-ref --format='%(refname:short)' refs/heads refs/remotes | \
  SINCE_ARG="${SINCE_ARG[*]}" UNTIL_ARG="${UNTIL_ARG[*]}" python3 -c 'import sys,json,subprocess,os
since_arg = os.environ.get("SINCE_ARG", "").split()
until_arg = os.environ.get("UNTIL_ARG", "").split()
branches = [line.strip() for line in sys.stdin if line.strip()]
author_branches = {}
for branch in branches:
    try:
        cmd = ["git", "log", branch, "--pretty=%ae|%an"] + since_arg + until_arg
        result = subprocess.run(cmd, capture_output=True, text=True, check=True)
        for line in result.stdout.strip().split("\n"):
            if not line or "|" not in line:
                continue
            email, name = line.split("|", 1)
            email = email.strip()
            name = name.strip()
            if "@" not in email:
                continue
            key = email
            if key not in author_branches:
                author_branches[key] = {"email": email, "name": name, "branches": set()}
            author_branches[key]["branches"].add(branch)
    except Exception:
        pass

result = {}
for key, data in author_branches.items():
    result[key] = {
        "email": data["email"],
        "name": data["name"],
        "branches": sorted(list(data["branches"]))
    }
print(json.dumps(result, ensure_ascii=False, indent=2))'
) > "${AUTHOR_BRANCHES_JSON}" 2>/dev/null || true

# 7) Información de ramas (JSON)
echo "[INFO] Generando información de ramas..."
BRANCHES_JSON="${REPO_OUT}/branches.json"
(cd "${REPO_PATH}" && {
  git for-each-ref --format='%(refname:short)|%(objectname:short)|%(committerdate:iso8601)|local' refs/heads
  git for-each-ref --format='%(refname:short)|%(objectname:short)|%(committerdate:iso8601)|remote' refs/remotes
} | python3 -c 'import sys,json
out=[]
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    parts = line.split("|")
    if len(parts) >= 4:
        out.append({"branch":parts[0],"commit":parts[1],"when":parts[2],"type":parts[3]})
print(json.dumps(out, ensure_ascii=False, indent=2))'
) > "${BRANCHES_JSON}" 2>/dev/null || true

# 8) Timeline de commits (JSON)
echo "[INFO] Generando timeline de commits..."
TIMELINE_JSON="${REPO_OUT}/commit_timeline.json"
(cd "${REPO_PATH}" && \
  git log --date=iso-strict "${SINCE_ARG[@]}" "${UNTIL_ARG[@]}" --pretty='format:%H%x1f%an%x1f%ae%x1f%ad%x1f%s%x1e' \
  | python3 -c 'import sys,json
data=sys.stdin.buffer.read().decode("utf-8","replace")
recs=[r for r in data.split("\x1e") if r.strip()]
out=[]
for r in recs:
    p=r.split("\x1f")
    p+=[""]*(5-len(p))
    if "@" in p[2]:
        out.append({"hash":p[0],"author_name":p[1],"author_email":p[2],"date":p[3],"subject":p[4]})
print(json.dumps(out, ensure_ascii=False))'
) > "${TIMELINE_JSON}" 2>/dev/null || true

# 9) Resumen del repo (JSON)
echo "[INFO] Generando resumen del repositorio..."
jq -n \
  --arg name "${REPO_NAME}" \
  --arg current_branch "${CURRENT_BRANCH}" \
  --arg remote_url "${REMOTE_URL}" \
  --arg since "${SINCE:-}" \
  --arg until "${UNTIL:-}" \
  --arg inspector_html "$(basename "${INSPECTOR_HTML}")" \
  --arg fame_json "$(basename "${FAME_JSON}")" \
  --arg fame_csv "$(basename "${FAME_CSV}")" \
  --arg gqs_txt "$(basename "${GQS_TXT}")" \
  --arg branches_json "$(basename "${BRANCHES_JSON}")" \
  --arg timeline_json "$(basename "${TIMELINE_JSON}")" \
  '{
    repo: $name,
    current_branch: $current_branch,
    remote_url: $remote_url,
    window: {since:$since, until:$until},
    artifacts: {
      gitinspector_html: $inspector_html,
      git_fame_json: $fame_json,
      git_fame_csv: $fame_csv,
      git_quick_stats_txt: $gqs_txt,
      branches_json: $branches_json,
      commit_timeline_json: $timeline_json
    }
  }' > "${REPO_OUT}/repo_summary.json"

# 10) Generar datos agregados para consolidación posterior
if [[ -s "${FAME_CSV}" && -n "${AGG_DIR:-}" ]]; then
  mkdir -p "${AGG_DIR}"
  REPO="${REPO_NAME}" FAME_CSV="${FAME_CSV}" EMAIL_MAP="${EMAIL_MAP_JQ:-{}}" \
  python3 -c 'import os,csv,json,sys
repo=os.environ["REPO"]
csv_path=os.environ["FAME_CSV"]
try:
    email_map=json.loads(os.environ.get("EMAIL_MAP","{}"))
except Exception:
    email_map={}

def to_int(x,default=0):
    try:
        return int(x)
    except Exception:
        try:
            return int(float(x))
        except Exception:
            return default

with open(csv_path, newline="", encoding="utf-8", errors="replace") as f:
    reader=csv.DictReader(f)
    for row in reader:
        # git_fame.csv usa "Author" para email, otros usan "email"/"Email" o "name"/"Name"
        author_field = row.get("Author") or row.get("author") or ""
        email = row.get("email") or row.get("Email") or ""
        name = row.get("name") or row.get("Name") or ""
        
        # Si Author contiene @, es un email
        if "@" in author_field:
            email = author_field if not email else email
            # Si no hay nombre, usar el email como nombre
            if not name:
                name = author_field
        
        # Si no hay email válido, saltar
        if not email or not isinstance(email, str) or "@" not in email:
            continue
            
        files = to_int(row.get("fils") or row.get("files") or row.get("Files") or 0)
        lines = to_int(row.get("loc") or row.get("lines") or row.get("Lines") or 0)
        commits = to_int(row.get("coms") or row.get("commits") or row.get("Commits") or 0)
        alumno = email_map.get(email) if email else None
        out = {
            "repo": repo,
            "name": name,
            "email": email,
            "alumno": alumno,
            "files": files,
            "lines": lines,
            "commits": commits
        }
        print(json.dumps(out, ensure_ascii=False))
' >> "${AGG_DIR}/_contributors.ndjson" 2>/dev/null || true
fi

# 11) SUMMARY.md (Resumen navegable)
echo "[INFO] Generando SUMMARY.md..."
SUMMARY_MD="${REPO_OUT}/SUMMARY.md"
cat > "${SUMMARY_MD}" <<MDEOF
# Resumen del repositorio: ${REPO_NAME}

Ventana: ${SINCE:-all} .. ${UNTIL:-now}

## Artefactos generados

- gitinspector (principal): [$(basename "${INSPECTOR_HTML}")]($(basename "${INSPECTOR_HTML}"))
- gitinspector consolidado (JSON): [$(basename "${INSPECTOR_CONSOLIDATED_JSON}")]($(basename "${INSPECTOR_CONSOLIDATED_JSON}"))
- gitinspector consolidado (CSV): [$(basename "${INSPECTOR_CONSOLIDATED_CSV}")]($(basename "${INSPECTOR_CONSOLIDATED_CSV}"))
- gitinspector por rama: [gitinspector_by_branch/](gitinspector_by_branch/)
- git-fame (CSV): [$(basename "${FAME_CSV}")]($(basename "${FAME_CSV}"))
- Autores: [$(basename "${AUTHORS_CSV}")]($(basename "${AUTHORS_CSV}"))
- Commits por día: [$(basename "${COMMITS_BY_DAY_CSV}")]($(basename "${COMMITS_BY_DAY_CSV}"))
- Commits por hora: [$(basename "${COMMITS_BY_HOUR_CSV}")]($(basename "${COMMITS_BY_HOUR_CSV}"))
- Ficheros calientes: [$(basename "${HOT_FILES_CSV}")]($(basename "${HOT_FILES_CSV}"))
- Merges: [$(basename "${MERGES_JSON}")]($(basename "${MERGES_JSON}"))
- Actividad por rama: [$(basename "${BRANCHES_ACTIVITY_CSV}")]($(basename "${BRANCHES_ACTIVITY_CSV}"))
- Timeline commits: [$(basename "${TIMELINE_JSON}")]($(basename "${TIMELINE_JSON}"))
- Ramas (detallado): [$(basename "${BRANCHES_JSON}")]($(basename "${BRANCHES_JSON}"))

## Pistas para evaluación

- **Regularidad**: mira *commits_by_day.csv*
- **Colaboración**: *merge_commits.json* y *branches_activity.csv*
- **Aportación individual**: *git_fame.csv* + *authors_summary.csv*
- **Áreas de trabajo**: *hot_files.csv* (módulos más tocados)
MDEOF

echo "[OK] Repositorio ${REPO_NAME} analizado -> ${REPO_OUT}"
