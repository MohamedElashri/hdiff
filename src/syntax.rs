use std::{path::Path, sync::LazyLock};

use serde::{Deserialize, Serialize};
use syntect::{
    easy::HighlightLines,
    highlighting::{Theme, ThemeSet},
    parsing::{SyntaxReference, SyntaxSet},
};

static SYNTAXES: LazyLock<SyntaxSet> = LazyLock::new(SyntaxSet::load_defaults_newlines);
static THEMES: LazyLock<ThemeSet> = LazyLock::new(|| {
    let mut themes = ThemeSet::load_defaults();
    crate::syntax_themes::extend(&mut themes);
    themes
});

#[derive(Deserialize)]
pub struct Input {
    name: String,
    text: String,
}

#[derive(Serialize)]
pub struct Side {
    pub language: String,
    lines: Vec<Vec<Run>>,
}

#[derive(Serialize)]
pub struct Coloring {
    sides: [Option<Side>; 2],
    #[serde(flatten)]
    colors: ThemeColors,
}

#[derive(Serialize)]
pub struct ThemeColors {
    background: Option<u32>,
    foreground: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    tokens: Option<Vec<u32>>,
}

impl From<&Theme> for ThemeColors {
    fn from(theme: &Theme) -> Self {
        Self {
            background: theme.settings.background.map(rgb),
            foreground: theme.settings.foreground.map(rgb),
            tokens: theme
                .name
                .as_ref()
                .filter(|name| name.starts_with("hdiff "))
                .map(|_| {
                    theme
                        .scopes
                        .iter()
                        .filter_map(|item| item.style.foreground.map(rgb))
                        .collect()
                }),
        }
    }
}

#[derive(Serialize)]
struct Run {
    start: usize,
    length: usize,
    rgb: u32,
}

pub fn catalog() -> Vec<&'static str> {
    let mut names: Vec<_> = SYNTAXES
        .syntaxes()
        .iter()
        .filter(|syntax| !syntax.hidden && syntax.name != "Plain Text")
        .map(|syntax| syntax.name.as_str())
        .collect();
    names.sort_unstable_by_key(|name| name.to_lowercase());
    names.dedup();
    names
}

pub fn highlight(
    inputs: [Input; 2],
    language: Option<&str>,
    theme: &str,
) -> Result<Coloring, String> {
    let theme = find_theme(theme)?;
    let [a, b] = inputs;
    Ok(Coloring {
        sides: [
            highlight_side(a, language, theme)?,
            highlight_side(b, language, theme)?,
        ],
        colors: theme.into(),
    })
}

pub fn theme_colors(theme: &str) -> Result<ThemeColors, String> {
    find_theme(theme).map(Into::into)
}

fn find_theme(theme: &str) -> Result<&'static Theme, String> {
    THEMES
        .themes
        .get(theme)
        .ok_or_else(|| "The syntax theme is unavailable.".to_owned())
}

fn rgb(color: syntect::highlighting::Color) -> u32 {
    u32::from_be_bytes([0, color.r, color.g, color.b])
}

fn detect(input: &Input, language: Option<&str>) -> Option<&'static SyntaxReference> {
    if let Some(language) = language {
        return SYNTAXES.find_syntax_by_name(language);
    }
    let name = input.name.split(" @ ").next().unwrap_or(&input.name);
    let path = Path::new(name);
    path.file_name()
        .and_then(|name| name.to_str())
        .and_then(|name| SYNTAXES.find_syntax_by_extension(name))
        .or_else(|| {
            let extension = path.extension()?.to_str()?.to_ascii_lowercase();
            SYNTAXES.find_syntax_by_extension(&extension)
        })
        .or_else(|| SYNTAXES.find_syntax_by_first_line(input.text.lines().next()?))
}

fn highlight_side(
    input: Input,
    language: Option<&str>,
    theme: &Theme,
) -> Result<Option<Side>, String> {
    let Some(syntax) = detect(&input, language) else {
        return Ok(None);
    };
    let mut highlighter = HighlightLines::new(syntax, theme);
    let mut lines = Vec::new();
    for line in input.text.split_inclusive('\n') {
        // Leave unusually long lines readable without putting pathological regexes on the hot path.
        if line.len() > 32_768 {
            lines.push(Vec::new());
            continue;
        }
        let line_runs = highlighter
            .highlight_line(line, &SYNTAXES)
            .map_err(|error| error.to_string())?;
        let mut offset = 0;
        let mut runs = Vec::new();
        for (style, fragment) in line_runs {
            let length = fragment.encode_utf16().count();
            if theme.settings.foreground != Some(style.foreground) && length > 0 {
                runs.push(Run {
                    start: offset,
                    length,
                    rgb: rgb(style.foreground),
                });
            }
            offset += length;
        }
        lines.push(runs);
    }
    Ok(Some(Side {
        language: syntax.name.clone(),
        lines,
    }))
}
