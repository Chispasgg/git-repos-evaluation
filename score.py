#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
score.py
Calcula puntuaciones por alumno a partir de los artefactos generados por estadisticas.sh
y genera un informe HTML con ranking y banderas de calidad.

Entrada esperada (RUN_DIR = out/YYYYMMDD_HHMM):
  RUN_DIR/
    _aggregate/
      contributors.json              # (opcional) para email->alumno
    <repo_1>/
      commit_timeline.json
      merge_commits.json
      git_fame.csv
    <repo_2>/ ...

Salida:
  RUN_DIR/_aggregate/scores_by_repo.csv
  RUN_DIR/_aggregate/scores.csv
  RUN_DIR/_aggregate/report.html

Uso:
  python3 score.py out/20251029_0928 \
    --config weights_config.json \
    --html

  O con parámetros manuales:
  python3 score.py out/20251029_0928 \
    --weights 0.3,0.3,0.2,0.2 \
    --target-days 14 \
    --target-merges 3 \
    --html

    
Lógica de la rúbrica (resumen)
    Regularidad (30%) = 50% cobertura + 50% uniformidad
        Cobertura = min(1, days_active / min(span_days, target_days))
        Uniformidad = 1 - CV(commits_por_día) (acotado a [0..1])
    Aportación (30%) = 70% share líneas + 30% share commits dentro del repo.
    Integración (20%) = merges del autor / max merges del repo (si no hay merges, 0).
    Profundidad (20%) = min-max normalizado de líneas/fichero por autor en el repo.
    Los scores por repo se promedian para el score global del alumno.
"""
from __future__ import annotations
import argparse
import csv
import dataclasses
import datetime as dt
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# ------------------------- utilidades -------------------------

def parse_date(s: str) -> Optional[dt.date]:
    if not s:
        return None
    try:
        return dt.datetime.fromisoformat(s.replace("Z","+00:00")).date()
    except Exception:
        try:
            return dt.date.fromisoformat(s[:10])
        except Exception:
            return None

def safe_int(x, default=0) -> int:
    try:
        return int(x)
    except Exception:
        try:
            return int(float(x))
        except Exception:
            return default

def read_json(p: Path, default=None):
    if not p.exists():
        return default
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        return default

def read_csv_dicts(p: Path) -> List[dict]:
    if not p.exists():
        return []
    try:
        with p.open("r", encoding="utf-8", newline="") as f:
            return list(csv.DictReader(f))
    except Exception:
        return []

# ------------------------- modelo -------------------------

@dataclasses.dataclass
class AuthorRepoStats:
    email: Optional[str]
    name: str
    alumno: Optional[str]
    repo: str
    commits_total: int = 0
    lines_total: int = 0
    files_total: int = 0
    days_active: int = 0
    span_days: int = 0
    cv_daily: float = 1.0
    merges_authored: int = 0
    lines_per_file: float = 0.0
    insertions_total: int = 0
    deletions_total: int = 0
    branches_count: int = 0

@dataclasses.dataclass
class Weights:
    regularidad: float = 0.30
    aportacion: float = 0.30
    integracion: float = 0.20
    profundidad: float = 0.20

@dataclasses.dataclass
class Config:
    weights: Weights
    target_days: int = 14
    target_merges: int = 3
    thresholds: dict = None
    descriptions: dict = None
    
    def __post_init__(self):
        if self.thresholds is None:
            self.thresholds = {
                "regularidad": {"excellent": 85, "good": 70, "warning": 40},
                "aportacion": {"excellent": 85, "good": 60, "warning": 20},
                "integracion": {"excellent": 80, "good": 50, "warning": 20},
                "profundidad": {"excellent": 80, "good": 50, "warning": 25},
                "score_total": {"excellent": 85, "good": 70, "warning": 50}
            }
        if self.descriptions is None:
            self.descriptions = {
                "regularidad": "Mide la consistencia y distribución temporal de los commits",
                "aportacion": "Mide la cantidad de código aportado (líneas y commits)",
                "integracion": "Mide la participación en merges y trabajo colaborativo",
                "profundidad": "Mide la complejidad del trabajo (líneas por archivo)",
                "score_total": "Puntuación final ponderada de todas las métricas"
            }
    
    @staticmethod
    def from_json(path: Path) -> 'Config':
        """Carga configuración desde archivo JSON"""
        data = read_json(path)
        if not data:
            raise ValueError(f"No se pudo cargar la configuración desde {path}")
        
        weights_data = data.get("weights", {})
        weights = Weights(
            regularidad=weights_data.get("regularidad", 0.30),
            aportacion=weights_data.get("aportacion", 0.30),
            integracion=weights_data.get("integracion", 0.20),
            profundidad=weights_data.get("profundidad", 0.20)
        )
        
        targets = data.get("targets", {})
        return Config(
            weights=weights,
            target_days=targets.get("target_days", 14),
            target_merges=targets.get("target_merges", 3),
            thresholds=data.get("thresholds"),
            descriptions=data.get("descriptions")
        )

# ------------------------- unificación de emails -------------------------

class EmailUnifier:
    """Unifica múltiples emails del mismo alumno"""
    
    def __init__(self, aliases_file: Optional[Path] = None):
        self.email_to_primary: Dict[str, str] = {}  # alias -> primary
        self.primary_to_aliases: Dict[str, List[str]] = {}  # primary -> [aliases]
        self.primary_names: Dict[str, str] = {}  # primary -> name
        
        if aliases_file and aliases_file.exists():
            self._load_aliases(aliases_file)
    
    def _load_aliases(self, path: Path):
        """Carga el archivo de aliases JSON"""
        data = read_json(path)
        if not data or "aliases" not in data:
            return
        
        aliases_config = data["aliases"]
        for primary_email, config in aliases_config.items():
            primary = config.get("primary_email", primary_email).strip()
            alias_list = config.get("alias_emails", [])
            name = config.get("name", "")
            
            # Registrar primary
            self.email_to_primary[primary] = primary
            self.primary_to_aliases[primary] = [primary] + alias_list
            if name:
                self.primary_names[primary] = name
            
            # Registrar cada alias apuntando al primary
            for alias in alias_list:
                alias = alias.strip()
                if alias:
                    self.email_to_primary[alias] = primary
    
    def get_primary_email(self, email: str) -> str:
        """Retorna el email primario para un email dado (o el mismo si no tiene alias)"""
        if not email:
            return email
        email = email.strip()
        return self.email_to_primary.get(email, email)
    
    def get_all_emails(self, primary_email: str) -> List[str]:
        """Retorna todos los emails (primary + aliases) de un primary email"""
        primary = self.get_primary_email(primary_email)
        return self.primary_to_aliases.get(primary, [primary])
    
    def get_name(self, email: str) -> Optional[str]:
        """Retorna el nombre asociado al email (si existe en aliases)"""
        primary = self.get_primary_email(email)
        return self.primary_names.get(primary)

# ------------------------- carga artefactos -------------------------

def load_git_fame(repo_dir: Path) -> Dict[str, dict]:
    fame_csv = repo_dir / "git_fame.csv"
    rows = read_csv_dicts(fame_csv)
    out: Dict[str, dict] = {}
    for r in rows:
        # git_fame.csv usa "Author" para email/nombre
        author_field = r.get("Author") or r.get("author") or ""
        name = r.get("name") or r.get("Name") or author_field or ""
        email = r.get("email") or r.get("Email") or None
        
        # Si Author contiene @, es un email
        if "@" in author_field and not email:
            email = author_field
        
        # git_fame.csv usa nombres de columna abreviados: fils, coms, loc
        files = safe_int(r.get("fils") or r.get("files") or r.get("Files") or 0)
        lines = safe_int(r.get("loc") or r.get("lines") or r.get("Lines") or 0)
        commits = safe_int(r.get("coms") or r.get("commits") or r.get("Commits") or 0)
        
        key = (email or name or "").strip()
        if not key:
            continue
        out[key] = {"name": name, "email": email, "lines": lines, "files": files, "commits": commits}
    return out

def load_commit_timeline(repo_dir: Path) -> List[dict]:
    timeline = read_json(repo_dir / "commit_timeline.json", default=[])
    if not isinstance(timeline, list):
        return []
    for c in timeline:
        c.setdefault("author_email", None)
        c.setdefault("author_name", None)
        c.setdefault("date", None)
    return timeline

def load_merges(repo_dir: Path) -> List[dict]:
    merges = read_json(repo_dir / "merge_commits.json", default=[])
    if not isinstance(merges, list):
        return []
    for m in merges:
        m.setdefault("email", m.get("author_email"))
        m.setdefault("author", m.get("author_name"))
        m.setdefault("date", m.get("date"))
    return merges

def load_branches(repo_dir: Path) -> int:
    """Carga el archivo branches.json y retorna el número de branches"""
    branches = read_json(repo_dir / "branches.json", default=[])
    if not isinstance(branches, list):
        return 0
    return len(branches)

def load_author_branches(repo_dir: Path) -> Dict[str, List[str]]:
    """Carga el archivo author_branches.json y retorna un dict email -> [branches]"""
    author_branches = read_json(repo_dir / "author_branches.json", default={})
    if not isinstance(author_branches, dict):
        return {}
    result = {}
    for email, data in author_branches.items():
        if isinstance(data, dict) and "branches" in data:
            result[email] = data["branches"]
    return result

def load_gitinspector_consolidated(repo_dir: Path) -> Dict[str, dict]:
    """Carga gitinspector_consolidated.json y retorna dict name -> {insertions, deletions, commits, branches}"""
    data = read_json(repo_dir / "gitinspector_consolidated.json", default=[])
    if not isinstance(data, list):
        return {}
    result = {}
    for author in data:
        name = author.get("name", "").strip()
        if not name:
            continue
        result[name] = {
            "insertions": author.get("total_insertions", 0),
            "deletions": author.get("total_deletions", 0),
            "commits": author.get("total_commits", 0),
            "branches": author.get("branches", [])
        }
    return result

# ------------------------- métricas -------------------------

def calc_regularidad_for_author(timeline: List[dict], key: str, by_email: bool, target_days: int = 14):
    dates: Dict[dt.date, int] = Counter()
    for c in timeline:
        author_key = (c.get("author_email") or "").strip() if by_email else (c.get("author_name") or "").strip()
        if author_key != key:
            continue
        d = parse_date(c.get("date"))
        if d:
            dates[d] += 1

    if not dates:
        return (0, 1, 1.0)

    days_active = len(dates)
    min_d = min(dates.keys()); max_d = max(dates.keys())
    span_days = (max_d - min_d).days + 1
    series = [dates.get(min_d + dt.timedelta(days=i), 0) for i in range(span_days)]
    mean = sum(series) / float(span_days)
    if mean <= 0:
        cv = 1.0
    else:
        var = sum((x - mean) ** 2 for x in series) / float(span_days)
        std = math.sqrt(var)
        cv = min(1.0, (std / mean) if mean > 0 else 1.0)
    return (days_active, max(span_days, 1), cv)

def normalize_share(value: float, total: float) -> float:
    if total <= 0:
        return 0.0
    return max(0.0, min(1.0, value / total))

def minmax(value: float, vmin: float, vmax: float) -> float:
    if vmax <= vmin:
        return 0.0
    return max(0.0, min(1.0, (value - vmin) / (vmax - vmin)))

# ------------------------- scoring repo -------------------------

def score_repo(repo_dir: Path,
               contributors_map: Dict[str, str],
               weights: Weights,
               target_days: int,
               target_merges: int,
               email_unifier: Optional[EmailUnifier] = None) -> Dict[str, AuthorRepoStats]:
    """
    Calcula scores por autor en un repositorio.
    Si email_unifier es proporcionado, unifica múltiples emails del mismo autor.
    """
    fame = load_git_fame(repo_dir)
    timeline = load_commit_timeline(repo_dir)
    merges = load_merges(repo_dir)
    gitinspector_data = load_gitinspector_consolidated(repo_dir)

    # Si hay unificador, normalizar todos los emails a primarios
    if email_unifier:
        # Normalizar fame
        fame_unified = {}
        for key, data in fame.items():
            email = data.get("email")
            if email:
                primary = email_unifier.get_primary_email(email)
                if primary not in fame_unified:
                    fame_unified[primary] = {"name": data["name"], "email": primary, "lines": 0, "files": 0, "commits": 0}
                fame_unified[primary]["lines"] += data.get("lines", 0)
                fame_unified[primary]["files"] += data.get("files", 0)
                fame_unified[primary]["commits"] += data.get("commits", 0)
            else:
                fame_unified[key] = data
        fame = fame_unified
        
        # Normalizar timeline
        for c in timeline:
            email = c.get("author_email")
            if email:
                c["author_email"] = email_unifier.get_primary_email(email)
        
        # Normalizar merges
        for m in merges:
            email = m.get("email") or m.get("author_email")
            if email:
                primary = email_unifier.get_primary_email(email)
                m["email"] = primary
                if "author_email" in m:
                    m["author_email"] = primary

    author_keys = set(fame.keys())
    for c in timeline:
        k = (c.get("author_email") or c.get("author_name") or "").strip()
        if k:
            author_keys.add(k)

    total_lines_repo = sum(v.get("lines", 0) for v in fame.values()) or 0
    total_commits_repo = sum(v.get("commits", 0) for v in fame.values()) or 0

    merges_by_author: Counter = Counter()
    for m in merges:
        k = (m.get("email") or m.get("author") or "").strip()
        if k:
            merges_by_author[k] += 1
    max_merges_repo = max(merges_by_author.values()) if merges_by_author else 0

    result: Dict[str, AuthorRepoStats] = {}

    for k in author_keys:
        v = fame.get(k, {})
        name = v.get("name") or ""
        email = v.get("email")
        if not name and email:
            for vv in fame.values():
                if (vv.get("email") or "").strip() == email:
                    name = vv.get("name"); break
        if not email and "@" in k: email = k
        alumno = contributors_map.get((email or "").strip()) or None

        s = AuthorRepoStats(email=email, name=name or (email or k), alumno=alumno, repo=repo_dir.name)
        s.lines_total = v.get("lines", 0)
        s.files_total = v.get("files", 0)
        s.commits_total = v.get("commits", 0)
        s.lines_per_file = s.lines_total / float(max(s.files_total, 1))

        by_email = (email is not None)
        key_for_tl = (email if by_email else (name or k)).strip()
        s.days_active, s.span_days, s.cv_daily = calc_regularidad_for_author(timeline, key_for_tl, by_email, target_days)
        s.merges_authored = merges_by_author.get((email or name or k).strip(), 0)
        
        # Añadir datos de gitinspector_consolidated
        # Intentar match por nombre completo primero, luego por cualquier parte del nombre
        gi_data = None
        if name in gitinspector_data:
            gi_data = gitinspector_data[name]
        else:
            # Buscar coincidencias parciales (por si gitinspector usa nombre completo diferente)
            for gi_name, gi_info in gitinspector_data.items():
                # Comparar nombres normalizados (minúsculas, sin espacios extras)
                if name and gi_name:
                    name_norm = " ".join(name.lower().split())
                    gi_name_norm = " ".join(gi_name.lower().split())
                    # Match si uno contiene al otro o viceversa
                    if name_norm in gi_name_norm or gi_name_norm in name_norm:
                        gi_data = gi_info
                        break
        
        if gi_data:
            s.insertions_total = gi_data.get("insertions", 0)
            s.deletions_total = gi_data.get("deletions", 0)
            s.branches_count = len(gi_data.get("branches", []))

        result[k] = s

    lpf_vals = [x.lines_per_file for x in result.values()]
    lpf_min = min(lpf_vals) if lpf_vals else 0.0
    lpf_max = max(lpf_vals) if lpf_vals else 0.0

    for s in result.values():
        cobertura = min(1.0, s.days_active / float(min(s.span_days or 1, target_days))) if s.span_days else 0.0
        uniformidad = max(0.0, min(1.0, 1.0 - s.cv_daily))
        reg = 0.5*cobertura + 0.5*uniformidad
        aport = 0.7*normalize_share(s.lines_total, total_lines_repo) + 0.3*normalize_share(s.commits_total, total_commits_repo)
        integ = (s.merges_authored / float(max_merges_repo)) if max_merges_repo > 0 else 0.0
        prof = minmax(s.lines_per_file, lpf_min, lpf_max) if (lpf_max > lpf_min) else 0.0

        s._score_regularidad = reg*100.0
        s._score_aportacion  = aport*100.0
        s._score_integracion = integ*100.0
        s._score_profundidad = prof*100.0
        s._score_total       = (weights.regularidad*reg + weights.aportacion*aport + weights.integracion*integ + weights.profundidad*prof)*100.0

    return result

# ------------------------- HTML: estilos + JS -------------------------

CSS = """
<style>
:root{
  --ok:#22c55e; --warn:#f59e0b; --bad:#ef4444; --muted:#9ca3af; --bg:#0b1020; --card:#111827; --text:#e5e7eb; --accent:#3b82f6;
  --border:#1f2937; --hover:#0f172a; --excellent:#10b981; --good:#3b82f6; --warning:#f59e0b; --danger:#ef4444;
}
*{box-sizing:border-box}
body{font-family:system-ui,-apple-system,Segoe UI,Roboto,Ubuntu,Cantarell,Noto Sans,sans-serif;background:var(--bg);color:var(--text);margin:0;padding:0}
.container{max-width:1400px;margin:0 auto;padding:20px}
h1,h2,h3{margin:8px 0 12px 0;line-height:1.2}
h1{font-size:2rem;border-bottom:2px solid var(--accent);padding-bottom:10px}
h2{font-size:1.5rem;color:var(--accent)}
h3{font-size:1.2rem;color:var(--text)}
.card{background:var(--card);border-radius:12px;padding:20px;margin:20px 0;box-shadow:0 4px 20px rgba(0,0,0,.5);border:1px solid var(--border)}
.kpi{display:grid;grid-template-columns:repeat(auto-fit, minmax(150px, 1fr));gap:16px;margin-bottom:20px}
.kpi .item{background:#0f172a;border:2px solid var(--border);border-radius:10px;padding:16px;text-align:center;transition:all 0.3s}
.kpi .item:hover{border-color:var(--accent);transform:translateY(-2px)}
.kpi .item .value{font-size:2rem;font-weight:bold;color:var(--accent);margin:8px 0}
.small{font-size:13px;color:#9ca3af;font-weight:500;text-transform:uppercase;letter-spacing:0.5px}
.weights-info{background:#0f172a;border-left:4px solid var(--accent);padding:16px;margin:20px 0;border-radius:8px}
.weights-grid{display:grid;grid-template-columns:repeat(auto-fit, minmax(200px, 1fr));gap:12px;margin-top:12px}
.weight-item{display:flex;justify-content:space-between;padding:8px;background:var(--card);border-radius:6px}
.weight-item .label{color:var(--text)}
.weight-item .value{font-weight:bold;color:var(--accent)}
.score-bar{width:100%;height:24px;background:#0f172a;border-radius:12px;overflow:hidden;position:relative;border:1px solid var(--border)}
.score-bar-fill{height:100%;background:linear-gradient(90deg, var(--danger), var(--warning), var(--excellent));transition:width 0.5s ease;display:flex;align-items:center;justify-content:flex-end;padding-right:8px;font-weight:bold;font-size:12px}
.score-bar-fill.excellent{background:var(--excellent)}
.score-bar-fill.good{background:var(--good)}
.score-bar-fill.warning{background:var(--warning)}
.score-bar-fill.danger{background:var(--danger)}
.detail-section{margin:20px 0;padding:20px;background:#0f172a;border-radius:10px;border:1px solid var(--border)}
.metric-card{display:grid;grid-template-columns:repeat(auto-fit, minmax(250px, 1fr));gap:16px;margin:16px 0}
.metric-item{background:var(--card);border-radius:8px;padding:16px;border-left:4px solid var(--muted)}
.metric-item.excellent{border-left-color:var(--excellent)}
.metric-item.good{border-left-color:var(--good)}
.metric-item.warning{border-left-color:var(--warning)}
.metric-item.danger{border-left-color:var(--danger)}
.metric-item h4{margin:0 0 8px 0;color:var(--text);font-size:14px}
.metric-item .metric-value{font-size:1.8rem;font-weight:bold;margin:8px 0}
.metric-item .metric-desc{font-size:12px;color:var(--muted);margin-top:8px}
.table-wrap{overflow-x:auto;border:1px solid var(--border);border-radius:12px;margin:20px 0}
table{width:100%;border-collapse:separate;border-spacing:0}
thead th{position:sticky;top:0;background:#0e162b;border-bottom:2px solid var(--accent);padding:12px;font-weight:600;text-align:left;z-index:2;font-size:13px}
tbody td{padding:12px;border-bottom:1px solid var(--border);vertical-align:middle;font-size:14px}
tfoot td{padding:12px;border-top:2px solid var(--accent);background:#0b1224;font-weight:600}
tr:hover{background:var(--hover)}
tbody tr.highlight{background:rgba(59,130,246,.1)}
.badge{display:inline-block;padding:4px 10px;border-radius:999px;font-size:11px;margin:2px;border:1px solid transparent;font-weight:600;text-transform:uppercase;letter-spacing:0.3px}
.badge.ok{background:rgba(34,197,94,.2);color:var(--ok);border-color:rgba(34,197,94,.4)}
.badge.excellent{background:rgba(16,185,129,.2);color:var(--excellent);border-color:rgba(16,185,129,.4)}
.badge.good{background:rgba(59,130,246,.2);color:var(--good);border-color:rgba(59,130,246,.4)}
.badge.warn{background:rgba(245,158,11,.2);color:var(--warn);border-color:rgba(245,158,11,.4)}
.badge.warning{background:rgba(245,158,11,.2);color:var(--warning);border-color:rgba(245,158,11,.4)}
.badge.bad{background:rgba(239,68,68,.2);color:var(--bad);border-color:rgba(239,68,68,.4)}
.badge.danger{background:rgba(239,68,68,.2);color:var(--danger);border-color:rgba(239,68,68,.4)}
.badge.muted{background:rgba(156,163,175,.15);color:var(--muted);border-color:rgba(156,163,175,.35)}
.filters input{width:100%;padding:8px 10px;margin:6px 0;border:1px solid var(--border);border-radius:8px;background:#0b1224;color:var(--text);outline:none;font-size:13px}
.filters input:focus{border-color:var(--accent)}
.filters input::placeholder{color:#6b7280}
th.sortable{cursor:pointer;user-select:none;transition:color 0.2s}
th.sortable:hover{color:var(--accent)}
th.sortable::after{content:" ⇅";opacity:0.4;font-size:10px}
.student-detail{margin:30px 0;padding:24px;background:linear-gradient(135deg, #111827 0%, #0f172a 100%);border-radius:12px;border:1px solid var(--border);box-shadow:0 4px 15px rgba(0,0,0,.4)}
.student-header{display:flex;justify-content:space-between;align-items:center;margin-bottom:20px;padding-bottom:16px;border-bottom:2px solid var(--border)}
.student-info h3{margin:0;color:var(--accent);font-size:1.4rem}
.student-info .email{color:var(--muted);font-size:14px;margin-top:4px}
.student-score{text-align:right}
.student-score .score-value{font-size:3rem;font-weight:bold;color:var(--excellent);line-height:1}
.student-score .score-label{font-size:12px;color:var(--muted);text-transform:uppercase}
.legend{display:flex;gap:16px;flex-wrap:wrap;padding:16px;background:#0f172a;border-radius:8px;margin:20px 0;border:1px solid var(--border)}
.legend-item{display:flex;align-items:center;gap:8px}
.legend-color{width:16px;height:16px;border-radius:4px;border:1px solid rgba(255,255,255,.2)}
.legend-color.excellent{background:var(--excellent)}
.legend-color.good{background:var(--good)}
.legend-color.warning{background:var(--warning)}
.legend-color.danger{background:var(--danger)}
.nav-tabs{display:flex;gap:8px;margin:20px 0;border-bottom:2px solid var(--border)}
.nav-tab{padding:12px 24px;background:transparent;border:none;color:var(--muted);cursor:pointer;border-bottom:3px solid transparent;transition:all 0.3s;font-weight:500}
.nav-tab.active{color:var(--accent);border-bottom-color:var(--accent)}
.nav-tab:hover{color:var(--text)}
.tab-content{display:none}
.tab-content.active{display:block}
@media (max-width: 1280px){ .container{max-width:100%;padding:16px} }
@media (max-width: 768px){
  body{font-size:14px}
  .kpi{grid-template-columns:repeat(auto-fit, minmax(120px, 1fr))}
  .metric-card{grid-template-columns:1fr}
  thead th, tbody td, tfoot td{padding:8px;font-size:12px}
  .student-header{flex-direction:column;align-items:flex-start}
  .student-score{text-align:left;margin-top:16px}
}
@media print{
  body{background:white;color:black}
  .card,.detail-section{border:1px solid #ddd;box-shadow:none}
}
</style>
"""


JS = """
<script>
window.__tableMeta = {}; // id -> { types:[], numericIdxs:[...] }

// Ordenación simple + actualización de medias
function sortTable(id, col, numeric=false, desc=false){
  const table=document.getElementById(id);
  if(!table) return;
  const tbody=table.tBodies[0];
  const rows=[...tbody.querySelectorAll("tr.data")];
  rows.sort((a,b)=>{
    const A=a.children[col].dataset.val ?? a.children[col].innerText.trim();
    const B=b.children[col].dataset.val ?? b.children[col].innerText.trim();
    if(numeric){
      const aN=parseFloat(A)||0, bN=parseFloat(B)||0;
      return aN-bN;
    }
    return A.localeCompare(B, undefined, {sensitivity:"base"});
  });
  if(desc) rows.reverse();
  rows.forEach(r=>tbody.appendChild(r));
  updateSummaries(id); // recalcula medias tras ordenar
}

// Filtros por cabecera: soporta texto y comparaciones numéricas >, >=, <, <=, =
function attachFilters(id, types){
  const table=document.getElementById(id);
  if(!table) return;
  // Metadatos
  const numericIdxs = (types||[]).map((t,i)=> t==="num" ? i : -1).filter(i=>i>=0);
  window.__tableMeta[id] = { types: types||[], numericIdxs };
  const thead=table.tHead;
  // Fila de filtros
  const filterRow=document.createElement("tr");
  filterRow.className="filters";
  const ths=[...thead.rows[0].cells];
  ths.forEach((th,i)=>{
    const thf=document.createElement("th");
    const input=document.createElement("input");
    input.placeholder="Filtrar...";
    input.dataset.col=i;
    input.dataset.type=(types[i]||"text");
    input.addEventListener("input", debounce(()=>applyFilters(id), 120));
    thf.appendChild(input);
    filterRow.appendChild(thf);
  });
  thead.appendChild(filterRow);

  // Pie de tabla (medias)
  ensureFooter(id);
  updateSummaries(id); // cálculo inicial
}

function ensureFooter(id){
  const table=document.getElementById(id);
  if(!table) return;
  if (!table.tFoot){
    const tfoot=table.createTFoot();
    const tr=document.createElement("tr");
    tr.className="summary";
    const cols = table.tHead.rows[0].cells.length;
    for(let i=0;i<cols;i++){
      const td=document.createElement("td");
      tr.appendChild(td);
    }
    tfoot.appendChild(tr);
  } else if (table.tFoot.rows.length===0){
    const tr=document.createElement("tr");
    tr.className="summary";
    const cols = table.tHead.rows[0].cells.length;
    for(let i=0;i<cols;i++){ tr.appendChild(document.createElement("td")); }
    table.tFoot.appendChild(tr);
  }
}

// Aplica filtros actuales
function applyFilters(id){
  const table=document.getElementById(id);
  if(!table) return;
  const inputs=[...table.tHead.querySelectorAll("tr.filters input")];
  const rows=[...table.tBodies[0].querySelectorAll("tr.data")];
  rows.forEach(row=>{
    let show=true;
    inputs.forEach(inp=>{
      if(!show) return;
      const col=parseInt(inp.dataset.col,10);
      const type=inp.dataset.type||"text";
      const q=inp.value.trim();
      if(!q) return;
      const cell=row.children[col];
      const raw=(cell.dataset.val ?? cell.innerText).trim();

      if(type==="num"){
        const rule=parseNumFilter(q);
        const val=parseFloat(raw)||0;
        if(rule){
          if(rule.op===">" && !(val>rule.val)) show=false;
          else if(rule.op===">=" && !(val>=rule.val)) show=false;
          else if(rule.op==="<" && !(val<rule.val)) show=false;
          else if(rule.op==="<=" && !(val<=rule.val)) show=false;
          else if(rule.op==="=" && !(val==rule.val)) show=false;
        }else{
          if(!raw.toLowerCase().includes(q.toLowerCase())) show=false;
        }
      }else{
        if(!raw.toLowerCase().includes(q.toLowerCase())) show=false;
      }
    });
    row.style.display= show ? "" : "none";
  });
  updateSummaries(id); // recalcula medias tras filtrar
}

function parseNumFilter(expr){
  if(!expr) return null;
  expr=expr.trim().replace(',', '.');
  const m=expr.match(/^(>=|<=|>|<|=)?\\s*(-?\\d+(?:\\.\\d+)?)/);
  if(!m) return null;
  const op=m[1]||"="; const val=parseFloat(m[2]);
  return {op, val};
}

function updateSummaries(id){
  const table=document.getElementById(id);
  if(!table || !table.tFoot) return;
  const meta=window.__tableMeta[id] || { types:[], numericIdxs:[] };
  const tfootRow = table.tFoot.rows[0];
  const cells = tfootRow.cells;
  const rows=[...table.tBodies[0].querySelectorAll("tr.data")].filter(r=>r.style.display!=="none");

  // Escribe etiqueta "Media" en la primera columna
  if(cells.length>0){ cells[0].innerHTML = "Media"; }

  // Para columnas numéricas: media = sum(col) / n_visible
  const n = rows.length || 0;
  for(let c=1; c<cells.length; c++){
    if((meta.types[c]||"text")==="num"){
      let sum=0;
      rows.forEach(r=>{
        const raw = (r.children[c].dataset.val ?? r.children[c].innerText).trim();
        const val = parseFloat(raw);
        if(!isNaN(val)) sum += val;
      });
      const avg = (n>0) ? (sum/n) : 0;
      cells[c].dataset.val = isFinite(avg) ? avg.toFixed(2) : "0.00";
      cells[c].innerHTML = isFinite(avg) ? avg.toFixed(2) : "0.00";
    }else{
      cells[c].innerHTML = ""; // no numérico → vacío
      cells[c].dataset.val = "";
    }
  }
}

function debounce(fn, ms){ let t; return (...args)=>{ clearTimeout(t); t=setTimeout(()=>fn.apply(this,args), ms); }; }
</script>
"""


def fmt(v: float) -> str:
    try:
        return f"{float(v):.2f}"
    except Exception:
        return "0.00"

def get_score_class(value: float, thresholds: dict) -> str:
    """Determina la clase CSS basada en umbrales"""
    if value >= thresholds.get("excellent", 85):
        return "excellent"
    elif value >= thresholds.get("good", 70):
        return "good"
    elif value >= thresholds.get("warning", 50):
        return "warning"
    else:
        return "danger"

def flag_badges(s: AuthorRepoStats, config: Config) -> List[str]:
    flags=[]
    if s.commits_total==0 and s.lines_total==0: 
        flags.append('<span class="badge danger">Sin actividad</span>')
        return flags
    
    # Regularidad
    if s._score_regularidad >= config.thresholds["regularidad"]["excellent"]:
        flags.append('<span class="badge excellent">★ Regularidad excelente</span>')
    elif s._score_regularidad < config.thresholds["regularidad"]["warning"]:
        flags.append('<span class="badge warning">⚠ Baja regularidad</span>')
    
    # Burst detection
    if s.span_days >= 4 and s.cv_daily > 0.8:
        flags.append('<span class="badge warning">⚡ Burst última hora</span>')
    
    # Aportación
    if s._score_aportacion >= config.thresholds["aportacion"]["excellent"]:
        flags.append('<span class="badge excellent">★ Aportación excelente</span>')
    elif s._score_aportacion < config.thresholds["aportacion"]["warning"]:
        flags.append('<span class="badge muted">Aportación baja</span>')
    
    # Integración
    if s._score_integracion >= config.thresholds["integracion"]["excellent"]:
        flags.append('<span class="badge excellent">★ Integración excelente</span>')
    elif s._score_integracion < config.thresholds["integracion"]["warning"]:
        flags.append('<span class="badge muted">Poca integración</span>')
    
    # Profundidad
    if s._score_profundidad >= config.thresholds["profundidad"]["excellent"]:
        flags.append('<span class="badge excellent">★ Profundidad excelente</span>')
    elif s._score_profundidad < config.thresholds["profundidad"]["warning"]:
        flags.append('<span class="badge muted">Baja profundidad</span>')
    
    # Score total
    if s._score_total >= config.thresholds["score_total"]["excellent"]:
        flags.append('<span class="badge ok">✓ EXCELENTE</span>')
    elif s._score_total >= config.thresholds["score_total"]["good"]:
        flags.append('<span class="badge good">✓ Muy bueno</span>')
    elif s._score_total < config.thresholds["score_total"]["warning"]:
        flags.append('<span class="badge danger">⚠ Requiere atención</span>')
    
    return flags

# ------------------------- pipeline principal -------------------------

def main():
    ap = argparse.ArgumentParser(description="Calcula puntuaciones por alumno y genera informe HTML responsive con filtros.")
    ap.add_argument("run_dir", help="Directorio out/YYYYMMDD_HHMM con artefactos")
    ap.add_argument("--config", help="Archivo JSON con configuración de pesos y umbrales")
    ap.add_argument("--aliases", help="Archivo JSON con unificación de emails (aliases)")
    ap.add_argument("--weights", default="0.3,0.3,0.2,0.2", help="Pesos (regularidad,aportacion,integracion,profundidad); suman 1.0 (se ignora si se usa --config)")
    ap.add_argument("--target-days", type=int, default=14, help="Días objetivo para regularidad (se ignora si se usa --config)")
    ap.add_argument("--target-merges", type=int, default=3, help="Merges objetivo (se ignora si se usa --config)")
    ap.add_argument("--html", action="store_true", help="Genera informe HTML")
    args = ap.parse_args()

    # Cargar configuración
    if args.config:
        print(f"[INFO] Cargando configuración desde {args.config}")
        config_path = Path(args.config)
        if not config_path.exists():
            # Intentar buscar en el directorio del script
            script_dir = Path(__file__).parent
            config_path = script_dir / args.config
        if not config_path.exists():
            raise SystemExit(f"ERROR: No se encontró el archivo de configuración {args.config}")
        config = Config.from_json(config_path)
        print(f"[INFO] Configuración cargada: Regularidad={config.weights.regularidad}, Aportación={config.weights.aportacion}, Integración={config.weights.integracion}, Profundidad={config.weights.profundidad}")
    else:
        # Usar parámetros de línea de comandos
        w_parts = [float(x.strip()) for x in args.weights.split(",")]
        if len(w_parts)!=4 or not math.isclose(sum(w_parts),1.0,rel_tol=1e-3):
            raise SystemExit("ERROR: --weights debe tener 4 valores que sumen 1.0, ej 0.3,0.3,0.2,0.2")
        weights = Weights(*w_parts)
        config = Config(weights=weights, target_days=args.target_days, target_merges=args.target_merges)

    run_dir = Path(args.run_dir)
    agg_dir = run_dir / "_aggregate"
    agg_dir.mkdir(parents=True, exist_ok=True)
    
    # Cargar unificador de emails
    email_unifier = None
    if args.aliases:
        aliases_path = Path(args.aliases)
        if not aliases_path.exists():
            script_dir = Path(__file__).parent
            aliases_path = script_dir / args.aliases
        if aliases_path.exists():
            print(f"[INFO] Cargando unificación de emails desde {aliases_path}")
            email_unifier = EmailUnifier(aliases_path)
            # Contar cuántos emails se unifican
            total_aliases = sum(len(aliases) - 1 for aliases in email_unifier.primary_to_aliases.values())
            print(f"[INFO] {len(email_unifier.primary_to_aliases)} estudiantes con {total_aliases} emails alias detectados")
        else:
            print(f"[WARN] No se encontró el archivo de aliases: {args.aliases}")
    else:
        # Buscar email_aliases.json en el directorio del script
        script_dir = Path(__file__).parent
        default_aliases = script_dir / "email_aliases.json"
        if default_aliases.exists():
            print(f"[INFO] Usando archivo de aliases por defecto: {default_aliases}")
            email_unifier = EmailUnifier(default_aliases)
            total_aliases = sum(len(aliases) - 1 for aliases in email_unifier.primary_to_aliases.values())
            if total_aliases > 0:
                print(f"[INFO] {len(email_unifier.primary_to_aliases)} estudiantes con {total_aliases} emails alias detectados")

    # Mapa email->alumno (opcional)
    email_to_alumno: Dict[str,str] = {}
    contributors_json = read_json(agg_dir / "contributors.json", default=[])
    if isinstance(contributors_json, list):
        for row in contributors_json:
            em=(row.get("email") or "").strip(); al=(row.get("alumno") or "").strip()
            if em and al:
                # Si hay unificador, usar email primario
                if email_unifier:
                    em = email_unifier.get_primary_email(em)
                email_to_alumno[em]=al
    
    # Añadir nombres de email_unifier si existen
    if email_unifier:
        for primary, name in email_unifier.primary_names.items():
            if primary not in email_to_alumno and name:
                email_to_alumno[primary] = name

    repos = [p for p in run_dir.iterdir() if p.is_dir() and p.name != "_aggregate"]

    # Cargar número de branches por repo
    repo_branches: Dict[str, int] = {}
    repo_author_branches: Dict[str, Dict[str, List[str]]] = {}
    for repo_dir in repos:
        repo_branches[repo_dir.name] = load_branches(repo_dir)
        repo_author_branches[repo_dir.name] = load_author_branches(repo_dir)

    # Scoring
    per_repo_scores: List[Tuple[str, AuthorRepoStats]] = []
    for repo_dir in repos:
        repo_scores = score_repo(repo_dir, contributors_map=email_to_alumno,
                                 weights=config.weights, target_days=config.target_days, 
                                 target_merges=config.target_merges, email_unifier=email_unifier)
        for _, s in repo_scores.items():
            per_repo_scores.append((repo_dir.name, s))

    # CSV detalle por repo
    by_repo_csv = agg_dir / "scores_by_repo.csv"
    with by_repo_csv.open("w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(["repo","alumno","name","email","score_total","score_regularidad","score_aportacion","score_integracion","score_profundidad","commits","lines","files","merges","insertions","deletions","branches_count","days_active","span_days","lines_per_file"])
        for repo_name, s in per_repo_scores:
            w.writerow([repo_name, s.alumno or "", s.name, s.email or "", f"{s._score_total:.2f}", f"{s._score_regularidad:.2f}", f"{s._score_aportacion:.2f}", f"{s._score_integracion:.2f}", f"{s._score_profundidad:.2f}", s.commits_total, s.lines_total, s.files_total, s.merges_authored, s.insertions_total, s.deletions_total, s.branches_count, s.days_active, s.span_days, f"{s.lines_per_file:.2f}"])

    # Agregado global
    global_stats: Dict[str, dict] = {}
    def keyg(s: AuthorRepoStats) -> str: return (s.email or s.name).strip()
    for _, s in per_repo_scores:
        k = keyg(s)
        if k not in global_stats:
            global_stats[k] = {"alumno": s.alumno or "", "name": s.name, "email": s.email or "",
                               "repos": set(), "score_total": 0.0, "score_regularidad": 0.0, "score_aportacion": 0.0, "score_integracion": 0.0, "score_profundidad": 0.0,
                               "commits_total": 0, "lines_total": 0, "files_total": 0, "merges_total": 0, "insertions_total": 0, "deletions_total": 0, "branches_total": 0, "days_active_total": 0}
        g = global_stats[k]
        g["repos"].add(s.repo)
        g["score_total"] += s._score_total
        g["score_regularidad"] += s._score_regularidad
        g["score_aportacion"]  += s._score_aportacion
        g["score_integracion"] += s._score_integracion
        g["score_profundidad"] += s._score_profundidad
        g["commits_total"] += s.commits_total
        g["lines_total"] += s.lines_total
        g["files_total"] += s.files_total
        g["merges_total"] += s.merges_authored
        g["insertions_total"] += s.insertions_total
        g["deletions_total"] += s.deletions_total
        g["branches_total"] += s.branches_count
        g["days_active_total"] += s.days_active

    for g in global_stats.values():
        n=max(1,len(g["repos"]))
        for k in ("score_total","score_regularidad","score_aportacion","score_integracion","score_profundidad"):
            g[k]=g[k]/n
        g["repos_count"]=n
        g["repos"]=sorted(list(g["repos"]))

    # CSV global
    scores_csv = agg_dir / "scores.csv"
    with scores_csv.open("w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(["alumno","name","email","repos_count","score_total","score_regularidad","score_aportacion","score_integracion","score_profundidad","commits_total","lines_total","files_total","merges_total","insertions_total","deletions_total","branches_total","days_active_total"])
        for _, g in sorted(global_stats.items(), key=lambda kv: kv[1]["score_total"], reverse=True):
            w.writerow([g["alumno"], g["name"], g["email"], g["repos_count"], f"{g['score_total']:.2f}", f"{g['score_regularidad']:.2f}", f"{g['score_aportacion']:.2f}", f"{g['score_integracion']:.2f}", f"{g['score_profundidad']:.2f}", g["commits_total"], g["lines_total"], g["files_total"], g["merges_total"], g["insertions_total"], g["deletions_total"], g["branches_total"], g["days_active_total"]])

    if args.html:
        # Render HTML
        report = agg_dir / "report.html"
        with report.open("w", encoding="utf-8") as f:
            f.write("<!doctype html><html><head><meta charset='utf-8'><meta name='viewport' content='width=device-width, initial-scale=1'>")
            f.write("<title>Informe de Evaluación de Contribuciones Git</title>")
            f.write(CSS + JS + "</head><body><div class='container'>")
            f.write(f"<h1>📊 Informe de Evaluación de Contribuciones Git</h1>")
            f.write(f"<p style='color:var(--muted);margin-top:-8px'>Análisis: <code>{run_dir.name}</code></p>")

            # Información de configuración
            total_commits=sum(g['commits_total'] for g in global_stats.values())
            total_lines=sum(g['lines_total'] for g in global_stats.values())
            total_insertions=sum(g['insertions_total'] for g in global_stats.values())
            total_deletions=sum(g['deletions_total'] for g in global_stats.values())
            
            f.write('<div class="card"><h2>📋 Resumen General</h2><div class="kpi">')
            f.write(f'<div class="item"><div class="small">👥 Estudiantes</div><div class="value">{len(global_stats)}</div></div>')
            f.write(f'<div class="item"><div class="small">📦 Repositorios</div><div class="value">{len(repos)}</div></div>')
            f.write(f'<div class="item"><div class="small">💾 Commits totales</div><div class="value">{total_commits}</div></div>')
            f.write(f'<div class="item"><div class="small">📝 Líneas totales</div><div class="value">{total_lines}</div></div>')
            f.write(f'<div class="item"><div class="small">➕ Inserciones</div><div class="value">{total_insertions}</div></div>')
            f.write(f'<div class="item"><div class="small">➖ Deleciones</div><div class="value">{total_deletions}</div></div>')
            f.write('</div></div>')
            
            # Configuración de pesos
            f.write('<div class="weights-info"><h3>⚖️ Configuración de Evaluación</h3>')
            f.write('<div class="weights-grid">')
            f.write(f'<div class="weight-item"><span class="label">📅 Regularidad:</span><span class="value">{config.weights.regularidad*100:.0f}%</span></div>')
            f.write(f'<div class="weight-item"><span class="label">💡 Aportación:</span><span class="value">{config.weights.aportacion*100:.0f}%</span></div>')
            f.write(f'<div class="weight-item"><span class="label">🔀 Integración:</span><span class="value">{config.weights.integracion*100:.0f}%</span></div>')
            f.write(f'<div class="weight-item"><span class="label">📊 Profundidad:</span><span class="value">{config.weights.profundidad*100:.0f}%</span></div>')
            f.write('</div></div>')
            
            # Leyenda de colores
            f.write('<div class="legend"><strong>Leyenda:</strong>')
            f.write('<div class="legend-item"><div class="legend-color excellent"></div><span>Excelente (≥85%)</span></div>')
            f.write('<div class="legend-item"><div class="legend-color good"></div><span>Muy Bueno (≥70%)</span></div>')
            f.write('<div class="legend-item"><div class="legend-color warning"></div><span>Aceptable (≥50%)</span></div>')
            f.write('<div class="legend-item"><div class="legend-color danger"></div><span>Requiere Atención (&lt;50%)</span></div>')
            f.write('</div>')

            # Ranking global
            f.write('<div class="card"><h2>🏆 Ranking Global de Estudiantes</h2><div class="table-wrap">')
            f.write('<table id="tblGlobal"><thead><tr>')
            headers = ["#","Alumno","Nombre","Email","Repos","Score","Regularidad","Aportación","Integración","Profundidad","Commits","Líneas","Ficheros","Merges","Insertions","Deletions","Branches","Estado"]
            types   = ["num","text","text","text","num","num","num","num","num","num","num","num","num","num","num","num","num","text"]
            for idx,h in enumerate(headers):
                numeric = "true" if types[idx]=="num" else "false"
                desc = "true" if h=="#" else "false"
                f.write(f'<th class="sortable" onclick="sortTable(\'tblGlobal\', {idx}, {numeric}, {desc})">{h}</th>')
            f.write('</tr></thead><tbody>')
            sorted_global = sorted(global_stats.items(), key=lambda kv: kv[1]["score_total"], reverse=True)
            for rank, (_, g) in enumerate(sorted_global, start=1):
                # Usar umbrales de configuración
                flags=[]
                score_class = get_score_class(g["score_total"], config.thresholds["score_total"])
                
                if g["score_total"] >= config.thresholds["score_total"]["excellent"]:
                    flags.append('<span class="badge excellent">★ EXCELENTE</span>')
                elif g["score_total"] >= config.thresholds["score_total"]["good"]:
                    flags.append('<span class="badge good">✓ MUY BUENO</span>')
                elif g["score_total"] < config.thresholds["score_total"]["warning"]:
                    flags.append('<span class="badge danger">⚠ REQUIERE ATENCIÓN</span>')
                
                if g["score_regularidad"] < config.thresholds["regularidad"]["warning"]:
                    flags.append('<span class="badge warning">⚠ Baja regularidad</span>')
                if g["score_aportacion"] < config.thresholds["aportacion"]["warning"]:
                    flags.append('<span class="badge muted">Aportación baja</span>')
                if g["score_integracion"] < config.thresholds["integracion"]["warning"]:
                    flags.append('<span class="badge muted">Poca integración</span>')
                if g["score_profundidad"] < config.thresholds["profundidad"]["warning"]:
                    flags.append('<span class="badge muted">Baja profundidad</span>')

                row_class = "highlight" if rank <= 3 else ""
                f.write(f'<tr class="data {row_class}">')
                f.write(f'<td data-val="{rank}"><strong>{rank}</strong></td>')
                f.write(f'<td><strong>{g["alumno"] or ""}</strong></td>')
                f.write(f'<td>{g["name"]}</td>')
                f.write(f'<td style="font-size:12px">{g["email"]}</td>')
                f.write(f'<td data-val="{g["repos_count"]}">{g["repos_count"]}</td>')
                
                # Score total con barra de progreso
                score_val = g["score_total"]
                score_class = get_score_class(score_val, config.thresholds["score_total"])
                f.write(f'<td data-val="{fmt(score_val)}"><div class="score-bar"><div class="score-bar-fill {score_class}" style="width:{score_val}%">{fmt(score_val)}</div></div></td>')
                
                # Métricas con colores
                reg_class = get_score_class(g["score_regularidad"], config.thresholds["regularidad"])
                apo_class = get_score_class(g["score_aportacion"], config.thresholds["aportacion"])
                int_class = get_score_class(g["score_integracion"], config.thresholds["integracion"])
                pro_class = get_score_class(g["score_profundidad"], config.thresholds["profundidad"])
                
                f.write(f'<td data-val="{fmt(g["score_regularidad"])}" class="{reg_class}">{fmt(g["score_regularidad"])}</td>')
                f.write(f'<td data-val="{fmt(g["score_aportacion"])}" class="{apo_class}">{fmt(g["score_aportacion"])}</td>')
                f.write(f'<td data-val="{fmt(g["score_integracion"])}" class="{int_class}">{fmt(g["score_integracion"])}</td>')
                f.write(f'<td data-val="{fmt(g["score_profundidad"])}" class="{pro_class}">{fmt(g["score_profundidad"])}</td>')
                f.write(f'<td data-val="{g["commits_total"]}">{g["commits_total"]}</td>')
                f.write(f'<td data-val="{g["lines_total"]}">{g["lines_total"]}</td>')
                f.write(f'<td data-val="{g["files_total"]}">{g["files_total"]}</td>')
                f.write(f'<td data-val="{g["merges_total"]}">{g["merges_total"]}</td>')
                f.write(f'<td data-val="{g["insertions_total"]}">{g["insertions_total"]}</td>')
                f.write(f'<td data-val="{g["deletions_total"]}">{g["deletions_total"]}</td>')
                f.write(f'<td data-val="{g["branches_total"]}">{g["branches_total"]}</td>')
                f.write(f'<td>{" ".join(flags)}</td>')
                f.write('</tr>')
            f.write('</tbody></table></div></div>')
            # attach filters
            f.write(f"<script>attachFilters('tblGlobal', {json.dumps(types)});</script>")

            # Sección de detalle por estudiante
            f.write('<div class="card"><h2>👤 Detalle por Estudiante</h2>')
            for rank, (_, g) in enumerate(sorted_global, start=1):
                email_key = g["email"]
                # Encontrar todos los repos de este estudiante
                student_repos = [(repo_name, s) for (repo_name, s) in per_repo_scores if (s.email or "").strip() == email_key or s.name == g["name"]]
                if not student_repos: continue
                
                f.write(f'<div class="student-detail">')
                f.write('<div class="student-header">')
                f.write(f'<div class="student-info"><h3>#{rank} {g["alumno"] or g["name"]}</h3>')
                f.write(f'<div class="email">{g["email"]}</div></div>')
                f.write(f'<div class="student-score"><div class="score-value">{fmt(g["score_total"])}</div>')
                f.write('<div class="score-label">Score Total</div></div></div>')
                
                # Métricas detalladas
                f.write('<div class="metric-card">')
                metrics = [
                    ("Regularidad", g["score_regularidad"], config.thresholds["regularidad"], config.descriptions.get("regularidad", "")),
                    ("Aportación", g["score_aportacion"], config.thresholds["aportacion"], config.descriptions.get("aportacion", "")),
                    ("Integración", g["score_integracion"], config.thresholds["integracion"], config.descriptions.get("integracion", "")),
                    ("Profundidad", g["score_profundidad"], config.thresholds["profundidad"], config.descriptions.get("profundidad", ""))
                ]
                for metric_name, value, threshold, desc in metrics:
                    m_class = get_score_class(value, threshold)
                    f.write(f'<div class="metric-item {m_class}"><h4>{metric_name}</h4>')
                    f.write(f'<div class="metric-value">{fmt(value)}</div>')
                    f.write(f'<div class="score-bar"><div class="score-bar-fill {m_class}" style="width:{value}%"></div></div>')
                    f.write(f'<div class="metric-desc">{desc}</div></div>')
                f.write('</div>')
                
                # Tabla de repositorios del estudiante
                f.write('<div class="detail-section"><h3>📦 Contribuciones por Repositorio</h3><div class="table-wrap">')
                tid=f"tblStudent_{rank}"
                f.write(f'<table id="{tid}"><thead><tr>')
                headers_s = ["Repositorio","Score","Regularidad","Aportación","Integración","Profundidad","Commits","Líneas","Ficheros","Merges","Días activos","Estado"]
                types_s = ["text","num","num","num","num","num","num","num","num","num","num","text"]
                for h in headers_s:
                    f.write(f'<th>{h}</th>')
                f.write('</tr></thead><tbody>')
                for repo_name, s in sorted(student_repos, key=lambda x: x[1]._score_total, reverse=True):
                    flags=" ".join(flag_badges(s, config))
                    f.write('<tr class="data">')
                    f.write(f'<td><strong>{repo_name}</strong></td>')
                    score_class = get_score_class(s._score_total, config.thresholds["score_total"])
                    f.write(f'<td data-val="{fmt(s._score_total)}"><div class="score-bar"><div class="score-bar-fill {score_class}" style="width:{s._score_total}%">{fmt(s._score_total)}</div></div></td>')
                    f.write(f'<td data-val="{fmt(s._score_regularidad)}">{fmt(s._score_regularidad)}</td>')
                    f.write(f'<td data-val="{fmt(s._score_aportacion)}">{fmt(s._score_aportacion)}</td>')
                    f.write(f'<td data-val="{fmt(s._score_integracion)}">{fmt(s._score_integracion)}</td>')
                    f.write(f'<td data-val="{fmt(s._score_profundidad)}">{fmt(s._score_profundidad)}</td>')
                    f.write(f'<td data-val="{s.commits_total}">{s.commits_total}</td>')
                    f.write(f'<td data-val="{s.lines_total}">{s.lines_total}</td>')
                    f.write(f'<td data-val="{s.files_total}">{s.files_total}</td>')
                    f.write(f'<td data-val="{s.merges_authored}">{s.merges_authored}</td>')
                    f.write(f'<td data-val="{s.days_active}">{s.days_active}</td>')
                    f.write(f'<td>{flags}</td>')
                    f.write('</tr>')
                f.write('</tbody></table></div></div></div>')
            f.write('</div>')
            
            # Detalle por repo
            f.write('<div class="card"><h2>📦 Detalle por Repositorio</h2></div>')
            for repo_dir in repos:
                rows = [s for (r, s) in per_repo_scores if r == repo_dir.name]
                if not rows: continue
                num_branches = repo_branches.get(repo_dir.name, 0)
                author_branches_data = repo_author_branches.get(repo_dir.name, {})
                total_commits_repo = sum(s.commits_total for s in rows)
                total_lines_repo = sum(s.lines_total for s in rows)
                f.write(f'<div class="card"><h2>📁 {repo_dir.name}</h2>')
                f.write(f'<p><span class="badge muted">{num_branches} branches</span> <span class="badge muted">{total_commits_repo} commits</span> <span class="badge muted">{total_lines_repo} líneas</span></p>')
                f.write('<div class="table-wrap">')
                tid=f"tbl_{repo_dir.name}"
                headers_r = ["Alumno","Nombre","Email","Score","Regularidad","Aportación","Integración","Profundidad","Commits","Líneas","Ficheros","Merges","Insertions","Deletions","Branches (GI)","Días activos","Span días","L/F","Branches (Git)","Estado"]
                types_r   = ["text","text","text","num","num","num","num","num","num","num","num","num","num","num","num","num","num","num","text","text"]
                f.write(f'<table id="{tid}"><thead><tr>')
                for h in headers_r:
                    f.write(f'<th>{h}</th>')
                f.write('</tr></thead><tbody>')
                for s in sorted(rows, key=lambda x: x._score_total, reverse=True):
                    flags=" ".join(flag_badges(s, config))
                    # Obtener branches del usuario
                    user_branches = author_branches_data.get(s.email or "", [])
                    branches_str = ", ".join(user_branches[:5]) if user_branches else "-"
                    if len(user_branches) > 5:
                        branches_str += f" (+{len(user_branches)-5} más)"
                    f.write('<tr class="data">')
                    f.write(f'<td><strong>{s.alumno or ""}</strong></td>')
                    f.write(f'<td>{s.name}</td>')
                    f.write(f'<td style="font-size:12px">{s.email or ""}</td>')
                    score_class = get_score_class(s._score_total, config.thresholds["score_total"])
                    f.write(f'<td data-val="{fmt(s._score_total)}"><div class="score-bar"><div class="score-bar-fill {score_class}" style="width:{s._score_total}%">{fmt(s._score_total)}</div></div></td>')
                    f.write(f'<td data-val="{fmt(s._score_regularidad)}">{fmt(s._score_regularidad)}</td>')
                    f.write(f'<td data-val="{fmt(s._score_aportacion)}">{fmt(s._score_aportacion)}</td>')
                    f.write(f'<td data-val="{fmt(s._score_integracion)}">{fmt(s._score_integracion)}</td>')
                    f.write(f'<td data-val="{fmt(s._score_profundidad)}">{fmt(s._score_profundidad)}</td>')
                    f.write(f'<td data-val="{s.commits_total}">{s.commits_total}</td>')
                    f.write(f'<td data-val="{s.lines_total}">{s.lines_total}</td>')
                    f.write(f'<td data-val="{s.files_total}">{s.files_total}</td>')
                    f.write(f'<td data-val="{s.merges_authored}">{s.merges_authored}</td>')
                    f.write(f'<td data-val="{s.insertions_total}">{s.insertions_total}</td>')
                    f.write(f'<td data-val="{s.deletions_total}">{s.deletions_total}</td>')
                    f.write(f'<td data-val="{s.branches_count}">{s.branches_count}</td>')
                    f.write(f'<td data-val="{s.days_active}">{s.days_active}</td>')
                    f.write(f'<td data-val="{s.span_days}">{s.span_days}</td>')
                    f.write(f'<td data-val="{fmt(s.lines_per_file)}">{fmt(s.lines_per_file)}</td>')
                    f.write(f'<td title="{", ".join(user_branches)}" data-val="{len(user_branches)}" style="font-size:11px">{branches_str}</td>')
                    f.write(f'<td>{flags}</td>')
                    f.write('</tr>')
                f.write('</tbody></table></div></div>')
                f.write(f"<script>attachFilters('{tid}', {json.dumps(types_r)});</script>")

            f.write("</div></body></html>")
        print(f"[OK] Generado {scores_csv}, {by_repo_csv} y {report}")

if __name__ == "__main__":
    print("Calculando puntuaciones y generando informe HTML...")
    main()
