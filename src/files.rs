//! Filesystem and repository inputs used by the comparison engine.

mod folder;
mod repository;
mod source;

pub use folder::{EntryType, FolderOptions, FolderRow, Folders};
pub use repository::{Commit, GitRow, Repository};
pub use source::{Content, Source, display_name, save_atomic};

#[cfg(feature = "bridge")]
pub(crate) use folder::workflows as folder_workflows;
#[cfg(feature = "bridge")]
pub(crate) use repository::repository_browser;
pub(crate) use source::{is_relative_item_path, missing_image_peers};

#[cfg(all(target_os = "linux", feature = "bridge"))]
pub(crate) mod text_edits;

#[cfg(test)]
fn sandbox() -> tempfile::TempDir {
    use std::{fs, path::Path};

    let target = Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
    fs::create_dir_all(&target).unwrap();
    tempfile::tempdir_in(target).unwrap()
}
