#!/usr/bin/env bash
# consolidate_results.sh
# Consolida resultados de todos los repositorios analizados

set -euo pipefail

# Cargar configuración del entorno
if [[ -z "${RUN_DIR:-}" ]] || [[ ! -f "${RUN_DIR}/.env" ]]; then
  echo "[ERROR] No se encontró la configuración del entorno"
  echo "[ERROR] Asegúrate de ejecutar setup_environment.sh primero"
  exit 1
fi

source "${RUN_DIR}/.env"

echo "[INFO] Consolidando resultados en ${AGG_DIR}"

# 1) Consolidar contributors (NDJSON -> JSON y CSV)
if [[ -f "${AGG_DIR}/_contributors.ndjson" ]]; then
  echo "[INFO] Consolidando datos de contribuidores..."
  
  # Convertir NDJSON a JSON
  jq -s '.' "${AGG_DIR}/_contributors.ndjson" > "${AGG_DIR}/contributors.json"
  
  # Convertir a CSV
  jq -r '
    (["repo","alumno","name","email","files","lines","commits"]),
    (.[] | [
      .repo,
      (.alumno // ""),
      .name,
      (.email // ""),
      (.files|tostring),
      (.lines|tostring),
      (.commits|tostring)
    ])
    | @csv
  ' "${AGG_DIR}/contributors.json" > "${AGG_DIR}/contributors.csv"
  
  echo "[OK] Generado ${AGG_DIR}/contributors.json"
  echo "[OK] Generado ${AGG_DIR}/contributors.csv"
else
  echo "[WARN] No se encontraron datos de contribuidores para consolidar"
fi

# 2) Generar resumen por alumno (agregando datos de todos los repos)
if [[ -f "${AGG_DIR}/contributors.json" ]]; then
  echo "[INFO] Generando resumen por alumno..."
  
  jq -r '
    group_by(.alumno // .email) |
    map({
      alumno: (.[0].alumno // "sin_mapear"),
      email: .[0].email,
      name: .[0].name,
      total_repos: (map(.repo) | unique | length),
      total_commits: (map(.commits) | add),
      total_lines: (map(.lines) | add),
      total_files: (map(.files) | add),
      repos: (map(.repo) | unique)
    }) |
    sort_by(-.total_commits)
  ' "${AGG_DIR}/contributors.json" > "${AGG_DIR}/summary_by_student.json"
  
  # CSV del resumen por alumno
  jq -r '
    (["alumno","email","name","total_repos","total_commits","total_lines","total_files","repos"]),
    (.[] | [
      .alumno,
      .email,
      .name,
      (.total_repos|tostring),
      (.total_commits|tostring),
      (.total_lines|tostring),
      (.total_files|tostring),
      (.repos | join(";"))
    ])
    | @csv
  ' "${AGG_DIR}/summary_by_student.json" > "${AGG_DIR}/summary_by_student.csv"
  
  echo "[OK] Generado ${AGG_DIR}/summary_by_student.json"
  echo "[OK] Generado ${AGG_DIR}/summary_by_student.csv"
fi

# 3) Generar resumen por repositorio (agregando todos los autores)
if [[ -f "${AGG_DIR}/contributors.json" ]]; then
  echo "[INFO] Generando resumen por repositorio..."
  
  jq -r '
    group_by(.repo) |
    map({
      repo: .[0].repo,
      total_authors: (map(.email) | unique | length),
      total_commits: (map(.commits) | add),
      total_lines: (map(.lines) | add),
      total_files: (map(.files) | unique | length),
      authors: (map({email: .email, name: .name, commits: .commits}) | unique)
    }) |
    sort_by(-.total_commits)
  ' "${AGG_DIR}/contributors.json" > "${AGG_DIR}/summary_by_repo.json"
  
  # CSV del resumen por repo
  jq -r '
    (["repo","total_authors","total_commits","total_lines","total_files"]),
    (.[] | [
      .repo,
      (.total_authors|tostring),
      (.total_commits|tostring),
      (.total_lines|tostring),
      (.total_files|tostring)
    ])
    | @csv
  ' "${AGG_DIR}/summary_by_repo.json" > "${AGG_DIR}/summary_by_repo.csv"
  
  echo "[OK] Generado ${AGG_DIR}/summary_by_repo.json"
  echo "[OK] Generado ${AGG_DIR}/summary_by_repo.csv"
fi

# 4) Consolidar commits por día de todos los repos
echo "[INFO] Consolidando commits por día..."
{
  echo "date,repo,commits"
  find "${RUN_DIR}" -name "commits_by_day.csv" -type f | while read -r file; do
    repo=$(basename "$(dirname "$file")")
    tail -n +2 "$file" | awk -F',' -v repo="$repo" '{print $1 "," repo "," $2}'
  done
} > "${AGG_DIR}/all_commits_by_day.csv"
echo "[OK] Generado ${AGG_DIR}/all_commits_by_day.csv"

# 5) Consolidar commits por hora de todos los repos
echo "[INFO] Consolidando commits por hora..."
{
  echo "hour,repo,commits"
  find "${RUN_DIR}" -name "commits_by_hour.csv" -type f | while read -r file; do
    repo=$(basename "$(dirname "$file")")
    tail -n +2 "$file" | awk -F',' -v repo="$repo" '{print $1 "," repo "," $2}'
  done
} > "${AGG_DIR}/all_commits_by_hour.csv"
echo "[OK] Generado ${AGG_DIR}/all_commits_by_hour.csv"

# 6) Top ficheros calientes globales
echo "[INFO] Consolidando ficheros más modificados..."
{
  echo "count,file,repo"
  find "${RUN_DIR}" -name "hot_files.csv" -type f | while read -r file; do
    repo=$(basename "$(dirname "$file")")
    tail -n +2 "$file" | awk -F',' -v repo="$repo" '{print $1 "," $2 "," repo}'
  done | sort -t',' -k1,1nr | head -100
} > "${AGG_DIR}/all_hot_files.csv"
echo "[OK] Generado ${AGG_DIR}/all_hot_files.csv"

# 7) Consolidar todos los merges
echo "[INFO] Consolidando merges..."
{
  find "${RUN_DIR}" -name "merge_commits.json" -type f -exec cat {} \; | \
  jq -s 'add | unique_by(.hash) | sort_by(.date) | reverse'
} > "${AGG_DIR}/all_merge_commits.json" 2>/dev/null || echo "[]" > "${AGG_DIR}/all_merge_commits.json"
echo "[OK] Generado ${AGG_DIR}/all_merge_commits.json"

# 8) Índice de metadatos de ejecución
echo "[INFO] Generando índice..."
jq -n \
  --arg root "${ROOT_DIR}" \
  --arg run_dir "${RUN_DIR}" \
  --arg date "${DATE_TAG}" \
  --arg since "${SINCE:-all}" \
  --arg until "${UNTIL:-now}" \
  '{
    root: $root,
    run_dir: $run_dir,
    executed_at: $date,
    time_window: {since: $since, until: $until}
  }' > "${RUN_DIR}/index.json"
echo "[OK] Generado ${RUN_DIR}/index.json"

# 9) Generar SUMMARY.md global
echo "[INFO] Generando SUMMARY.md global..."
GLOBAL_SUMMARY="${RUN_DIR}/SUMMARY.md"
{
  echo "# Resumen Global de Análisis Git"
  echo
  echo "Fecha de ejecución: ${DATE_TAG}"
  echo "Ventana de tiempo: ${SINCE:-all} .. ${UNTIL:-now}"
  echo "Directorio raíz: ${ROOT_DIR}"
  echo
  echo "## Archivos consolidados"
  echo
  echo "### Por estudiante"
  echo "- [summary_by_student.json](_aggregate/summary_by_student.json)"
  echo "- [summary_by_student.csv](_aggregate/summary_by_student.csv)"
  echo
  echo "### Por repositorio"
  echo "- [summary_by_repo.json](_aggregate/summary_by_repo.json)"
  echo "- [summary_by_repo.csv](_aggregate/summary_by_repo.csv)"
  echo
  echo "### Métricas globales"
  echo "- [contributors.json](_aggregate/contributors.json) - Todos los contribuidores"
  echo "- [contributors.csv](_aggregate/contributors.csv)"
  echo "- [all_commits_by_day.csv](_aggregate/all_commits_by_day.csv)"
  echo "- [all_commits_by_hour.csv](_aggregate/all_commits_by_hour.csv)"
  echo "- [all_hot_files.csv](_aggregate/all_hot_files.csv) - Top 100 archivos modificados"
  echo "- [all_merge_commits.json](_aggregate/all_merge_commits.json)"
  echo
  echo "## Repositorios analizados"
  echo
  
  # Listar todos los repos analizados
  find "${RUN_DIR}" -maxdepth 1 -mindepth 1 -type d ! -name "_aggregate" | sort | while read -r repo_dir; do
    repo_name=$(basename "$repo_dir")
    if [[ -f "${repo_dir}/SUMMARY.md" ]]; then
      echo "- [${repo_name}](${repo_name}/SUMMARY.md)"
    fi
  done
  
  echo
  echo "## Estadísticas rápidas"
  echo
  
  if [[ -f "${AGG_DIR}/summary_by_student.json" ]]; then
    total_students=$(jq 'length' "${AGG_DIR}/summary_by_student.json")
    echo "- **Total estudiantes**: ${total_students}"
  fi
  
  if [[ -f "${AGG_DIR}/summary_by_repo.json" ]]; then
    total_repos=$(jq 'length' "${AGG_DIR}/summary_by_repo.json")
    total_commits=$(jq '[.[].total_commits] | add' "${AGG_DIR}/summary_by_repo.json")
    total_lines=$(jq '[.[].total_lines] | add' "${AGG_DIR}/summary_by_repo.json")
    echo "- **Total repositorios**: ${total_repos}"
    echo "- **Total commits**: ${total_commits}"
    echo "- **Total líneas**: ${total_lines}"
  fi
  
} > "${GLOBAL_SUMMARY}"
echo "[OK] Generado ${GLOBAL_SUMMARY}"

echo
echo "[DONE] Consolidación completada: ${AGG_DIR}"
