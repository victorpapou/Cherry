//! Changing the set of spaces and columns. Not part of undo: a change that
//! removes a column also drops the undo history, which may point at it.

use super::*;
use std::fs;

impl Board {
    /// A new space with the three usual columns, at the end.
    pub fn create_space(&mut self, name: &str) -> Result<String, CoreError> {
        let id = new_id();
        let column = |name: &str, icon: &str, done| ColumnMeta {
            id: new_id(),
            name: name.into(),
            icon: icon.into(),
            done,
            timer: None,
        };
        let mut spaces = self.spaces.clone();
        spaces.spaces.push(Space {
            id: id.clone(),
            name: name.into(),
            columns: vec![
                column("Бэклог", "tray", false),
                column("В работе", "hammer", false),
                column("Готово", "checkmark.circle", true),
            ],
            tracked: None,
            color: 0,
        });
        self.apply_spaces(spaces)?;
        Ok(id)
    }

    pub fn rename_space(&mut self, id: &str, name: &str) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        space_mut(&mut spaces, id)?.name = name.into();
        self.apply_spaces(spaces)
    }

    /// Puts a space at `to` in the row of tabs.
    pub fn move_space(&mut self, id: &str, to: usize) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        space_mut(&mut spaces, id)?;
        let from = spaces.spaces.iter().position(|s| s.id == id).unwrap();
        let space = spaces.spaces.remove(from);
        spaces.spaces.insert(to.min(spaces.spaces.len()), space);
        self.apply_spaces(spaces)
    }

    pub fn set_space_color(&mut self, id: &str, color: u8) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        space_mut(&mut spaces, id)?.color = color;
        self.apply_spaces(spaces)
    }

    /// Removes a space with everything in it, files included; never the last
    /// one. The app asks first and waits before calling (owner 2026-12-13).
    pub fn delete_space(&mut self, id: &str) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        let columns: Vec<String> = space_mut(&mut spaces, id)?
            .columns
            .iter()
            .map(|c| c.id.clone())
            .collect();
        if spaces.spaces.len() == 1 {
            return Err(CoreError::InvalidCommand);
        }
        let tasks: Vec<String> = columns
            .iter()
            .flat_map(|c| self.snapshot(ColumnId::new(c)))
            .map(|row| row.task_id)
            .collect();
        let other = spaces.spaces.iter().find(|s| s.id != id).map(|s| s.id.clone());
        // Its timer goes with it.
        if self.viewed == id {
            self.viewed = other.clone().unwrap_or_default();
        }
        if self.timer_space == id {
            let now = self.now();
            let fx = self.timer.stop(now);
            self.apply_timer_fx(fx, None)?;
            if let Some(next) = other {
                self.load_timer(&next)?;
                self.viewed = next;
            }
        }
        spaces.spaces.retain(|s| s.id != id);
        self.apply_spaces(spaces)?;
        self.purge_pages(&tasks)?;
        match fs::remove_dir_all(self.root.join("spaces").join(id)) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(storage(error)),
            _ => Ok(()),
        }
    }

    pub fn add_column(&mut self, space: &str, name: &str, icon: &str) -> Result<ColumnId, CoreError> {
        let id = new_id();
        let mut spaces = self.spaces.clone();
        space_mut(&mut spaces, space)?.columns.push(ColumnMeta {
            id: id.clone(),
            name: name.into(),
            icon: icon.into(),
            done: false,
            timer: None,
        });
        self.apply_spaces(spaces)?;
        Ok(ColumnId::new(&id))
    }

    pub fn update_column(&mut self, column: ColumnId, name: &str, icon: &str) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        let (space, at) = position(&spaces, column)?;
        let meta = &mut spaces.spaces[space].columns[at];
        meta.name = name.into();
        meta.icon = icon.into();
        self.apply_spaces(spaces)
    }

    /// Puts the column at `index` of its space.
    pub fn move_column(&mut self, column: ColumnId, index: usize) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        let (space, at) = position(&spaces, column)?;
        let columns = &mut spaces.spaces[space].columns;
        let meta = columns.remove(at);
        columns.insert(index.min(columns.len()), meta);
        self.apply_spaces(spaces)
    }

    /// Ticked tasks of the column's space go to it from now on.
    pub fn set_done_column(&mut self, column: ColumnId) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        let (space, at) = position(&spaces, column)?;
        for (index, meta) in spaces.spaces[space].columns.iter_mut().enumerate() {
            meta.done = index == at;
        }
        self.apply_spaces(spaces)
    }

    /// Removes a column; its tasks go to `move_to`, which a column with
    /// tasks requires. The last column of a space stays.
    pub fn delete_column(&mut self, column: ColumnId, move_to: Option<ColumnId>) -> Result<(), CoreError> {
        let mut spaces = self.spaces.clone();
        let (space, at) = position(&spaces, column)?;
        if spaces.spaces[space].columns.len() == 1 {
            return Err(CoreError::InvalidCommand);
        }
        let ids: Vec<String> = self
            .snapshot(column)
            .into_iter()
            .filter(|row| row.depth == 0)
            .map(|row| row.id)
            .collect();
        if !ids.is_empty() {
            let to = move_to.filter(|to| *to != column).ok_or(CoreError::InvalidCommand)?;
            self.dispatch(Command::Move { ids, to, after: None })?;
        }
        // The counted column going away stops the timer.
        self.pause_if_tracked(column)?;
        spaces.spaces[space].columns.remove(at);
        self.apply_spaces(spaces)?;
        self.sync_active()
    }

    /// Whether the column shows the timer. Turning off the counted one
    /// stops it.
    pub fn set_column_timer(&mut self, column: ColumnId, on: bool) -> Result<(), CoreError> {
        position(&self.spaces, column)?;
        if !on {
            self.pause_if_tracked(column)?;
        }
        let mut spaces = self.spaces.clone();
        self.choose_timer_columns(&mut spaces);
        let (space, at) = position(&spaces, column)?;
        spaces.spaces[space].columns[at].timer = Some(on);
        self.apply_spaces(spaces)?;
        self.sync_active()
    }

    /// Saves the list, then rebuilds the documents to match it, keeping the
    /// loaded ones. Files of removed columns stay on disk.
    fn apply_spaces(&mut self, spaces: spaces::Spaces) -> Result<(), CoreError> {
        self.flush()?;
        spaces::save(&self.root, &spaces).map_err(storage)?;
        let mut old = std::mem::take(&mut self.docs.columns);
        let mut removed = false;
        for space in &spaces.spaces {
            let dir = spaces::columns_dir(&self.root, &space.id);
            fs::create_dir_all(&dir).map_err(storage)?;
            for meta in &space.columns {
                let id = ColumnId::new(&meta.id);
                let document = match old.iter().position(|c| c.id == id) {
                    Some(at) => old.remove(at).document,
                    None => Document::new(),
                };
                self.docs.columns.push(Column {
                    id,
                    name: meta.name.clone(),
                    space: space.id.clone(),
                    done: meta.done,
                    document,
                });
            }
        }
        removed |= !old.is_empty();
        if removed {
            self.undo_ops.clear();
            self.redo_ops.clear();
        }
        self.dirty = vec![false; self.docs.columns.len()];
        self.spaces = spaces;
        self.version += 1;
        Ok(())
    }
}

/// Short and unique enough for a column or space directory.
fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

fn space_mut<'a>(spaces: &'a mut spaces::Spaces, id: &str) -> Result<&'a mut Space, CoreError> {
    spaces.spaces.iter_mut().find(|s| s.id == id).ok_or(CoreError::NotFound)
}

fn position(spaces: &spaces::Spaces, column: ColumnId) -> Result<(usize, usize), CoreError> {
    spaces
        .spaces
        .iter()
        .enumerate()
        .find_map(|(s, space)| {
            let at = space.columns.iter().position(|c| c.id == column.file_name())?;
            Some((s, at))
        })
        .ok_or(CoreError::NotFound)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn create(board: &mut Board, column: ColumnId, title: &str) {
        board
            .dispatch(Command::Create {
                column,
                after: None,
                parent: None,
                title: title.into(),
            })
            .unwrap();
    }

    #[test]
    fn spaces_and_columns_change_and_persist() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let (space, extra, first);
        {
            let mut board = Board::open(&dir).unwrap();
            space = board.create_space("Work").unwrap();
            first = ColumnId::new(&board.spaces()[1].columns[0].id);
            extra = board.add_column(&space, "Later", "clock").unwrap();
            board.move_column(extra, 0).unwrap();
            board.update_column(extra, "Someday", "clock").unwrap();
            create(&mut board, extra, "task");
            assert!(board.delete_column(extra, None).is_err());
            board.delete_column(extra, Some(first)).unwrap();
            assert_eq!(board.snapshot(first)[0].title, "task");

            // A task crosses spaces by an ordinary move.
            let id = board.snapshot(first)[0].id.clone();
            board
                .dispatch(Command::Move { ids: vec![id], to: ColumnId::Backlog, after: None })
                .unwrap();
            board.flush().unwrap();
        }
        let mut board = Board::open(&dir).unwrap();
        assert_eq!(board.spaces()[1].columns.len(), 3);
        assert_eq!(board.snapshot(ColumnId::Backlog)[0].title, "task");
        board.delete_space(&space).unwrap();
        assert!(board.delete_space("main").is_err());
        fs::remove_dir_all(dir).unwrap();
    }
}

#[cfg(test)]
mod delete_tests {
    use super::*;

    const PNG: &[u8] = &[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
        0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00,
        0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78,
        0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
        0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];

    #[test]
    fn a_space_goes_with_its_tasks_and_files() {
        let dir = std::env::temp_dir().join(format!("yatt-delete-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        let space = board.create_space("gone").unwrap();
        let column = ColumnId::new(&board.spaces().last().unwrap().columns[0].id);
        board
            .dispatch(Command::Create { column, after: None, parent: None, title: "task".into() })
            .unwrap();
        let task = board.snapshot(column)[0].id.clone();
        let picture = dir.join("source.png");
        std::fs::write(&picture, PNG).unwrap();
        board.dispatch(Command::AddImage { id: task.clone(), path: picture.to_string_lossy().into() }).unwrap();
        board.flush().unwrap();
        let count = |name: &str| std::fs::read_dir(dir.join(name)).map(|d| d.count()).unwrap_or(0);
        assert!(count("attachments") > 0 && count("tasks") > 0);

        board.delete_space(&space).unwrap();
        assert!(!dir.join("spaces").join(&space).exists());
        assert_eq!(count("attachments"), 0);
        assert_eq!(count("tasks"), 0);
        // The first space can go too, and the board opens without it.
        board.create_space("stays").unwrap();
        board.delete_space("main").unwrap();
        drop(board);
        let board = Board::open(&dir).unwrap();
        assert_eq!(board.spaces().len(), 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
