#!/usr/bin/env bash
# INICIO RÁPIDO - Sistema Modular de Análisis Git

cat <<'EOF'
╔══════════════════════════════════════════════════════════════╗
║         INICIO RÁPIDO - Sistema Modular Git Stats           ║
╚══════════════════════════════════════════════════════════════╝

📖 DOCUMENTACIÓN COMPLETA
────────────────────────────────────────────────────────────────
  • README_SCRIPTS.md      → Documentación completa
  • DIAGRAMA_FLUJO.txt     → Diagrama visual del flujo
  • RESUMEN_CAMBIOS.md     → Descripción de cambios


🚀 USO BÁSICO
────────────────────────────────────────────────────────────────

1️⃣  Análisis simple (todos los commits):

    ./main_estadisticas.sh ./2025-2026


2️⃣  Análisis con rango de fechas:

    ./main_estadisticas.sh ./2025-2026 \
      --since 2025-09-01 \
      --until 2025-11-22


3️⃣  Análisis con mapeo de estudiantes:

    # Crear alumnos.csv:
    # email,alumno
    # juan@example.com,Juan Pérez
    # maria@example.com,María García

    ./main_estadisticas.sh ./2025-2026 \
      --email-map alumnos.csv


4️⃣  Análisis completo con paralelización (más rápido):

    ./main_estadisticas.sh ./2025-2026 \
      --since 2025-09-01 \
      --until 2025-11-22 \
      --email-map alumnos.csv \
      --out resultados \
      --parallel


🔍 VERIFICAR DEPENDENCIAS
────────────────────────────────────────────────────────────────
Antes de ejecutar, verifica que tienes todo instalado:

    ./check_dependencies.sh


📊 VER RESULTADOS
────────────────────────────────────────────────────────────────
Los resultados se guardan en: out/<timestamp>/

Archivos principales:
  • SUMMARY.md                              → Resumen general
  • _aggregate/contributors.csv             → Todos los contribuidores
  • _aggregate/summary_by_student.csv       → Por estudiante
  • _aggregate/summary_by_repo.csv          → Por repositorio
  • scores.html (si existe)                 → Puntuaciones


Ver resumen:
    cat out/*/SUMMARY.md

Ver último resultado:
    ls -lt out/ | head -2


🛠️  USO AVANZADO (Scripts individuales)
────────────────────────────────────────────────────────────────

Analizar solo un repositorio:

    # 1. Configurar entorno
    ./setup_environment.sh ./2025-2026 --out test
    source test/*/. env

    # 2. Analizar repo específico
    ./analyze_repo.sh ./2025-2026/grupo_1

    # 3. Consolidar (opcional)
    ./consolidate_results.sh


📦 INSTALAR DEPENDENCIAS
────────────────────────────────────────────────────────────────

Ubuntu/Debian:
    sudo apt update
    sudo apt install git jq python3 git-quick-stats
    pip install gitinspector git-fame

macOS:
    brew install git jq python3 git-quick-stats
    pip3 install gitinspector git-fame

Opcional (paralelización):
    sudo apt install parallel     # Ubuntu
    brew install parallel         # macOS


❓ OPCIONES DISPONIBLES
────────────────────────────────────────────────────────────────
  --since YYYY-MM-DD      Fecha de inicio
  --until YYYY-MM-DD      Fecha de fin
  --email-map FILE        CSV con email,alumno
  --out DIRECTORY         Directorio de salida (default: out)
  --parallel              Activar procesamiento paralelo
  -h, --help              Mostrar ayuda


📝 EJEMPLOS REALES
────────────────────────────────────────────────────────────────

# Análisis del primer trimestre
./main_estadisticas.sh ./2025-2026 \
  --since 2025-09-01 \
  --until 2025-12-31 \
  --out primer_trimestre

# Análisis solo de octubre
./main_estadisticas.sh ./2025-2026 \
  --since 2025-10-01 \
  --until 2025-10-31

# Análisis rápido (solo verificar)
./check_dependencies.sh && \
./main_estadisticas.sh ./2025-2026 --parallel


🆘 PROBLEMAS COMUNES
────────────────────────────────────────────────────────────────

❌ "Falta binario: git-fame"
   → pip install git-fame

❌ "No es un repositorio git"
   → Verifica que las carpetas tienen .git/

❌ "No se encontró la configuración"
   → Ejecuta setup_environment.sh primero

❌ El script es muy lento
   → Usa --parallel (requiere GNU parallel)


📞 MÁS AYUDA
────────────────────────────────────────────────────────────────
  • Ver diagrama completo: ./DIAGRAMA_FLUJO.txt
  • Ver documentación: less README_SCRIPTS.md
  • Ver cambios: less RESUMEN_CAMBIOS.md
  • Ayuda del script: ./main_estadisticas.sh --help

EOF
