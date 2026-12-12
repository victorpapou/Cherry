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

    /// The column a space's timer counts: the chosen one if it is there,
    /// else the second («В работе» in a new space).
    pub(crate) fn tracked_column(&self) -> Option<ColumnId> {
        let columns = &self.spaces.spaces.iter().find(|s| s.id == self.timer_space)?.columns;
        let chosen = self.settings.working_column;
        if columns.iter().any(|c| c.id == chosen.file_name()) {
            return Some(chosen);
        }
        columns.get(1).or(columns.first()).map(|c| ColumnId::new(&c.id))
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
}
