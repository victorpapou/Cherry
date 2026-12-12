//! Spaces: each is a board of its own. `spaces.json` lists them with their
//! columns; a space's column documents live in `spaces/<id>/columns/`.

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// The space the single board of the earlier layout became.
pub(crate) const MAIN_SPACE: &str = "main";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ColumnMeta {
    /// Also the column's file name.
    pub id: String,
    pub name: String,
    /// SF Symbol name.
    pub icon: String,
    /// Ticked tasks go here.
    #[serde(default)]
    pub done: bool,
    /// «Считать здесь время». `None` until the user chooses: then only the
    /// column the timer counted before.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<bool>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Space {
    pub id: String,
    pub name: String,
    pub columns: Vec<ColumnMeta>,
    /// The column the space's timer was last started in.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tracked: Option<String>,
    /// The tab plate's colour: 0 is grey, 1… the app's palette.
    #[serde(default, skip_serializing_if = "is_grey")]
    pub color: u8,
}

fn is_grey(color: &u8) -> bool {
    *color == 0
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Spaces {
    pub spaces: Vec<Space>,
}

impl Spaces {
    /// One space with the four columns the app has had.
    fn initial() -> Self {
        let column = |id: &str, name: &str, icon: &str, done| ColumnMeta {
            id: id.into(),
            name: name.into(),
            icon: icon.into(),
            done,
            timer: None,
        };
        Self {
            spaces: vec![Space {
                id: MAIN_SPACE.into(),
                name: "Мои задачи".into(),
                columns: vec![
                    column("backlog", "Бэклог", "tray", false),
                    column("in_progress", "В работе", "hammer", false),
                    column("review", "На ревью", "eyes", false),
                    column("done", "Готово", "checkmark.circle", true),
                ],
                tracked: None,
                color: 0,
            }],
        }
    }
}

/// Writes `spaces.json` (temp + rename).
pub(crate) fn save(data_dir: &Path, spaces: &Spaces) -> io::Result<()> {
    let file = data_dir.join("spaces.json");
    let tmp = file.with_extension("json.tmp");
    fs::write(&tmp, serde_json::to_vec_pretty(spaces).map_err(io::Error::other)?)?;
    fs::rename(&tmp, &file)
}

pub(crate) fn columns_dir(data_dir: &Path, space: &str) -> PathBuf {
    data_dir.join("spaces").join(space).join("columns")
}

/// Reads `spaces.json`, first moving the earlier layout (`columns/`) into the
/// main space after a copy of it into `backup/`. Safe to repeat.
pub(crate) fn open(data_dir: &Path) -> io::Result<Spaces> {
    let file = data_dir.join("spaces.json");
    let old = data_dir.join("columns");
    let new = columns_dir(data_dir, MAIN_SPACE);
    if old.is_dir() && !new.exists() {
        let backup = data_dir
            .join("backup")
            .join(format!("pre-spaces-{}", Timestamp::now().as_second()));
        copy_files(&old, &backup.join("columns"))?;
        for name in ["settings.json", "timer.json", "timelog.jsonl"] {
            let path = data_dir.join(name);
            if path.is_file() {
                fs::copy(&path, backup.join(name))?;
            }
        }
        if let Some(parent) = new.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::rename(&old, &new)?;
    }
    match fs::read(&file) {
        // A damaged list is an error: writing a fresh one would hide spaces.
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(io::Error::other),
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let spaces = Spaces::initial();
            fs::create_dir_all(data_dir)?;
            save(data_dir, &spaces)?;
            Ok(spaces)
        }
        Err(error) => Err(error),
    }
}

fn copy_files(from: &Path, to: &Path) -> io::Result<()> {
    fs::create_dir_all(to)?;
    for entry in fs::read_dir(from)? {
        let path = entry?.path();
        if let (true, Some(name)) = (path.is_file(), path.file_name()) {
            fs::copy(&path, to.join(name))?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp() -> PathBuf {
        std::env::temp_dir().join(format!("yatt-spaces-{}", uuid::Uuid::new_v4()))
    }

    #[test]
    fn the_old_columns_move_into_the_main_space_once_with_a_copy() {
        let dir = temp();
        fs::create_dir_all(dir.join("columns")).unwrap();
        fs::write(dir.join("columns/backlog.ydoc"), b"tasks").unwrap();

        let first = open(&dir).unwrap();
        assert_eq!(first.spaces[0].columns.len(), 4);
        let moved = columns_dir(&dir, MAIN_SPACE).join("backlog.ydoc");
        assert_eq!(fs::read(&moved).unwrap(), b"tasks");
        assert!(!dir.join("columns").exists());

        assert_eq!(open(&dir).unwrap(), first);
        let backups: Vec<_> = fs::read_dir(dir.join("backup")).unwrap().flatten().collect();
        assert_eq!(backups.len(), 1);
        let copy = backups[0].path().join("columns/backlog.ydoc");
        assert_eq!(fs::read(copy).unwrap(), b"tasks");
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_damaged_list_is_not_replaced() {
        let dir = temp();
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("spaces.json"), b"{").unwrap();
        assert!(open(&dir).is_err());
        assert_eq!(fs::read(dir.join("spaces.json")).unwrap(), b"{");
        fs::remove_dir_all(dir).unwrap();
    }
}
