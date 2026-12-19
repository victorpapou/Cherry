//! A timer of its own in every space: own time, durations and log. One runs
//! at a time: the loaded one (`timer_space`). The open space is `viewed`; its
//! timer is loaded as soon as nothing else is running, and starting it pauses
//! the one that was.

use super::*;

impl Board {
    /// The main space keeps the files where they have always been.
    pub(crate) fn timer_dir(&self, space: &str) -> PathBuf {
        if space == spaces::MAIN_SPACE {
            self.root.clone()
        } else {
            self.root.join("spaces").join(space)
        }
    }

    /// The open space: the timer shown and controlled from the board.
    pub fn view_space(&mut self, space: &str) -> Result<(), CoreError> {
        if !self.spaces.spaces.iter().any(|s| s.id == space) {
            return Err(CoreError::NotFound);
        }
        self.viewed = space.to_owned();
        if !self.timer.is_running() {
            self.load_timer(space)?;
        }
        Ok(())
    }

    /// Before a command of the open space's timer: pauses the other one and
    /// takes its place.
    pub(crate) fn activate_viewed_timer(&mut self) -> Result<(), CoreError> {
        if self.viewed == self.timer_space {
            return Ok(());
        }
        if self.timer.is_running() {
            let now = self.now();
            let fx = self.timer.pause(now);
            self.apply_timer_fx(fx, None)?;
        }
        let space = self.viewed.clone();
        self.load_timer(&space)
    }

    pub(crate) fn load_timer(&mut self, space: &str) -> Result<(), CoreError> {
        if space == self.timer_space {
            return Ok(());
        }
        self.save_timer_state()?;
        let dir = self.timer_dir(space);
        self.timelog = TimeLog::open(&dir).map_err(|error| CoreError::Storage(error.to_string()))?;
        let mut timer = load_timer_file(&dir).unwrap_or_else(|| {
            let mut timer = Timer::default();
            timer.settings = self.settings.timer;
            timer
        });
        if space == spaces::MAIN_SPACE {
            timer.settings = self.settings.timer;
        }
        self.timer = timer;
        self.timer_space = space.to_owned();
        self.save_settings()?;
        self.sync_active()
    }

    /// Whether the column has the timer: as chosen, or, before any choice,
    /// only the working column (the second one if it is not in the space).
    pub fn column_times(&self, space: &spaces::Space, at: usize) -> bool {
        space.columns[at].timer.unwrap_or_else(|| {
            let working = self.settings.working_column.file_name();
            let default = space.columns.iter().position(|c| c.id == working);
            at == default.unwrap_or(1.min(space.columns.len() - 1))
        })
    }

    /// The column a space's timer counts: the one it was started in, else
    /// the working one, else the first with a timer.
    pub fn tracked_column_of(&self, space: &str) -> Option<ColumnId> {
        let space = self.spaces.spaces.iter().find(|s| s.id == space)?;
        let timed: Vec<&str> = (0..space.columns.len())
            .filter(|at| self.column_times(space, *at))
            .map(|at| space.columns[at].id.as_str())
            .collect();
        let working = self.settings.working_column.file_name();
        space
            .tracked
            .as_deref()
            .filter(|id| timed.contains(id))
            .or_else(|| timed.iter().copied().find(|id| *id == working))
            .or_else(|| timed.first().copied())
            .map(ColumnId::new)
    }

    pub(crate) fn tracked_column(&self) -> Option<ColumnId> {
        self.tracked_column_of(&self.timer_space)
    }

    /// Writes every default down, so a later change of the working column
    /// moves no button.
    pub(crate) fn choose_timer_columns(&self, spaces: &mut spaces::Spaces) {
        for space in &mut spaces.spaces {
            for at in 0..space.columns.len() {
                space.columns[at].timer = Some(self.column_times(space, at));
            }
        }
    }

    /// Pauses the running timer if `column` is what it counts.
    pub(crate) fn pause_if_tracked(&mut self, column: ColumnId) -> Result<(), CoreError> {
        if self.timer.is_running() && self.tracked_column() == Some(column) {
            let now = self.now();
            let fx = self.timer.pause(now);
            self.apply_timer_fx(fx, None)?;
        }
        Ok(())
    }

    /// The open space's timer: the live one, or its saved, paused state.
    pub fn viewed_timer_snapshot(&self) -> TimerSnapshot {
        if self.viewed == self.timer_space {
            return self.timer_snapshot();
        }
        let timer = load_timer_file(&self.timer_dir(&self.viewed)).unwrap_or_default();
        self.snapshot_of(&timer)
    }

    /// The space whose timer is running, if any.
    pub fn running_space(&self) -> Option<&str> {
        self.timer.is_running().then_some(self.timer_space.as_str())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn columns_with_a_timer_are_chosen_and_the_started_one_is_counted() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        let (main, backlog, work) = ("main", ColumnId::Backlog, ColumnId::InProgress);
        assert_eq!(board.tracked_column_of(main), Some(work));

        board.set_column_timer(backlog, true).unwrap();
        assert_eq!(board.tracked_column_of(main), Some(work));
        board.dispatch(Command::SetWorkingColumn { column: backlog }).unwrap();
        assert_eq!(board.tracked_column_of(main), Some(backlog));

        board.dispatch(Command::TimerStartPause).unwrap();
        board.set_column_timer(backlog, false).unwrap();
        assert_eq!(board.running_space(), None);
        assert_eq!(board.tracked_column_of(main), Some(work));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_space_has_a_timer_of_its_own_and_one_runs_at_a_time() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        let space = board.create_space("Work").unwrap();
        board.dispatch(Command::TimerStartPause).unwrap();

        board.view_space(&space).unwrap();
        assert!(!board.viewed_timer_snapshot().is_running);
        assert_eq!(board.running_space(), Some("main"));

        board.dispatch(Command::TimerStopwatch).unwrap();
        assert_eq!(board.running_space(), Some(space.as_str()));
        board.view_space("main").unwrap();
        let main = board.viewed_timer_snapshot();
        assert!(!main.is_running && main.phase != Phase::Idle);
        assert!(dir.join("spaces").join(&space).join("timelog.jsonl").is_file());

        assert!(board.delete_space(&space).is_ok());
        assert_eq!(board.running_space(), None);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn time_of_a_task_is_seen_while_another_space_runs_the_timer() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        let other = board.create_space("Work").unwrap();
        let mut log = TimeLog::open(&board.timer_dir(&other)).unwrap();
        let at: jiff::Timestamp = "2026-01-01T10:00:00Z".parse().unwrap();
        let end: jiff::Timestamp = "2026-01-01T10:05:00Z".parse().unwrap();
        log.entry_opened("task".into(), "s".into(), at).unwrap();
        log.entry_closed("task", "s", end).unwrap();
        assert_eq!(board.task_time("task").total_ms, 300_000);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_due_date_is_set_undone_and_kept_by_a_rename() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        let column = ColumnId::Backlog;
        board
            .dispatch(Command::Create { column, after: None, parent: None, title: "a".into() })
            .unwrap();
        let id = board.snapshot(column)[0].id.clone();
        board.dispatch(Command::SetDue { id: id.clone(), due: Some("2026-12-24".into()) }).unwrap();
        board.dispatch(Command::Rename { id: id.clone(), title: "b".into() }).unwrap();
        assert_eq!(board.snapshot(column)[0].due.as_deref(), Some("2026-12-24"));
        board.dispatch(Command::Undo).unwrap();
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(column)[0].due, None);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn joining_the_first_line_to_the_title_is_one_undo_step() {
        let dir = std::env::temp_dir().join(format!("yatt-core-{}", uuid::Uuid::new_v4()));
        let mut board = Board::open(&dir).unwrap();
        let column = ColumnId::Backlog;
        board
            .dispatch(Command::Create { column, after: None, parent: None, title: "a".into() })
            .unwrap();
        let id = board.snapshot(column)[0].id.clone();
        let items = |text: &str| vec![PageItem { block: String::new(), text: text.into() }];
        board.dispatch(Command::SetPageContent { id: id.clone(), items: items("b\nc") }).unwrap();
        let before: Vec<String> = board.page(&id).into_iter().map(|b| b.text).collect();
        let rest = items("c");
        board.dispatch(Command::MergeUp { id: id.clone(), title: "ab".into(), items: rest }).unwrap();
        assert_eq!(board.snapshot(column)[0].title, "ab");
        board.dispatch(Command::Undo).unwrap();
        assert_eq!(board.snapshot(column)[0].title, "a");
        assert_eq!(board.page(&id).into_iter().map(|b| b.text).collect::<Vec<_>>(), before);
        fs::remove_dir_all(dir).unwrap();
    }
}
