use std::{
    fs,
    path::{Path, PathBuf},
};

use super::{g, git_path};

const VERSION: &str = "version https://git-lfs.github.com/spec/v1";

pub(super) fn hydrate(root: &Path, data: Vec<u8>) -> Vec<u8> {
    let Some((oid, size)) = pointer(&data) else {
        return data;
    };
    let Some(cache) = cache_root(root) else {
        return data;
    };
    let object = cache
        .join("objects")
        .join(&oid[..2])
        .join(&oid[2..4])
        .join(oid);
    if !fs::metadata(&object).is_ok_and(|metadata| metadata.is_file() && metadata.len() == size) {
        return data;
    }
    match fs::read(object) {
        Ok(content) if u64::try_from(content.len()) == Ok(size) => content,
        _ => data,
    }
}

fn pointer(data: &[u8]) -> Option<(&str, u64)> {
    if data.len() >= 1024 || !data.ends_with(b"\n") {
        return None;
    }
    let mut lines = std::str::from_utf8(data).ok()?.lines();
    if lines.next()? != VERSION {
        return None;
    }
    let mut oid = None;
    let mut size = None;
    for line in lines {
        let (key, value) = line.split_once(' ')?;
        match key {
            "oid" if oid.is_none() => {
                let hash = value.strip_prefix("sha256:")?;
                if hash.len() != 64
                    || !hash
                        .bytes()
                        .all(|digit| digit.is_ascii_digit() || (b'a'..=b'f').contains(&digit))
                {
                    return None;
                }
                oid = Some(hash);
            }
            "size" if size.is_none() => {
                if value.is_empty() || !value.bytes().all(|digit| digit.is_ascii_digit()) {
                    return None;
                }
                size = Some(value.parse().ok()?);
            }
            // LFS extensions can transform the stored content. Preserve the pointer unless
            // that conversion is available so the comparison does not show encoded data.
            _ => return None,
        }
    }
    oid.zip(size)
}

fn cache_root(root: &Path) -> Option<PathBuf> {
    fn path(output: std::process::Output) -> PathBuf {
        git_path(output.stdout.strip_suffix(b"\n").unwrap_or(&output.stdout))
    }
    let configured = g(root, &["config", "--path", "--get", "lfs.storage"])
        .ok()
        .map(path);
    if let Some(directory) = &configured
        && directory.is_absolute()
    {
        return Some(directory.clone());
    }
    let git_dir = path(
        g(
            root,
            &["rev-parse", "--path-format=absolute", "--git-common-dir"],
        )
        .ok()?,
    );
    Some(git_dir.join(configured.unwrap_or_else(|| PathBuf::from("lfs"))))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::files::Repository;

    #[test]
    fn git_previews_read_cached_lfs_objects_without_fetching() {
        let temporary = tempfile::tempdir().unwrap();
        let root = temporary.path();
        g(root, &["init", "-q"]).unwrap();
        g(root, &["config", "user.email", "test@example.invalid"]).unwrap();
        g(root, &["config", "user.name", "Fixture"]).unwrap();
        let data = b"original contents\n";
        let oid = "8ebfda4fe17813f754b7da237ea36b039c762c7043490b9cecc9b5bd139bd883";
        let pointer = format!("{VERSION}\noid sha256:{oid}\nsize {}\n", data.len());
        fs::write(root.join("fixture.txt"), &pointer).unwrap();
        g(root, &["add", "fixture.txt"]).unwrap();
        g(
            root,
            &["-c", "commit.gpgsign=false", "commit", "-qm", "Add pointer"],
        )
        .unwrap();
        fs::write(root.join("fixture.txt"), "working copy\n").unwrap();
        let repo = Repository::compare(root, "HEAD", "").unwrap();
        let row = &repo.rows[0];
        assert_eq!(repo.pair(row).unwrap()[0].as_text(), Some(pointer.as_str()));

        let cache = root
            .join(".git/lfs/objects")
            .join(&oid[..2])
            .join(&oid[2..4]);
        fs::create_dir_all(&cache).unwrap();
        fs::write(cache.join(oid), data).unwrap();
        let pair = repo.pair(row).unwrap();
        assert_eq!(pair[0].as_text(), Some("original contents\n"));
        assert_eq!(pair[1].as_text(), Some("working copy\n"));

        fs::write(cache.join(oid), b"truncated").unwrap();
        assert_eq!(repo.pair(row).unwrap()[0].as_text(), Some(pointer.as_str()));
    }
}
