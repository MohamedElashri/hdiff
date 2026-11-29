use std::{
    ffi::OsStr,
    fs::{self, File},
    io::{self, BufReader, Write},
    path::{Component, Path, PathBuf},
    sync::Arc,
};

use image::{ImageFormat, RgbaImage};

use crate::images::ImageAsset;

#[cfg(all(target_os = "linux", feature = "bridge"))]
pub(super) fn rename_with_flags(
    source: &Path,
    target: &Path,
    flags: libc::c_uint,
) -> io::Result<()> {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};
    let source = CString::new(source.as_os_str().as_bytes())?;
    let target = CString::new(target.as_os_str().as_bytes())?;
    // The owned, nul-terminated paths remain valid for the call.
    let status = unsafe {
        libc::renameat2(
            libc::AT_FDCWD,
            source.as_ptr(),
            libc::AT_FDCWD,
            target.as_ptr(),
            flags,
        )
    };
    if status == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[derive(Clone)]
pub enum Content {
    Text(Arc<str>),
    Image(Arc<ImageAsset>),
    Binary(Arc<[u8]>),
}

#[derive(Clone)]
pub struct Source {
    pub name: String,
    pub path: Option<PathBuf>,
    pub content: Content,
}

impl Source {
    pub fn text(name: impl Into<String>, body: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            path: None,
            content: Content::Text(Arc::from(body.into())),
        }
    }

    pub fn read(path: &Path) -> Result<Self, String> {
        let bytes = fs::read(path).map_err(|e| format!("Can't read {}. {e}", path.display()))?;
        let mut source = Self::from_bytes(display_name(path), bytes)?;
        source.path = Some(path.to_path_buf());
        Ok(source)
    }

    pub fn from_bytes(name: String, bytes: Vec<u8>) -> Result<Self, String> {
        let format = image::guess_format(&bytes).ok().or_else(|| {
            Path::new(&name)
                .extension()
                .and_then(OsStr::to_str)
                .and_then(ImageFormat::from_extension)
        });

        let content = match ImageAsset::decode(&bytes, format)
            .map_err(|error| format!("Can't open {name}. {error}"))?
        {
            Some(image) => Content::Image(Arc::new(image)),
            None => match decode_text(&bytes) {
                Some(text) => Content::Text(text.into()),
                None => Content::Binary(bytes.into()),
            },
        };

        Ok(Self {
            name,
            path: None,
            content,
        })
    }

    pub fn same_item(&self, other: &Self) -> bool {
        match (&self.content, &other.content) {
            (Content::Text(a), Content::Text(b)) => Arc::ptr_eq(a, b),
            (Content::Image(a), Content::Image(b)) => Arc::ptr_eq(a, b),
            (Content::Binary(a), Content::Binary(b)) => Arc::ptr_eq(a, b),
            _ => false,
        }
    }

    pub fn as_text(&self) -> Option<&str> {
        match &self.content {
            Content::Text(text) => Some(text),
            _ => None,
        }
    }
}

pub(super) fn decode_text(bytes: &[u8]) -> Option<String> {
    if let Some(data) = bytes
        .strip_prefix(&[0xff, 0xfe])
        .or_else(|| bytes.strip_prefix(&[0xfe, 0xff]))
    {
        if data.len() % 2 != 0 {
            return None;
        }
        let little = bytes[0] == 0xff;
        let units: Vec<_> = data
            .chunks_exact(2)
            .map(|b| {
                if little {
                    u16::from_le_bytes([b[0], b[1]])
                } else {
                    u16::from_be_bytes([b[0], b[1]])
                }
            })
            .collect();
        return String::from_utf16(&units).ok();
    }
    let bytes = bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(bytes);
    let text = std::str::from_utf8(bytes).ok()?;
    (!text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t' | '\u{c}')))
    .then(|| text.to_owned())
}

pub fn display_name(path: &Path) -> String {
    path.file_name()
        .unwrap_or(path.as_os_str())
        .to_string_lossy()
        .into_owned()
}

pub fn save_atomic(path: &Path, contents: &[u8]) -> io::Result<()> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut temp = tempfile::NamedTempFile::new_in(parent)?;
    temp.write_all(contents)?;
    temp.persist(path).map_err(|e| e.error)?;
    Ok(())
}

pub(crate) fn is_relative_item_path(path: &Path) -> bool {
    !path.as_os_str().is_empty()
        && path
            .components()
            .all(|part| matches!(part, Component::Normal(_)))
}

pub(super) fn equal_files(a: &Path, b: &Path) -> io::Result<bool> {
    equal_file_streams(File::open(a)?, File::open(b)?)
}

pub(super) fn equal_file_streams(a: File, b: File) -> io::Result<bool> {
    use io::BufRead;
    let mut a = BufReader::with_capacity(64 * 1024, a);
    let mut b = BufReader::with_capacity(64 * 1024, b);
    loop {
        let a_buf = a.fill_buf()?;
        let b_buf = b.fill_buf()?;
        let n = a_buf.len().min(b_buf.len());
        if n == 0 {
            return Ok(a_buf.len() == b_buf.len());
        }
        if a_buf[..n] != b_buf[..n] {
            return Ok(false);
        }
        a.consume(n);
        b.consume(n);
    }
}

pub(crate) fn missing_image_peers(
    a: Option<Source>,
    b: Option<Source>,
    empty: impl Fn() -> Source,
) -> [Source; 2] {
    fn peer(other: Option<&Source>, mut source: Source) -> Source {
        match other.map(|s| &s.content) {
            Some(Content::Image(img)) => {
                source.content =
                    Content::Image(Arc::new(RgbaImage::new(img.width(), img.height()).into()))
            }
            Some(Content::Binary(_)) => source.content = Content::Binary(Arc::from([])),
            _ => {}
        }
        source
    }
    let [missing_a, missing_b] = [peer(b.as_ref(), empty()), peer(a.as_ref(), empty())];
    [a.unwrap_or(missing_a), b.unwrap_or(missing_b)]
}
