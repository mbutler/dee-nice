// Copyright (C) 2026 Matthew Butler
//
// dee-nice is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

//! Where the shell finds mpv, ffmpeg, and ffprobe.
//!
//! A copy beside this executable wins, including an mpv.app nested in the same
//! folder. A universal app keeps each architecture in its own folder, named
//! with this process's `std::env::consts::ARCH`, and that folder is next. Then
//! the `DEE_NICE_*` override. `PATH` is the developer fallback.

use std::path::{Path, PathBuf};

pub fn find_tool(env_var: &str, file_name: &str) -> Option<PathBuf> {
    if let Some(path) = bundled_tool(file_name) {
        return Some(path);
    }
    if let Some(path) = env_file(env_var) {
        return Some(path);
    }
    on_path(file_name)
}

fn bundled_tool(file_name: &str) -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let dir = exe.parent()?;
    bundled_in(dir, file_name)
}

pub(crate) fn bundled_in(dir: &Path, file_name: &str) -> Option<PathBuf> {
    bundled_for_arch(dir, file_name, std::env::consts::ARCH)
}

fn bundled_for_arch(dir: &Path, file_name: &str, arch: &str) -> Option<PathBuf> {
    file_in(dir, file_name).or_else(|| file_in(&dir.join(arch), file_name))
}

/// A tool file, a conda-style `bin/` tool, or the executable inside `name.app`.
fn file_in(dir: &Path, file_name: &str) -> Option<PathBuf> {
    let sibling = dir.join(file_name);
    if sibling.is_file() {
        return Some(sibling);
    }
    let in_bin = dir.join("bin").join(file_name);
    if in_bin.is_file() {
        return Some(in_bin);
    }
    let nested = dir
        .join(format!("{file_name}.app"))
        .join("Contents")
        .join("MacOS")
        .join(file_name);
    nested.is_file().then_some(nested)
}

fn env_file(var: &str) -> Option<PathBuf> {
    let path = PathBuf::from(std::env::var_os(var)?);
    path.is_file().then_some(path)
}

fn on_path(file_name: &str) -> Option<PathBuf> {
    let paths = std::env::var_os("PATH")?;
    for directory in std::env::split_paths(&paths) {
        let candidate = directory.join(file_name);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static NEXT_DIR: AtomicU64 = AtomicU64::new(0);

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            let tick = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|duration| duration.as_nanos())
                .unwrap_or(0);
            let n = NEXT_DIR.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!("dee-nice-tools-{tick}-{n}"));
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn a_sibling_tool_wins_over_a_nested_app() {
        let dir = TempDir::new();
        let sibling = dir.0.join("mpv");
        fs::write(&sibling, b"sibling").unwrap();
        let nested = dir.0.join("mpv.app/Contents/MacOS");
        fs::create_dir_all(&nested).unwrap();
        fs::write(nested.join("mpv"), b"nested").unwrap();
        assert_eq!(bundled_in(&dir.0, "mpv"), Some(sibling));
    }

    #[test]
    fn a_nested_app_is_the_bundled_tool_when_there_is_no_sibling() {
        let dir = TempDir::new();
        let nested = dir.0.join("mpv.app/Contents/MacOS/mpv");
        fs::create_dir_all(nested.parent().unwrap()).unwrap();
        fs::write(&nested, b"nested").unwrap();
        assert_eq!(bundled_in(&dir.0, "mpv"), Some(nested));
        assert_eq!(bundled_in(&dir.0, "ffmpeg"), None);
    }

    #[test]
    fn the_running_arch_folder_supplies_a_bin_tool_and_a_nested_player() {
        let dir = TempDir::new();
        let arch = dir.0.join("x86_64");
        let ffmpeg = arch.join("bin/ffmpeg");
        fs::create_dir_all(ffmpeg.parent().unwrap()).unwrap();
        fs::write(&ffmpeg, b"ffmpeg").unwrap();
        let nested = arch.join("mpv.app/Contents/MacOS/mpv");
        fs::create_dir_all(nested.parent().unwrap()).unwrap();
        fs::write(&nested, b"mpv").unwrap();
        assert_eq!(bundled_for_arch(&dir.0, "ffmpeg", "x86_64"), Some(ffmpeg));
        assert_eq!(bundled_for_arch(&dir.0, "mpv", "x86_64"), Some(nested));
        assert_eq!(bundled_for_arch(&dir.0, "ffmpeg", "aarch64"), None);
    }

    #[test]
    fn a_sibling_wins_over_the_arch_folder() {
        let dir = TempDir::new();
        let sibling = dir.0.join("ffmpeg");
        fs::write(&sibling, b"sibling").unwrap();
        let arch_bin = dir.0.join("aarch64/bin");
        fs::create_dir_all(&arch_bin).unwrap();
        fs::write(arch_bin.join("ffmpeg"), b"arch").unwrap();
        assert_eq!(bundled_for_arch(&dir.0, "ffmpeg", "aarch64"), Some(sibling));
    }
}
