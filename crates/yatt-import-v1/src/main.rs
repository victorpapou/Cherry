//! yatt-import-v1: copies the data of Yatt v1 into the Yatt v2 data folder.
//!
//! A separate tool, not part of the app. It only READS v1 (the database is
//! copied to a temp folder first; nothing in the v1 folder is changed) and
//! writes v2 through `yatt-core`, so the columns are real v2 documents.
//!
//! Usage: yatt-import-v1 [--v1 DIR] [--v2 DIR] [--dry-run]
//! Close Yatt v2 before running it. Safe to run twice: it refuses when the
//! v2 board already has tasks or a marker file (`import-v1.json`) exists.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use jiff::{Timestamp, tz::TimeZone};
use rusqlite::Connection;
use serde_json::json;
use yatt_core::{Board, ColumnId, Command, PageItem};

const MARKER: &str = "import-v1.json";

struct V1Task {
    id: String,
    title: String,
    notes: String,
    status: String,
    parent: Option<String>,
    archived: bool,
    priority: i64,
    due: Option<i64>,
    estimate: Option<i64>,
    project: Option<String>,
}

#[derive(Default)]
struct Report {
    tasks: usize,
    done: usize,
    pages: usize,
    images: usize,
    images_missing: usize,
    sessions: usize,
    entries: usize,
    skipped_trashed: usize,
    skipped_entries: usize,
}

fn main() {
    if let Err(e) = run() {
        eprintln!("Ошибка: {e:#}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    let home = PathBuf::from(std::env::var_os("HOME").context("нет $HOME")?);
    let support = home.join("Library/Application Support");
    let mut v1 = support.join("yatt");
    let mut v2 = support.join("Cherry");
    let mut dry = false;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--v1" => v1 = PathBuf::from(args.next().context("--v1 DIR")?),
            "--v2" => v2 = PathBuf::from(args.next().context("--v2 DIR")?),
            "--dry-run" => dry = true,
            other => bail!("неизвестный аргумент {other}"),
        }
    }
    let db_path = v1.join("yatt.sqlite");
    if !db_path.is_file() {
        bail!("база v1 не найдена: {}", db_path.display());
    }
    if v2.join(MARKER).exists() {
        println!("Уже импортировано ({}). Ничего не делаю.", v2.join(MARKER).display());
        return Ok(());
    }

    // Work on a copy so the v1 files are never touched (WAL is applied to the copy).
    let tmp = std::env::temp_dir().join(format!("yatt-import-v1-{}", std::process::id()));
    fs::create_dir_all(&tmp)?;
    for suffix in ["", "-wal", "-shm"] {
        let from = v1.join(format!("yatt.sqlite{suffix}"));
        if from.is_file() {
            fs::copy(&from, tmp.join(format!("yatt.sqlite{suffix}")))?;
        }
    }
    let result = import(&tmp.join("yatt.sqlite"), &v1, &v2, dry);
    let _ = fs::remove_dir_all(&tmp);
    let report = result?;
    println!(
        "{}Задач: {} (отмечено выполненными: {}), страниц с заметками: {}, картинок: {} (не найдено: {}), \
         сессий: {}, записей времени: {} (пропущено: {}), удалённых в корзину не переносил: {}.",
        if dry { "[пробный прогон] " } else { "Готово. " },
        report.tasks,
        report.done,
        report.pages,
        report.images,
        report.images_missing,
        report.sessions,
        report.entries,
        report.skipped_entries,
        report.skipped_trashed
    );
    Ok(())
}

fn columns(conn: &Connection, table: &str) -> Result<HashSet<String>> {
    let mut stmt = conn.prepare(&format!("PRAGMA table_info({table})"))?;
    let names = stmt.query_map([], |r| r.get::<_, String>(1))?.collect::<rusqlite::Result<_>>()?;
    Ok(names)
}

fn import(db: &Path, v1: &Path, v2: &Path, dry: bool) -> Result<Report> {
    let conn = Connection::open(db)?;
    let have = columns(&conn, "tasks")?;
    let sel = |name: &str| if have.contains(name) { name.to_string() } else { format!("NULL AS {name}") };
    let sql = format!(
        "SELECT id, title, notes, status, {}, {}, {}, {}, {}, {}, {} FROM tasks ORDER BY position, created_at",
        sel("parent_id"),
        sel("deleted_at"),
        sel("archived_at"),
        sel("priority"),
        sel("due_at"),
        sel("estimate_pomodoros"),
        sel("project_id"),
    );
    let mut all: Vec<(V1Task, bool)> = Vec::new();
    {
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map([], |r| {
            Ok((
                V1Task {
                    id: r.get(0)?,
                    title: r.get(1)?,
                    notes: r.get(2)?,
                    status: r.get(3)?,
                    parent: r.get(4)?,
                    archived: r.get::<_, Option<i64>>(6)?.is_some(),
                    priority: r.get::<_, Option<i64>>(7)?.unwrap_or(0),
                    due: r.get(8)?,
                    estimate: r.get(9)?,
                    project: r.get(10)?,
                },
                r.get::<_, Option<i64>>(5)?.is_some(),
            ))
        })?;
        for row in rows {
            all.push(row?);
        }
    }
    // Live = not in the trash, and no ancestor in the trash.
    let index: HashMap<String, usize> = all.iter().enumerate().map(|(i, (t, _))| (t.id.clone(), i)).collect();
    let live_of = |mut i: usize| -> bool {
        for _ in 0..64 {
            if all[i].1 {
                return false;
            }
            match all[i].0.parent.as_ref().and_then(|p| index.get(p)) {
                Some(&p) => i = p,
                None => return true,
            }
        }
        false
    };
    let mut report = Report::default();
    let mut tasks: Vec<V1Task> = Vec::new();
    let mut old_index: HashMap<String, usize> = HashMap::new();
    let live: Vec<bool> = (0..all.len()).map(live_of).collect();
    let mut taken: Vec<Option<V1Task>> = all.into_iter().map(|(t, _)| Some(t)).collect();
    for (i, t) in taken.iter_mut().enumerate() {
        if live[i] {
            let t = t.take().unwrap();
            old_index.insert(t.id.clone(), tasks.len());
            tasks.push(t);
        } else {
            report.skipped_trashed += 1;
        }
    }
    let mut kids: Vec<Vec<usize>> = vec![Vec::new(); tasks.len()];
    let mut roots: Vec<usize> = Vec::new();
    for (i, t) in tasks.iter().enumerate() {
        match t.parent.as_ref().and_then(|p| old_index.get(p)) {
            Some(&p) => kids[p].push(i),
            None => roots.push(i),
        }
    }

    // Tags, projects, note files.
    let mut tags: HashMap<String, Vec<String>> = HashMap::new();
    {
        let pos = if columns(&conn, "task_tags")?.contains("position") { "tt.position," } else { "" };
        let mut stmt = conn.prepare(&format!(
            "SELECT tt.task_id, g.name FROM task_tags tt JOIN tags g ON g.id = tt.tag_id \
             WHERE g.deleted_at IS NULL ORDER BY {pos} g.name"
        ))?;
        for row in stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
            let (t, n) = row?;
            tags.entry(t).or_default().push(n);
        }
    }
    let mut projects: HashMap<String, String> = HashMap::new();
    {
        let mut stmt = conn.prepare("SELECT id, name FROM projects")?;
        for row in stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
            let (i, n) = row?;
            projects.insert(i, n);
        }
    }
    let notes_dir = v1.join("notes");
    let files = note_files(&notes_dir);

    if dry {
        report.tasks = tasks.len();
        report.done = tasks.iter().filter(|t| t.status == "done").count();
        return Ok(report);
    }

    let mut board = Board::open(v2).map_err(|e| anyhow::anyhow!("{e}"))?;
    for space in board.spaces().to_vec() {
        for column in &space.columns {
            if !board.snapshot(ColumnId::new(&column.id)).is_empty() {
                bail!("в v2 уже есть задачи; импорт делается только в пустую доску");
            }
        }
    }
    if fs::metadata(v2.join("timelog.jsonl")).is_ok_and(|m| m.len() > 0) {
        bail!("в v2 уже есть учтённое время; импорт делается только в пустую доску");
    }

    let mut imp = Importer {
        board: &mut board,
        known: HashMap::new(),
        tasks: &tasks,
        kids: &kids,
        tags: &tags,
        projects: &projects,
        files: &files,
        notes_dir: &notes_dir,
        map: HashMap::new(),
        report,
    };
    // Roots per column in v1 order; archived tasks follow in Done.
    let col_of = |s: &str| match s {
        "in_progress" => ColumnId::InProgress,
        "review" => ColumnId::Review,
        "done" => ColumnId::Done,
        _ => ColumnId::Backlog,
    };
    for column in [ColumnId::Backlog, ColumnId::InProgress, ColumnId::Review, ColumnId::Done] {
        let mut order: Vec<usize> = roots
            .iter()
            .copied()
            .filter(|&i| !tasks[i].archived && col_of(&tasks[i].status) == column)
            .collect();
        if column == ColumnId::Done {
            order.extend(roots.iter().copied().filter(|&i| tasks[i].archived));
        }
        let mut prev: Option<String> = None;
        for i in order {
            let sid = imp.node(i, column, None, prev.clone(), column == ColumnId::Done)?;
            prev = Some(sid);
        }
    }
    let map = std::mem::take(&mut imp.map);
    let mut report = imp.report;
    board.flush().map_err(|e| anyhow::anyhow!("{e}"))?;

    // Time: sessions and per-task entries, as the v2 time log wants them.
    let log = time_lines(&conn, &map, &mut report)?;
    if !log.is_empty() {
        let path = v2.join("timelog.jsonl");
        let tmp = v2.join("timelog.jsonl.tmp");
        fs::write(&tmp, log)?;
        fs::rename(&tmp, &path)?;
    }
    fs::write(
        v2.join(MARKER),
        serde_json::to_string_pretty(&json!({
            "imported_at": Timestamp::now().to_string(),
            "source": v1.display().to_string(),
            "tasks": report.tasks, "sessions": report.sessions, "entries": report.entries,
        }))?,
    )?;
    Ok(report)
}

struct Importer<'a> {
    board: &'a mut Board,
    known: HashMap<ColumnId, HashSet<String>>,
    tasks: &'a [V1Task],
    kids: &'a [Vec<usize>],
    tags: &'a HashMap<String, Vec<String>>,
    projects: &'a HashMap<String, String>,
    files: &'a HashMap<String, String>,
    notes_dir: &'a Path,
    /// v1 task id -> v2 task id.
    map: HashMap<String, String>,
    report: Report,
}

impl Importer<'_> {
    fn node(
        &mut self,
        i: usize,
        column: ColumnId,
        parent: Option<String>,
        after: Option<String>,
        done: bool,
    ) -> Result<String> {
        let tasks = self.tasks;
        let kids = self.kids;
        let t = &tasks[i];
        let known = self.known.entry(column).or_default();
        self.board
            .dispatch(Command::Create { column, after, parent, title: t.title.clone() })
            .map_err(|e| anyhow::anyhow!("{e}"))?;
        let row = self
            .board
            .snapshot(column)
            .into_iter()
            .find(|r| !known.contains(&r.id))
            .context("созданная задача не найдена в снимке")?;
        known.insert(row.id.clone());
        let sid = row.id;
        self.map.insert(t.id.clone(), row.task_id);
        self.report.tasks += 1;
        if done {
            self.board
                .dispatch(Command::SetDone { id: sid.clone(), done: true })
                .map_err(|e| anyhow::anyhow!("{e}"))?;
            self.report.done += 1;
        }
        self.page(&sid, t)?;
        let mut prev: Option<String> = None;
        for &c in &kids[i] {
            let cdone = tasks[c].status == "done";
            prev = Some(self.node(c, column, Some(sid.clone()), prev.clone(), cdone)?);
        }
        Ok(sid)
    }

    fn page(&mut self, sid: &str, t: &V1Task) -> Result<()> {
        let body = self.files.get(&t.id).cloned().unwrap_or_else(|| t.notes.clone());
        // Child items are separate tasks now: drop their link lines.
        let body: String = body
            .lines()
            .filter(|l| !l.contains("<!--yatt:"))
            .collect::<Vec<_>>()
            .join("\n");
        let (text, images, missing) = extract_images(&body, self.notes_dir);
        self.report.images_missing += missing;
        let mut paragraphs = paragraphs(&text);
        let mut meta: Vec<String> = Vec::new();
        if let Some(p) = t.project.as_ref().and_then(|p| self.projects.get(p)) {
            meta.push(format!("Проект: {p}"));
        }
        if let Some(tags) = self.tags.get(&t.id) {
            meta.push(format!("Теги: {}", tags.join(", ")));
        }
        if t.priority > 0 {
            meta.push(format!("Приоритет: {}", t.priority));
        }
        if let Some(due) = t.due.and_then(|ms| Timestamp::from_millisecond(ms).ok()) {
            meta.push(format!("Срок: {}", due.to_zoned(TimeZone::system()).date()));
        }
        if let Some(n) = t.estimate {
            meta.push(format!("Оценка: {n} помидоров"));
        }
        if !meta.is_empty() {
            paragraphs.push(meta.join("\n"));
        }
        if !paragraphs.is_empty() {
            let items = paragraphs.into_iter().map(|text| PageItem { block: String::new(), text }).collect();
            self.board
                .dispatch(Command::SetPageContent { id: sid.to_string(), items })
                .map_err(|e| anyhow::anyhow!("{e}"))?;
            self.report.pages += 1;
        }
        for path in images {
            match self.board.dispatch(Command::AddImage { id: sid.to_string(), path: path.to_string_lossy().into() }) {
                Ok(_) => self.report.images += 1,
                Err(e) => {
                    eprintln!("не удалось перенести картинку {}: {e}", path.display());
                    self.report.images_missing += 1;
                }
            }
        }
        Ok(())
    }
}

fn paragraphs(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur: Vec<&str> = Vec::new();
    for line in text.lines() {
        if line.trim().is_empty() {
            if !cur.is_empty() {
                out.push(cur.join("\n"));
                cur.clear();
            }
        } else {
            cur.push(line.trim_end());
        }
    }
    if !cur.is_empty() {
        out.push(cur.join("\n"));
    }
    out
}

/// Cuts `![alt](path)` out of the text when the file exists; the files are
/// copied into v2's own attachments, so v1 can be deleted afterwards.
fn extract_images(text: &str, notes_dir: &Path) -> (String, Vec<PathBuf>, usize) {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default();
    let mut out = String::new();
    let mut images = Vec::new();
    let mut missing = 0;
    let mut rest = text;
    while let Some(at) = rest.find("![") {
        let after = &rest[at..];
        let parsed = after.find("](").and_then(|mid| {
            if after[..mid].contains('\n') {
                return None;
            }
            let open = mid + 2;
            let close = after[open..].find(')')? + open;
            Some((open, close))
        });
        match parsed {
            Some((open, close)) => {
                let raw = after[open..close].trim();
                let raw = raw.split(" \"").next().unwrap_or(raw).trim_start_matches("file://").replace("%20", " ");
                let path = if let Some(r) = raw.strip_prefix("~/") {
                    home.join(r)
                } else if raw.starts_with('/') {
                    PathBuf::from(&raw)
                } else {
                    notes_dir.join(&raw)
                };
                out.push_str(&rest[..at]);
                if path.is_file() {
                    images.push(path);
                } else {
                    missing += 1;
                    out.push_str(&after[..=close]);
                }
                rest = &after[close + 1..];
            }
            None => {
                out.push_str(&rest[..at + 2]);
                rest = &rest[at + 2..];
            }
        }
    }
    out.push_str(rest);
    (out, images, missing)
}

/// task id -> body of its note file (the file wins over the database in v1).
fn note_files(dir: &Path) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let Ok(read) = fs::read_dir(dir) else { return out };
    for entry in read.flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("md") || !path.is_file() {
            continue;
        }
        let Ok(text) = fs::read_to_string(&path) else { continue };
        let Some(rest) = text.strip_prefix("---\n").or_else(|| text.strip_prefix("---\r\n")) else { continue };
        let Some(end) = rest.find("\n---") else { continue };
        let head = &rest[..end];
        let Some(id) = head.lines().find_map(|l| l.trim().strip_prefix("id:").map(|v| v.trim().trim_matches('"').to_string()))
        else {
            continue;
        };
        let after = &rest[end + 4..];
        let after = after.strip_prefix("\r\n").or_else(|| after.strip_prefix('\n')).unwrap_or(after);
        let body = after.trim_start_matches(['\r', '\n']).trim_end_matches(['\r', '\n']);
        out.insert(id, body.to_string());
    }
    out
}

fn iso(ms: i64) -> Option<String> {
    Timestamp::from_millisecond(ms).ok().map(|t| t.to_string())
}

fn time_lines(conn: &Connection, map: &HashMap<String, String>, report: &mut Report) -> Result<String> {
    let kind = |k: &str| match k {
        "short_break" => "ShortBreak",
        "long_break" => "LongBreak",
        "stopwatch" => "Stopwatch",
        _ => "Work",
    };
    let outcome = |o: &str| match o {
        "skipped" => "Skipped",
        "abandoned" => "Abandoned",
        _ => "Completed",
    };
    let mut lines: Vec<String> = Vec::new();
    let mut sessions: HashSet<String> = HashSet::new();
    {
        let mut stmt = conn.prepare("SELECT id, kind, planned_secs, started_at, ended_at, outcome FROM focus_sessions ORDER BY started_at")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, Option<i64>>(2)?,
                r.get::<_, i64>(3)?,
                r.get::<_, Option<i64>>(4)?,
                r.get::<_, Option<String>>(5)?,
            ))
        })?;
        for row in rows {
            let (id, k, planned, start, end, out) = row?;
            let Some(started) = iso(start) else { continue };
            let (ended, out) = match end.and_then(iso) {
                Some(e) => (e, outcome(out.as_deref().unwrap_or("completed"))),
                None => (started.clone(), "Abandoned"),
            };
            lines.push(
                json!({"type":"session","id":id,"kind":kind(&k),"planned_secs":planned,
                       "started_at":started,"ended_at":ended,"outcome":out})
                .to_string(),
            );
            sessions.insert(id);
            report.sessions += 1;
        }
    }
    let mut entries: Vec<String> = Vec::new();
    {
        let mut stmt = conn.prepare("SELECT id, task_id, session_id, started_at, ended_at FROM time_entries ORDER BY started_at")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_, i64>(3)?,
                r.get::<_, Option<i64>>(4)?,
            ))
        })?;
        for row in rows {
            let (id, task, session, start, end) = row?;
            let (Some(task), Some(end)) = (task.and_then(|t| map.get(&t).cloned()), end) else {
                report.skipped_entries += 1;
                continue;
            };
            let (Some(s), Some(e)) = (iso(start), iso(end)) else {
                report.skipped_entries += 1;
                continue;
            };
            if end < start {
                report.skipped_entries += 1;
                continue;
            }
            let session = match session.filter(|s| sessions.contains(s)) {
                Some(s) => s,
                None => {
                    let sid = format!("v1-{id}");
                    lines.push(
                        json!({"type":"session","id":sid,"kind":"Stopwatch","started_at":s,"ended_at":e,"outcome":"Completed"})
                            .to_string(),
                    );
                    report.sessions += 1;
                    sid
                }
            };
            entries.push(json!({"type":"entry","task_id":task,"session_id":session,"started_at":s}).to_string());
            entries.push(json!({"type":"entry","task_id":task,"session_id":session,"started_at":s,"ended_at":e}).to_string());
            report.entries += 1;
        }
    }
    lines.extend(entries);
    if lines.is_empty() {
        return Ok(String::new());
    }
    Ok(lines.join("\n") + "\n")
}
