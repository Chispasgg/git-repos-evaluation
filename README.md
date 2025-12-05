# 📊 Git Repository Evaluation System

Sistema modular de análisis de repositorios Git para evaluación académica de estudiantes. Genera estadísticas completas, métricas de calidad y reportes visuales con puntuaciones por alumno.

## 🎯 Características principales

- ✅ **Análisis automatizado** de múltiples repositorios Git
- 📈 **Estadísticas completas** por alumno y por repositorio
- 🏆 **Sistema de puntuación** basado en 4 métricas clave
- 📊 **Reportes HTML** interactivos con rankings
- 🔄 **Procesamiento paralelo** para mayor velocidad
- 📧 **Mapeo de emails** a nombres de estudiantes
- ⚙️ **Configuración flexible** mediante archivos JSON
- 🎨 **Exclusión de ramas** no relevantes para el análisis

## 📋 Índice

- [Requisitos](#requisitos)
- [Instalación](#instalación)
- [Inicio rápido](#inicio-rápido)
- [Uso avanzado](#uso-avanzado)
- [Configuración](#configuración)
- [Sistema de puntuación](#sistema-de-puntuación)
- [Resultados](#resultados)
- [Arquitectura](#arquitectura)

## 🔧 Requisitos

### Dependencias obligatorias

- **bash** >= 4.0
- **git** >= 2.0
- **jq** >= 1.5
- **python3** >= 3.6
- **gitinspector**
- **git-quick-stats**
- **git-fame**

### Dependencias opcionales

- **GNU parallel** (para procesamiento paralelo más rápido)

### Verificación

```bash
./check_dependencies.sh
```

## 📦 Instalación

### Ubuntu/Debian

```bash
sudo apt update
sudo apt install git jq python3 git-quick-stats
pip install gitinspector git-fame

# Opcional: paralelización
sudo apt install parallel
```

### macOS

```bash
brew install git jq python3 git-quick-stats
pip3 install gitinspector git-fame

# Opcional: paralelización
brew install parallel
```

### Verificar instalación

```bash
./check_dependencies.sh
```

## 🚀 Inicio rápido

### 1. Análisis básico

Analiza todos los commits de todos los repositorios:

```bash
./main_estadisticas.sh ./2025-2026
```

### 2. Análisis con rango de fechas

```bash
./main_estadisticas.sh ./2025-2026 \
  --since 2025-09-01 \
  --until 2025-11-22
```

### 3. Con mapeo de estudiantes

Crea un archivo `alumnos.csv`:

```csv
email,alumno
juan@example.com,Juan Pérez
maria@example.com,María García
```

Ejecuta:

```bash
./main_estadisticas.sh ./2025-2026 \
  --since 2025-09-01 \
  --until 2025-11-22 \
  --email-map alumnos.csv
```

### 4. Análisis completo con paralelización

```bash
./main_estadisticas.sh ./2025-2026 \
  --since 2025-09-01 \
  --until 2025-11-22 \
  --email-map alumnos.csv \
  --out resultados \
  --parallel
```

## 💡 Uso avanzado

### Opciones disponibles

| Opción | Descripción |
|--------|-------------|
| `--since YYYY-MM-DD` | Fecha de inicio para filtrar commits |
| `--until YYYY-MM-DD` | Fecha de fin para filtrar commits |
| `--email-map FILE` | Archivo CSV con mapeo email → alumno |
| `--out DIRECTORY` | Directorio de salida (default: `out`) |
| `--parallel` | Activar procesamiento paralelo |
| `-h, --help` | Mostrar ayuda |

### Análisis de repositorio individual

```bash
# 1. Configurar entorno
./setup_environment.sh ./2025-2026 --out test
source test/*/.env

# 2. Analizar repo específico
./analyze_repo.sh ./2025-2026/grupo_1

# 3. Consolidar resultados
./consolidate_results.sh
```

### Ver guía rápida

```bash
./INICIO_RAPIDO.sh
```

## ⚙️ Configuración

El sistema utiliza varios archivos de configuración JSON para personalizar el análisis:

### 1. `weights_config.json`

Define pesos, umbrales y objetivos del sistema de puntuación:

```bash
# Crear desde plantilla
cp weights_config.template.json weights_config.json
```

```json
{
  "weights": {
    "regularidad": 0.25,
    "integracion": 0.25,
    "aportacion": 0.25,
    "profundidad": 0.25
  },
  "targets": {
    "target_days": 7,
    "target_merges": 1
  },
  "thresholds": {
    "regularidad": {
      "excellent": 85,
      "good": 70,
      "warning": 40
    }
  }
}
```

### 2. `email_aliases.json`

Unifica múltiples emails del mismo alumno:

```bash
cp email_aliases.template.json email_aliases.json
```

```json
{
  "aliases": {
    "alumno@universidad.com": {
      "primary_email": "alumno@universidad.com",
      "alias_emails": [
        "alumno@gmail.com",
        "alumno@personal.com"
      ],
      "name": "Nombre del Alumno"
    }
  }
}
```

### 3. `excluded_branches.json`

Excluye ramas específicas del análisis:

```bash
cp excluded_branches.template.json excluded_branches.json
```

```json
{
  "grupo_1": ["develop", "feature/temp"],
  "grupo_2": ["experimental"],
  "grupo_3": []
}
```

### 4. `groups_to_analyze.json`

Filtra qué repositorios analizar:

```bash
cp groups_to_analyze.template.json groups_to_analyze.json
```

```json
{
  "groups_to_check": [
    "grupo_1",
    "grupo_2",
    "grupo_3"
  ]
}
```

## 🏆 Sistema de puntuación

El sistema calcula 4 métricas principales que se combinan para obtener una puntuación final:

### Métricas

#### 1. **Regularidad** (peso: 25%)
Mide la consistencia y distribución temporal de los commits.

- **Cobertura**: días activos / días objetivo
- **Uniformidad**: distribución equilibrada de commits

#### 2. **Aportación** (peso: 25%)
Mide la cantidad de código aportado.

- 70% share de líneas
- 30% share de commits

#### 3. **Integración** (peso: 25%)
Mide la participación en merges y trabajo colaborativo.

- Merges del autor / merges totales del repo

#### 4. **Profundidad** (peso: 25%)
Mide la complejidad del trabajo.

- Líneas promedio por archivo modificado

### Fórmula

```
Score_Total = (Regularidad × 0.25) + (Aportación × 0.25) + 
              (Integración × 0.25) + (Profundidad × 0.25)
```

### Banderas de calidad

- 🟢 **Excelente**: ≥ 85 puntos
- 🟡 **Bueno**: ≥ 70 puntos
- 🟠 **Advertencia**: ≥ 40 puntos
- 🔴 **Bajo**: < 40 puntos

## 📊 Resultados

Los resultados se guardan en `out/<timestamp>/`:

```
out/20251205_1430/
├── SUMMARY.md                          # Resumen ejecutivo
├── _aggregate/                         # Datos consolidados
│   ├── contributors.csv                # Todos los contribuidores
│   ├── contributors.json               # Formato JSON
│   ├── summary_by_student.csv          # Resumen por alumno
│   ├── summary_by_student.json         # Formato JSON
│   ├── summary_by_repo.csv             # Resumen por repositorio
│   ├── summary_by_repo.json            # Formato JSON
│   ├── scores_by_repo.csv              # Puntuaciones por repo
│   ├── scores.csv                      # Puntuaciones globales
│   └── report.html                     # Reporte visual interactivo
├── grupo_1/                            # Datos por repositorio
│   ├── commit_timeline.json            # Timeline de commits
│   ├── merge_commits.json              # Merges realizados
│   ├── git_fame.csv                    # Análisis de contribuciones
│   ├── gitinspector/                   # Reportes gitinspector
│   └── stats/                          # Estadísticas adicionales
└── .env                                # Variables de entorno
```

### Archivos principales

| Archivo | Descripción |
|---------|-------------|
| `SUMMARY.md` | Resumen general con estadísticas clave |
| `report.html` | Reporte HTML interactivo con rankings y gráficos |
| `scores.csv` | Puntuaciones finales por alumno |
| `contributors.csv` | Lista completa de contribuidores |
| `summary_by_student.csv` | Estadísticas agregadas por estudiante |

### Ver resultados

```bash
# Ver resumen
cat out/*/SUMMARY.md

# Ver último resultado
ls -lt out/ | head -2

# Abrir reporte HTML
xdg-open out/*/\_aggregate/report.html  # Linux
open out/*/\_aggregate/report.html      # macOS
```

## 🏗️ Arquitectura

El sistema está compuesto por scripts modulares que trabajan en pipeline:

```
main_estadisticas.sh (Orquestador principal)
    │
    ├─► check_dependencies.sh      # Verificar herramientas
    ├─► setup_environment.sh        # Configurar entorno
    ├─► analyze_repo.sh (×N)        # Analizar cada repositorio
    ├─► consolidate_results.sh      # Consolidar datos
    └─► generate_scores.sh          # Calcular puntuaciones
            └─► score.py            # Motor de puntuación
```

### Descripción de scripts

| Script | Función |
|--------|---------|
| `main_estadisticas.sh` | Orquestador principal del flujo completo |
| `check_dependencies.sh` | Verifica dependencias instaladas |
| `setup_environment.sh` | Configura variables y directorios |
| `analyze_repo.sh` | Analiza un repositorio individual |
| `consolidate_results.sh` | Consolida resultados en JSON/CSV |
| `generate_scores.sh` | Genera puntuaciones con score.py |
| `score.py` | Motor de cálculo de puntuaciones |
| `INICIO_RAPIDO.sh` | Guía rápida de uso |

## 📈 Casos de uso

### Análisis por trimestre

```bash
# Primer trimestre
./main_estadisticas.sh ./2025-2026 \
  --since 2025-09-01 \
  --until 2025-12-31 \
  --out primer_trimestre

# Segundo trimestre
./main_estadisticas.sh ./2025-2026 \
  --since 2026-01-01 \
  --until 2026-03-31 \
  --out segundo_trimestre
```

### Análisis de proyecto específico

```bash
./main_estadisticas.sh ./proyectos/proyecto_final \
  --since 2025-11-01 \
  --until 2025-12-15 \
  --email-map estudiantes.csv \
  --parallel
```

### Comparar periodos

```bash
# Periodo 1
./main_estadisticas.sh ./repos \
  --since 2025-09-01 \
  --until 2025-10-31 \
  --out periodo1

# Periodo 2
./main_estadisticas.sh ./repos \
  --since 2025-11-01 \
  --until 2025-12-31 \
  --out periodo2

# Comparar resultados
diff periodo1/*/scores.csv periodo2/*/scores.csv
```

## 🐛 Problemas comunes

### ❌ "Falta binario: git-fame"

```bash
pip install git-fame
# o
pipx install git-fame
```

### ❌ "No es un repositorio git"

Verifica que las carpetas contengan `.git/`:

```bash
ls -la ./2025-2026/grupo_1/.git
```

### ❌ "No se encontró la configuración"

Ejecuta `setup_environment.sh` primero:

```bash
./setup_environment.sh ./2025-2026 --out test
source test/*/.env
```

### ❌ "Permission denied"

Da permisos de ejecución:

```bash
chmod +x *.sh
```

### ❌ Python no encuentra módulos

Instala las dependencias de Python:

```bash
pip install gitinspector git-fame
```

## 📝 Ejemplos de salida

### SUMMARY.md

```markdown
# Resumen de Análisis Git

## Información general
- Fecha de análisis: 2025-12-05 14:30
- Repositorios analizados: 25
- Total de commits: 1,234
- Total de contribuidores: 50

## Top 5 contribuidores
1. Juan Pérez - 234 commits
2. María García - 189 commits
3. Carlos López - 156 commits
...
```

### scores.csv

```csv
alumno,email,score_total,regularidad,aportacion,integracion,profundidad
Juan Pérez,juan@example.com,87.5,90.2,85.0,88.0,87.0
María García,maria@example.com,82.3,78.5,88.0,80.0,82.0
```

## 🤝 Contribución

Este es un proyecto interno de EUNEIZ para evaluación académica.

## 📄 Licencia

Uso interno - EUNEIZ

## 👥 Autores

- Sistema desarrollado para evaluación de proyectos Git en entorno educativo
- EUNEIZ - Universidad del País Vasco

## 📞 Soporte

Para problemas o preguntas, consulta:
- Ejecuta `./INICIO_RAPIDO.sh` para guía rápida
- Revisa `./check_dependencies.sh` para validar instalación
- Consulta los archivos `.template.json` para ejemplos de configuración

---

**Versión**: 1.0  
**Última actualización**: Diciembre 2025

