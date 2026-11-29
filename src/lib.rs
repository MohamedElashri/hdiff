pub mod files;
pub mod images;
pub mod text_diff;

#[cfg(feature = "bridge")]
mod bridge;
#[cfg(feature = "bridge")]
mod syntax;
#[cfg(feature = "bridge")]
mod syntax_themes;
