//! Yatt core: one `gpui_kit_block_editor::Document` per column, commands,
//! `TaskId` attrs, `.ydoc` storage and one undo stack for the whole app.
//!
//! No GPUI context is required: `Document` is a plain yrs-backed structure.
//! Everything here must be called from the thread that opened the `Board`;
//! `Board` itself is not `Send`/`Sync` because `Document` is not.

#![forbid(unsafe_code)]

use std::sync::Mutex;
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use gpui_kit_block_editor::{
    FileMediaStore, MediaAttachment, MediaKind, MediaStore,
    BlockSpec, Document, RICH_DOCUMENT_VERSION, RichDocument, RichNode, RichRun, Section,
    SectionKind,
};
use jiff::Timestamp;
use serde_json::Value;

mod blocking;
mod blocks;
pub mod l10n;
mod pages;
mod space_ops;
mod spaces;
pub use blocking::BlockRules;
pub use spaces::{ColumnMeta, Space};
mod timer;
mod timer_space;
mod timelog;

use pages::PageStore;

pub use blocks::md_dialect;

pub use timer::{
    Effect, Mode, Outcome, Phase, SessionKind, Timer, TimerSettings,
};
pub use timelog::{TaskTime, TimeLog};

/// The task-list attr that survives section recreation across columns.
const TASK_ID_ATTR: &str = "task_id";

/// How far the clock may jump (sleep, closed app) before a running timer
/// is cut at the last moment it was seen. v1 default.
const MAX_GAP_MS: i64 = 15_000;

/// A column's id, unique across spaces and also its file name. Interned, so
/// that it stays `Copy`; there are only as many as there are columns.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ColumnId(&'static str);

/// The columns of the main space, which every board has had from the start.
#[allow(non_upper_case_globals)]
impl ColumnId {
    pub const Backlog: ColumnId = ColumnId("backlog");
    pub const InProgress: ColumnId = ColumnId("in_progress");
    pub const Review: ColumnId = ColumnId("review");
    pub const Done: ColumnId = ColumnId("done");

    pub fn new(id: &str) -> Self {
        static IDS: Mutex<Vec<&'static str>> = Mutex::new(Vec::new());
        if let Some(known) = ["backlog", "in_progress", "review", "done"].iter().find(|k| **k == id) {
            return ColumnId(known);
        }
        let mut ids = IDS.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        ColumnId(match ids.iter().find(|known| **known == id) {
            Some(known) => known,
            None => {
                let leaked: &'static str = Box::leak(id.to_owned().into_boxed_str());
                ids.push(leaked);
                leaked
            }
        })
    }

    pub fn file_name(self) -> &'static str {
        self.0
    }
}

/// User-facing board settings, persisted in `settings.json` next to
/// `columns/`. Defaults apply when the file is missing or unreadable.
#[derive(Clone, Copy, Debug)]
pub struct Settings {
    /// Checking a top-level task outside Done moves it (with its subtree)
    /// to the top of Done as one undo step.
    pub auto_move_done: bool,
    /// The column whose top-level tasks are tracked while a timer runs.
    /// Subtasks are not tracked (owner decision).
    pub working_column: ColumnId,
    /// Pomodoro durations, cycle rule and the two auto-starts.
    pub timer: TimerSettings,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            auto_move_done: true,
            working_column: ColumnId::InProgress,
            timer: TimerSettings::default(),
        }
    }
}

/// One task row in a column snapshot. `id` is the `SectionId`; `task_id` is
/// the ULID stored in the content attrs and stable across columns.
#[derive(Clone, Debug)]
pub struct TaskRow {
    pub id: String,
    pub task_id: String,
    pub title: String,
    pub done: bool,
    /// Number of ancestor tasks; top-level tasks have depth 0.
    pub depth: u32,
    /// Nearest ancestor task's `SectionId`, if any.
    pub parent: Option<String>,
    /// Local file paths of the task's images, in order.
    pub images: Vec<String>,
    /// The page has words in it (pictures show on the card by themselves).
    pub has_note: bool,
    /// The due date, `YYYY-MM-DD`.
    pub due: Option<String>,
}

/// One piece of a page body: a paragraph (`block` empty) or the picture block
/// with this id.
#[derive(Clone, Debug)]
pub struct PageItem {
    pub block: String,
    pub text: String,
}

#[derive(Clone, Debug)]
pub enum Command {
    /// Reorder a block on the page of task `id`: before `before`, or last.
    MoveBlock {
        id: String,
        block: String,
        before: Option<String>,
    },
    /// Set the body of the page of task `id`: paragraphs and pictures in
    /// order. A picture left out is removed from the page.
    SetPageContent {
        id: String,
        items: Vec<PageItem>,
    },
    /// The first line of the page joins the title: the new title of task `id`
    /// and what is left of its page, as one undo step.
    MergeUp {
        id: String,
        title: String,
        items: Vec<PageItem>,
    },
    /// Set the done flag; does nothing when it already has this value.
    SetDone {
        id: String,
        done: bool,
    },
    /// One user action, possibly several text edits. Executed as a single
    /// undo step; if any sub-command fails the batch stops with the error and
    /// has no effect on the undo stack (the failed sub-command leaves the
    /// document as it was before it failed).
    Batch {
        commands: Vec<Command>,
    },
    Create {
        column: ColumnId,
        /// Insert after this task; `None` appends at the end. For a subtask
        /// (`parent` set) this is the sibling anchor inside the parent task's
        /// list.
        after: Option<String>,
        /// Parent task whose children receive the new task. `None` = top-level
        /// task of the column.
        parent: Option<String>,
        title: String,
    },
    Rename {
        id: String,
        title: String,
    },
    /// Imports the image file at `path` into `attachments/` and adds it to
    /// the task (a media block inside the task's section). Not allowed in a
    /// batch: the import touches the disk.
    AddImage {
        id: String,
        path: String,
    },
    /// The already imported attachment (what `AddImage` turns into).
    InsertMedia {
        id: String,
        attachment: MediaAttachment,
    },
    /// Adds markdown to the end of the task's page in one undo step:
    /// `![name](/absolute/path)` becomes a picture, the rest paragraphs.
    AppendNote {
        id: String,
        markdown: String,
    },
    /// Removes the image with this asset id from the task.
    RemoveImage {
        id: String,
        asset_id: String,
    },
    /// A table at the end of the page; `markdown` is a pipe table.
    AddTable {
        id: String,
        markdown: String,
    },
    /// New cells for the table block `block`.
    SetTable {
        id: String,
        block: String,
        markdown: String,
    },
    /// The width of a picture or video block on the page; 0 forgets it.
    SetMediaWidth {
        id: String,
        block: String,
        width: u32,
    },
    /// Set or clear the due date of the task (`YYYY-MM-DD`).
    SetDue {
        id: String,
        due: Option<String>,
    },
    Toggle {
        id: String,
    },
    Delete {
        ids: Vec<String>,
    },
    Indent {
        id: String,
    },
    Outdent {
        id: String,
    },
    Move {
        ids: Vec<String>,
        to: ColumnId,
        after: Option<String>,
    },
    /// Used by dragging: puts exactly this task or subtask, with its
    /// subtasks, under `parent` (`None` = top level of `to`), in front of
    /// `before` (`None` = last there).
    Place {
        id: String,
        to: ColumnId,
        parent: Option<String>,
        before: Option<String>,
    },
    /// `Place` of a copy: the task and its subtasks stay where they are.
    /// Pages (notes, pictures) are not copied.
    Duplicate {
        id: String,
        to: ColumnId,
        parent: Option<String>,
        before: Option<String>,
    },
    SetAutoMoveDone {
        enabled: bool,
    },
    SetWorkingColumn {
        column: ColumnId,
    },
    SetTimerSettings {
        settings: TimerSettings,
    },
    TimerStartPause,
    TimerStopwatch,
    TimerStop,
    TimerSkip,
    Undo,
    Redo,
}

#[derive(Debug)]
pub enum CoreError {
    NotFound,
    InvalidMove,
    /// A command was not allowed in the given position (e.g. `Undo`, `Redo`,
    /// `SetAutoMoveDone` or a nested `Batch` inside a `Batch`).
    InvalidCommand,
    Storage(String),
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CoreError::NotFound => write!(f, "task not found"),
            CoreError::InvalidMove => write!(f, "invalid move"),
            CoreError::InvalidCommand => write!(f, "invalid command"),
            CoreError::Storage(message) => write!(f, "storage: {message}"),
        }
    }
}

impl std::error::Error for CoreError {}

/// UI snapshot of the timer at the current clock: what the status bar,
/// the header buttons and the menus need.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TimerSnapshot {
    pub mode: Mode,
    pub phase: Phase,
    pub is_running: bool,
    pub remaining_ms: Option<i64>,
    /// Time accrued in the current session (banked + running), for the
    /// stopwatch status text.
    pub elapsed_ms: i64,
    /// Planned length of the current phase (`None` for the stopwatch and
    /// idle); the progress disc divides remaining by it.
    pub planned_ms: Option<i64>,
    /// The tasks currently tracked (top-level of the working column).
    pub active_task_ids: Vec<String>,
}

/// One `columns_changed` notification, drained by the FFI layer.
#[derive(Clone, Debug)]
pub struct BoardEvent {
    pub columns: Vec<ColumnId>,
    pub version: u64,
    pub origin: Option<u64>,
    /// Set on a timer-only event (empty columns) when the phase ended.
    pub phase_finished: Option<(Phase, Phase)>,
}

/// A cross-column move kept whole so one undo step reverses it. yrs undo
/// managers are per `Document`, so the inverse is replayed manually.
struct MoveRecord {
    from: ColumnId,
    to: ColumnId,
    /// Subtree specs captured at move time, in order. Restoring these on
    /// undo also restores the pre-toggle checkbox state.
    specs: Vec<BlockSpec>,
    /// Specs re-inserted on redo; differ from `specs` when the move was
    /// triggered by `Toggle` (the checked flag is part of the move).
    redo_specs: Vec<BlockSpec>,
    /// Per-spec sibling anchor in the source column for restore.
    anchors_src: Vec<Option<String>>,
    /// Sibling anchor in the target column (`before` of `after`).
    anchor_dst: Option<String>,
    /// SectionIds currently living in `to`.
    live_ids: Vec<String>,
    /// SectionIds living in `from` right after an undo; `Some` only then.
    restored_ids: Option<Vec<String>>,
    /// Whether the tasks currently sit in `to`.
    in_target: bool,
}

/// One block of a task page, for the editor.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PageBlock {
    pub id: String,
    /// `image`, `video`; the block schema adds more.
    pub kind: String,
    pub asset_id: String,
    pub name: String,
    pub path: String,
    /// The text of a textual block; empty for a picture.
    pub text: String,
    /// The width the person gave a picture or a video, in points; 0 when
    /// it was never resized.
    pub width: u32,
}

/// One subtree participating in a cross-column move. `insert` is what lands
/// in the target (may carry a toggled checkbox), `restore` is what undo puts
/// back into the source.
struct MoveItem {
    /// Live `SectionId` in the source document, removed by the move.
    id: String,
    insert: BlockSpec,
    restore: BlockSpec,
    /// Next sibling in the source column at capture time.
    anchor_src: Option<String>,
}

/// One document with its own history: a column or a task page.
#[derive(Clone, Debug, PartialEq, Eq)]
enum DocKey {
    Column(ColumnId),
    Page(String),
}

/// Ops consumed by `Op::Doc`; `Move` records are produced by `move_across`.
enum Op {
    /// The documents changed by a single command, and the pages it sent to
    /// the trash by deleting their tasks.
    Doc { docs: Vec<DocKey>, trashed: Vec<String> },
    Move(MoveRecord),
}

/// The column documents of every space, in board order.
/// Command execution takes `&mut Docs` and `&mut Option<Op>` explicitly, so a
/// batch can validate against private copies without ever swapping the real
/// documents out of the board.
#[derive(Default)]
struct Docs {
    columns: Vec<Column>,
}

struct Column {
    id: ColumnId,
    name: String,
    space: String,
    done: bool,
    document: Document,
}

impl Docs {
    /// Empty documents for the same columns.
    fn blank(&self) -> Docs {
        Docs {
            columns: self
                .columns
                .iter()
                .map(|c| Column {
                    id: c.id,
                    name: c.name.clone(),
                    space: c.space.clone(),
                    done: c.done,
                    document: Document::new(),
                })
                .collect(),
        }
    }

    fn ids(&self) -> Vec<ColumnId> {
        self.columns.iter().map(|c| c.id).collect()
    }

    fn contains(&self, column: ColumnId) -> bool {
        self.columns.iter().any(|c| c.id == column)
    }

    /// Callers pass only columns the board has: ids from outside are checked
    /// in `dispatch` and `snapshot`.
    fn index(&self, column: ColumnId) -> usize {
        self.columns
            .iter()
            .position(|c| c.id == column)
            .expect("a column of this board")
    }

    fn name(&self, column: ColumnId) -> &str {
        &self.columns[self.index(column)].name
    }

    /// Where ticked tasks of `column`'s space go.
    fn done_for(&self, column: ColumnId) -> Option<ColumnId> {
        let space = &self.columns[self.index(column)].space;
        self.columns.iter().find(|c| c.done && &c.space == space).map(|c| c.id)
    }

    fn get(&self, column: ColumnId) -> &Document {
        &self.columns[self.index(column)].document
    }

    fn get_mut(&mut self, column: ColumnId) -> &mut Document {
        let index = self.index(column);
        &mut self.columns[index].document
    }
}

impl Op {
    fn doc(columns: &[ColumnId]) -> Self {
        Op::Doc {
            docs: columns.iter().copied().map(DocKey::Column).collect(),
            trashed: Vec::new(),
        }
    }
}

/// Commands a `Batch` may contain: only ones that mutate documents. `Undo`,
/// `Redo`, `SetAutoMoveDone` and a nested `Batch` are rejected.
fn is_batch_command(command: &Command) -> bool {
    matches!(
        command,
        Command::Create { .. }
            | Command::Rename { .. }
            | Command::SetDue { .. }
            | Command::Toggle { .. }
            | Command::Delete { .. }
            | Command::Indent { .. }
            | Command::Outdent { .. }
            | Command::Move { .. }
            | Command::Place { .. }
            | Command::Duplicate { .. }
    )
}

/// The whole board state. One per thread; see the module docs.
pub struct Board {
    root: PathBuf,
    dir: PathBuf,
    /// Image files, UUID-named, under `attachments/`.
    media: FileMediaStore,
    docs: Docs,
    pages: PageStore,
    spaces: spaces::Spaces,
    viewed: String,
    timer_space: String,
    dirty: Vec<bool>,
    settings: Settings,
    /// The state machine (ported from v1). Its `settings` copy is refreshed
    /// from `settings.json` whenever `SetTimerSettings` arrives.
    timer: Timer,
    /// The time log (`timelog.jsonl`), written by the timer effects.
    timelog: TimeLog,
    /// Test hook: overrides the clock with a fixed `Timestamp`. `None` uses
    /// the real system clock.
    now_override: Option<Timestamp>,
    /// Second of the last `timer.json` save, for the periodic save while
    /// the timer runs.
    last_timer_save: i64,
    undo_ops: Vec<Op>,
    redo_ops: Vec<Op>,
    events: Vec<BoardEvent>,
    version: u64,
    next_command: u64,
    /// Set by `move_across`; consumed by the `Move` dispatch arm.
    pending_op: Option<Op>,
}

impl Board {
    /// Open (or create) the board under `data_dir`. Loads every column's
    /// `.ydoc` through `apply_update`; never through JSON or Markdown.
    pub fn open(data_dir: &Path) -> Result<Self, CoreError> {
        let spaces = spaces::open(data_dir).map_err(storage)?;
        let columns_dir = spaces::columns_dir(data_dir, spaces::MAIN_SPACE);
        fs::create_dir_all(&columns_dir).map_err(storage)?;

        let mut columns = Vec::new();
        for space in &spaces.spaces {
            let dir = spaces::columns_dir(data_dir, &space.id);
            fs::create_dir_all(&dir).map_err(storage)?;
            for meta in &space.columns {
                let mut document = Document::new();
                match fs::read(dir.join(format!("{}.ydoc", meta.id))) {
                    Ok(bytes) => document
                        .apply_update(&bytes)
                        .map_err(|error| CoreError::Storage(error.to_string()))?,
                    Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                    Err(error) => return Err(storage(error)),
                }
                columns.push(Column {
                    id: ColumnId::new(&meta.id),
                    name: meta.name.clone(),
                    space: space.id.clone(),
                    done: meta.done,
                    document,
                });
            }
        }

        let settings = load_settings(&data_dir.join("settings.json"));
        // `timer.json` holds the phase state; its settings copy is
        // superseded by the source of truth in `settings.json`.
        let mut timer = load_timer_file(data_dir).unwrap_or_default();
        timer.settings = settings.timer;
        let timelog = TimeLog::open(data_dir).map_err(|error| CoreError::Storage(error.to_string()))?;

        let mut board = Self {
            dirty: vec![false; columns.len()],
            docs: Docs { columns },
            spaces,
            viewed: spaces::MAIN_SPACE.into(),
            timer_space: spaces::MAIN_SPACE.into(),
            pages: PageStore::open(data_dir).map_err(storage)?,
            root: data_dir.to_path_buf(),
            dir: columns_dir,
            media: FileMediaStore::new(data_dir.join("attachments")),
            settings,
            timer,
            timelog,
            now_override: None,
            last_timer_save: 0,
            undo_ops: Vec::new(),
            redo_ops: Vec::new(),
            events: Vec::new(),
            version: 0,
            next_command: 0,
            pending_op: None,
        };
        board.migrate_images()?;
        // The first space may be gone: look at one that is there.
        if !board.spaces.spaces.iter().any(|s| s.id == board.viewed) {
            let first = board.spaces.spaces.first().map(|s| s.id.clone()).unwrap_or_default();
            board.load_timer(&first)?;
            board.viewed = first;
        }
        // The space whose timer was loaded at the last quit.
        if let Some(space) = saved_timer_space(data_dir) {
            if board.spaces.spaces.iter().any(|s| s.id == space) {
                board.load_timer(&space)?;
                board.viewed = space;
            }
        }
        Ok(board)
    }

    /// Pictures used to live inside the task's section of the column
    /// document; move them into task pages (once, after a backup of
    /// `columns/`). Safe to repeat: a picture already in the page is only
    /// removed from the column.
    fn migrate_images(&mut self) -> Result<(), CoreError> {
        let mut found: Vec<(ColumnId, String)> = Vec::new();
        for column in self.docs.ids() {
            let document = self.docs.get(column);
            for section in document.sections() {
                if section.kind.is_list_item() && !media_under(document, Some(&section.id)).is_empty() {
                    found.push((column, section.id));
                }
            }
        }
        if found.is_empty() {
            return Ok(());
        }
        let backup = self
            .root
            .join("backup")
            .join(format!("pre-pages-{}", Timestamp::now().as_second()));
        fs::create_dir_all(&backup).map_err(storage)?;
        for entry in fs::read_dir(&self.dir).map_err(storage)? {
            let path = entry.map_err(storage)?.path();
            if let (true, Some(name)) = (path.is_file(), path.file_name()) {
                fs::copy(&path, backup.join(name)).map_err(storage)?;
            }
        }
        for (column, id) in &found {
            ensure_task_ids(self.docs.get_mut(*column));
            let section = find_section(self.docs.get(*column), id).ok_or(CoreError::NotFound)?;
            let task_id = task_id_of(&section.content).ok_or(CoreError::NotFound)?;
            for (_, attachment) in media_under(self.docs.get(*column), Some(id)) {
                let page = self.pages.edit(&task_id);
                if !page_media(page).iter().any(|(_, a)| a.asset_id == attachment.asset_id) {
                    insert_media(page, &attachment)?;
                }
            }
        }
        // Pages reach the disk before the columns lose the pictures.
        self.pages.flush().map_err(storage)?;
        for (column, id) in found {
            let document = self.docs.get_mut(column);
            for (section, _) in media_under(document, Some(&id)) {
                document.remove_section(&section.id).map_err(invalid)?;
            }
            document.stop_capturing();
            let index = self.docs.index(column);
            self.dirty[index] = true;
        }
        self.flush()
    }

    fn knows_columns(&self, command: &Command) -> bool {
        match command {
            Command::Create { column, .. } | Command::SetWorkingColumn { column } => {
                self.docs.contains(*column)
            }
            Command::Move { to, .. }
            | Command::Place { to, .. }
            | Command::Duplicate { to, .. } => self.docs.contains(*to),
            Command::Batch { commands } => commands.iter().all(|c| self.knows_columns(c)),
            _ => true,
        }
    }

    /// Every space with its columns, in order.
    pub fn spaces(&self) -> &[Space] {
        &self.spaces.spaces
    }

    /// Current settings snapshot.
    pub fn settings(&self) -> Settings {
        self.settings
    }

    /// All tasks of a column in display order.
    pub fn snapshot(&self, column: ColumnId) -> Vec<TaskRow> {
        if !self.docs.contains(column) {
            return Vec::new();
        }
        task_rows(self.docs.get(column), &self.media, &self.pages)
    }

    /// The task `id` and all its descendants, in document order.
    pub fn subtree(&self, id: &str) -> Vec<TaskRow> {
        for column in self.docs.ids() {
            let rows = self.snapshot(column);
            if let Some(start) = rows.iter().position(|row| row.id == id) {
                let depth = rows[start].depth;
                let end = rows[start + 1..]
                    .iter()
                    .position(|row| row.depth <= depth)
                    .map_or(rows.len(), |offset| start + 1 + offset);
                return rows[start..end].to_vec();
            }
        }
        Vec::new()
    }

    /// The blocks of the page of task `id`, in order. `id` is the task's
    /// section or its `TaskId`: the latter is found at once, the former by
    /// reading every column, which a list of many tasks cannot afford.
    pub fn page(&self, id: &str) -> Vec<PageBlock> {
        let page = self.pages.get(id).or_else(|| {
            let (_, section) = Self::locate(&self.docs, id).ok()?;
            task_id_of(&section.content).and_then(|t| self.pages.get(&t))
        });
        let Some(page) = page else {
            return Vec::new();
        };
        page.children(None)
            .into_iter()
            .filter_map(|section| self.page_block(page, section))
            .collect()
    }

    /// One root section of a page as a block of the schema.
    fn page_block(&self, page: &Document, section: Section) -> Option<PageBlock> {
        let mut block = PageBlock {
            id: section.id.clone(),
            kind: String::new(),
            asset_id: String::new(),
            name: String::new(),
            path: String::new(),
            text: String::new(),
            width: 0,
        };
        let named = section.content.blocks.iter().find_map(|node| {
            node.attrs.get(blocks::KIND_ATTR).and_then(Value::as_str)
        });
        if let Ok(Some(attachment)) = MediaAttachment::from_content(&section.content) {
            block.kind = if attachment.kind == MediaKind::Video { "video" } else { "image" }.into();
            block.width = section
                .content
                .blocks
                .first()
                .and_then(|node| node.attrs.get(WIDTH_ATTR))
                .and_then(Value::as_u64)
                .unwrap_or(0) as u32;
            block.path = self.media.local_path(&attachment).ok()?.to_string_lossy().into_owned();
            block.asset_id = attachment.asset_id;
            block.name = attachment.file_name;
        } else if section.kind == SectionKind::Quote {
            block.kind = named.unwrap_or("quote").into();
            block.text = page
                .children(Some(&section.id))
                .iter()
                .map(|child| child.content.plain_text())
                .collect::<Vec<_>>()
                .join("\n");
        } else {
            block.kind = named.unwrap_or("paragraph").into();
            block.text = section.content.plain_text();
        }
        Some(block)
    }

    /// Markdown of one task: title, state, subtasks (linking their pages) and
    /// page blocks. `with_ids` marks blocks and tasks for an agent.
    pub fn task_markdown(&self, id: &str, with_ids: bool) -> Option<String> {
        let column = Self::locate(&self.docs, id).ok()?.0;
        let rows = self.subtree(id);
        let task = rows.first()?;
        let mark = |kind: &str, id: &str| {
            if with_ids { format!(" <!-- {kind}:{id} -->") } else { String::new() }
        };
        let state = if task.done { "Выполнена" } else { "Не выполнена" };
        let mut out = format!(
            "# {}{}\nКолонка: {} · {state}\n",
            task.title,
            mark("task", &task.id),
            self.docs.name(column),
        );
        if rows.len() > 1 {
            out.push('\n');
        }
        for row in &rows[1..] {
            let indent = "  ".repeat((row.depth - task.depth - 1) as usize);
            let check = if row.done { "x" } else { " " };
            out.push_str(&format!("{indent}- [{check}] {}", row.title));
            if self.pages.get(&row.task_id).is_some_and(|p| !p.sections().is_empty()) {
                out.push_str(&format!(" → tasks/{}.md", row.task_id));
            }
            out.push_str(&mark("task", &row.id));
            out.push('\n');
        }
        let blocks = self.page(id);
        if !blocks.is_empty() {
            out.push('\n');
        }
        for block in blocks {
            out.push_str(&blocks::to_markdown(&block));
            out.push_str(&mark("b", &block.id));
            out.push('\n');
        }
        Some(out)
    }

    /// The readable copy of a column: every task, pictures under each.
    fn column_markdown(&self, column: ColumnId) -> String {
        let mut out = String::new();
        for row in self.snapshot(column) {
            let indent = "  ".repeat(row.depth as usize);
            let check = if row.done { "x" } else { " " };
            out.push_str(&format!("{indent}- [{check}] {}\n", row.title));
            for block in self.page(&row.id) {
                for line in blocks::to_markdown(&block).lines() {
                    // This copy lies deeper than a page's: `spaces/<id>/columns/`.
                    let line = line.replace("](../attachments/", "](../../../attachments/");
                    out.push_str(&format!("{indent}  {line}\n"));
                }
            }
        }
        out
    }

    /// Removes the pages of `tasks`, and the pictures no other page holds.
    fn purge_pages(&mut self, tasks: &[String]) -> Result<(), CoreError> {
        let mut pictures = Vec::new();
        for task in tasks {
            if let Some(page) = self.pages.get(task) {
                pictures.extend(page_media(page).into_iter().map(|(_, a)| a));
            }
            self.pages.purge(task).map_err(storage)?;
        }
        let kept: HashSet<String> = self
            .pages
            .all()
            .flat_map(|page| page_media(page))
            .map(|(_, a)| a.asset_id)
            .collect();
        for picture in pictures.iter().filter(|p| !kept.contains(&p.asset_id)) {
            if let Ok(path) = self.media.local_path(picture) {
                match fs::remove_file(path) {
                    Err(error) if error.kind() != io::ErrorKind::NotFound => return Err(storage(error)),
                    _ => {}
                }
            }
        }
        Ok(())
    }

    /// `tasks/<TaskId>.md` for every task with a page; copies of tasks that
    /// lost their page are removed. Written only when the text changes.
    fn write_task_copies(&self) -> Result<(), CoreError> {
        let dir = self.root.join("tasks");
        let mut live = HashSet::new();
        for column in self.docs.ids() {
            for row in self.snapshot(column) {
                if !self.pages.get(&row.task_id).is_some_and(|p| !p.sections().is_empty()) {
                    continue;
                }
                let Some(text) = self.task_markdown(&row.id, false) else {
                    continue;
                };
                let name = format!("{}.md", row.task_id);
                let path = dir.join(&name);
                if fs::read_to_string(&path).ok().as_deref() != Some(text.as_str()) {
                    fs::create_dir_all(&dir).map_err(storage)?;
                    fs::write(&path, text).map_err(storage)?;
                }
                live.insert(name);
            }
        }
        for entry in fs::read_dir(&dir).into_iter().flatten().flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.ends_with(".md") && !live.contains(&name) {
                fs::remove_file(entry.path()).map_err(storage)?;
            }
        }
        Ok(())
    }

    /// Whether the shared history stack has something to undo. Timer and
    /// settings changes never enter the stack (only `after_mutation` ops).
    pub fn can_undo(&self) -> bool {
        !self.undo_ops.is_empty()
    }

    /// Whether the shared history stack has something to redo.
    pub fn can_redo(&self) -> bool {
        !self.redo_ops.is_empty()
    }

    /// Direct child tasks of `id`, in order. Searches every column.
    pub fn children(&self, id: &str) -> Vec<TaskRow> {
        let mut rows = Vec::new();
        for document in self.docs.columns.iter().map(|c| &c.document) {
            for row in task_rows(document, &self.media, &self.pages) {
                if row.parent.as_deref() == Some(id) {
                    rows.push(row);
                }
            }
        }
        rows
    }

    /// Apply one command. Returns the command id echoed back in events.
    /// Mutations mark the touched columns dirty; `flush` persists them.
    pub fn dispatch(&mut self, command: Command) -> Result<u64, CoreError> {
        if !self.knows_columns(&command) {
            return Err(CoreError::NotFound);
        }
        let command = match command {
            Command::AddImage { id, path } => {
                let attachment = self.import_picture(&path)?;
                Command::InsertMedia { id, attachment }
            }
            Command::SetDone { id, done } => {
                let (_, section) = Self::locate(&self.docs, &id)?;
                let SectionKind::ListItem { checked } = section.kind else {
                    return Err(CoreError::InvalidMove);
                };
                if checked.unwrap_or(false) == done {
                    return Ok(self.next_id());
                }
                Command::Toggle { id }
            }
            other => other,
        };
        let command_id = self.next_id();
        let mut open = Vec::new();
        match &command {
            Command::Batch { commands } => {
                self.dispatch_batch(commands, command_id)?;
            }
            Command::Undo => {
                self.undo(command_id)?;
            }
            Command::Redo => {
                self.redo(command_id)?;
            }
            Command::Move { ids, to, .. } => {
                if ids.is_empty() {
                    return Ok(command_id);
                }
                // Owner 2026-12-12: a move of a subtask moves its whole
                // top-level task with the subtree — normalize every id to
                // its root task and dedupe, preserving order (a multi-select
                // may contain a parent and its own subtasks).
                let mut roots: Vec<String> = Vec::with_capacity(ids.len());
                for id in ids {
                    let root = Self::locate(&self.docs, id)
                        .ok()
                        .and_then(|(column, _)| root_task_id(self.docs.get(column), id))
                        .ok_or(CoreError::InvalidMove)?;
                    if !roots.contains(&root) {
                        roots.push(root);
                    }
                }
                let ids = &roots;
                let (from, _) = Self::locate(&self.docs, &ids[0])?;
                for id in &ids[1..] {
                    let (column, _) = Self::locate(&self.docs, id)?;
                    if column != from {
                        return Err(CoreError::InvalidMove);
                    }
                }
                let before = match &command {
                    Command::Move { after: Some(after), .. } => next_sibling(self.docs.get(*to), after)?,
                    _ => None,
                };
                if before.as_ref().is_some_and(|b| ids.contains(b)) {
                    return Ok(command_id);
                }
                let moved_columns = if from == *to {
                    Self::move_within(&mut self.docs, from, ids, before.as_deref())?;
                    vec![from]
                } else {
                    Self::move_across(
                        &mut self.docs,
                        &mut self.pending_op,
                        from,
                        *to,
                        ids,
                        before.as_deref(),
                    )?
                };
                // `move_within` produced a doc-level change; `move_across`
                // produced a manual record. Rebuild the op for the log.
                let op = self
                    .pending_op
                    .take()
                    .unwrap_or_else(|| Op::doc(&moved_columns));
                self.after_mutation(command_id, &moved_columns, op)?;
            }
            Command::Place { id, to, parent, before } => {
                let columns = self.place(id, *to, parent.as_deref(), before.as_deref())?;
                self.after_mutation(command_id, &columns, Op::doc(&columns))?;
            }
            Command::SetAutoMoveDone { enabled } => {
                if self.settings.auto_move_done != *enabled {
                    self.settings.auto_move_done = *enabled;
                    self.save_settings()?;
                }
            }
            Command::SetWorkingColumn { column } => {
                // The column's space counts it from now on.
                let mut spaces = self.spaces.clone();
                self.choose_timer_columns(&mut spaces);
                for space in &mut spaces.spaces {
                    if let Some(meta) = space.columns.iter_mut().find(|c| c.id == column.file_name()) {
                        meta.timer = Some(true);
                        space.tracked = Some(meta.id.clone());
                    }
                }
                if spaces != self.spaces {
                    spaces::save(&self.root, &spaces)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                    self.spaces = spaces;
                }
                if self.settings.working_column != *column {
                    self.settings.working_column = *column;
                    self.save_settings()?;
                }
                // The tracked task set may change with the working column.
                self.sync_active()?;
            }
            Command::SetTimerSettings { settings } => {
                let settings = Self::clamp_timer_settings(*settings);
                // Each space keeps durations of its own; the main one's
                // live in `settings.json`.
                self.activate_viewed_timer()?;
                if self.timer_space == spaces::MAIN_SPACE {
                    self.settings.timer = settings;
                }
                self.timer.settings = settings;
                self.save_timer_state()?;
                self.save_settings()?;
            }
            // Turned into `InsertMedia` before this match.
            Command::AddImage { .. } => return Err(CoreError::InvalidCommand),
            Command::TimerStartPause => {
                self.activate_viewed_timer()?;
                let now = self.now();
                let fx = if self.timer.is_running() {
                    self.timer.pause(now)
                } else if self.timer.phase == Phase::Idle {
                    self.timer.start(Mode::Pomodoro, now)
                } else {
                    self.timer.resume(now)
                };
                if !fx.is_empty() {
                    self.apply_timer_fx(fx, Some(command_id))?;
                }
            }
            Command::TimerStopwatch => {
                self.activate_viewed_timer()?;
                let now = self.now();
                let fx = if self.timer.phase == Phase::Idle {
                    self.timer.start(Mode::Stopwatch, now)
                } else {
                    Vec::new()
                };
                if !fx.is_empty() {
                    self.apply_timer_fx(fx, Some(command_id))?;
                }
            }
            Command::TimerStop => {
                self.activate_viewed_timer()?;
                let now = self.now();
                let fx = self.timer.stop(now);
                if !fx.is_empty() {
                    self.apply_timer_fx(fx, Some(command_id))?;
                }
            }
            Command::TimerSkip => {
                self.activate_viewed_timer()?;
                let now = self.now();
                let fx = self.timer.skip(now);
                if !fx.is_empty() {
                    self.apply_timer_fx(fx, Some(command_id))?;
                }
            }
            Command::InsertMedia { id, attachment } => {
                self.edit_page(command_id, id, |page| insert_media(page, attachment))?;
            }
            Command::AppendNote { id, markdown } => {
                // Every file is imported before the page changes: a bad one
                // leaves the note as it was.
                let parts = note_parts(markdown)
                    .into_iter()
                    .map(|part| match part {
                        NotePart::Text(text) => Ok((Some(text), None)),
                        NotePart::Image(path) => {
                            self.import_picture(&path).map(|attachment| (None, Some(attachment)))
                        }
                    })
                    .collect::<Result<Vec<_>, CoreError>>()?;
                self.edit_page(command_id, id, |page| {
                    for (text, attachment) in &parts {
                        if let Some(attachment) = attachment {
                            insert_media(page, attachment)?;
                        } else if let Some(text) = text {
                            if blocks::is_table(text) {
                                insert_table(page, text)?;
                                continue;
                            }
                            insert_paragraph(page, text)?;
                        }
                    }
                    Ok(())
                })?;
            }
            Command::AddTable { id, markdown } => {
                if !blocks::is_table(markdown) {
                    return Err(CoreError::InvalidCommand);
                }
                self.edit_page(command_id, id, |page| insert_table(page, markdown))?;
            }
            Command::SetTable { id, block, markdown } => {
                if !blocks::is_table(markdown) {
                    return Err(CoreError::InvalidCommand);
                }
                self.edit_page(command_id, id, |page| set_table(page, block, markdown))?;
            }
            Command::RemoveImage { id, asset_id } => {
                self.edit_page(command_id, id, |page| remove_media(page, asset_id))?;
            }
            Command::SetMediaWidth { id, block, width } => {
                self.edit_page(command_id, id, |page| set_media_width(page, block, *width))?;
            }
            Command::SetPageContent { id, items } => {
                self.edit_page(command_id, id, |page| set_page_content(page, items))?;
            }
            Command::MoveBlock { id, block, before } => {
                self.edit_page(command_id, id, |page| {
                    page.move_section(block, before.as_deref()).map_err(invalid)
                })?;
            }
            Command::MergeUp { id, title, items } => {
                let (column, section) = Self::locate(&self.docs, id)?;
                let task_id = task_id_of(&section.content).ok_or(CoreError::NotFound)?;
                let page = self.pages.edit(&task_id);
                page.stop_capturing();
                page.begin_history_group();
                let result = set_page_content(page, items);
                page.end_history_group();
                result?;
                let doc = self.docs.get_mut(column);
                doc.stop_capturing();
                doc.begin_history_group();
                let renamed = rename(doc, id, title);
                doc.end_history_group();
                renamed?;
                let op = Op::Doc {
                    docs: vec![DocKey::Page(task_id), DocKey::Column(column)],
                    trashed: Vec::new(),
                };
                self.after_mutation(command_id, &[column], op)?;
            }
            // Turned into `Toggle` before this match.
            Command::SetDone { .. } => return Err(CoreError::InvalidCommand),
            Command::Create { .. }
            | Command::Rename { .. }
            | Command::SetDue { .. }
            | Command::Toggle { .. }
            | Command::Delete { .. }
            | Command::Indent { .. }
            | Command::Outdent { .. }
            | Command::Duplicate { .. } => {
                let doomed = self.doomed_pages(std::slice::from_ref(&command));
                let mut made = Vec::new();
                let columns = Self::run(
                    &mut self.docs,
                    &mut self.pending_op,
                    self.settings,
                    &command,
                    &mut open,
                    &mut made,
                )?;
                self.copy_pages(&made)?;
                Self::close_groups(&mut self.docs, &mut open, &columns);
                let op = self
                    .pending_op
                    .take()
                    .unwrap_or_else(|| Op::doc(&columns));
                let op = self.trash_pages(op, doomed);
                self.after_mutation(command_id, &columns, op)?;
            }
        }
        Ok(command_id)
    }

    /// Copies a picture or a video into `attachments/`; anything else is
    /// refused.
    fn import_picture(&self, path: &str) -> Result<MediaAttachment, CoreError> {
        let attachment = self.media.import_file(Path::new(path), None).map_err(invalid)?;
        // Only the video formats macOS can play.
        if attachment.kind == MediaKind::Image
            || matches!(attachment.mime_type.as_str(), "video/mp4" | "video/quicktime")
        {
            return Ok(attachment);
        }
        if let Ok(copy) = self.media.local_path(&attachment) {
            let _ = fs::remove_file(copy);
        }
        Err(CoreError::InvalidCommand)
    }

    /// A copy takes the note and pictures of its original with it. Undo
    /// leaves the page lying, so redo finds it.
    fn copy_pages(&mut self, made: &[(String, String)]) -> Result<(), CoreError> {
        for (from, to) in made {
            let Some(state) = self.pages.get(from).map(Document::encode_state) else {
                continue;
            };
            self.pages.edit(to).apply_update(&state).map_err(|e| storage(io::Error::other(e.to_string())))?;
        }
        Ok(())
    }

    /// Change the page of task `id` as one undo step.
    fn edit_page(
        &mut self,
        command_id: u64,
        id: &str,
        change: impl FnOnce(&mut Document) -> Result<(), CoreError>,
    ) -> Result<(), CoreError> {
        let (column, section) = Self::locate(&self.docs, id)?;
        if !section.kind.is_list_item() {
            return Err(CoreError::InvalidMove);
        }
        let task_id = task_id_of(&section.content).ok_or(CoreError::NotFound)?;
        let page = self.pages.edit(&task_id);
        page.stop_capturing();
        page.begin_history_group();
        let result = change(page);
        page.end_history_group();
        result?;
        let op = Op::Doc { docs: vec![DocKey::Page(task_id)], trashed: Vec::new() };
        self.after_mutation(command_id, &[column], op)
    }

    /// Task ids of the pages the `Delete`s in `commands` will orphan.
    fn doomed_pages(&self, commands: &[Command]) -> Vec<String> {
        let mut doomed = Vec::new();
        for command in commands {
            let Command::Delete { ids } = command else {
                continue;
            };
            for id in ids {
                if let Ok((_, section)) = Self::locate(&self.docs, id)
                    && let Some(task_id) = task_id_of(&section.content)
                    && self.pages.get(&task_id).is_some()
                {
                    doomed.push(task_id);
                }
            }
        }
        doomed
    }

    fn trash_pages(&mut self, op: Op, doomed: Vec<String>) -> Op {
        match op {
            Op::Doc { docs, mut trashed } => {
                for task_id in doomed {
                    if self.pages.trash(&task_id) {
                        trashed.push(task_id);
                    }
                }
                Op::Doc { docs, trashed }
            }
            other => other,
        }
    }

    /// The column holding the task with this `TaskId`.
    fn column_of_task(&self, task_id: &str) -> Option<ColumnId> {
        self.docs.ids().into_iter().find(|column| {
            self.docs
                .get(*column)
                .sections()
                .iter()
                .any(|section| task_id_of(&section.content).as_deref() == Some(task_id))
        })
    }

    /// Columns to report for an op: the changed ones and the owners of the
    /// changed pages (their previews moved).
    fn op_columns(&self, docs: &[DocKey]) -> Vec<ColumnId> {
        let mut columns: Vec<ColumnId> = docs
            .iter()
            .filter_map(|key| match key {
                DocKey::Column(column) => Some(*column),
                DocKey::Page(task_id) => self.column_of_task(task_id),
            })
            .collect();
        columns.sort_by_key(|c| docs_index(&self.docs, *c));
        columns.dedup();
        columns
    }

    /// `Command::Batch` over a slice of commands: one undo step over all of
    /// them. Sub-commands open one history group per affected document through
    /// the shared `open` set; the outermost close ends the batch's group.
    fn dispatch_batch(
        &mut self,
        commands: &[Command],
        command_id: u64,
    ) -> Result<u64, CoreError> {
        if commands.is_empty() {
            return Ok(command_id);
        }
        // Only mutating commands may appear inside a batch. Undo/Redo/settings
        // and nested batches are rejected before anything is touched.
        if commands.iter().any(|command| !is_batch_command(command)) {
            return Err(CoreError::InvalidCommand);
        }
        // Validation pass: run the whole batch against private copies of the
        // column documents. Only when every sub-command succeeds do we run it
        // for real, inside one history group; the real documents and their
        // undo/redo history are never swapped or touched by a failed batch.
        //
        // Only the documents the batch actually names are copied: the
        // touched set is static (every batch command carries its column or
        // task ids, and `run` touches nothing else), and copying all four
        // documents cost ~40 ms per split at 500 rows (stress spike 2d).
        let touched = self.batch_columns(commands)?;
        let mut copies = self.docs.blank();
        for column in touched {
            let bytes = self.docs.get(column).encode_state();
            copies
                .get_mut(column)
                .apply_update(&bytes)
                .map_err(|error| CoreError::Storage(error.to_string()))?;
        }
        let mut validation_pending = None;
        Self::run_batch(
            &mut copies,
            &mut validation_pending,
            self.settings,
            commands,
            &mut Vec::new(),
            &mut Vec::new(),
        )?;

        let doomed = self.doomed_pages(commands);
        // Commit pass: one history group over all sub-commands of the batch.
        let mut open = Vec::new();
        let mut made = Vec::new();
        let columns = Self::run_batch(
            &mut self.docs,
            &mut self.pending_op,
            self.settings,
            commands,
            &mut open,
            &mut made,
        )?;
        self.copy_pages(&made)?;
        let mut columns = columns;
        columns.sort_by_key(|c| docs_index(&self.docs, *c));
        columns.dedup();
        Self::close_groups(&mut self.docs, &mut open, &columns);
        // The batch records one doc-level undo entry over every touched column;
        // any per-command move marker is irrelevant here.
        self.pending_op = None;
        let op = self.trash_pages(Op::doc(&columns), doomed);
        self.after_mutation(command_id, &columns, op)?;
        Ok(command_id)
    }

    /// Columns a batch will touch, derived statically from its commands.
    /// Every batch command names its column explicitly or through task ids,
    /// and `run` touches nothing else, so this set is exact. A missing task
    /// id fails with the same `CoreError` the batch itself would produce
    /// (its first sub-command with that id fails identically).
    ///
    /// Ids created by earlier sub-commands cannot appear here: `Create`
    /// generates its `SectionId` internally, so a caller never knows it.
    fn batch_columns(&self, commands: &[Command]) -> Result<Vec<ColumnId>, CoreError> {
        let mut columns = Vec::new();
        for command in commands {
            match command {
                Command::Create { column, .. } => columns.push(*column),
                Command::Rename { id, .. }
                | Command::SetDue { id, .. }
                | Command::Toggle { id }
                | Command::Indent { id }
                | Command::Outdent { id } => {
                    let (column, section) = Self::locate(&self.docs, id)?;
                    columns.push(column);
                    // Toggle mirrors `run`: with `auto_move_done` an undone
                    // top-level task outside Done moves its subtree there,
                    // so the Done copy must exist for validation.
                    if let Command::Toggle { .. } = command {
                        let done = match section.kind {
                            SectionKind::ListItem { checked } => checked.unwrap_or(false),
                            _ => return Err(CoreError::InvalidMove),
                        };
                        if !done
                            && self.settings.auto_move_done
                            && self.docs.done_for(column).is_some_and(|to| to != column)
                            && !has_task_ancestor(self.docs.get(column), &section)
                        {
                            columns.extend(self.docs.done_for(column));
                        }
                    }
                }
                // Images live in task pages, never inside a batch.
                Command::AddImage { .. }
                | Command::InsertMedia { .. }
                | Command::AppendNote { .. }
                | Command::RemoveImage { .. }
                | Command::SetMediaWidth { .. }
                | Command::AddTable { .. }
                | Command::SetTable { .. }
                | Command::MoveBlock { .. }
                | Command::SetPageContent { .. }
                | Command::MergeUp { .. }
                | Command::SetDone { .. } => return Err(CoreError::InvalidCommand),
                Command::Delete { ids } => {
                    for id in ids {
                        columns.push(Self::locate(&self.docs, id)?.0);
                    }
                }
                Command::Place { id, to, .. } | Command::Duplicate { id, to, .. } => {
                    columns.push(Self::locate(&self.docs, id)?.0);
                    columns.push(*to);
                }
                Command::Move { ids, to, .. } => {
                    // `run` with empty ids is a no-op.
                    for id in ids {
                        columns.push(Self::locate(&self.docs, id)?.0);
                    }
                    if !ids.is_empty() {
                        columns.push(*to);
                    }
                }
                Command::Batch { .. } | Command::SetAutoMoveDone { .. } | Command::Undo
                | Command::Redo
                | Command::SetWorkingColumn { .. }
                | Command::SetTimerSettings { .. }
                | Command::TimerStartPause
                | Command::TimerStopwatch
                | Command::TimerStop
                | Command::TimerSkip => {
                    // Rejected by `is_batch_command` before this runs.
                    return Err(CoreError::InvalidCommand);
                }
            }
        }
        columns.sort_by_key(|c| docs_index(&self.docs, *c));
        columns.dedup();
        Ok(columns)
    }

    /// Run every sub-command of a batch against `docs`, accumulating the
    /// touched columns.
    fn run_batch(        docs: &mut Docs,
        pending: &mut Option<Op>,
        settings: Settings,
        commands: &[Command],
        open: &mut Vec<ColumnId>,
        copies: &mut Vec<(String, String)>,
    ) -> Result<Vec<ColumnId>, CoreError> {
        let mut columns: Vec<ColumnId> = Vec::new();
        for command in commands {
            columns.extend(Self::run(docs, pending, settings, command, open, copies)?);
        }
        Ok(columns)
    }

    /// Close the history group opened for a column through `open`, if any.
    /// Called once per standalone command (via `dispatch`) or once per batch
    /// (after all of its sub-commands have run).
    fn close_groups(docs: &mut Docs, open: &mut Vec<ColumnId>, columns: &[ColumnId]) {
        for column in columns {
            if open.contains(column) {
                docs.get_mut(*column).end_history_group();
                open.retain(|c| c != column);
            }
        }
    }

    /// Execute one mutating command, opening a history group on first touch
    /// of each affected document through `open`. The caller closes groups via
    /// `close_groups`. Returns the columns the command touched.
    fn run(
        docs: &mut Docs,
        pending: &mut Option<Op>,
        settings: Settings,
        command: &Command,
        open: &mut Vec<ColumnId>,
        copies: &mut Vec<(String, String)>,
    ) -> Result<Vec<ColumnId>, CoreError> {
        match command {
            Command::Create { column, after, parent, title } => {
                let column = *column;
                let touched = vec![column];
                {
                    let doc = docs.get_mut(column);
                    doc.stop_capturing();
                    let needs_group = !open.contains(&column);
                    if needs_group {
                        open.push(column);
                        doc.begin_history_group();
                    }
                    let list = match parent {
                        Some(parent_id) => task_list_id(doc, parent_id)?,
                        None => ensure_root_list(doc)?,
                    };
                    check_sibling(doc, &list, after.as_deref())?;
                    let spec = task_spec(title);
                    let before = match after {
                        Some(id) => next_sibling(doc, id)?,
                        // No anchor means "first": the first subtask of
                        // `parent`, or the first top-level task of the
                        // column. Owner 2026-12-12 (фаза 4d): the Backlog
                        // placeholder is the column's first line, and a task
                        // typed into it appears right below it — at the top.
                        None => doc
                            .children(Some(&list))
                            .first()
                            .map(|section| section.id.clone()),
                    };
                    doc.insert_block(Some(&list), before.as_deref(), &spec).map_err(invalid)?;
                }
                Ok(touched)
            }
            Command::Rename { id, title } => {
                let (column, _) = Self::locate(docs, id)?;
                let touched = vec![column];
                {
                    let doc = docs.get_mut(column);
                    doc.stop_capturing();
                    let needs_group = !open.contains(&column);
                    if needs_group {
                        open.push(column);
                        doc.begin_history_group();
                    }
                    rename(doc, id, title)?;
                }
                Ok(touched)
            }
            Command::SetDue { id, due } => {
                let (column, section) = Self::locate(docs, id)?;
                if due_of(&section.content) != *due {
                    let doc = docs.get_mut(column);
                    doc.stop_capturing();
                    if !open.contains(&column) {
                        open.push(column);
                        doc.begin_history_group();
                    }
                    set_due(doc, id, due.as_deref())?;
                }
                Ok(vec![column])
            }
            Command::Toggle { id } => {
                let (column, section) = Self::locate(docs, id)?;
                let mut touched = vec![column];
                let done = match section.kind {
                    SectionKind::ListItem { checked } => checked.unwrap_or(false),
                    _ => return Err(CoreError::InvalidMove),
                };
                if !done
                    && settings.auto_move_done
                    && docs.done_for(column).is_some_and(|to| to != column)
                    && !has_task_ancestor(docs.get(column), &section)
                {
                    Self::toggle_move_to_done(docs, pending, column, id)?;
                    touched.extend(docs.done_for(column));
                    return Ok(touched);
                }
                {
                    let doc = docs.get_mut(column);
                    doc.stop_capturing();
                    let needs_group = !open.contains(&column);
                    if needs_group {
                        open.push(column);
                        doc.begin_history_group();
                    }
                    let result = doc.set_kind(
                        id,
                        SectionKind::ListItem {
                            checked: Some(!done),
                        },
                    );
                    result.map_err(invalid)?;
                }
                Ok(touched)
            }
            Command::Delete { ids } => {
                if ids.is_empty() {
                    return Ok(Vec::new());
                }
                let mut by_column: HashMap<ColumnId, Vec<String>> = HashMap::new();
                for id in ids {
                    let (column, _) = Self::locate(docs, id)?;
                    by_column.entry(column).or_default().push(id.clone());
                }
                let mut columns = Vec::new();
                for (column_key, column_ids) in &by_column {
                    let column = *column_key;
                    {
                        let doc = docs.get_mut(column);
                        let needs_group = !open.contains(&column);
                        if needs_group {
                            open.push(column);
                            doc.begin_history_group();
                        }
                        let deleted: HashSet<String> = column_ids.iter().cloned().collect();
                        for id in column_ids {
                            promote_task_children(doc, id, &deleted)?;
                        }
                        let mut result = Ok(());
                        for id in column_ids {
                            result = result.and_then(|_| doc.remove_section(id).map_err(invalid));
                        }
                        result?;
                        columns.push(column);
                    }
                }
                columns.sort_by_key(|c| docs_index(docs, *c));
                Ok(columns)
            }
            Command::Indent { id } => {
                let (column, _) = Self::locate(docs, id)?;
                let touched = vec![column];
                {
                    let doc = docs.get_mut(column);
                    doc.stop_capturing();
                    let needs_group = !open.contains(&column);
                    if needs_group {
                        open.push(column);
                        doc.begin_history_group();
                    }
                    let result = doc.indent_section(id);
                    result.map_err(invalid)?;
                }
                Ok(touched)
            }
            Command::Outdent { id } => {
                let (column, _) = Self::locate(docs, id)?;
                let touched = vec![column];
                {
                    let doc = docs.get_mut(column);
                    doc.stop_capturing();
                    let needs_group = !open.contains(&column);
                    if needs_group {
                        open.push(column);
                        doc.begin_history_group();
                    }
                    let result = doc.outdent_section(id);
                    result.map_err(invalid)?;
                }
                Ok(touched)
            }
            // Inside a batch, and for a copy: each column's own history.
            Command::Place { id, to, parent, before } | Command::Duplicate { id, to, parent, before } => {
                let copy = matches!(command, Command::Duplicate { .. });
                let (from, section) = Self::locate(docs, id)?;
                let mut spec = spec_of(docs.get(from), &section)?;
                if copy {
                    renew_task_ids(&mut spec, copies);
                }
                let mut touched = vec![*to];
                if from != *to && !copy {
                    touched.push(from);
                }
                for column in &touched {
                    let doc = docs.get_mut(*column);
                    doc.stop_capturing();
                    if !open.contains(column) {
                        open.push(*column);
                        doc.begin_history_group();
                    }
                }
                let doc = docs.get_mut(*to);
                let list = match parent {
                    Some(parent) => task_list_id(doc, parent)?,
                    None => ensure_root_list(doc)?,
                };
                check_sibling(doc, &list, before.as_deref())?;
                if from == *to && !copy {
                    doc.move_sections(std::slice::from_ref(id), Some(&list), before.as_deref())
                        .map_err(invalid)?;
                } else {
                    doc.insert_block(Some(&list), before.as_deref(), &spec).map_err(invalid)?;
                    if !copy {
                        docs.get_mut(from).remove_section(id).map_err(invalid)?;
                    }
                }
                Ok(touched)
            }
            _ => Err(CoreError::InvalidMove),
        }
    }

    /// Persist `settings.json` atomically (temp file + rename).
    fn save_settings(&self) -> Result<(), CoreError> {
        let path = self.root.join("settings.json");
        let tmp = path.with_extension("json.tmp");
        let body = serde_json::json!({
            "auto_move_done": self.settings.auto_move_done,
            "working_column": self.settings.working_column.file_name(),
            "timer": self.settings.timer,
            "timer_space": self.timer_space,
        });
        fs::write(&tmp, body.to_string()).map_err(storage)?;
        fs::rename(&tmp, &path).map_err(storage)
    }

    /// The app is quitting: the undo history dies with the process anyway,
    /// so nothing deleted must outlive it on disk. Columns are rebuilt fresh
    /// (deleted tasks leave no tombstones in the files), the trash older
    /// than its week is erased, and everything is written (owner 2026-12-18).
    pub fn shutdown(&mut self) -> Result<(), CoreError> {
        self.compact_columns()?;
        self.remove_orphan_columns()?;
        self.pages
            .purge_stale_trash(pages::TRASH_TTL)
            .map_err(storage)?;
        self.flush()
    }

    /// Column files of columns that no longer exist: invisible on the grid,
    /// they would sit on the disk forever (owner 2026-12-18).
    fn remove_orphan_columns(&self) -> Result<(), CoreError> {
        let spaces_dir = self.root.join("spaces");
        let Ok(spaces) = fs::read_dir(&spaces_dir) else {
            return Ok(());
        };
        for space in spaces.flatten() {
            let columns_dir = space.path().join("columns");
            let Ok(files) = fs::read_dir(&columns_dir) else {
                continue;
            };
            let space_id = space.file_name().to_string_lossy().to_string();
            let live: HashSet<&str> = self
                .docs
                .columns
                .iter()
                .filter(|column| column.space == space_id)
                .map(|column| column.id.file_name())
                .collect();
            for file in files.flatten() {
                let path = file.path();
                let is_board_file = matches!(
                    path.extension().and_then(|e| e.to_str()),
                    Some("ydoc") | Some("md")
                );
                let stem = path.file_stem().and_then(|s| s.to_str());
                if is_board_file && !stem.map(|s| live.contains(s)).unwrap_or(false) {
                    fs::remove_file(&path).map_err(storage)?;
                }
            }
        }
        Ok(())
    }

    /// A fresh document per column holding only the live sections: the
    /// deleted ones leave no trace in the encoded state. `TaskId`s ride in
    /// the content attrs and survive; `SectionId`s are session-scoped.
    fn compact_columns(&mut self) -> Result<(), CoreError> {
        for column in self.docs.ids() {
            let document = self.docs.get_mut(column);
            // The root list is rebuilt by `ensure_root_list`; its children —
            // the tasks — move over in document order.
            let old_root = root_list_id(document);
            let top: Vec<Section> = document
                .sections()
                .iter()
                .filter(|section| {
                    section.parent.as_ref().map(|p| p.to_string()) == old_root
                })
                .cloned()
                .collect();
            let mut fresh = Document::new();
            let list = ensure_root_list(&mut fresh)?;
            for section in &top {
                let spec = spec_of(document, section)?;
                fresh
                    .insert_block(Some(&list), None, &spec)
                    .map_err(invalid)?;
            }
            *document = fresh;
            let index = self.docs.index(column);
            self.dirty[index] = true;
        }
        Ok(())
    }

    /// Persist every dirty column. Atomic per file: temp + rename.
    pub fn flush(&mut self) -> Result<(), CoreError> {
        let changed = self.dirty.contains(&true) || self.pages.is_dirty();
        for column in self.docs.ids() {
            if !self.dirty[self.docs.index(column)] {
                continue;
            }
            let bytes = self.docs.get(column).encode_state();
            let dir = spaces::columns_dir(&self.root, &self.docs.columns[self.docs.index(column)].space);
            let path = dir.join(format!("{}.ydoc", column.file_name()));
            let tmp = path.with_extension("ydoc.tmp");
            fs::write(&tmp, &bytes).map_err(storage)?;
            fs::rename(&tmp, &path).map_err(storage)?;
            // A readable copy for people and agents; `.ydoc` stays the source
            // of truth and this file is never read back.
            let md = dir.join(format!("{}.md", column.file_name()));
            fs::write(&md, self.column_markdown(column)).map_err(storage)?;
            let index = self.docs.index(column);
            self.dirty[index] = false;
        }
        self.pages.flush().map_err(storage)?;
        if changed {
            self.write_task_copies()?;
        }
        // The timer state is persisted too, so a quit without further ticks
        // does not lose the phase.
        self.save_timer_state()?;
        Ok(())
    }

    /// Drain pending `columns_changed` notifications.
    pub fn drain_events(&mut self) -> Vec<BoardEvent> {
        std::mem::take(&mut self.events)
    }

    // ---- timer (phase 4) ----

    /// The clock: the test override, otherwise the system clock.
    fn now(&self) -> Timestamp {
        self.now_override.unwrap_or_else(Timestamp::now)
    }

    /// Test-only clock pin (cfg(test)); not part of the FFI surface.
    #[cfg(test)]
    pub fn set_clock_override(&mut self, now: Option<Timestamp>) {
        self.now_override = now;
    }

    /// The live timer state.
    pub fn timer(&self) -> &Timer {
        &self.timer
    }

    /// The working column (the tracked task set's column).
    pub fn working_column(&self) -> ColumnId {
        self.settings.working_column
    }

    /// A snapshot of the timer at the current clock.
    pub fn timer_snapshot(&self) -> TimerSnapshot {
        self.snapshot_of(&self.timer)
    }

    fn snapshot_of(&self, timer: &Timer) -> TimerSnapshot {
        let now = self.now();
        let planned = timer.planned_secs();
        let remaining_ms = planned
            .map(|p| (p as i64 * 1000 - timer.elapsed_ms(now)).max(0));
        TimerSnapshot {
            mode: timer.mode,
            phase: timer.phase,
            is_running: timer.is_running(),
            remaining_ms,
            elapsed_ms: timer.elapsed_ms(now),
            planned_ms: planned.map(|p| p as i64 * 1000),
            active_task_ids: timer.active_tasks.iter().cloned().collect(),
        }
    }

    /// Total, today's time and pomodoro count for a task. Open entries count
    /// up to the current clock.
    pub fn task_time(&self, task_id: &str) -> TaskTime {
        let now = self.now();
        let mut time = self.timelog.task_time(task_id, now);
        // Every space has a log of its own; only the loaded one is in memory.
        for space in &self.spaces.spaces {
            let dir = self.timer_dir(&space.id);
            if space.id == self.timer_space || !dir.join("timelog.jsonl").is_file() {
                continue;
            }
            if let Ok(log) = TimeLog::open(&dir) {
                let other = log.task_time(task_id, now);
                time.total_ms += other.total_ms;
                time.today_ms += other.today_ms;
                time.pomodoros += other.pomodoros;
            }
        }
        time
    }

    /// Makes the timer's active task set equal the top-level tasks of the
    /// working column: tasks moved in get an entry open, moved out or
    /// deleted close theirs. Runs after every board change, undo and redo.
    fn sync_active(&mut self) -> Result<(), CoreError> {
        let want: HashSet<String> = self
            .tracked_column()
            .map(|column| self.snapshot(column))
            .unwrap_or_default()
            .into_iter()
            .filter(|row| row.parent.is_none())
            .map(|row| row.task_id)
            .collect();
        let have: HashSet<String> = self.timer.active_tasks.iter().cloned().collect();
        if want == have {
            return Ok(());
        }
        let now = self.now();
        let mut fx = Vec::new();
        for id in have.difference(&want) {
            fx.extend(self.timer.remove_task(id, now));
        }
        for id in want.difference(&have) {
            fx.extend(self.timer.add_task(id, now));
        }
        if !fx.is_empty() {
            self.apply_timer_fx(fx, None)?;
        }
        Ok(())
    }

    /// Writes the timer effects to the time log and persists the state.
    /// Effects append one line each; the state goes to `timer.json`
    /// atomically. A non-empty `fx` also produces one timer-only event
    /// (empty columns) carrying the phase transitions, if any.
    fn apply_timer_fx(&mut self, fx: Vec<Effect>, origin: Option<u64>) -> Result<(), CoreError> {
        if fx.is_empty() {
            return Ok(());
        }
        let mut phase_finished: Option<(Phase, Phase)> = None;
        for effect in fx {
            match effect {
                Effect::SessionStarted {
                    id,
                    kind,
                    planned_secs,
                    at,
                } => {
                    self.timelog
                        .session_started(id, kind, planned_secs, at)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                }
                Effect::SessionEnded { id, outcome, at } => {
                    self.timelog
                        .session_ended(&id, outcome, at)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                }
                Effect::EntryOpened { task, session, at } => {
                    self.timelog
                        .entry_opened(task, session, at)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                }
                Effect::EntryClosed { task, session, at } => {
                    self.timelog
                        .entry_closed(&task, &session, at)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                }
                Effect::PhaseFinished { phase, next } => {
                    phase_finished = Some((phase, next));
                }
            }
        }
        self.save_timer_state()?;
        self.version += 1;
        self.events.push(BoardEvent {
            columns: Vec::new(),
            version: self.version,
            origin,
            phase_finished,
        });
        Ok(())
    }

    /// Persist the timer state to `timer.json` (temp + rename).
    fn save_timer_state(&mut self) -> Result<(), CoreError> {
        let dir = self.timer_dir(&self.timer_space);
        fs::create_dir_all(&dir).map_err(storage)?;
        let path = dir.join("timer.json");
        let tmp = path.with_extension("json.tmp");
        let body = serde_json::to_string(&self.timer)
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        fs::write(&tmp, body).map_err(storage)?;
        fs::rename(&tmp, &path).map_err(storage)
    }

    /// Advances the machine: heartbeat (sleep / closed-app gap cut) plus the
    /// tick (phases whose deadline passed). Returns true when something
    /// worth redrawing changed.
    pub fn tick_timer(&mut self) -> Result<bool, CoreError> {
        let now = self.now();
        let mut fx = self.timer.heartbeat(now, MAX_GAP_MS);
        fx.extend(self.timer.tick(now));
        let changed = !fx.is_empty();
        if changed {
            self.apply_timer_fx(fx, None)?;
        }
        // Keep the persisted state fresh while running: save at most
        // every 5 s (v1 did the same).
        let second = now.as_second();
        if self.timer.is_running() && second - self.last_timer_save >= 5 {
            self.last_timer_save = second;
            self.save_timer_state()?;
        }
        Ok(changed)
    }

    /// The Mac is going to sleep (or the screen locked): finish what ended
    /// before now, then pause there.
    pub fn system_sleep(&mut self) -> Result<(), CoreError> {
        let now = self.now();
        let fx = self.timer.interrupt(now);
        self.apply_timer_fx(fx, None)?;
        Ok(())
    }

    /// Clamps duration/cycle values like the v1 settings UI did (the UI
    /// sends minutes; the stored values are seconds).
    fn clamp_timer_settings(settings: TimerSettings) -> TimerSettings {
        TimerSettings {
            work_secs: settings.work_secs.clamp(60, 240 * 60),
            short_break_secs: settings.short_break_secs.clamp(60, 120 * 60),
            long_break_secs: settings.long_break_secs.clamp(60, 120 * 60),
            long_break_every: settings.long_break_every.clamp(2, 12),
            auto_start_breaks: settings.auto_start_breaks,
            auto_start_work: settings.auto_start_work,
        }
    }

    fn next_id(&mut self) -> u64 {
        self.next_command += 1;
        self.next_command
    }

    /// Shared tail of every mutating command: task-id repair, dirty flags,
    /// event emission and undo-log bookkeeping.
    fn after_mutation(
        &mut self,
        command_id: u64,
        columns: &[ColumnId],
        op: Op,
    ) -> Result<(), CoreError> {
        for column in columns {
            ensure_task_ids(self.docs.get_mut(*column));
            let index = self.docs.index(*column);
            self.dirty[index] = true;
        }
        self.version += 1;
        let mut touched: Vec<ColumnId> = columns.to_vec();
        touched.sort_by_key(|c| docs_index(&self.docs, *c));
        touched.dedup();
        self.events.push(BoardEvent {
            columns: touched,
            version: self.version,
            origin: Some(command_id),
            phase_finished: None,
        });
        self.undo_ops.push(op);
        self.redo_ops.clear();
        // The tracked task set follows the working column after every board
        // change, undo and redo included.
        self.sync_active()
    }

    fn locate(docs: &Docs, id: &str) -> Result<(ColumnId, Section), CoreError> {
        for column in docs.ids() {
            if let Some(section) = find_section(docs.get(column), id) {
                return Ok((column, section));
            }
        }
        Err(CoreError::NotFound)
    }

    fn undo(&mut self, command_id: u64) -> Result<(), CoreError> {
        let Some(mut op) = self.undo_ops.pop() else {
            return Ok(());
        };
        let columns = match &op {
            Op::Doc { docs, .. } => self.op_columns(docs),
            Op::Move(record) => vec![record.from, record.to],
        };
        match &mut op {
            Op::Doc { docs, trashed } => {
                for task_id in trashed.iter() {
                    self.pages.restore(task_id);
                }
                for key in docs.iter().rev() {
                    match key {
                        DocKey::Column(column) => {
                            self.docs.get_mut(*column).undo();
                            let index = self.docs.index(*column);
            self.dirty[index] = true;
                        }
                        DocKey::Page(task_id) => {
                            self.pages.edit(task_id).undo();
                        }
                    }
                }
            }
            Op::Move(record) => self.undo_move(record)?,
        }
        let mut columns = columns;
        if let Op::Doc { docs, .. } = &op {
            columns = self.op_columns(docs);
        }
        for column in &columns {
            let index = self.docs.index(*column);
            self.dirty[index] = true;
        }
        self.version += 1;
        self.events.push(BoardEvent {
            columns,
            version: self.version,
            origin: Some(command_id),
            phase_finished: None,
        });
        self.redo_ops.push(op);
        // The tracked task set follows the working column.
        self.sync_active()?;
        Ok(())
    }

    fn redo(&mut self, command_id: u64) -> Result<(), CoreError> {
        let Some(mut op) = self.redo_ops.pop() else {
            return Ok(());
        };
        let columns = match &op {
            Op::Doc { docs, .. } => self.op_columns(docs),
            Op::Move(record) => vec![record.from, record.to],
        };
        match &mut op {
            Op::Doc { docs, trashed } => {
                for task_id in trashed.iter() {
                    self.pages.trash(task_id);
                }
                for key in docs.iter() {
                    match key {
                        DocKey::Column(column) => {
                            self.docs.get_mut(*column).redo();
                            let index = self.docs.index(*column);
            self.dirty[index] = true;
                        }
                        DocKey::Page(task_id) => {
                            self.pages.edit(task_id).redo();
                        }
                    }
                }
            }
            Op::Move(record) => self.redo_move(record)?,
        }
        for column in &columns {
            let index = self.docs.index(*column);
            self.dirty[index] = true;
        }
        self.version += 1;
        self.events.push(BoardEvent {
            columns,
            version: self.version,
            origin: Some(command_id),
            phase_finished: None,
        });
        self.undo_ops.push(op);
        // The tracked task set follows the working column.
        self.sync_active()?;
        Ok(())
    }

    /// `Command::Place`: the columns it changed.
    fn place(
        &mut self,
        id: &str,
        to: ColumnId,
        parent: Option<&str>,
        before: Option<&str>,
    ) -> Result<Vec<ColumnId>, CoreError> {
        let (from, section) = Self::locate(&self.docs, id)?;
        // Not under or in front of itself or its own subtasks.
        let sections = self.docs.get(from).sections();
        for anchor in [parent, before].into_iter().flatten() {
            let mut at = Some(anchor.to_owned());
            while let Some(current) = at {
                if current == id {
                    return Err(CoreError::InvalidMove);
                }
                at = sections.iter().find(|s| s.id == current).and_then(|s| s.parent.clone());
            }
        }
        let spec = spec_of(self.docs.get(from), &section)?;
        let doc = self.docs.get_mut(to);
        if let Some(parent) = parent {
            find_section(doc, parent).ok_or(CoreError::NotFound)?;
        }
        doc.stop_capturing();
        doc.begin_history_group();
        let placed = (|| {
            let list = match parent {
                Some(parent) => task_list_id(doc, parent)?,
                None => ensure_root_list(doc)?,
            };
            check_sibling(doc, &list, before)?;
            if from == to {
                doc.move_sections(&[id.to_owned()], Some(&list), before).map_err(invalid)?;
            } else {
                doc.insert_block(Some(&list), before, &spec).map_err(invalid)?;
            }
            Ok::<(), CoreError>(())
        })();
        doc.end_history_group();
        doc.stop_capturing();
        placed?;
        if from == to {
            return Ok(vec![from]);
        }
        let source = self.docs.get_mut(from);
        source.stop_capturing();
        source.begin_history_group();
        let removed = source.remove_section(id).map_err(invalid);
        source.end_history_group();
        source.stop_capturing();
        removed?;
        Ok(vec![from, to])
    }

    /// Reorder inside one column through the document's own `move_sections`,
    /// so the crate's undo manager handles it.
    fn move_within(
        docs: &mut Docs,
        column: ColumnId,
        ids: &[String],
        before: Option<&str>,
    ) -> Result<(), CoreError> {
        let doc = docs.get_mut(column);
        doc.stop_capturing();
        let list = ensure_root_list(doc)?;
        check_sibling(doc, &list, before)?;
        doc.move_sections(ids, Some(&list), before)
            .map_err(invalid)?;
        Ok(())
    }

    /// Move tasks between two column documents as one manual undo record.
    fn move_across(
        docs: &mut Docs,
        pending: &mut Option<Op>,
        from: ColumnId,
        to: ColumnId,
        ids: &[String],
        before: Option<&str>,
    ) -> Result<Vec<ColumnId>, CoreError> {
        // Read phase: specs and restore anchors, before anything is removed.
        let (items, anchor_dst) = {
            let src = docs.get(from);
            let mut items = Vec::with_capacity(ids.len());
            for id in ids {
                let section = find_section(src, id).ok_or(CoreError::NotFound)?;
                let spec = spec_of(src, &section)?;
                items.push(MoveItem {
                    id: id.clone(),
                    insert: spec.clone(),
                    restore: spec,
                    anchor_src: next_sibling(src, id)?,
                });
            }
            let dst = docs.get(to);
            if before.is_some() {
                let list = root_list_id(dst).ok_or(CoreError::InvalidMove)?;
                check_sibling(dst, &list, before)?;
            }
            let anchor_dst = before.map(str::to_owned);
            (items, anchor_dst)
        };
        Self::commit_move(docs, pending, from, to, items, anchor_dst)?;
        Ok(vec![from, to])
    }

    /// `Toggle` on a top-level task outside Done with `auto_move_done`:
    /// check the box and move the subtree to the top of Done in one step.
    /// The checked flag is baked into the inserted spec; undo restores the
    /// original (unchecked) spec, so one `⌘Z` reverts both.
    fn toggle_move_to_done(
        docs: &mut Docs,
        pending: &mut Option<Op>,
        from: ColumnId,
        id: &str,
    ) -> Result<(), CoreError> {
        let to = docs.done_for(from).ok_or(CoreError::InvalidMove)?;
        let (item, anchor_dst) = {
            let src = docs.get(from);
            let section = find_section(src, id).ok_or(CoreError::NotFound)?;
            let restore = spec_of(src, &section)?;
            let mut insert = restore.clone();
            insert.kind = SectionKind::ListItem {
                checked: Some(true),
            };
            let dst = docs.get(to);
            // Insert before the first existing task = top of the column.
            let anchor_dst = root_list_id(dst)
                .and_then(|list| dst.children(Some(&list)).first().map(|c| c.id.clone()));
            (
                MoveItem {
                    id: id.to_owned(),
                    insert,
                    restore,
                    anchor_src: next_sibling(src, id)?,
                },
                anchor_dst,
            )
        };
        Self::commit_move(docs, pending, from, to, vec![item], anchor_dst)
    }

    /// Shared tail of `move_across`/`toggle_move_to_done`: remove from the
    /// source, insert into the target, record one manual undo op.
    fn commit_move(
        docs: &mut Docs,
        pending: &mut Option<Op>,
        from: ColumnId,
        to: ColumnId,
        items: Vec<MoveItem>,
        anchor_dst: Option<String>,
    ) -> Result<(), CoreError> {
        let (src, dst) = two_docs(docs, from, to);
        src.begin_history_group();
        for item in &items {
            src.remove_section(&item.id).map_err(invalid)?;
        }
        src.end_history_group();
        src.stop_capturing();

        let list_to = ensure_root_list(dst)?;
        let mut live_ids = Vec::with_capacity(items.len());
        dst.begin_history_group();
        for item in &items {
            let id = dst
                .insert_block(Some(&list_to), anchor_dst.as_deref(), &item.insert)
                .map_err(invalid)?;
            live_ids.push(id);
        }
        dst.end_history_group();
        dst.stop_capturing();

        let record = MoveRecord {
            from,
            to,
            specs: items.iter().map(|item| item.restore.clone()).collect(),
            redo_specs: items.iter().map(|item| item.insert.clone()).collect(),
            anchors_src: items.iter().map(|item| item.anchor_src.clone()).collect(),
            anchor_dst,
            live_ids,
            restored_ids: None,
            in_target: true,
        };
        *pending = Some(Op::Move(record));
        Ok(())
    }

    fn undo_move(&mut self, record: &mut MoveRecord) -> Result<(), CoreError> {
        debug_assert!(record.in_target);
        // Remove the copies from the target, restore the specs in the source.
        {
            let dst = self.docs.get_mut(record.to);
            dst.begin_history_group();
            for id in &record.live_ids {
                dst.remove_section(id).map_err(invalid)?;
            }
            dst.end_history_group();
            dst.stop_capturing();
        }
        let src = self.docs.get_mut(record.from);
        src.begin_history_group();
        let mut restored = Vec::with_capacity(record.specs.len());
        let list = ensure_root_list(src)?;
        for (spec, anchor) in record
            .specs
            .iter()
            .zip(record.anchors_src.iter())
        {
            let id = insert_tolerant(src, &list, anchor.as_deref(), spec)?;
            restored.push(id);
        }
        src.end_history_group();
        src.stop_capturing();
        record.restored_ids = Some(restored);
        record.in_target = false;
        for column in [record.from, record.to] {
            let index = self.docs.index(column);
            self.dirty[index] = true;
        }
        Ok(())
    }

    fn redo_move(&mut self, record: &mut MoveRecord) -> Result<(), CoreError> {
        debug_assert!(!record.in_target);
        let ids = record.restored_ids.take().ok_or(CoreError::InvalidMove)?;
        {
            let src = self.docs.get_mut(record.from);
            src.begin_history_group();
            for id in &ids {
                src.remove_section(id).map_err(invalid)?;
            }
            src.end_history_group();
            src.stop_capturing();
        }
        let dst = self.docs.get_mut(record.to);
        dst.begin_history_group();
        let list = ensure_root_list(dst)?;
        let mut live = Vec::with_capacity(record.redo_specs.len());
        for spec in &record.redo_specs {
            live.push(insert_tolerant(dst, &list, record.anchor_dst.as_deref(), spec)?);
        }
        dst.end_history_group();
        dst.stop_capturing();
        record.live_ids = live;
        record.in_target = true;
        for column in [record.from, record.to] {
            let index = self.docs.index(column);
            self.dirty[index] = true;
        }
        Ok(())
    }
}

fn storage(error: io::Error) -> CoreError {
    CoreError::Storage(error.to_string())
}

fn invalid(_error: anyhow::Error) -> CoreError {
    CoreError::InvalidMove
}

fn two_docs(docs: &mut Docs, a: ColumnId, b: ColumnId) -> (&mut Document, &mut Document) {
    let (ai, bi) = (docs.index(a), docs.index(b));
    assert_ne!(ai, bi);
    let (left, right) = docs.columns.split_at_mut(ai.max(bi));
    let (first, second) = (&mut left[ai.min(bi)].document, &mut right[0].document);
    if ai < bi {
        (first, second)
    } else {
        (second, first)
    }
}

fn find_section(document: &Document, id: &str) -> Option<Section> {
    document.sections().into_iter().find(|s| s.id == id)
}

/// True when any ancestor of `section` is a task (`ListItem`), i.e. the
/// section is a subtask rather than a top-level task of its column.
fn has_task_ancestor(document: &Document, section: &Section) -> bool {
    let sections = document.sections();
    let by_id: HashMap<&str, &Section> = sections
        .iter()
        .map(|s| (s.id.as_str(), s))
        .collect();
    let mut ancestor = section.parent.as_deref();
    while let Some(id) = ancestor {
        let Some(owner) = by_id.get(id) else {
            return false;
        };
        if owner.kind.is_list_item() {
            return true;
        }
        ancestor = owner.parent.as_deref();
    }
    false
}

/// The top-level task that owns `section`: the section itself when it is a
/// top-level task, otherwise its highest task ancestor. Owner 2026-12-12:
/// a cross-column move of a subtask moves its whole top-level task with the
/// subtree, so `Move` normalizes every id through this. `None` for
/// non-task sections (the root list), which cannot be moved. The ancestor
/// chain contains intermediate non-editable list containers, so walk it to
/// the end and remember the last task seen.
fn root_task_id(document: &Document, id: &str) -> Option<String> {
    let sections = document.sections();
    let by_id: HashMap<&str, &Section> = sections
        .iter()
        .map(|s| (s.id.as_str(), s))
        .collect();
    let current = by_id.get(id)?;
    if !current.kind.is_list_item() {
        return None;
    }
    let mut root = current.id.clone();
    let mut ancestor = current.parent.as_deref();
    while let Some(id) = ancestor {
        let Some(owner) = by_id.get(id) else {
            break;
        };
        if owner.kind.is_list_item() {
            root = owner.id.clone();
        }
        ancestor = owner.parent.as_deref();
    }
    Some(root)
}

fn docs_index(docs: &Docs, column: ColumnId) -> usize {
    docs.index(column)
}

/// Read `settings.json`; missing or malformed fields fall back to defaults.
fn load_settings(path: &Path) -> Settings {
    let Ok(bytes) = fs::read(path) else {
        return Settings::default();
    };
    let Ok(value) = serde_json::from_slice::<Value>(&bytes) else {
        return Settings::default();
    };
    Settings {
        auto_move_done: value
            .get("auto_move_done")
            .and_then(Value::as_bool)
            .unwrap_or(true),
        working_column: value
            .get("working_column")
            .and_then(Value::as_str)
            .map(ColumnId::new)
            .unwrap_or(ColumnId::InProgress),
        timer: value
            .get("timer")
            .cloned()
            .and_then(|t| serde_json::from_value::<TimerSettings>(t).ok())
            .unwrap_or_default(),
    }
}

fn saved_timer_space(root: &Path) -> Option<String> {
    let bytes = fs::read(root.join("settings.json")).ok()?;
    let value: Value = serde_json::from_slice(&bytes).ok()?;
    Some(value.get("timer_space")?.as_str()?.to_owned())
}

/// Loads the persisted timer state from `timer.json`. `None` when absent.
fn load_timer_file(root: &Path) -> Option<Timer> {
    let path = root.join("timer.json");
    let bytes = fs::read(path).ok()?;
    serde_json::from_slice(&bytes).ok()
}

/// The existing root `List` container id, without creating one.
fn root_list_id(document: &Document) -> Option<String> {
    document
        .children(None)
        .into_iter()
        .find(|section| matches!(section.kind, SectionKind::List { .. }))
        .map(|section| section.id)
}

/// The subtask-list container id of a task (`List` nested under the task's
/// section). `None` for tasks without subtasks.
fn task_list_id(document: &mut Document, task_id: &str) -> Result<String, CoreError> {
    let task = find_section(document, task_id).ok_or(CoreError::NotFound)?;
    let list_id = document
        .children(Some(&task.id))
        .into_iter()
        .find(|section| matches!(section.kind, SectionKind::List { .. }))
        .map(|section| section.id);
    if let Some(id) = list_id {
        return Ok(id);
    }
    document
        .insert_block(
            Some(&task.id),
            None,
            &BlockSpec {
                kind: SectionKind::List {
                    ordered: false,
                    start: 1,
                },
                content: RichDocument::default(),
                children: vec![],
            },
        )
        .map_err(invalid)
}

/// The root `List` container of a column, created on demand. All tasks of a
/// column are `ListItem` children of this one list.
fn ensure_root_list(document: &mut Document) -> Result<String, CoreError> {
    if let Some(id) = root_list_id(document) {
        return Ok(id);
    }
    document
        .insert_block(
            None,
            None,
            &BlockSpec {
                kind: SectionKind::List {
                    ordered: false,
                    start: 1,
                },
                content: RichDocument::default(),
                children: vec![],
            },
        )
        .map_err(invalid)
}

/// `after`/`before` anchors must be direct children of `list`, otherwise the
/// document's own placement validation would reject the insert later.
fn check_sibling(
    document: &Document,
    list: &str,
    anchor: Option<&str>,
) -> Result<(), CoreError> {
    let Some(anchor) = anchor else {
        return Ok(());
    };
    let section = find_section(document, anchor).ok_or(CoreError::NotFound)?;
    if section.parent.as_deref() != Some(list) {
        return Err(CoreError::InvalidMove);
    }
    Ok(())
}

/// The next sibling section id of `id` inside its parent, if any.
fn next_sibling(document: &Document, id: &str) -> Result<Option<String>, CoreError> {
    let sections = document.sections();
    let index = sections
        .iter()
        .position(|section| section.id == id)
        .ok_or(CoreError::NotFound)?;
    let parent = sections[index].parent.clone();
    Ok(sections[index + 1..]
        .iter()
        .find(|section| section.parent == parent)
        .map(|section| section.id.clone()))
}

/// Insert a spec before `anchor`, falling back to `fallback`, then to append.
/// Anchors captured before a batch removal can go stale when their section
/// was itself moved; the task list tolerates appending in that case.
fn insert_tolerant(
    document: &mut Document,
    list: &str,
    anchor: Option<&str>,
    spec: &BlockSpec,
) -> Result<String, CoreError> {
    if let Some(anchor) = anchor
        && let Ok(id) = document.insert_block(Some(list), Some(anchor), spec)
    {
        return Ok(id);
    }
    document
        .insert_block(Some(list), None, spec)
        .map_err(invalid)
}

/// Rebuild the `BlockSpec` subtree of a section: kind, content and children.
fn spec_of(document: &Document, section: &Section) -> Result<BlockSpec, CoreError> {
    let mut children = Vec::new();
    for child in document.children(Some(&section.id)) {
        let child_section = find_section(document, &child.id).ok_or(CoreError::NotFound)?;
        children.push(spec_of(document, &child_section)?);
    }
    Ok(BlockSpec {
        kind: section.kind.clone(),
        content: section.content.clone(),
        children,
    })
}

/// A copy is a task of its own, its subtasks too.
fn renew_task_ids(spec: &mut BlockSpec, copies: &mut Vec<(String, String)>) {
    fn walk(nodes: &mut [RichNode], copies: &mut Vec<(String, String)>) {
        for node in nodes {
            if let Some(id) = node.attrs.get_mut(TASK_ID_ATTR) {
                let new = new_ulid();
                if let Value::String(old) = id {
                    copies.push((old.clone(), new.clone()));
                }
                *id = Value::String(new);
            }
            walk(&mut node.children, copies);
        }
    }
    walk(&mut spec.content.blocks, copies);
    for child in &mut spec.children {
        renew_task_ids(child, copies);
    }
}

fn task_spec(title: &str) -> BlockSpec {
    let mut node = RichNode::paragraph(title);
    node.attrs
        .insert(TASK_ID_ATTR.to_owned(), Value::String(new_ulid()));
    BlockSpec {
        kind: SectionKind::ListItem {
            checked: Some(false),
        },
        content: RichDocument {
            version: RICH_DOCUMENT_VERSION,
            blocks: vec![node],
        },
        children: vec![],
    }
}

/// First `task_id` attr found in the content tree.
fn task_id_of(content: &RichDocument) -> Option<String> {
    fn walk(nodes: &[RichNode]) -> Option<String> {
        for node in nodes {
            if let Some(id) = node
                .attrs
                .get(TASK_ID_ATTR)
                .and_then(Value::as_str)
                .map(str::to_owned)
            {
                return Some(id);
            }
            if let Some(id) = walk(&node.children) {
                return Some(id);
            }
        }
        None
    }
    walk(&content.blocks)
}

const DUE_ATTR: &str = "yatt.due";

fn due_of(content: &RichDocument) -> Option<String> {
    content.blocks.first()?.attrs.get(DUE_ATTR).and_then(Value::as_str).map(str::to_owned)
}

fn set_due(document: &mut Document, id: &str, due: Option<&str>) -> Result<(), CoreError> {
    let mut content = find_section(document, id).ok_or(CoreError::NotFound)?.content;
    let node = content.blocks.first_mut().ok_or(CoreError::NotFound)?;
    match due {
        Some(date) => {
            date.parse::<jiff::civil::Date>().map_err(|_| CoreError::InvalidCommand)?;
            node.attrs.insert(DUE_ATTR.to_owned(), Value::String(date.to_owned()));
        }
        None => {
            node.attrs.remove(DUE_ATTR);
        }
    }
    document.set_content(id, &content).map_err(invalid)
}

/// Give every task section a `TaskId` if it lacks one. Runs after each
/// mutation; `set_content` preserves node ids and attrs.
fn ensure_task_ids(document: &mut Document) {
    let missing: Vec<String> = document
        .sections()
        .into_iter()
        .filter(|section| section.kind.is_list_item())
        .filter(|section| task_id_of(&section.content).is_none())
        .map(|section| section.id)
        .collect();
    for id in missing {
        let Some(mut section) = find_section(document, &id) else {
            continue;
        };
        if section.content.blocks.is_empty() {
            section.content.blocks.push(RichNode::paragraph(""));
        }
        if let Some(node) = section.content.blocks.first_mut() {
            node.attrs
                .insert(TASK_ID_ATTR.to_owned(), Value::String(new_ulid()));
        }
        let _ = document.set_content(&id, &section.content);
    }
}

/// Replace a task's text with `title`, keeping node ids, attrs (`TaskId`)
/// and the section kind untouched.
fn rename(document: &mut Document, id: &str, title: &str) -> Result<(), CoreError> {
    let section = find_section(document, id).ok_or(CoreError::NotFound)?;
    let mut content = section.content.clone();
    if content.blocks.is_empty() {
        content.blocks.push(RichNode::paragraph(""));
    }
    let node = content.blocks.first_mut().unwrap();
    node.runs = if title.is_empty() {
        Vec::new()
    } else {
        vec![RichRun {
            text: title.to_owned(),
            ..RichRun::default()
        }]
    };
    document.set_content(id, &content).map_err(invalid)
}

/// The media blocks of a task: its `Text` children whose whole content is one
/// media atom, in order.
/// The pictures of a document's root (a page) or under `parent`, in order.
fn media_under(document: &Document, parent: Option<&str>) -> Vec<(Section, MediaAttachment)> {
    document
        .children(parent)
        .into_iter()
        .filter(|section| matches!(section.kind, SectionKind::Text))
        .filter_map(|section| {
            let attachment = MediaAttachment::from_content(&section.content).ok().flatten()?;
            Some((section, attachment))
        })
        .collect()
}

fn page_media(page: &Document) -> Vec<(Section, MediaAttachment)> {
    media_under(page, None)
}

/// Append a picture block to a task page: always last (owner 2026-12-12).
fn insert_media(page: &mut Document, attachment: &MediaAttachment) -> Result<(), CoreError> {
    let content = attachment.to_content().map_err(invalid)?;
    page.insert_block(
        None,
        None,
        &BlockSpec { kind: SectionKind::Text, content, children: vec![] },
    )
    .map(|_| ())
    .map_err(invalid)
}

fn insert_table(page: &mut Document, markdown: &str) -> Result<(), CoreError> {
    page.insert_block(None, None, &blocks::table_spec(markdown)).map(|_| ()).map_err(invalid)
}

fn is_table_block(section: &Section) -> bool {
    section
        .content
        .blocks
        .iter()
        .any(|node| node.attrs.get(blocks::KIND_ATTR).and_then(Value::as_str) == Some("table"))
}

fn set_table(page: &mut Document, block: &str, markdown: &str) -> Result<(), CoreError> {
    let section = page
        .children(None)
        .into_iter()
        .find(|section| section.id == block && is_table_block(section))
        .ok_or(CoreError::NotFound)?;
    let content = blocks::table_spec(markdown).content;
    page.set_content(&section.id, &content).map_err(invalid)
}

/// Node attribute: the width a picture was resized to.
const WIDTH_ATTR: &str = "yatt.width";

fn set_media_width(page: &mut Document, block: &str, width: u32) -> Result<(), CoreError> {
    let (section, _) = page_media(page)
        .into_iter()
        .find(|(section, _)| section.id == block)
        .ok_or(CoreError::NotFound)?;
    let mut content = section.content;
    let node = content.blocks.first_mut().ok_or(CoreError::NotFound)?;
    if width == 0 {
        node.attrs.remove(WIDTH_ATTR);
    } else {
        node.attrs.insert(WIDTH_ATTR.to_owned(), Value::from(width));
    }
    page.set_content(&section.id, &content).map_err(invalid)
}

fn insert_paragraph(page: &mut Document, text: &str) -> Result<(), CoreError> {
    let content = RichDocument {
        blocks: text.split('\n').map(RichNode::paragraph).collect(),
        ..RichDocument::default()
    };
    let spec = BlockSpec { kind: SectionKind::Text, content, children: vec![] };
    page.insert_block(None, None, &spec).map(|_| ()).map_err(invalid)
}

enum NotePart {
    Text(String),
    Image(String),
}

/// Markdown split at its pictures. Only an absolute path is a picture; any
/// other `![…](…)` stays text.
fn note_parts(markdown: &str) -> Vec<NotePart> {
    fn push(parts: &mut Vec<NotePart>, text: &str) {
        let text = text.trim_matches('\n');
        // A table is a part of its own, cut from the prose around it.
        let mut run = Vec::new();
        let mut piped = false;
        for line in text.split('\n').map(Some).chain([None]) {
            let is_piped = line.is_some_and(|line| line.starts_with('|'));
            if line.is_none() || is_piped != piped {
                let joined = run.join("\n");
                let joined = joined.trim_matches('\n');
                if !joined.trim().is_empty() {
                    parts.push(NotePart::Text(joined.to_owned()));
                }
                run.clear();
                piped = is_piped;
            }
            run.extend(line);
        }
    }
    let mut parts = Vec::new();
    let (mut done, mut from) = (0, 0);
    while let Some(start) = markdown[from..].find("![").map(|at| from + at) {
        from = start + 2;
        let Some(open) = markdown[from..].find("](").map(|at| from + at + 2) else {
            break;
        };
        let Some(close) = markdown[open..].find(')').map(|at| open + at) else {
            break;
        };
        let path = &markdown[open..close];
        if markdown[from..open].contains('\n') || !path.starts_with('/') {
            continue;
        }
        push(&mut parts, &markdown[done..start]);
        parts.push(NotePart::Image(path.to_owned()));
        (done, from) = (close + 1, close + 1);
    }
    push(&mut parts, &markdown[done..]);
    parts
}

fn is_paragraph(section: &Section) -> bool {
    section.kind == SectionKind::Text
        && !matches!(MediaAttachment::from_content(&section.content), Ok(Some(_)))
        && !section.content.blocks.iter().any(|n| n.attrs.contains_key(blocks::KIND_ATTR))
}

fn page_has_words(page: &Document) -> bool {
    let written = |content: &RichDocument| !content.plain_text().trim().is_empty();
    page.children(None).into_iter().any(|section| {
        !matches!(MediaAttachment::from_content(&section.content), Ok(Some(_)))
            && (written(&section.content)
                || page.children(Some(&section.id)).iter().any(|child| written(&child.content)))
    })
}

/// Rewrite the page body to `items`: paragraph blocks are reused in order,
/// pictures keep their blocks and only move.
fn set_page_content(page: &mut Document, items: &[PageItem]) -> Result<(), CoreError> {
    let mut paragraphs = page.children(None).into_iter().filter(is_paragraph).collect::<Vec<_>>().into_iter();
    // Blocks the text only holds a place for: pictures, videos, tables.
    let fixed = page_media(page)
        .into_iter()
        .map(|(section, _)| section.id)
        .chain(page.children(None).into_iter().filter(is_table_block).map(|section| section.id))
        .collect::<Vec<_>>();
    let mut order = Vec::new();
    for item in items {
        if !item.block.is_empty() {
            if !fixed.contains(&item.block) {
                return Err(CoreError::NotFound);
            }
            order.push(item.block.clone());
            continue;
        }
        let content = RichDocument {
            blocks: item.text.split('\n').map(RichNode::paragraph).collect(),
            ..RichDocument::default()
        };
        match paragraphs.next() {
            Some(section) => {
                if section.content.plain_text() != item.text {
                    page.set_content(&section.id, &content).map_err(invalid)?;
                }
                order.push(section.id);
            }
            None => {
                let spec = BlockSpec { kind: SectionKind::Text, content, children: vec![] };
                order.push(page.insert_block(None, None, &spec).map_err(invalid)?);
            }
        }
    }
    let stale = paragraphs
        .map(|section| section.id)
        .chain(fixed.iter().cloned())
        .filter(|id| !order.contains(id))
        .collect::<Vec<_>>();
    for id in stale {
        page.remove_section(&id).map_err(invalid)?;
    }
    let current = page.children(None).into_iter().map(|s| s.id).collect::<Vec<_>>();
    if !current.ends_with(&order) {
        for id in &order {
            page.move_section(id, None).map_err(invalid)?;
        }
    }
    Ok(())
}

fn remove_media(page: &mut Document, asset_id: &str) -> Result<(), CoreError> {
    let (section, _) = page_media(page)
        .into_iter()
        .find(|(_, attachment)| attachment.asset_id == asset_id)
        .ok_or(CoreError::NotFound)?;
    page.remove_section(&section.id).map_err(invalid)
}

/// Promote subtasks of a task that are about to be deleted together with it
/// (or that are deleted in the same batch) but were not part of the deletion
/// themselves: they move up one level — to the deleted task's parent — instead
/// of vanishing with its subtree.
fn promote_task_children(
    document: &mut Document,
    id: &str,
    deleted: &HashSet<String>,
) -> Result<(), CoreError> {
    let Some(section) = find_section(document, id) else {
        return Ok(());
    };
    if !section.kind.is_list_item() {
        return Ok(());
    }
    // Subtasks live as `ListItem`s inside the task's `List` container, so the
    // task's surviving children are the list items of that container.
    let task_children = document
        .children(Some(&section.id))
        .into_iter()
        .filter(|child| matches!(child.kind, SectionKind::List { .. }))
        .flat_map(|list| {
            document
                .children(Some(&list.id))
                .into_iter()
                .filter(|child| child.kind.is_list_item())
                .map(|child| child.id)
        })
        .filter(|child_id| !deleted.contains(child_id))
        .collect::<Vec<String>>();
    // Surviving subtasks are promoted to the level the deleted task occupied:
    // into the list that currently holds it (its parent's task list, or the
    // column root list for a top-level task). The insertion anchor is computed
    // once: every child is moved before the same sibling, which preserves their
    // relative order (each lands right after the previously moved one).
    let before = next_sibling(document, id)?;
    let target_list = match section.parent.as_deref() {
        Some(parent_id)
            if find_section(document, parent_id)
                .is_some_and(|parent| matches!(parent.kind, SectionKind::List { .. })) =>
        {
            parent_id.to_owned()
        }
        _ => ensure_root_list(document)?,
    };
    for child_id in task_children {
        if find_section(document, &child_id).is_none() {
            continue;
        }
        document
            .move_sections(&[child_id], Some(&target_list), before.as_deref())
            .map_err(invalid)?;
    }
    Ok(())
}

/// Flatten a document into task rows with task-ancestor depth and parent.
fn task_rows(document: &Document, media: &FileMediaStore, pages: &PageStore) -> Vec<TaskRow> {
    let sections = document.sections();
    let by_id: HashMap<&str, &Section> = sections
        .iter()
        .map(|section| (section.id.as_str(), section))
        .collect();
    let mut rows = Vec::new();
    for section in &sections {
        if !section.kind.is_list_item() {
            continue;
        }
        let done = match section.kind {
            SectionKind::ListItem { checked } => checked.unwrap_or(false),
            _ => false,
        };
        // Walk ancestors; List containers are skipped, the first ListItem
        // ancestor is the parent task.
        let mut parent = None;
        let mut depth = 0u32;
        let mut ancestor = section.parent.as_deref();
        while let Some(id) = ancestor {
            let Some(owner) = by_id.get(id) else {
                break;
            };
            if owner.kind.is_list_item() {
                if parent.is_none() {
                    parent = Some(owner.id.clone());
                }
                depth += 1;
            }
            ancestor = owner.parent.as_deref();
        }
        rows.push(TaskRow {
            id: section.id.clone(),
            task_id: task_id_of(&section.content).unwrap_or_default(),
            title: section.content.plain_text(),
            due: due_of(&section.content),
            done,
            depth,
            parent,
            images: task_id_of(&section.content)
                .and_then(|task_id| pages.get(&task_id))
                .map(page_media)
                .unwrap_or_default()
                .iter()
                .filter_map(|(_, attachment)| media.local_path(attachment).ok())
                .map(|path| path.to_string_lossy().into_owned())
                .collect(),
            has_note: task_id_of(&section.content)
                .and_then(|task_id| pages.get(&task_id))
                .is_some_and(page_has_words),
        });
    }
    rows
}

/// Crockford base32 ULID: 48-bit ms timestamp + 80-bit random, 26 chars.
/// `uuid` is already in the dependency tree via the block editor; it only
/// supplies the random tail.
pub fn new_ulid() -> String {
    const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    let millis = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
        & 0xFFFF_FFFF_FFFF;
    let random = uuid::Uuid::new_v4();
    let bytes = random.as_bytes();

    let mut value: u128 = (millis as u128) << 80;
    let mut random: u128 = 0;
    for &byte in bytes.iter().take(10) {
        random = (random << 8) | byte as u128;
    }
    value |= random;

    // 26 chars x 5 bits = 130 bits; the value is 128 bits, so the first
    // character's top two bits are always zero, as in real ULIDs.
    let mut out = String::with_capacity(26);
    for i in (0..26).rev() {
        out.push(ALPHABET[((value >> (i * 5)) & 0x1F) as usize] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_board() -> (Board, PathBuf) {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        (Board::open(&dir).unwrap(), dir)
    }

    #[test]
    fn create_snapshot_toggle_delete() {
        let (mut board, _dir) = temp_board();
        board
            .dispatch(Command::SetAutoMoveDone { enabled: false })
            .unwrap();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "first".into(),
            })
            .unwrap();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "second".into(),
            })
            .unwrap();
        // No anchor prepends (owner 2026-12-12: the Backlog placeholder is
        // the first line, tasks typed into it appear at the top), so the
        // second create is the first row.
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].title, "second");
        assert_eq!(rows[1].title, "first");
        assert!(!rows[0].task_id.is_empty());
        assert_ne!(rows[0].task_id, rows[1].task_id);

        board
            .dispatch(Command::Toggle { id: rows[0].id.clone() })
            .unwrap();
        assert!(board.snapshot(ColumnId::Backlog)[0].done);

        let task_id = rows[1].task_id.clone();
        board
            .dispatch(Command::Rename {
                id: rows[1].id.clone(),
                title: "renamed".into(),
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows[1].title, "renamed");
        assert_eq!(rows[1].task_id, task_id);

        board
            .dispatch(Command::Delete {
                ids: vec![rows[0].id.clone()],
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].title, "renamed");
    }

    /// A valid 1×1 PNG.
    const PNG: &[u8] = &[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
        0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00,
        0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78,
        0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
        0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];

    #[test]
    fn table_block_is_added_edited_and_keeps_its_place() {
        let dir = std::env::temp_dir().join(format!("yatt-table-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        board
            .dispatch(Command::Create { column: ColumnId::Backlog, after: None, parent: None, title: "t".into() })
            .unwrap();
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::AppendNote {
                id: id.clone(),
                markdown: "before\n| a | b |\n| --- | --- |\n| 1 | 2 |\nafter".into(),
            })
            .unwrap();
        let page = board.page(&id);
        assert_eq!(page.iter().map(|b| b.kind.as_str()).collect::<Vec<_>>(), ["paragraph", "table", "paragraph"]);
        let table = page[1].id.clone();
        let markdown = "| x |\n| --- |".to_owned();
        board
            .dispatch(Command::SetTable { id: id.clone(), block: table.clone(), markdown: markdown.clone() })
            .unwrap();
        let items = vec![
            PageItem { block: String::new(), text: "before".into() },
            PageItem { block: table.clone(), text: String::new() },
        ];
        board.dispatch(Command::SetPageContent { id: id.clone(), items }).unwrap();
        let page = board.page(&id);
        assert_eq!((page.len(), page[1].text.as_str()), (2, markdown.as_str()));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn video_and_width_live_in_the_block_and_survive_restart() {
        let dir = std::env::temp_dir().join(format!("yatt-video-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let video = dir.join("clip.mp4");
        fs::write(&video, b"\0\0\0\x18ftypisom\0\0\0\0isomiso2").unwrap();
        let text = dir.join("a.txt");
        fs::write(&text, b"plain").unwrap();
        let mut board = Board::open(&dir.join("data")).unwrap();
        board
            .dispatch(Command::Create { column: ColumnId::Backlog, after: None, parent: None, title: "t".into() })
            .unwrap();
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board.dispatch(Command::AddImage { id: id.clone(), path: video.to_string_lossy().into() }).unwrap();
        assert!(board
            .dispatch(Command::AddImage { id: id.clone(), path: text.to_string_lossy().into() })
            .is_err());
        let page = board.page(&id);
        assert_eq!((page.len(), page[0].kind.as_str(), page[0].width), (1, "video", 0));
        let block = page[0].id.clone();
        board
            .dispatch(Command::SetMediaWidth { id: id.clone(), block: block.clone(), width: 180 })
            .unwrap();
        assert_eq!(board.page(&id)[0].width, 180);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.page(&id)[0].width, 0);
        board.dispatch(Command::Redo).unwrap();
        // Moving the block in the text keeps its width.
        board
            .dispatch(Command::SetPageContent {
                id: id.clone(),
                items: vec![
                    PageItem { block: String::new(), text: "x".into() },
                    PageItem { block, text: String::new() },
                ],
            })
            .unwrap();
        assert!(board.task_markdown(&id, false).unwrap().contains("](../attachments/"));
        board.flush().unwrap();
        drop(board);
        let board = Board::open(&dir.join("data")).unwrap();
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        let page = board.page(&id);
        assert_eq!((page[1].kind.as_str(), page[1].width), ("video", 180));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn images_live_in_the_task_beside_subtasks() {
        let (mut board, dir) = temp_board();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "task".into(),
            })
            .unwrap();
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(id.clone()),
                title: "sub".into(),
            })
            .unwrap();
        assert!(board.snapshot(ColumnId::Backlog)[0].images.is_empty());

        let file = dir.join("pic.png");
        fs::write(&file, PNG).unwrap();
        let add = |board: &mut Board| {
            board
                .dispatch(Command::AddImage { id: id.clone(), path: file.to_string_lossy().into() })
                .unwrap();
        };
        add(&mut board);
        add(&mut board);
        let rows = board.snapshot(ColumnId::Backlog);
        // Images are not task rows; the subtask is untouched.
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].images.len(), 2);
        assert!(rows[1].images.is_empty());
        assert!(Path::new(&rows[0].images[0]).is_file());
        assert!(dir.join("attachments").is_dir());

        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 1);
        board.dispatch(Command::Redo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 2);

        // Survives a restart and shows in the readable copy.
        board.flush().unwrap();
        let task_id = board.snapshot(ColumnId::Backlog)[0].task_id.clone();
        assert!(dir.join("tasks").join(format!("{task_id}.ydoc")).is_file());
        drop(board);
        let board = Board::open(&dir).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 2);

        // A file that is not an image is refused and changes nothing.
        let mut board = board;
        let junk = dir.join("junk.png");
        fs::write(&junk, b"not an image").unwrap();
        assert!(board
            .dispatch(Command::AddImage { id: id.clone(), path: junk.to_string_lossy().into() })
            .is_err());
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 2);
    }

    #[test]
    fn old_pictures_move_from_the_column_into_task_pages_once() {
        let (mut board, dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "task");
        let row = board.snapshot(ColumnId::Backlog)[0].clone();
        // The old layout: the picture inside the task's section.
        let file = dir.join("pic.png");
        fs::write(&file, PNG).unwrap();
        let attachment = board.media.import_file(&file, Some(MediaKind::Image)).unwrap();
        let spec = BlockSpec {
            kind: SectionKind::Text,
            content: attachment.to_content().unwrap(),
            children: vec![],
        };
        board
            .docs
            .get_mut(ColumnId::Backlog)
            .insert_block(Some(&row.id), None, &spec)
            .unwrap();
        board.dirty[0] = true;
        board.flush().unwrap();
        drop(board);

        let board = Board::open(&dir).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 1);
        assert!(media_under(board.docs.get(ColumnId::Backlog), Some(&row.id)).is_empty());
        assert!(dir.join("tasks").join(format!("{}.ydoc", row.task_id)).is_file());
        assert_eq!(fs::read_dir(dir.join("backup")).unwrap().count(), 1);
        drop(board);
        let board = Board::open(&dir).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 1);
        assert_eq!(fs::read_dir(dir.join("backup")).unwrap().count(), 1);
    }

    #[test]
    fn page_blocks_reorder_and_show_in_the_task_copy() {
        let (mut board, dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "task");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(id.clone()),
                title: "sub".into(),
            })
            .unwrap();
        for name in ["a.png", "b.png"] {
            let file = dir.join(name);
            fs::write(&file, PNG).unwrap();
            board
                .dispatch(Command::AddImage { id: id.clone(), path: file.to_string_lossy().into() })
                .unwrap();
        }
        let names = |board: &Board| -> Vec<String> {
            board.page(&id).iter().map(|b| b.name.clone()).collect()
        };
        let blocks = board.page(&id);
        board
            .dispatch(Command::MoveBlock {
                id: id.clone(),
                block: blocks[1].id.clone(),
                before: Some(blocks[0].id.clone()),
            })
            .unwrap();
        assert_eq!(names(&board), ["b.png", "a.png"]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(names(&board), ["a.png", "b.png"]);
        board.dispatch(Command::Redo).unwrap();

        let sub = board.subtree(&id)[1].id.clone();
        assert_eq!(board.subtree(&id).len(), 2);
        board.dispatch(Command::SetDone { id: sub.clone(), done: true }).unwrap();
        board.dispatch(Command::SetDone { id: sub, done: true }).unwrap();
        assert!(board.subtree(&id)[1].done);

        let text = |board: &Board| {
            board.page(&id).iter().find(|b| b.kind == "paragraph").map(|b| b.text.clone())
        };
        let shape = |board: &Board| -> Vec<String> {
            board
                .page(&id)
                .iter()
                .map(|b| if b.kind == "image" { b.name.clone() } else { b.text.clone() })
                .collect()
        };
        let pictures = board.page(&id);
        let text = |value: &str| PageItem { block: String::new(), text: value.into() };
        let image = |index: usize| PageItem { block: pictures[index].id.clone(), text: String::new() };
        let before = shape(&board);
        board
            .dispatch(Command::SetPageContent {
                id: id.clone(),
                items: vec![text("one\n\ntwo"), image(1), text("tail"), image(0)],
            })
            .unwrap();
        assert_eq!(shape(&board), ["one\n\ntwo", "a.png", "tail", "b.png"]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(shape(&board), before);
        board.dispatch(Command::Redo).unwrap();
        board
            .dispatch(Command::SetPageContent { id: id.clone(), items: vec![image(1), image(0)] })
            .unwrap();
        assert_eq!(shape(&board), ["a.png", "b.png"]);
        board.dispatch(Command::Undo).unwrap();
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(shape(&board), before);

        board.flush().unwrap();
        let task_id = board.snapshot(ColumnId::Backlog)[0].task_id.clone();
        let md = fs::read_to_string(dir.join("tasks").join(format!("{task_id}.md"))).unwrap();
        assert!(md.starts_with("# task\nКолонка: Бэклог · Не выполнена"), "{md}");
        assert!(md.contains("- [x] sub") && md.find("b.png") < md.find("a.png"), "{md}");
        let column = fs::read_to_string(dir.join("spaces/main/columns/backlog.md")).unwrap();
        assert!(column.contains("![b.png](../../../attachments/"), "{column}");
        drop(board);
        let board = Board::open(&dir).unwrap();
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        assert_eq!(board.page(&id)[0].name, "b.png");
    }

    #[test]
    fn deleting_a_task_trashes_its_page_and_undo_brings_it_back() {
        let (mut board, dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "task");
        let row = board.snapshot(ColumnId::Backlog)[0].clone();
        let file = dir.join("pic.png");
        fs::write(&file, PNG).unwrap();
        board
            .dispatch(Command::AddImage { id: row.id.clone(), path: file.to_string_lossy().into() })
            .unwrap();
        board.flush().unwrap();
        let page = dir.join("tasks").join(format!("{}.ydoc", row.task_id));
        assert!(page.is_file());

        board.dispatch(Command::Delete { ids: vec![row.id.clone()] }).unwrap();
        board.flush().unwrap();
        assert!(!page.exists());
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].images.len(), 1);
        board.flush().unwrap();
        assert!(page.is_file());
        board.dispatch(Command::Redo).unwrap();
        assert!(board.snapshot(ColumnId::Backlog).is_empty());

        // Undoing the first picture leaves no empty page file behind.
        board.dispatch(Command::Undo).unwrap();
        board.dispatch(Command::Undo).unwrap();
        board.flush().unwrap();
        assert!(!page.exists());
    }

    #[test]
    fn indent_outdent_nesting() {
        let (mut board, _dir) = temp_board();
        for title in ["a", "b"] {
            board
                .dispatch(Command::Create {
                    column: ColumnId::Backlog,
                    after: None,
                    parent: None,
                    title: title.into(),
                })
                .unwrap();
        }
        let rows = board.snapshot(ColumnId::Backlog);
        board
            .dispatch(Command::Indent { id: rows[1].id.clone() })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows[1].depth, 1);
        assert_eq!(rows[1].parent.as_deref(), Some(rows[0].id.as_str()));
        assert_eq!(board.children(&rows[0].id).len(), 1);

        board
            .dispatch(Command::Outdent { id: rows[1].id.clone() })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows[1].depth, 0);
        assert_eq!(rows[1].parent, None);
    }

    /// Outdenting a middle child of a list lands it after the parent's whole
    /// subtree (`outdent_section` reparents before the parent's next
    /// sibling): the text order changes, and the Swift translator builds its
    /// expected text and caret around this.
    #[test]
    fn outdenting_a_middle_child_lands_after_the_parent_subtree() {
        let (mut board, _dir) = temp_board();
        // `Create` without an anchor prepends: build the tree bottom-up.
        for title in ["хлеб", "молочка"] {
            board
                .dispatch(Command::Create {
                    column: ColumnId::Backlog,
                    after: None,
                    parent: None,
                    title: title.into(),
                })
                .unwrap();
        }
        let rows = board.snapshot(ColumnId::Backlog);
        let parent = rows[0].id.clone();
        for title in ["молоко", "", "масло"] {
            board
                .dispatch(Command::Create {
                    column: ColumnId::Backlog,
                    after: None,
                    parent: Some(parent.clone()),
                    title: title.into(),
                })
                .unwrap();
        }
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(
            rows.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(),
            ["молочка", "масло", "", "молоко", "хлеб"]
        );
        let empty = rows.iter().find(|r| r.title.is_empty()).unwrap().id.clone();
        board.dispatch(Command::Outdent { id: empty }).unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        let titles: Vec<_> = rows.iter().map(|r| r.title.as_str()).collect();
        assert_eq!(titles, ["молочка", "масло", "молоко", "", "хлеб"]);
        assert_eq!(rows[3].depth, 0);
    }

    #[test]
    fn undo_redo_per_command() {
        let (mut board, _dir) = temp_board();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "x".into(),
            })
            .unwrap();
        board.dispatch(Command::Undo).unwrap();
        assert!(board.snapshot(ColumnId::Backlog).is_empty());
        board.dispatch(Command::Redo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 1);
    }

    /// Phase 4d: the app-wide menu needs the stack state (`canUndo` /
    /// `canRedo`) without trying an undo. Timer and settings commands never
    /// enter the stack.
    #[test]
    fn can_undo_can_redo_reflect_the_stack() {
        let (mut board, _dir) = temp_board();
        assert!(!board.can_undo());
        assert!(!board.can_redo());
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "x".into(),
            })
            .unwrap();
        assert!(board.can_undo());
        assert!(!board.can_redo());
        board.dispatch(Command::Undo).unwrap();
        assert!(!board.can_undo());
        assert!(board.can_redo());
        board.dispatch(Command::Redo).unwrap();
        assert!(board.can_undo());
        assert!(!board.can_redo());
        // Settings changes do not push undo ops.
        board
            .dispatch(Command::SetAutoMoveDone { enabled: false })
            .unwrap();
        assert!(board.can_undo());
        assert!(!board.can_redo());
    }

    #[test]
    fn a_batch_of_places_adopts_and_undoes_as_one() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "a");
        let a = board.snapshot(ColumnId::Backlog)[0].id.clone();
        for title in ["x", "y"] {
            let after = board.snapshot(ColumnId::Backlog).iter().skip(1).last().map(|r| r.id.clone());
            board
                .dispatch(Command::Create { column: ColumnId::Backlog, after, parent: Some(a.clone()), title: title.into() })
                .unwrap();
        }
        let shape = |board: &Board| {
            board.snapshot(ColumnId::Backlog).into_iter().map(|r| (r.title, r.depth)).collect::<Vec<_>>()
        };
        let before = shape(&board);
        let rows = board.snapshot(ColumnId::Backlog);
        let (x, y) = (rows[1].id.clone(), rows[2].id.clone());
        let to = ColumnId::Backlog;
        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Place { id: x.clone(), to, parent: None, before: None },
                    Command::Place { id: y, to, parent: Some(x), before: None },
                ],
            })
            .unwrap();
        assert_eq!(shape(&board), [("a".into(), 0), ("x".into(), 0), ("y".into(), 1)]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(shape(&board), before);
    }

    #[test]
    fn a_copy_takes_the_pictures_with_it() {
        let (mut board, dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "a");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        let file = dir.join("a.png");
        fs::write(&file, PNG).unwrap();
        board.dispatch(Command::AddImage { id: id.clone(), path: file.to_string_lossy().into_owned() }).unwrap();
        let to = ColumnId::Backlog;
        board.dispatch(Command::Duplicate { id: id.clone(), to, parent: None, before: None }).unwrap();
        let rows = board.snapshot(to);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[1].images, rows[0].images);
        assert!(!rows[1].images.is_empty());
        board.dispatch(Command::Delete { ids: vec![id] }).unwrap();
        assert!(Path::new(&board.snapshot(to)[0].images[0]).is_file());
    }

    #[test]
    fn place_puts_a_task_at_the_top_and_across() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "a");
        create(&mut board, ColumnId::Backlog, "b");
        let titles = |board: &Board, column| {
            board.snapshot(column).into_iter().map(|t| t.title).collect::<Vec<_>>()
        };
        let rows = board.snapshot(ColumnId::Backlog);
        let (a, b) = (rows[0].id.clone(), rows[1].id.clone());
        board
            .dispatch(Command::Place { id: b.clone(), to: ColumnId::Backlog, parent: None, before: Some(a) })
            .unwrap();
        assert_eq!(titles(&board, ColumnId::Backlog), ["b", "a"]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(titles(&board, ColumnId::Backlog), ["a", "b"]);
        let b = board.snapshot(ColumnId::Backlog)[1].id.clone();
        board
            .dispatch(Command::Place { id: b, to: ColumnId::Review, parent: None, before: None })
            .unwrap();
        assert_eq!(titles(&board, ColumnId::Review), ["b"]);
        assert_eq!(titles(&board, ColumnId::Backlog), ["a"]);
    }

    #[test]
    fn move_across_columns_preserves_task_id_and_undo() {
        let (mut board, _dir) = temp_board();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "stay".into(),
            })
            .unwrap();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "move me".into(),
            })
            .unwrap();
        // No anchor prepends, so "move me" (created last) is rows[0].
        let rows = board.snapshot(ColumnId::Backlog);
        let task_id = rows[0].task_id.clone();
        let id = rows[0].id.clone();

        board
            .dispatch(Command::Move {
                ids: vec![id.clone()],
                to: ColumnId::Review,
                after: None,
            })
            .unwrap();
        assert!(board.snapshot(ColumnId::Backlog).iter().all(|r| r.id != id));
        let moved = board.snapshot(ColumnId::Review);
        assert_eq!(moved.len(), 1);
        assert_eq!(moved[0].task_id, task_id);
        assert_eq!(moved[0].title, "move me");

        // One undo returns the task to Backlog.
        board.dispatch(Command::Undo).unwrap();
        let back = board.snapshot(ColumnId::Backlog);
        assert_eq!(back.len(), 2);
        assert!(board.snapshot(ColumnId::Review).is_empty());
        assert_eq!(back[0].task_id, task_id);

        // And redo moves it forward again.
        board.dispatch(Command::Redo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Review).len(), 1);
        assert_eq!(board.snapshot(ColumnId::Review)[0].task_id, task_id);
    }

    /// Moving a parent carries the whole subtree across columns; one undo
    /// brings every row back (owner rule: TaskId survives, SectionId is
    /// fresh after the move and after the undo).
    #[test]
    fn move_across_carries_subtree_and_undos_as_one_step() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        create(&mut board, ColumnId::Backlog, "child");
        // Nest "child" under "parent".
        let rows = board.snapshot(ColumnId::Backlog);
        let (parent, child) = (rows[0].id.clone(), rows[1].id.clone());
        let (parent_task, child_task) = (rows[0].task_id.clone(), rows[1].task_id.clone());
        board.dispatch(Command::Indent { id: child.clone() }).unwrap();

        board
            .dispatch(Command::Move {
                ids: vec![parent.clone()],
                to: ColumnId::InProgress,
                after: None,
            })
            .unwrap();

        let target = board.snapshot(ColumnId::InProgress);
        assert_eq!(target.len(), 2, "parent and subtask moved together");
        assert_eq!(target[0].task_id, parent_task);
        assert_eq!(target[1].task_id, child_task);
        assert_eq!(target[1].depth, 1);
        assert!(board.snapshot(ColumnId::Backlog).is_empty());

        // One undo restores both rows with their TaskIds; SectionIds are
        // fresh (the old source ids no longer exist).
        board.dispatch(Command::Undo).unwrap();
        let back = board.snapshot(ColumnId::Backlog);
        assert_eq!(back.len(), 2);
        assert_eq!(back[0].task_id, parent_task);
        assert_eq!(back[1].task_id, child_task);
        assert_eq!(back[1].depth, 1);
        assert_ne!(back[0].id, parent, "section is recreated on undo");
        assert_ne!(back[1].id, child, "section is recreated on undo");
    }

    /// Moving several rows in one command keeps their relative order in the
    /// target column (every insert goes before the same destination anchor).
    #[test]
    fn move_across_keeps_order_of_multiple_rows() {
        let (mut board, _dir) = temp_board();
        for title in ["a", "b", "c"] {
            create(&mut board, ColumnId::Backlog, title);
        }
        let rows = board.snapshot(ColumnId::Backlog);
        let (a, b) = (rows[0].id.clone(), rows[1].id.clone());

        board
            .dispatch(Command::Move {
                ids: vec![a, b],
                to: ColumnId::Review,
                after: None,
            })
            .unwrap();

        let target = board.snapshot(ColumnId::Review);
        assert_eq!(target.len(), 2);
        assert_eq!(target[0].title, "a");
        assert_eq!(target[1].title, "b");
    }

    /// Owner 2026-12-12: a cross-column move addressed to a subtask moves
    /// the subtask's whole top-level task with the subtree.
    #[test]
    fn move_of_subtask_moves_its_top_level_task() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        create(&mut board, ColumnId::Backlog, "child");
        let rows = board.snapshot(ColumnId::Backlog);
        let parent_task = rows[0].task_id.clone();
        let child = rows[1].id.clone();
        board.dispatch(Command::Indent { id: child.clone() }).unwrap();
        // A grandchild for the whole-subtree assertion, created directly
        // under the subtask.
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(child.clone()),
                title: "grandchild".into(),
            })
            .unwrap();

        // Move addressed to the subtask: its root task travels instead.
        board
            .dispatch(Command::Move {
                ids: vec![child],
                to: ColumnId::Review,
                after: None,
            })
            .unwrap();

        assert!(board.snapshot(ColumnId::Backlog).is_empty());
        let target = board.snapshot(ColumnId::Review);
        assert_eq!(target.len(), 3, "parent, child and grandchild moved");
        assert_eq!(target[0].task_id, parent_task);
        assert_eq!(target[0].depth, 0);
        assert_eq!(target[1].depth, 1);
        assert_eq!(target[2].depth, 2);
        assert_eq!(target[2].title, "grandchild");

        // One undo brings the whole tree back to Backlog.
        board.dispatch(Command::Undo).unwrap();
        let back = board.snapshot(ColumnId::Backlog);
        assert_eq!(back.len(), 3);
        assert_eq!(back[0].task_id, parent_task);
        assert_eq!(back[2].depth, 2);
    }

    /// A multi-select move containing a parent and its own subtask moves
    /// every top-level task once (ids normalize to distinct roots).
    #[test]
    fn move_with_parent_and_its_subtask_moves_each_root_once() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "first");
        create(&mut board, ColumnId::Backlog, "parent");
        create(&mut board, ColumnId::Backlog, "child");
        let rows = board.snapshot(ColumnId::Backlog);
        board
            .dispatch(Command::Indent { id: rows[2].id.clone() })
            .unwrap();

        board
            .dispatch(Command::Move {
                ids: vec![rows[1].id.clone(), rows[2].id.clone(), rows[0].id.clone()],
                to: ColumnId::Review,
                after: None,
            })
            .unwrap();

        let target = board.snapshot(ColumnId::Review);
        assert_eq!(
            target.iter().map(|r| r.title.as_str()).collect::<Vec<_>>(),
            vec!["parent", "child", "first"],
            "two roots in command order, the subtask is not a separate move"
        );
    }

    #[test]
    fn persistence_roundtrip() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let task_id;
        {
            let mut board = Board::open(&dir).unwrap();
            board
                .dispatch(Command::SetAutoMoveDone { enabled: false })
                .unwrap();
            board
                .dispatch(Command::Create {
                    column: ColumnId::InProgress,
                    after: None,
                    parent: None,
                    title: "persisted".into(),
                })
                .unwrap();
            board
                .dispatch(Command::Toggle {
                    id: board.snapshot(ColumnId::InProgress)[0].id.clone(),
                })
                .unwrap();
            board.flush().unwrap();
            task_id = board.snapshot(ColumnId::InProgress)[0].task_id.clone();
        }
        let board = Board::open(&dir).unwrap();
        let rows = board.snapshot(ColumnId::InProgress);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].title, "persisted");
        assert!(rows[0].done);
        assert_eq!(rows[0].task_id, task_id);
        let _ = fs::remove_dir_all(&dir);
    }

    /// Test helper: append a top-level task at the end of the column. The
    /// scenarios below are built in call order; the prepend-on-no-anchor
    /// rule itself (owner 2026-12-12, фаза 4d) is covered by
    /// `create_snapshot_toggle_delete`.
    fn create(board: &mut Board, column: ColumnId, title: &str) {
        let after = board
            .snapshot(column)
            .iter()
            .rev()
            .find(|row| row.depth == 0)
            .map(|row| row.id.clone());
        board
            .dispatch(Command::Create {
                column,
                after,
                parent: None,
                title: title.into(),
            })
            .unwrap();
    }

    #[test]
    fn auto_move_done_toggle_moves_top_level_to_done_top() {
        let (mut board, _dir) = temp_board();
        assert!(board.settings().auto_move_done);
        create(&mut board, ColumnId::Backlog, "a");
        create(&mut board, ColumnId::Backlog, "b");
        let rows = board.snapshot(ColumnId::Backlog);
        let a = rows[0].id.clone();
        let task_id = rows[0].task_id.clone();

        board.dispatch(Command::Toggle { id: a }).unwrap();

        // Task left Backlog, landed checked at the top of Done, TaskId kept.
        let backlog = board.snapshot(ColumnId::Backlog);
        assert_eq!(backlog.len(), 1);
        assert_eq!(backlog[0].title, "b");
        let done = board.snapshot(ColumnId::Done);
        assert_eq!(done.len(), 1);
        assert_eq!(done[0].title, "a");
        assert!(done[0].done);
        assert_eq!(done[0].task_id, task_id);
        assert_ne!(done[0].id, rows[0].id, "section is recreated");

        // Second task also goes to the top, ahead of the first.
        let b = backlog[0].id.clone();
        board.dispatch(Command::Toggle { id: b }).unwrap();
        let done = board.snapshot(ColumnId::Done);
        assert_eq!(done.len(), 2);
        assert_eq!(done[0].title, "b");
        assert_eq!(done[1].title, "a");

        // One undo restores "b" unchecked in Backlog; Done keeps "a".
        board.dispatch(Command::Undo).unwrap();
        let backlog = board.snapshot(ColumnId::Backlog);
        assert_eq!(backlog.len(), 1);
        assert_eq!(backlog[0].title, "b");
        assert!(!backlog[0].done);
        assert_eq!(board.snapshot(ColumnId::Done).len(), 1);

        // Redo checks and moves it again.
        board.dispatch(Command::Redo).unwrap();
        let done = board.snapshot(ColumnId::Done);
        assert_eq!(done.len(), 2);
        assert!(done.iter().all(|r| r.done));
        assert!(board.snapshot(ColumnId::Backlog).is_empty());
    }

    #[test]
    fn auto_move_done_subtask_only_checks() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        create(&mut board, ColumnId::Backlog, "child");
        let rows = board.snapshot(ColumnId::Backlog);
        board
            .dispatch(Command::Indent {
                id: rows[1].id.clone(),
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows[1].depth, 1);

        board
            .dispatch(Command::Toggle {
                id: rows[1].id.clone(),
            })
            .unwrap();

        assert!(board.snapshot(ColumnId::Done).is_empty());
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 2);
        assert!(rows[1].done);
        assert!(!rows[0].done);
    }

    #[test]
    fn auto_move_done_uncheck_in_done_stays() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "a");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board.dispatch(Command::Toggle { id }).unwrap();
        let done_id = board.snapshot(ColumnId::Done)[0].id.clone();

        board
            .dispatch(Command::Toggle { id: done_id })
            .unwrap();

        let done = board.snapshot(ColumnId::Done);
        assert_eq!(done.len(), 1);
        assert!(!done[0].done);
    }

    #[test]
    fn manual_move_to_done_keeps_flag() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "a");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();

        board
            .dispatch(Command::Move {
                ids: vec![id],
                to: ColumnId::Done,
                after: None,
            })
            .unwrap();

        let done = board.snapshot(ColumnId::Done);
        assert_eq!(done.len(), 1);
        assert!(!done[0].done);
    }

    #[test]
    fn auto_move_done_disabled_only_checks() {
        let (mut board, dir) = temp_board();
        board
            .dispatch(Command::SetAutoMoveDone { enabled: false })
            .unwrap();
        assert!(!board.settings().auto_move_done);
        create(&mut board, ColumnId::Backlog, "a");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();

        board.dispatch(Command::Toggle { id }).unwrap();

        assert!(board.snapshot(ColumnId::Done).is_empty());
        let rows = board.snapshot(ColumnId::Backlog);
        assert!(rows[0].done);

        // The setting survives a reopen.
        board.flush().unwrap();
        drop(board);
        let board = Board::open(&dir).unwrap();
        assert!(!board.settings().auto_move_done);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn batch_mutation_persists_across_restart() {
        let (mut board, dir) = temp_board();
        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "a".into(),
                    },
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "b".into(),
                    },
                ],
            })
            .unwrap();
        board.flush().unwrap();
        drop(board);
        let board = Board::open(&dir).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 2);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn batch_backspace_at_start_of_second_task_undos_together() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "x");
        create(&mut board, ColumnId::Backlog, "y");
        let x_id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        let y_id = board.snapshot(ColumnId::Backlog)[1].id.clone();

        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Rename {
                        id: x_id.clone(),
                        title: "xy".into(),
                    },
                    Command::Delete { ids: vec![y_id] },
                ],
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].title, "xy");

        board.dispatch(Command::Undo).unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].title, "x");
        assert_eq!(rows[1].title, "y");
    }

    #[test]
    fn batch_delete_selection_mid_a_to_mid_c_undos_together() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "a");
        create(&mut board, ColumnId::Backlog, "b");
        create(&mut board, ColumnId::Backlog, "c");
        let ids: Vec<String> = board
            .snapshot(ColumnId::Backlog)
            .iter()
            .map(|row| row.id.clone())
            .collect();
        // B has subtasks that are *not* part of the selection: deleting B must
        // promote them to B's parent level instead of dropping them. The
        // second one is anchored to the first because a parentless `Create`
        // now inserts at the top of the subtask list.
        let mut previous_subtask = None;
        for title in ["b1", "b2"] {
            board
                .dispatch(Command::Create {
                    column: ColumnId::Backlog,
                    after: previous_subtask.clone(),
                    parent: Some(ids[1].clone()),
                    title: title.into(),
                })
                .unwrap();
            previous_subtask = board
                .snapshot(ColumnId::Backlog)
                .into_iter()
                .rfind(|row| row.parent.as_deref() == Some(ids[1].as_str()))
                .map(|row| row.id);
        }
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 5);

        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Rename {
                        id: ids[0].clone(),
                        title: "ac".into(),
                    },
                    Command::Delete {
                        ids: vec![ids[1].clone()],
                    },
                    Command::Delete {
                        ids: vec![ids[2].clone()],
                    },
                ],
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].title, "ac");
        assert_eq!(rows[1].title, "b1");
        assert_eq!(rows[2].title, "b2");
        assert_eq!(rows[1].depth, 0);
        assert_eq!(rows[2].depth, 0);

        board.dispatch(Command::Undo).unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 5);
        assert_eq!(rows[0].title, "a");
        assert_eq!(rows[1].title, "b");
        assert_eq!(rows[2].title, "b1");
        assert_eq!(rows[3].title, "b2");
        assert_eq!(rows[4].title, "c");
        assert_eq!(rows[2].depth, 1);
        assert_eq!(rows[3].depth, 1);
    }

    #[test]
    fn enter_in_subtask_creates_sibling_subtask() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        let parent_id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(parent_id.clone()),
                title: "sub".into(),
            })
            .unwrap();
        let sub_id = board.snapshot(ColumnId::Backlog)[1].id.clone();

        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: Some(sub_id),
                parent: Some(parent_id),
                title: "sub2".into(),
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].depth, 0);
        assert_eq!(rows[1].depth, 1);
        assert_eq!(rows[2].depth, 1);
        assert_eq!(rows[2].parent.as_deref(), rows[1].parent.as_deref());
    }

    #[test]
    fn create_without_anchor_is_first_subtask() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        let parent_id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(parent_id.clone()),
                title: "existing".into(),
            })
            .unwrap();
        let existing_id = board.snapshot(ColumnId::Backlog)[1].id.clone();

        // No sibling anchor + a parent means "make it the first subtask".
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(parent_id),
                title: "first".into(),
            })
            .unwrap();

        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[1].title, "first");
        assert_eq!(rows[1].depth, 1);
        assert_eq!(rows[2].title, "existing");
        assert_eq!(rows[2].id, existing_id);
    }

    #[test]
    fn create_after_with_subtasks_inserts_after_entire_subtree() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        let parent_id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(parent_id.clone()),
                title: "sub".into(),
            })
            .unwrap();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: Some(parent_id),
                parent: None,
                title: "next".into(),
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[2].depth, 0);
        assert_eq!(rows[2].parent, None);
        assert_eq!(rows[2].title, "next");
    }

    #[test]
    fn undo_after_batch_and_followup_commands_reverts_in_order() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "one");
        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "two".into(),
                    },
                    Command::Create {
                        column: ColumnId::Done,
                        after: None,
                        parent: None,
                        title: "three".into(),
                    },
                ],
            })
            .unwrap();
        create(&mut board, ColumnId::Done, "four");
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 2);
        assert_eq!(board.snapshot(ColumnId::Done).len(), 2);

        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Done).len(), 1);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 1);
        assert!(board.snapshot(ColumnId::Done).is_empty());
        board.dispatch(Command::Undo).unwrap();
        assert!(board.snapshot(ColumnId::Backlog).is_empty());
    }

    #[test]
    fn batch_rejects_non_mutating_and_nested_commands() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "task");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        let undo_len = board.undo_ops.len();
        let valid = || Command::Rename {
            id: id.clone(),
            title: "renamed".into(),
        };
        let invalid_batches = vec![
            vec![Command::Undo],
            vec![Command::Redo],
            vec![Command::SetAutoMoveDone { enabled: false }],
            // A nested `Batch` is rejected as a whole, even though its contents
            // are mutating.
            vec![Command::Batch {
                commands: vec![valid()],
            }],
            // A valid command followed by a non-mutating one invalidates the
            // whole batch.
            vec![valid(), Command::Undo],
        ];
        for commands in invalid_batches {
            let error = board.dispatch(Command::Batch { commands }).unwrap_err();
            assert!(matches!(error, CoreError::InvalidCommand));
            // Nothing changed and no undo entry was recorded.
            let rows = board.snapshot(ColumnId::Backlog);
            assert_eq!(rows.len(), 1);
            assert_eq!(rows[0].title, "task");
            assert_eq!(board.undo_ops.len(), undo_len);
        }
    }

    #[test]
    fn failed_batch_restores_real_documents_for_next_commands() {
        let (mut board, dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "one");
        // First sub-command would succeed; the second fails, so the whole
        // batch must be rolled back without touching the real document.
        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "two".into(),
                    },
                    Command::Rename {
                        id: "definitely-missing".into(),
                        title: "nope".into(),
                    },
                ],
            })
            .unwrap_err();
        // The real document is still installed: a following command lands in
        // it and must survive a flush + reopen.
        create(&mut board, ColumnId::Backlog, "three");
        let titles: Vec<String> = board
            .snapshot(ColumnId::Backlog)
            .into_iter()
            .map(|row| row.title)
            .collect();
        assert_eq!(titles, ["one", "three"]);

        board.flush().unwrap();
        drop(board);
        let board = Board::open(&dir).unwrap();
        let titles: Vec<String> = board
            .snapshot(ColumnId::Backlog)
            .into_iter()
            .map(|row| row.title)
            .collect();
        assert_eq!(titles, ["one", "three"]);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn ulid_format() {
        let id = new_ulid();
        assert_eq!(id.len(), 26);
        assert!(id
            .chars()
            .all(|c| "0123456789ABCDEFGHJKMNPQRSTVWXYZ".contains(c)));
    }

    #[test]
    fn batch_create_is_one_undo_step() {
        let (mut board, _dir) = temp_board();
        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "a".into(),
                    },
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "b".into(),
                    },
                ],
            })
            .unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 2);

        board.dispatch(Command::Undo).unwrap();
        assert!(board.snapshot(ColumnId::Backlog).is_empty());

        board.dispatch(Command::Redo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 2);
    }

    #[test]
    fn batch_rename_then_create_undos_together() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "task");
        let id = board.snapshot(ColumnId::Backlog)[0].id.clone();

        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Rename {
                        id: id.clone(),
                        title: "renamed".into(),
                    },
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: Some(id.clone()),
                        parent: None,
                        title: "second".into(),
                    },
                ],
            })
            .unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].title, "renamed");
        assert_eq!(rows[1].title, "second");

        board.dispatch(Command::Undo).unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].title, "task");
    }

    #[test]
    fn batch_failed_subcommand_rolls_back_and_keeps_undo_stack() {
        let (mut board, _dir) = temp_board();
        board
            .dispatch(Command::SetAutoMoveDone { enabled: false })
            .unwrap();
        create(&mut board, ColumnId::Backlog, "task");
        create(&mut board, ColumnId::Backlog, "task2");
        create(&mut board, ColumnId::Backlog, "task3");
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 3);
        assert_eq!(board.undo_ops.len(), 3);

        board
            .dispatch(Command::Batch {
                commands: vec![
                    Command::Create {
                        column: ColumnId::Backlog,
                        after: None,
                        parent: None,
                        title: "extra".into(),
                    },
                    Command::Rename {
                        id: "definitely-missing".into(),
                        title: "nope".into(),
                    },
                ],
            })
            .unwrap_err();

        // The failed batch must not have changed the board and must not have
        // touched the undo history: the real documents were never swapped and
        // no batch entry was pushed.
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 3);
        assert_eq!(board.undo_ops.len(), 3);
        assert!(board.redo_ops.is_empty());

        // Three ordinary commands before the failed batch: three undos in
        // reverse order must revert all of them, one action per undo.
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 2);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 1);
        board.dispatch(Command::Undo).unwrap();
        assert!(board.snapshot(ColumnId::Backlog).is_empty());
    }

    #[test]
    fn delete_subtask_keeps_parent() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        let parent_id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(parent_id.clone()),
                title: "sub".into(),
            })
            .unwrap();
        let sub_id = board.snapshot(ColumnId::Backlog)[1].id.clone();

        board.dispatch(Command::Delete { ids: vec![sub_id] }).unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, parent_id);
    }

    #[test]
    fn delete_parent_promotes_subtasks_to_parent_level() {
        let (mut board, _dir) = temp_board();
        create(&mut board, ColumnId::Backlog, "parent");
        let parent_id = board.snapshot(ColumnId::Backlog)[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: Some(parent_id.clone()),
                title: "sub".into(),
            })
            .unwrap();

        board.dispatch(Command::Delete { ids: vec![parent_id] }).unwrap();
        let rows = board.snapshot(ColumnId::Backlog);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].depth, 0);
        assert!(rows[0].parent.is_none());
    }

    // ---- Phase 4: timer, time log, working column ----

    fn ts(secs: i64) -> Timestamp {
        Timestamp::from_second(1_800_000_000 + secs).unwrap()
    }

    fn create_task(board: &mut Board, column: ColumnId, title: &str) -> String {
        let _id = board
            .dispatch(Command::Create {
                column,
                after: None,
                parent: None,
                title: title.into(),
            })
            .unwrap();
        let rows = board.snapshot(column);
        assert_eq!(rows.len(), 1);
        rows[0].task_id.clone()
    }

    /// The SectionId of the only task in `column`.
    fn sole_section_id(board: &Board, column: ColumnId) -> String {
        let rows = board.snapshot(column);
        assert_eq!(rows.len(), 1);
        rows[0].id.clone()
    }

    #[test]
    fn timer_tracks_top_level_tasks_of_the_working_column_only() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        let a_id = create_task(&mut board, ColumnId::InProgress, "a");
        // A subtask of «a» must not be tracked (owner decision).
        let rows = board.snapshot(ColumnId::InProgress);
        let parent_section = rows[0].id.clone();
        board
            .dispatch(Command::Create {
                column: ColumnId::InProgress,
                after: None,
                parent: Some(parent_section),
                title: "sub".into(),
            })
            .unwrap();
        create_task(&mut board, ColumnId::Backlog, "b");
        // «b» is not tracked: the working column is «В работе».
        let _ = board.dispatch(Command::TimerStartPause).unwrap();
        // The pomodoro is running (idle → start); only «a» is active.
        let events = board.drain_events();
        assert!(events.iter().any(|e| e.columns.is_empty()));
        let active: Vec<String> = board.timer().active_tasks.iter().cloned().collect();
        assert_eq!(active, vec![a_id], "only the top-level task is tracked");
        board.set_clock_override(Some(ts(60)));
        // Only time accrues (no phase deadline passed), so tick_timer
        // reports no effect change; the clock is advanced regardless.
        let _ = board.tick_timer();
        let time = board.task_time(&board.snapshot(ColumnId::InProgress)[0].task_id);
        assert_eq!(time.total_ms, 60_000, "one minute accrued for «a»");
        let backlog_time = board.task_time(&board.snapshot(ColumnId::Backlog)[0].task_id);
        assert_eq!(backlog_time.total_ms, 0);
        // The subtask of «a» accrued nothing either (owner decision:
        // top-level tasks of the working column only).
        let sub_time = board
            .task_time(
                &board.snapshot(ColumnId::InProgress)
                    .iter()
                    .find(|row| row.parent.is_some())
                    .unwrap()
                    .task_id,
            );
        assert_eq!(sub_time.total_ms, 0, "subtasks are never tracked");
    }

    /// Advances the (overridden) clock to `to`, ticking at most every
    /// 10 s so the heartbeat does not cut the run as a sleep.
    fn advance_to(board: &mut Board, to: i64) {
        let mut now = 0i64;
        while now < to {
            now += 10;
            board.set_clock_override(Some(ts(now)));
            let _ = board.tick_timer();
        }
    }

    #[test]
    fn move_out_of_working_column_closes_entry_and_time_stays() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        let id = create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        advance_to(&mut board, 60);
        assert_eq!(
            board.task_time(&id).total_ms,
            60_000,
            "one minute accrued for «a»"
        );
        // Move the task out of the working column mid-run.
        let section_id = sole_section_id(&board, ColumnId::InProgress);
        board.dispatch(Command::Move {
            ids: vec![section_id],
            to: ColumnId::Backlog,
            after: None,
        })
        .unwrap();
        // The entry closed at the move moment: the time does not grow.
        advance_to(&mut board, 120);
        assert_eq!(
            board.task_time(&id).total_ms,
            60_000,
            "the moved-out task keeps its time; the gap is not counted"
        );
        // Undo brings the task back: the entry resumes from the undo
        // moment, so it must accrue again.
        board.dispatch(Command::Undo).unwrap();
        advance_to(&mut board, 240);
        // The first entry is 60 s; the resumed entry runs from the undo
        // moment (t=120) to t=240: 120 s.
        assert_eq!(
            board.task_time(&id).total_ms,
            180_000,
            "after undo the entry resumes from the undo moment"
        );
    }

    #[test]
    fn done_moves_the_task_out_of_the_working_column() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        let id = create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        advance_to(&mut board, 60);
        assert_eq!(board.task_time(&id).total_ms, 60_000);
        // Toggle done (auto_move_done moves the top-level task to Done).
        let rows = board.snapshot(ColumnId::InProgress);
        board
            .dispatch(Command::Toggle {
                id: rows[0].id.clone(),
            })
            .unwrap();
        // The task left the working column, so no entry is open; the
        // time accrued so far stays on the task.
        assert!(!board.timer().active_tasks.contains(&id));
        assert_eq!(board.task_time(&id).total_ms, 60_000);
        // The task is in Done now.
        assert_eq!(board.snapshot(ColumnId::Done).len(), 1);
    }

    #[test]
    fn delete_closes_the_entry() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        let id = create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        advance_to(&mut board, 60);
        assert_eq!(board.task_time(&id).total_ms, 60_000);
        let section_id = sole_section_id(&board, ColumnId::InProgress);
        board.dispatch(Command::Delete { ids: vec![section_id] }).unwrap();
        // The entry closed at the delete moment: the time does not grow.
        advance_to(&mut board, 120);
        assert_eq!(
            board.task_time(&id).total_ms,
            60_000,
            "a deleted task keeps its time; the gap is not counted"
        );
        assert!(!board.timer().active_tasks.contains(&id));
    }

    #[test]
    fn set_working_column_changes_what_is_tracked() {
        let (mut board, _dir) = temp_board();
        let id_backlog = create_task(&mut board, ColumnId::Backlog, "b");
        let id_progress = create_task(&mut board, ColumnId::InProgress, "a");
        board
            .dispatch(Command::SetWorkingColumn {
                column: ColumnId::Backlog,
            })
            .unwrap();
        assert_eq!(board.working_column(), ColumnId::Backlog);
        board.dispatch(Command::TimerStartPause).unwrap();
        let tracked = &board.snapshot(ColumnId::Backlog)[0].task_id;
        assert!(board.timer().active_tasks.contains(tracked));
        assert!(!board.timer().active_tasks.contains(&id_progress));
        let _ = id_backlog;
    }

    #[test]
    fn system_sleep_finishes_the_phase_at_its_deadline() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        // Jump past the 25-minute deadline.
        board.set_clock_override(Some(ts(25 * 60 + 10)));
        board.system_sleep().unwrap();
        // The work phase ran to its deadline; time counts the full phase.
        assert_eq!(
            board.task_time(&board.snapshot(ColumnId::InProgress)[0].task_id).total_ms,
            25 * 60_000
        );
        // A sleep cuts the gap: the machine is paused after the interrupt.
        assert!(!board.timer().is_running());
    }

    #[test]
    fn heartbeat_gap_is_not_counted() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        // Track up to t=100s, then sleep: the gap is cut at t=100s.
        board.set_clock_override(Some(ts(100)));
        let _ = board.tick_timer();
        board.set_clock_override(Some(ts(1000)));
        assert!(board.tick_timer().unwrap());
        assert!(!board.timer().is_running());
        assert_eq!(
            board.task_time(&board.snapshot(ColumnId::InProgress)[0].task_id).total_ms,
            100_000
        );
    }

    #[test]
    fn phase_finished_event_is_emitted() {
        let (mut board, _dir) = temp_board();
        board.set_clock_override(Some(ts(0)));
        create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        board.set_clock_override(Some(ts(25 * 60 + 5)));
        assert!(board.tick_timer().unwrap());
        let events = board.drain_events();
        assert!(events.iter().any(|e| e.phase_finished.is_some()));
    }

    #[test]
    fn set_timer_settings_clamps() {
        let (mut board, _dir) = temp_board();
        board
            .dispatch(Command::SetTimerSettings {
                settings: TimerSettings {
                    work_secs: 0,
                    short_break_secs: 0,
                    long_break_secs: 0,
                    long_break_every: 0,
                    auto_start_breaks: true,
                    auto_start_work: false,
                },
            })
            .unwrap();
        let s = board.timer().settings;
        assert_eq!(s.work_secs, 60);
        assert_eq!(s.short_break_secs, 60);
        assert_eq!(s.long_break_secs, 60);
        assert_eq!(s.long_break_every, 2);
    }

    #[test]
    fn time_log_survives_restart() {
        let dir = std::env::temp_dir()
            .join(format!("yatt-core-restart-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        board.set_clock_override(Some(ts(0)));
        let id = create_task(&mut board, ColumnId::InProgress, "a");
        board.dispatch(Command::TimerStartPause).unwrap();
        advance_to(&mut board, 60);
        assert_eq!(board.task_time(&id).total_ms, 60_000);
        board.flush().unwrap();
        drop(board);

        // Reopen on the same directory.
        let mut board = Board::open(&dir).unwrap();
        board.set_clock_override(Some(ts(60)));
        assert_eq!(
            board.task_time(&id).total_ms,
            60_000,
            "the time from before the restart is kept"
        );
        assert!(board.timer().active_tasks.contains(&id));
    }

    #[test]
    fn every_space_has_columns_and_a_done_of_its_own() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        fs::write(
            dir.join("spaces.json"),
            r#"{"spaces":[
                {"id":"main","name":"A","columns":[{"id":"done","name":"Готово","icon":"x","done":true}]},
                {"id":"work","name":"B","columns":[
                    {"id":"todo","name":"Дела","icon":"x"},
                    {"id":"shipped","name":"Выкатил","icon":"x","done":true}]}
            ]}"#,
        )
        .unwrap();
        let (todo, shipped) = (ColumnId::new("todo"), ColumnId::new("shipped"));
        {
            let mut board = Board::open(&dir).unwrap();
            board
                .dispatch(Command::Create {
                    column: todo,
                    after: None,
                    parent: None,
                    title: "release".into(),
                })
                .unwrap();
            let id = board.snapshot(todo)[0].id.clone();
            board.dispatch(Command::Toggle { id }).unwrap();
            assert_eq!(board.snapshot(shipped)[0].title, "release");
            assert!(board.snapshot(ColumnId::Done).is_empty());
            board.flush().unwrap();
            assert!(board.snapshot(ColumnId::Backlog).is_empty());
            let create = Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "nowhere".into(),
            };
            assert!(matches!(board.dispatch(create), Err(CoreError::NotFound)));
        }
        assert!(dir.join("spaces/work/columns/shipped.ydoc").is_file());
        assert_eq!(Board::open(&dir).unwrap().snapshot(shipped).len(), 1);
        fs::remove_dir_all(dir).unwrap();
    }

    /// A drop can put any row, subtask or not, at any level, across columns;
    /// one undo puts it back.
    #[test]
    fn place_moves_any_row_to_any_level() {
        let (mut board, _dir) = temp_board();
        let c = ColumnId::Backlog;
        create(&mut board, c, "b");
        create(&mut board, c, "a");
        create(&mut board, ColumnId::InProgress, "x");
        let shape = |board: &Board, column| {
            board.snapshot(column).iter().map(|r| format!("{}:{}", r.title, r.depth)).collect::<Vec<_>>()
        };
        let id = |board: &Board, column, title: &str| {
            board.snapshot(column).into_iter().find(|r| r.title == title).unwrap().id
        };
        let place = |board: &mut Board, what: String, to, parent: Option<String>, before: Option<String>| {
            board.dispatch(Command::Place { id: what, to, parent, before }).unwrap();
        };
        let (a, b) = (id(&board, c, "a"), id(&board, c, "b"));
        place(&mut board, b, c, Some(a), None);
        assert_eq!(shape(&board, c), ["a:0", "b:1"]);
        // A subtask out to the top level, in front of its parent; then back.
        let (a, b) = (id(&board, c, "a"), id(&board, c, "b"));
        place(&mut board, b, c, None, Some(a));
        assert_eq!(shape(&board, c), ["b:0", "a:0"]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(shape(&board, c), ["a:0", "b:1"]);
        // A subtask to another column, and a task with its subtask under it.
        let b = id(&board, c, "b");
        place(&mut board, b, ColumnId::InProgress, None, None);
        assert_eq!(shape(&board, c), ["a:0"]);
        assert_eq!(shape(&board, ColumnId::InProgress), ["x:0", "b:0"]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(shape(&board, c), ["a:0", "b:1"]);
        assert_eq!(shape(&board, ColumnId::InProgress), ["x:0"]);
        let (a, x) = (id(&board, c, "a"), id(&board, ColumnId::InProgress, "x"));
        place(&mut board, a, ColumnId::InProgress, Some(x), None);
        assert_eq!(shape(&board, c), Vec::<String>::new());
        assert_eq!(shape(&board, ColumnId::InProgress), ["x:0", "a:1", "b:2"]);
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(shape(&board, c), ["a:0", "b:1"]);
        assert_eq!(shape(&board, ColumnId::InProgress), ["x:0"]);
        board.dispatch(Command::Redo).unwrap();
        assert_eq!(shape(&board, ColumnId::InProgress), ["x:0", "a:1", "b:2"]);
        // Never under itself.
        let (a, b) = (id(&board, ColumnId::InProgress, "a"), id(&board, ColumnId::InProgress, "b"));
        assert!(board
            .dispatch(Command::Place { id: a, to: ColumnId::InProgress, parent: Some(b), before: None })
            .is_err());
    }

    /// Deleting and quitting leaves nothing dead on disk: the note's file
    /// moves to the trash (a week of backup), the column is rebuilt without
    /// tombstones, and reopening shows exactly what the grid shows
    /// (owner 2026-12-18). Undo inside the session still works.
    #[test]
    fn shutdown_erases_deleted_task_and_note_from_disk() {
        let (mut board, dir) = temp_board();
        board
            .dispatch(Command::SetAutoMoveDone { enabled: false })
            .unwrap();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "обречённая".into(),
            })
            .unwrap();
        let row = board.snapshot(ColumnId::Backlog)[0].clone();
        board
            .dispatch(Command::SetPageContent {
                id: row.id.clone(),
                items: vec![PageItem {
                    block: String::new(),
                    text: "заметка задачи".into(),
                }],
            })
            .unwrap();
        board.flush().unwrap();
        let column_file = dir.join("spaces/main/columns/backlog.ydoc");
        let after_create = fs::read(&column_file).unwrap().len();

        board
            .dispatch(Command::Delete { ids: vec![row.id.clone()] })
            .unwrap();
        board.flush().unwrap();
        let trashed = dir
            .join("tasks/.trash")
            .join(format!("{}.ydoc", row.task_id));
        assert!(trashed.is_file(), "the note waits in the trash for its week");
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 0);
        // Undo in the session still has the task.
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 1);
        board.dispatch(Command::Redo).unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 0);

        board.shutdown().unwrap();
        let after_shutdown = fs::read(&column_file).unwrap().len();
        assert!(
            after_shutdown < after_create,
            "the rebuilt column ({after_shutdown}) is smaller than the live one ({after_create})"
        );
        assert!(trashed.is_file(), "this week's trash stays as the backup");

        let reopened = Board::open(&dir).unwrap();
        assert_eq!(reopened.snapshot(ColumnId::Backlog).len(), 0);
        assert!(
            reopened.page(&row.task_id).is_empty(),
            "no live page of a deleted task"
        );
    }

    /// Compaction must keep the live tasks: shutdown, reopen, all there
    /// (owner 2026-12-18).
    #[test]
    fn compaction_keeps_live_tasks() {
        let (mut board, dir) = temp_board();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "остаюсь".into(),
            })
            .unwrap();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "тоже".into(),
            })
            .unwrap();
        board.shutdown().unwrap();
        assert_eq!(board.snapshot(ColumnId::Backlog).len(), 2, "in memory after compaction");
        let reopened = Board::open(&dir).unwrap();
        let titles: Vec<String> = reopened
            .snapshot(ColumnId::Backlog)
            .into_iter()
            .map(|r| r.title)
            .collect();
        assert_eq!(titles.len(), 2, "reopened: {titles:?}");
    }

    /// Trash older than its TTL is erased (owner 2026-12-18).    #[test]
    fn stale_trash_is_purged() {
        let (mut board, dir) = temp_board();
        board
            .dispatch(Command::Create {
                column: ColumnId::Backlog,
                after: None,
                parent: None,
                title: "с заметкой".into(),
            })
            .unwrap();
        let row = board.snapshot(ColumnId::Backlog)[0].clone();
        board
            .dispatch(Command::SetPageContent {
                id: row.id.clone(),
                items: vec![PageItem {
                    block: String::new(),
                    text: "текст".into(),
                }],
            })
            .unwrap();
        board.flush().unwrap();
        board
            .dispatch(Command::Delete { ids: vec![row.id.clone()] })
            .unwrap();
        board.flush().unwrap();
        let trashed = dir
            .join("tasks/.trash")
            .join(format!("{}.ydoc", row.task_id));
        assert!(trashed.is_file());

        board.pages.purge_stale_trash(Duration::ZERO).unwrap();
        assert!(!trashed.exists(), "a week-old trash file is gone");
    }
}
