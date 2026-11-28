use hdiff::{files, text_diff};
mod theme;
mod views;

use std::{
    collections::BTreeMap,
    env,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, mpsc},
};

use eframe::egui::{
    self, Align, Align2, Color32, FontId, Frame, Id, Key, Layout, Margin, Rect, RichText,
    ScrollArea, Sense, Stroke, Ui, Vec2, pos2, vec2,
};
use files::{
    Commit, Content, EntryType, FolderRow, Folders, Repository, Source, display_name, save_atomic,
};
use text_diff::{Choice, Diff, Kind, Merge, MergeDraft, Part};
use theme::*;
use views::{ImageAlignment, ImageState, ImageView, TextAction, TextLayout, TextOptions, TextView};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Mode {
    Text,
    Images,
    Folders,
    Merge,
    Git,
}

impl Mode {
    const ALL: [Self; 5] = [
        Self::Text,
        Self::Images,
        Self::Folders,
        Self::Merge,
        Self::Git,
    ];

    fn name(self) -> &'static str {
        match self {
            Self::Text => "Text",
            Self::Images => "Images",
            Self::Folders => "Folders",
            Self::Merge => "Merge",
            Self::Git => "Git",
        }
    }

    fn title(self) -> &'static str {
        match self {
            Self::Text => "Text comparison",
            Self::Images => "Image comparison",
            Self::Folders => "Folder comparison",
            Self::Merge => "Merge text",
            Self::Git => "Git changes",
        }
    }
}

#[derive(Default)]
struct Args {
    compare: Vec<PathBuf>,
    merge: bool,
    output: Option<PathBuf>,
}

impl Args {
    fn parse() -> Result<Option<Self>, String> {
        let mut result = Self::default();
        let mut args = env::args_os().skip(1);
        let mut options = true;
        while let Some(arg) = args.next() {
            if !options {
                result.compare.push(arg.into());
                continue;
            }
            match arg.to_str() {
                Some("--") => options = false,
                Some("--merge") => result.merge = true,
                Some("--output") => {
                    result.output = Some(args.next().ok_or("Give --output a file path.")?.into())
                }
                Some("--help" | "-h") => {
                    println!("hdiff [A B]\nhdiff --merge BASE A B [--output FILE]");
                    return Ok(None);
                }
                Some(s) if s.starts_with('-') => return Err(format!("Unknown option {s}.")),
                _ => result.compare.push(arg.into()),
            }
        }
        if result.merge && result.compare.len() != 3 {
            return Err("Use --merge BASE A B with three text files.".into());
        }
        if !result.merge && (result.compare.len() > 2 || result.output.is_some()) {
            return Err("Give hdiff up to two paths to compare.".into());
        }
        Ok(Some(result))
    }
}

fn main() {
    let args = match Args::parse() {
        Ok(Some(args)) => args,
        Ok(None) => return,
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(2);
        }
    };
    let merge_saved = Arc::new(Mutex::new(false));
    let has_output = args.output.is_some();
    let icon = eframe::icon_data::from_png_bytes(include_bytes!("../assets/hdiff.png"))
        .expect("the bundled hdiff icon is a valid PNG");
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("hdiff")
            .with_app_id("hdiff")
            .with_icon(icon)
            .with_inner_size([1240.0, 790.0])
            .with_min_inner_size([815.0, 570.0]),
        ..Default::default()
    };
    let merge_status = merge_saved.clone();
    let execution = eframe::run_native(
        "hdiff",
        options,
        Box::new(move |cc| {
            theme::install(&cc.egui_ctx);
            Ok(Box::new(Workbench::new(args, merge_status, &cc.egui_ctx)))
        }),
    );
    if let Err(error) = execution {
        eprintln!("Could not start hdiff. {error}");
        std::process::exit(1);
    }
    if has_output && !*merge_saved.lock().unwrap() {
        std::process::exit(1);
    }
}

type Slots = [Option<Source>; 2];

fn empty_slots() -> Slots {
    [None, None]
}

fn sample_text() -> [Source; 2] {
    [
        Source::text(
            "launch-plan.md",
            concat!(
                "# Product launch plan\n",
                "\n",
                "Release the desktop app to 4,000 early users.\n",
                "Launch window: Tuesday, October 14 at 09:00.\n",
                "\n",
                "## Before launch\n",
                "- Confirm the release build\n",
                "- Publish the help center guide\n",
                "- Send the team briefing\n",
                "\n",
                "## Launch day\n",
                "Post the release notes at 09:00.\n",
                "Watch crash reports and support requests.\n",
                "\n",
                "## Follow-up\n",
                "Share the first-day usage summary.\n",
                "Collect feedback from the launch group.\n",
                "\n",
                "Questions? Contact the release lead.\n",
            ),
        ),
        Source::text(
            "launch-plan-revised.md",
            concat!(
                "# Product launch plan\n",
                "\n",
                "Release the desktop app to 6,500 early users.\n",
                "Launch window: Wednesday, October 15 at 10:30.\n",
                "\n",
                "## Before launch\n",
                "- Confirm the release build\n",
                "- Publish the help center guide\n",
                "- Send the team briefing\n",
                "- Prepare the status page\n",
                "\n",
                "## Launch day\n",
                "Post the release notes at 10:30.\n",
                "Watch crash reports and support requests.\n",
                "Keep the status page up to date.\n",
                "\n",
                "## Follow-up\n",
                "Share the first-day usage summary.\n",
                "Collect feedback from the launch group.\n",
                "Schedule a review for Friday.\n",
                "\n",
                "Questions? Contact the release lead.\n",
            ),
        ),
    ]
}

fn sample_merge() -> [Source; 3] {
    [
        Source::text(
            "agenda-a.txt",
            "Workshop agenda\nMeet at the library at 10:30.\nBring a pencil.\nLeave notes at the desk.\n",
        ),
        Source::text(
            "agenda-base.txt",
            "Workshop agenda\nMeet at the library at 10:00.\nBring a notebook.\nLeave notes at the desk.\n",
        ),
        Source::text(
            "agenda-b.txt",
            "Workshop agenda\nMeet at the park at 09:30.\nBring a notebook.\nShare a photo after the walk.\n",
        ),
    ]
}

struct Banner {
    text: String,
    error: bool,
}
struct Paste {
    values: [String; 2],
    targets: [bool; 2],
}

enum ComparisonRequest {
    Paths(Vec<PathBuf>, usize),
    Pair([Source; 2]),
    Source(Source, usize),
    Merge([Option<Source>; 3]),
    MergePaths(Vec<PathBuf>, usize),
    Repository(PathBuf),
    Pasted([Option<Source>; 2]),
}

enum TabAction {
    New(Mode),
    Open(ComparisonRequest),
    Return,
}

struct Job<T>(mpsc::Receiver<T>);

impl<T: Send + 'static> Job<T> {
    fn start(ctx: &egui::Context, run: impl FnOnce() -> T + Send + 'static) -> Self {
        let (tx, rx) = mpsc::sync_channel(1);
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            if tx.send(run()).is_ok() {
                ctx.request_repaint();
            }
        });
        Self(rx)
    }

    fn take(job: &mut Option<Self>) -> Option<T> {
        let result = job.as_ref()?.0.try_recv();
        match result {
            Ok(value) => {
                *job = None;
                Some(value)
            }
            Err(mpsc::TryRecvError::Disconnected) => {
                *job = None;
                None
            }
            Err(mpsc::TryRecvError::Empty) => None,
        }
    }
}

struct Preview {
    sources: [Source; 2],
    diff: Option<Diff>,
    layout: TextLayout,
    image: ImageState,
}

impl Preview {
    fn new(sources: [Source; 2]) -> Self {
        let diff = sources[0]
            .as_text()
            .zip(sources[1].as_text())
            .map(|(a, b)| Diff::new(a, b, false));
        Self {
            sources,
            diff,
            layout: TextLayout::default(),
            image: ImageState::default(),
        }
    }

    fn draw(&mut self, ui: &mut Ui, height: f32) {
        match (&self.sources[0].content, &self.sources[1].content) {
            (Content::Text(_), Content::Text(_)) => {
                views::text_rows(
                    ui,
                    self.diff.as_ref().unwrap(),
                    &mut self.layout,
                    TextOptions {
                        view: TextView::Blocks,
                        wrap: true,
                        numbers: true,
                        collapse: false,
                        selected: None,
                        search: "",
                        search_row: None,
                        jump: None,
                        height,
                    },
                );
            }
            (Content::Image(a), Content::Image(b)) => self.image.render(ui, [a, b], height),
            (Content::Binary(a), Content::Binary(b)) => views::binary(ui, a, b, height),
            _ => views::empty(ui, Icon::Split, "Different file types", "", height),
        }
    }
}

type PreviewJob = Job<Result<Preview, String>>;

struct Session {
    id: u64,
    ctx: egui::Context,
    parent: Option<(u64, Mode)>,
    action: Option<TabAction>,
    show_changes: bool,
    mode: Mode,
    text: Slots,
    shelf: Vec<Source>,
    images: Slots,
    diff: Diff,
    text_layout: TextLayout,
    diff_job: Option<Job<Diff>>,
    diff_anchor: Option<(usize, usize)>,
    text_view: TextView,
    ignore: bool,
    collapse: bool,
    wrap: bool,
    numbers: bool,
    active_change: Option<usize>,
    jump: Option<usize>,
    search_visible: bool,
    search_focus: bool,
    query: String,
    match_row: Option<usize>,
    demo: bool,
    banner: Option<Banner>,
    paste: Option<Paste>,
    image: ImageState,
    folder_paths: [Option<PathBuf>; 2],
    folders: Option<Arc<Folders>>,
    folder_job: Option<Job<Result<Folders, String>>>,
    folder_selection: Option<PathBuf>,
    staged_roots: Option<[PathBuf; 2]>,
    copy_job: Option<Job<Vec<(PathBuf, Result<(), String>)>>>,
    copy_errors: BTreeMap<PathBuf, String>,
    preview: Option<Preview>,
    preview_job: Option<PreviewJob>,
    preview_requested: bool,
    preview_error: Option<String>,
    preview_version: u64,
    folder_pick: Option<usize>,
    folder_filter: String,
    only_changed: bool,
    staged: BTreeMap<PathBuf, usize>,
    confirm_copy: bool,
    merge_inputs: [Option<Source>; 3],
    merge: Option<Merge>,
    merge_selected: Option<usize>,
    merge_preview: bool,
    merge_draft: Option<MergeDraft>,
    last_merge_save: Option<String>,
    merge_output: Option<PathBuf>,
    merge_saved: Arc<Mutex<bool>>,
    git_path: Option<PathBuf>,
    git_a: String,
    git_b: String,
    git_filter: String,
    repo: Option<Arc<Repository>>,
    repo_job: Option<Job<Result<Repository, String>>>,
    history_job: Option<Job<Result<Vec<Commit>, String>>>,
    history_pair_job: Option<Job<Result<[Source; 2], String>>>,
    git_pick: Option<usize>,
    history: Vec<Commit>,
    history_a: Option<usize>,
    history_limit: usize,
    history_loaded: usize,
    settings_open: bool,
    settings_section: usize,
    font_scale: f32,
    about_open: bool,
}

impl Session {
    fn new(id: u64, mode: Mode, ctx: &egui::Context, merge_saved: Arc<Mutex<bool>>) -> Self {
        Self {
            id,
            ctx: ctx.clone(),
            parent: None,
            action: None,
            show_changes: false,
            mode,
            text: empty_slots(),
            shelf: Vec::new(),
            images: empty_slots(),
            diff: Diff::default(),
            text_layout: TextLayout::default(),
            diff_job: None,
            diff_anchor: None,
            text_view: TextView::Blocks,
            ignore: false,
            collapse: false,
            wrap: false,
            numbers: true,
            active_change: None,
            jump: None,
            search_visible: false,
            search_focus: false,
            query: String::new(),
            match_row: None,
            demo: false,
            banner: None,
            paste: None,
            image: ImageState::default(),
            folder_paths: [None, None],
            folders: None,
            folder_job: None,
            folder_selection: None,
            staged_roots: None,
            copy_job: None,
            copy_errors: BTreeMap::new(),
            preview: None,
            preview_job: None,
            preview_requested: false,
            preview_error: None,
            preview_version: 0,
            folder_pick: None,
            folder_filter: String::new(),
            only_changed: false,
            staged: BTreeMap::new(),
            confirm_copy: false,
            merge_inputs: [None, None, None],
            merge: None,
            merge_selected: None,
            merge_preview: false,
            merge_draft: None,
            last_merge_save: None,
            merge_output: None,
            merge_saved,
            git_path: None,
            git_a: "HEAD".into(),
            git_b: String::new(),
            git_filter: String::new(),
            repo: None,
            repo_job: None,
            history_job: None,
            history_pair_job: None,
            git_pick: None,
            history: Vec::new(),
            history_a: None,
            history_limit: 50,
            history_loaded: 0,
            settings_open: false,
            settings_section: 0,
            font_scale: 1.0,
            about_open: false,
        }
    }

    fn title(&self) -> String {
        let names = |slots: &Slots| {
            slots
                .iter()
                .flatten()
                .map(|source| source.name.as_str())
                .collect::<Vec<_>>()
                .join(" ↔ ")
        };
        let name = match self.mode {
            Mode::Text => names(&self.text),
            Mode::Images => names(&self.images),
            Mode::Folders => self
                .folder_paths
                .iter()
                .flatten()
                .map(|p| display_name(p))
                .collect::<Vec<_>>()
                .join(" ↔ "),
            Mode::Merge => self.merge_inputs[2]
                .as_ref()
                .or(self.merge_inputs[0].as_ref())
                .map_or_else(String::new, |source| format!("Merge {}", source.name)),
            Mode::Git => self
                .git_path
                .as_deref()
                .map(display_name)
                .unwrap_or_default(),
        };
        if name.is_empty() {
            self.mode.title().to_owned()
        } else {
            name
        }
    }

    fn has_inputs(&self) -> bool {
        match self.mode {
            Mode::Text => self.text.iter().any(Option::is_some),
            Mode::Images => self.images.iter().any(Option::is_some),
            Mode::Folders => self.folder_paths.iter().any(Option::is_some),
            Mode::Merge => self.merge_inputs.iter().any(Option::is_some),
            Mode::Git => self.git_path.is_some(),
        }
    }

    fn open(&mut self, request: ComparisonRequest) {
        if self.copy_job.is_some() {
            self.info("Wait for the folder copies to finish before replacing inputs.");
            return;
        }
        let outcome = match request {
            ComparisonRequest::Paths(paths, side) => match paths.as_slice() {
                [path] => {
                    self.load_path(side, path);
                    Ok(())
                }
                [a, b] if a.is_dir() && b.is_dir() => {
                    self.set_folders(a, b);
                    Ok(())
                }
                [a, b] if !a.is_dir() && !b.is_dir() => Source::read(a)
                    .and_then(|a| Source::read(b).map(|b| [a, b]))
                    .and_then(|pair| self.set_pair(pair)),
                _ => Err("Choose two files or two folders.".into()),
            },
            ComparisonRequest::Pair(pair) => self.set_pair(pair),
            ComparisonRequest::Source(source, side) => {
                self.set_source(source, side);
                Ok(())
            }
            ComparisonRequest::Merge(inputs) => {
                if self.merge_dirty() {
                    self.action = Some(TabAction::Open(ComparisonRequest::Merge(inputs)));
                    return;
                }
                self.merge_inputs = inputs;
                self.mode = Mode::Merge;
                self.rebuild_merge();
                Ok(())
            }
            ComparisonRequest::MergePaths(paths, side) => {
                let read_text = |p: &Path| {
                    Source::read(p).and_then(|source| {
                        if source.as_text().is_some() {
                            Ok(source)
                        } else {
                            Err("Merge needs a text file on each side.".into())
                        }
                    })
                };
                let result = match paths.as_slice() {
                    [path] => read_text(path).map(|source| {
                        let mut inputs = self.merge_inputs.clone();
                        inputs[side] = Some(source);
                        inputs
                    }),
                    [a, b] => {
                        read_text(a).and_then(|a| read_text(b).map(|b| [Some(a), None, Some(b)]))
                    }
                    [a, base, b] => read_text(a).and_then(|a| {
                        read_text(base)
                            .and_then(|base| read_text(b).map(|b| [Some(a), Some(base), Some(b)]))
                    }),
                    _ => Err("Choose two versions, with an optional base between them.".into()),
                };
                result.map(|inputs| self.open(ComparisonRequest::Merge(inputs)))
            }
            ComparisonRequest::Repository(path) => {
                self.mode = Mode::Git;
                self.git_path = Some(path);
                self.refresh_git();
                Ok(())
            }
            ComparisonRequest::Pasted(values) => {
                for (side, value) in values.into_iter().enumerate() {
                    if let Some(source) = value {
                        self.remember(&source);
                        self.text[side] = Some(source);
                    }
                }
                self.mode = Mode::Text;
                self.demo = false;
                self.rebuild_text();
                Ok(())
            }
        };
        if let Err(error) = outcome {
            self.error(error);
        }
    }

    fn error(&mut self, error: impl Into<String>) {
        self.banner = Some(Banner {
            text: error.into(),
            error: true,
        });
    }

    fn info(&mut self, text: impl Into<String>) {
        self.banner = Some(Banner {
            text: text.into(),
            error: false,
        });
    }

    fn rebuild_text(&mut self) {
        self.diff_anchor = self
            .active_change
            .and_then(|i| self.diff.changes.get(i))
            .map(|change| (change.left.start, change.right.start));
        self.diff = Diff::default();
        self.text_layout = TextLayout::default();
        self.diff_job = None;
        self.active_change = None;
        self.jump = None;
        self.match_row = None;
        let [Some(a), Some(b)] = &self.text else {
            return;
        };
        let (Content::Text(a), Content::Text(b)) = (&a.content, &b.content) else {
            return;
        };
        let (a, b, ignore) = (a.clone(), b.clone(), self.ignore);
        self.diff_job = Some(Job::start(&self.ctx, move || Diff::new(&a, &b, ignore)));
    }

    fn poll(&mut self) {
        if let Some(diff) = Job::take(&mut self.diff_job) {
            self.diff = diff;
            if let Some((a, b)) = self.diff_anchor.take() {
                self.active_change = self
                    .diff
                    .changes
                    .iter()
                    .enumerate()
                    .min_by_key(|(_, change)| {
                        change.left.start.abs_diff(a) + change.right.start.abs_diff(b)
                    })
                    .map(|(i, _)| i);
            } else {
                self.active_change = (!self.diff.changes.is_empty()).then_some(0);
            }
            if !self.query.is_empty() {
                self.find_match(0);
            }
        }
        if let Some(result) = Job::take(&mut self.folder_job) {
            match result {
                Ok(folders) => {
                    self.folder_pick = self
                        .folder_selection
                        .as_ref()
                        .and_then(|key| folders.rows.iter().position(|row| &row.path == key));
                    self.folder_paths = folders.roots.clone().map(Some);
                    self.folders = Some(folders.into());
                    self.queue_preview();
                }
                Err(error) => self.error(error),
            }
        }
        if let Some(result) = Job::take(&mut self.repo_job) {
            match result {
                Ok(repo) => {
                    self.git_path = Some(repo.root.clone());
                    self.repo = Some(repo.into());
                }
                Err(error) => self.error(error),
            }
        }
        if let Some(result) = Job::take(&mut self.history_job) {
            match result {
                Ok(history) if history.is_empty() => {
                    self.info("No commits were found for this file.")
                }
                Ok(history) => self.history = history,
                Err(error) => self.error(error),
            }
        }
        if let Some(result) = Job::take(&mut self.history_pair_job) {
            match result {
                Ok(pair) => self.action = Some(TabAction::Open(ComparisonRequest::Pair(pair))),
                Err(error) => self.error(error),
            }
        }
        if let Some(result) = Job::take(&mut self.preview_job) {
            match result {
                Ok(preview) => {
                    self.preview = Some(preview);
                    if self.preview_requested {
                        self.open_preview();
                    }
                }
                Err(error) => {
                    if self.preview_requested {
                        self.error(error.clone());
                    }
                    self.preview_error = Some(error);
                }
            }
            self.preview_requested = false;
        }
        if let Some(results) = Job::take(&mut self.copy_job) {
            let mut copied = 0;
            for (path, result) in results {
                match result {
                    Ok(()) => {
                        self.staged.remove(&path);
                        self.copy_errors.remove(&path);
                        copied += 1;
                    }
                    Err(error) => {
                        self.copy_errors.insert(path, error);
                    }
                }
            }
            self.refresh_folders();
            if self.copy_errors.is_empty() {
                self.info(format!("Copied {copied} items."));
            } else {
                self.error(format!(
                    "Copied {copied} items. {} still staged for retry.",
                    self.copy_errors.len()
                ));
            }
        }
    }

    fn rebuild_merge(&mut self) {
        self.merge = match &self.merge_inputs {
            [Some(a), base, Some(b)] => a.as_text().zip(b.as_text()).map(|(a, b)| {
                if let Some(base) = base.as_ref().and_then(Source::as_text) {
                    Merge::three(base, a, b)
                } else {
                    Merge::two(a, b)
                }
            }),
            _ => None,
        };
        self.merge_selected = self.merge.as_ref().and_then(|m| {
            m.parts
                .iter()
                .position(|p| matches!(p, Part::Review { .. }))
        });
        self.merge_preview = self.merge_selected.is_none();
        self.merge_draft = self.merge.as_ref().map(|m| MergeDraft::new(m.result()));
        self.last_merge_save = None;
    }

    fn merge_dirty(&self) -> bool {
        let Some(draft) = &self.merge_draft else {
            return false;
        };
        if self.last_merge_save.as_ref() == Some(&draft.text)
            && self.merge.as_ref().is_some_and(|m| m.unresolved() == 0)
        {
            return false;
        }
        draft.edited()
            || self.merge.as_ref().is_some_and(|merge| {
                merge.parts.iter().any(|part| {
                    matches!(
                        part,
                        Part::Review {
                            choice: Some(_),
                            ..
                        }
                    )
                })
            })
    }

    fn update_merge_draft(&mut self) {
        if let (Some(merge), Some(draft)) = (&self.merge, &mut self.merge_draft)
            && merge.unresolved() == 0
        {
            draft.update(merge.result());
        }
    }

    fn can_save_merge(&self) -> bool {
        self.merge
            .as_ref()
            .is_some_and(|merge| merge.unresolved() == 0)
            && self
                .merge_draft
                .as_ref()
                .is_some_and(|draft| !draft.needs_review)
    }

    fn load_path(&mut self, side: usize, path: &Path) {
        if self.copy_job.is_some() {
            return;
        }
        if path.is_dir() {
            self.mode = Mode::Folders;
            self.folder_paths[side] = Some(path.to_path_buf());
            self.refresh_folders();
            return;
        }
        match Source::read(path) {
            Ok(source) => self.set_source(source, side),
            Err(error) => self.error(error),
        }
    }

    fn remember(&mut self, source: &Source) {
        if !self.shelf.iter().any(|item| item.same_item(source)) {
            self.shelf.push(source.clone());
        }
    }

    fn set_source(&mut self, source: Source, side: usize) {
        let is_image = matches!(&source.content, Content::Image(_));
        if self.demo && !is_image && !self.shelf.iter().any(|item| item.same_item(&source)) {
            self.text = empty_slots();
            self.demo = false;
        }
        self.remember(&source);
        let slots = if is_image {
            &mut self.images
        } else {
            &mut self.text
        };
        let other = 1 - side;
        if slots[other].as_ref().is_some_and(|s| s.same_item(&source)) {
            if slots[side].is_some() {
                slots.swap(0, 1);
            } else {
                slots[side] = Some(source);
                slots[other] = None;
            }
        } else {
            slots[side] = Some(source);
        }
        if is_image {
            self.mode = Mode::Images;
            self.image.clear();
        } else {
            self.mode = Mode::Text;
            self.rebuild_text();
        }
    }

    fn set_pair(&mut self, pair: [Source; 2]) -> Result<(), String> {
        if std::mem::discriminant(&pair[0].content) != std::mem::discriminant(&pair[1].content) {
            return Err("Choose two files of the same type.".into());
        }
        for source in &pair {
            self.remember(source);
        }
        if matches!(&pair[0].content, Content::Image(_)) {
            self.images = pair.map(Some);
            self.image.clear();
            self.mode = Mode::Images;
        } else {
            self.text = pair.map(Some);
            self.demo = false;
            self.rebuild_text();
            self.mode = Mode::Text;
        }
        Ok(())
    }

    fn clear_preview(&mut self) {
        self.preview = None;
        self.preview_job = None;
        self.preview_error = None;
        self.preview_requested = false;
        self.preview_version += 1;
    }

    fn refresh_folders(&mut self) {
        if self.copy_job.is_some() {
            return;
        }
        let roots = match &self.folder_paths {
            [Some(a), Some(b)] => Some([a.clone(), b.clone()]),
            _ => None,
        };
        if roots != self.staged_roots {
            self.staged.clear();
            self.copy_errors.clear();
            self.folder_selection = None;
            self.staged_roots = roots.clone();
        }
        self.folders = None;
        self.clear_preview();
        self.folder_pick = None;
        self.folder_job = roots.map(|roots| Job::start(&self.ctx, move || Folders::compare(roots)));
    }

    fn refresh_git(&mut self) {
        self.history.clear();
        self.history_job = None;
        self.history_pair_job = None;
        self.history_a = None;
        self.git_pick = None;
        self.repo = None;
        self.clear_preview();
        let (a, b) = (self.git_a.clone(), self.git_b.clone());
        self.repo_job = self
            .git_path
            .clone()
            .map(|path| Job::start(&self.ctx, move || Repository::compare(&path, &a, &b)));
    }

    fn queue_preview(&mut self) {
        self.clear_preview();
        self.preview_job = match self.mode {
            Mode::Folders => self.folders.clone().and_then(|folder| {
                let row = folder.rows.get(self.folder_pick?)?.clone();
                if ![row.left, row.right]
                    .into_iter()
                    .all(|side| matches!(side, None | Some(EntryType::File)))
                {
                    return None;
                }
                Some(Job::start(&self.ctx, move || {
                    folder.previews(&row).map(Preview::new)
                }))
            }),
            Mode::Git => self.repo.clone().and_then(|repo| {
                let row = repo.rows.get(self.git_pick?)?.clone();
                Some(Job::start(&self.ctx, move || {
                    repo.pair(&row).map(Preview::new)
                }))
            }),
            _ => None,
        };
    }

    fn open_preview(&mut self) {
        if let Some(preview) = &self.preview {
            self.action = Some(TabAction::Open(ComparisonRequest::Pair(
                preview.sources.clone(),
            )));
        } else if self.preview_job.is_some() {
            self.preview_requested = true;
        } else if let Some(error) = self.preview_error.clone() {
            self.error(error);
        }
    }

    fn review_preview(&mut self, ui: &mut Ui, height: f32) {
        ui.push_id(self.preview_version, |ui| {
            let names = self
                .preview
                .as_ref()
                .map(|p| p.sources.each_ref().map(|s| s.name.clone()));
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    if let Some(names) = names {
                        let title = format!("{}  ↔  {}", names[0], names[1]);
                        let shown = ellipsize(
                            ui,
                            &title,
                            FontId::proportional(12.0),
                            (ui.available_width() - 115.0).max(40.0),
                        );
                        small(ui, shown).on_hover_text(title);
                    } else {
                        small(ui, "File preview");
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui
                            .add_enabled_ui(self.preview.is_some(), |ui| {
                                button(ui, "Open in tab", Some(Icon::Split), false)
                            })
                            .inner
                            .clicked()
                        {
                            self.open_preview();
                        }
                    });
                });
            });
            let height = (height - 35.0).max(100.0);
            if self.preview_job.is_some() {
                ui.spinner();
                small(ui, "Loading file comparison…");
            } else if let Some(preview) = &mut self.preview {
                preview.draw(ui, height);
            } else if let Some(error) = &self.preview_error {
                ui.label(error);
            } else {
                views::empty(ui, Icon::File, "Select a file to compare", "", height);
            }
        });
    }

    fn pick(&mut self, side: usize) {
        if self.copy_job.is_some() {
            return;
        }
        match self.mode {
            Mode::Folders => {
                let mut dialog = rfd::FileDialog::new().set_title(if side == 0 {
                    "Open folder A"
                } else {
                    "Open folder B"
                });
                if let Some(path) = self.folder_paths[side].as_ref() {
                    dialog = dialog.set_directory(path);
                }
                if let Some(path) = dialog.pick_folder() {
                    self.open(ComparisonRequest::Paths(vec![path], side));
                }
            }
            Mode::Git => {
                if let Some(p) = rfd::FileDialog::new()
                    .set_title("Open a Git repository")
                    .pick_folder()
                {
                    self.open(ComparisonRequest::Repository(p));
                }
            }
            Mode::Merge => {
                if let Some(p) = rfd::FileDialog::new()
                    .set_title("Open a text file")
                    .pick_file()
                {
                    self.open(ComparisonRequest::MergePaths(vec![p], side));
                }
            }
            Mode::Text | Mode::Images => {
                let mut dialog = rfd::FileDialog::new().set_title(if side == 0 {
                    "Open file A"
                } else {
                    "Open file B"
                });
                let slots = if self.mode == Mode::Images {
                    &self.images
                } else {
                    &self.text
                };
                if let Some(path) = slots[side]
                    .as_ref()
                    .and_then(|s| s.path.as_deref())
                    .and_then(Path::parent)
                {
                    dialog = dialog.set_directory(path);
                }
                if self.mode == Mode::Images {
                    dialog = dialog.add_filter(
                        "Images",
                        &[
                            "png", "jpg", "jpeg", "gif", "webp", "tif", "tiff", "bmp", "ico",
                        ],
                    );
                }
                if let Some(path) = dialog.pick_file() {
                    self.open(ComparisonRequest::Paths(vec![path], side));
                }
            }
        }
    }

    fn choose_files(&mut self) {
        match self.mode {
            Mode::Merge => {
                if let Some(paths) = rfd::FileDialog::new()
                    .set_title("Choose A, base and B in that order")
                    .pick_files()
                {
                    self.open(ComparisonRequest::MergePaths(paths, 0));
                }
            }
            Mode::Text | Mode::Images => {
                if let Some(paths) = rfd::FileDialog::new()
                    .set_title("Choose two files to compare")
                    .pick_files()
                {
                    let slots = if self.mode == Mode::Images {
                        &self.images
                    } else {
                        &self.text
                    };
                    let side = usize::from(slots[0].is_some() && slots[1].is_none());
                    self.open(ComparisonRequest::Paths(paths, side));
                }
            }
            Mode::Folders | Mode::Git => self.pick(0),
        }
    }

    fn select_change(&mut self, index: usize, scroll: bool) {
        self.active_change = Some(index);
        if scroll {
            self.jump = self.diff.changes.get(index).map(|c| c.row);
        }
    }

    fn navigate(&mut self, delta: isize) {
        let count = self.diff.changes.len();
        if count > 0 {
            let new = ((self.active_change.unwrap_or(0) as isize + delta)
                .rem_euclid(count as isize)) as usize;
            self.select_change(new, true);
        }
    }

    fn find_match(&mut self, advance: isize) {
        let matches: Vec<_> = if self.query.is_empty() {
            Vec::new()
        } else {
            self.diff
                .rows
                .iter()
                .enumerate()
                .filter(|(_, r)| {
                    [&r.left, &r.right]
                        .into_iter()
                        .flatten()
                        .any(|line| line.text.contains(&self.query))
                })
                .map(|(i, _)| i)
                .collect()
        };
        if matches.is_empty() {
            self.match_row = None;
            return;
        }
        let start = self
            .match_row
            .and_then(|r| matches.iter().position(|&i| i == r))
            .map(|i| i as isize)
            .unwrap_or(if advance < 0 { 0 } else { -advance });
        let position = (start + advance).rem_euclid(matches.len() as isize);
        self.match_row = Some(matches[position as usize]);
        self.jump = self.match_row;
    }

    fn swap(&mut self) {
        if self.copy_job.is_some() {
            return;
        }
        match self.mode {
            Mode::Text => {
                self.text.swap(0, 1);
                self.rebuild_text();
            }
            Mode::Images => {
                self.images.swap(0, 1);
                self.image.clear();
            }
            Mode::Folders => {
                self.folder_paths.swap(0, 1);
                self.refresh_folders();
            }
            Mode::Merge => {
                self.merge_inputs.swap(0, 2);
                self.rebuild_merge();
            }
            Mode::Git => {}
        }
    }

    fn from_text_to_merge(&mut self) {
        self.action = Some(TabAction::Open(ComparisonRequest::Merge([
            self.text[0].clone(),
            None,
            self.text[1].clone(),
        ])));
    }

    fn export_patch(&mut self) {
        if let [Some(a), Some(b)] = &self.text {
            let text = self.diff.patch(&a.name, &b.name);
            if let Some(path) = rfd::FileDialog::new()
                .set_title("Export patch")
                .set_file_name("changes.diff")
                .save_file()
            {
                match save_atomic(&path, text.as_bytes()) {
                    Ok(()) => self.info(format!("Saved {}", display_name(&path))),
                    Err(e) => self.error(e.to_string()),
                }
            }
        }
    }
}

fn type_label(kind: Kind) -> (&'static str, Color32, Color32) {
    match kind {
        Kind::Same => ("Same", MUTED, PAGE),
        Kind::Modified => ("Modified", ACCENT, SOFT),
        Kind::Removed => ("Removed", REMOVE, REMOVE_BG),
        Kind::Added => ("Added", ADD, ADD_BG),
    }
}

fn tag(ui: &mut Ui, name: &str, color: Color32, fill: Color32) {
    Frame::new()
        .fill(fill)
        .corner_radius(5)
        .inner_margin(Margin::symmetric(7, 3))
        .show(ui, |ui| {
            ui.label(RichText::new(name).size(11.0).strong().color(color));
        });
}

fn line(ui: &mut Ui, color: Color32) {
    let (r, _) = ui.allocate_exact_size(vec2(ui.available_width(), 1.0), Sense::hover());
    ui.painter()
        .hline(r.x_range(), r.center().y, Stroke::new(1.0_f32, color));
}

fn pane_separator(ui: &mut Ui, height: f32) {
    let (rect, _) = ui.allocate_exact_size(vec2(1.0, height), Sense::hover());
    ui.painter().vline(
        rect.center().x,
        rect.y_range(),
        Stroke::new(1.0_f32, BORDER),
    );
}

fn file_picker(
    ui: &mut Ui,
    width: f32,
    letter: &str,
    name: Option<&str>,
    hint: &str,
    glyph: Icon,
) -> bool {
    let (r, resp) = ui.allocate_exact_size(vec2(width, 33.0), Sense::click());
    let p = ui.painter().with_clip_rect(r);
    let badge = Rect::from_min_size(r.left_center() + vec2(10., -9.), vec2(19., 18.));
    let side = matches!(letter, "A" | "B" | "Base");
    let badge = if letter == "Base" {
        Rect::from_min_size(badge.min, vec2(34., 18.))
    } else {
        badge
    };
    if resp.hovered() || resp.has_focus() {
        p.rect_filled(r, 0, SOFT);
    }
    if resp.has_focus() {
        p.rect_stroke(r, 0, Stroke::new(1.0_f32, ACCENT), egui::StrokeKind::Inside);
    }
    if side {
        p.rect_filled(badge, 4, TOOLBAR);
        p.text(
            badge.center(),
            Align2::CENTER_CENTER,
            letter,
            FontId::proportional(11.0),
            ACCENT,
        );
    }
    let x = if side {
        badge.right() + 13.
    } else {
        r.left() + 17.
    };
    icon(&p, pos2(x, r.center().y), glyph, MUTED);
    let title = name.unwrap_or(hint);
    let font = FontId::proportional(13.0);
    let shown = ellipsize(ui, title, font.clone(), (r.right() - x - 44.).max(18.));
    p.text(
        pos2(x + 13., r.center().y),
        Align2::LEFT_CENTER,
        shown,
        font,
        if name.is_some() { INK } else { MUTED },
    );
    icon(&p, r.right_center() - vec2(16., 0.), Icon::Open, MUTED);
    resp.widget_info(|| {
        egui::WidgetInfo::labeled(egui::WidgetType::Button, true, format!("{letter} {title}"))
    });
    resp.on_hover_text(format!("{letter} · {title}")).clicked()
}

fn ellipsize(ui: &Ui, value: &str, font: FontId, width: f32) -> String {
    if ui
        .painter()
        .layout_no_wrap(value.into(), font.clone(), INK)
        .size()
        .x
        <= width
    {
        return value.into();
    }
    let mut result = String::new();
    for c in value.chars() {
        result.push(c);
        if ui
            .painter()
            .layout_no_wrap(format!("{result}…"), font.clone(), INK)
            .size()
            .x
            > width
        {
            result.pop();
            break;
        }
    }
    format!("{result}…")
}

impl Session {
    fn has_change_index(&self) -> bool {
        match self.mode {
            Mode::Text => !self.diff.changes.is_empty(),
            Mode::Merge => self
                .merge
                .as_ref()
                .is_some_and(|m| m.parts.iter().any(|p| matches!(p, Part::Review { .. }))),
            _ => false,
        }
    }

    fn changes_sidebar(&mut self, ctx: &egui::Context) {
        if !self.show_changes || !self.has_change_index() {
            return;
        }
        egui::SidePanel::left(Id::new(("changes_sidebar", self.id)))
            .exact_width(176.0)
            .resizable(false)
            .frame(
                Frame::new()
                    .fill(PAGE)
                    .stroke(Stroke::new(1.0_f32, BORDER))
                    .inner_margin(Margin::symmetric(8, 10)),
            )
            .show(ctx, |ui| {
                heading(
                    ui,
                    if self.mode == Mode::Merge {
                        "Conflicts"
                    } else {
                        "Changes"
                    },
                    13.0,
                );
                ui.add_space(4.0);
                ScrollArea::vertical().id_salt("changes").show(ui, |ui| {
                    ui.spacing_mut().item_spacing.y = 2.0;
                    match self.mode {
                        Mode::Text => {
                            let mut jump = None;
                            for (i, change) in self.diff.changes.iter().enumerate() {
                                let (status, tint, _) = type_label(change.kind);
                                let range = if change.right.is_empty() {
                                    &change.left
                                } else {
                                    &change.right
                                };
                                let lines = if range.len() > 1 {
                                    format!("{}–{}", range.start + 1, range.end)
                                } else {
                                    format!("{}", range.start + 1)
                                };
                                let selected = self.active_change == Some(i);
                                let text = RichText::new(format!("{status}  {lines}"))
                                    .size(12.0)
                                    .color(tint);
                                if ui
                                    .add_sized(
                                        [ui.available_width(), 28.0],
                                        egui::Button::new(text).selected(selected),
                                    )
                                    .clicked()
                                {
                                    jump = Some(i);
                                }
                            }
                            if let Some(i) = jump {
                                self.select_change(i, true);
                            }
                        }
                        Mode::Merge => {
                            let m = self.merge.as_ref().unwrap();
                            for (n, (i, part)) in m
                                .parts
                                .iter()
                                .enumerate()
                                .filter(|(_, p)| matches!(p, Part::Review { .. }))
                                .enumerate()
                            {
                                let resolved = matches!(
                                    part,
                                    Part::Review {
                                        choice: Some(_),
                                        ..
                                    }
                                );
                                if sidebar_item(
                                    ui,
                                    &format!("Change {}", n + 1),
                                    if resolved { Icon::Check } else { Icon::Merge },
                                    self.merge_selected == Some(i) && !self.merge_preview,
                                )
                                .clicked()
                                {
                                    self.merge_selected = Some(i);
                                    self.merge_preview = false;
                                }
                            }
                        }
                        _ => {}
                    }
                });
            });
    }

    fn toolbar(&mut self, ctx: &egui::Context) {
        egui::TopBottomPanel::top("toolbar")
            .frame(
                Frame::new()
                    .fill(TOOLBAR)
                    .inner_margin(Margin::symmetric(11, 7)),
            )
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    let (logo, _) = ui.allocate_exact_size(Vec2::splat(23.0), Sense::hover());
                    ui.painter().rect_filled(logo, 5, SOFT);
                    icon(ui.painter(), logo.center(), Icon::Logo, ACCENT);
                    heading(ui, "hdiff", 15.0);
                    ui.separator();
                    if let Some((_, back)) = self.parent {
                        let destination = match back {
                            Mode::Folders => "Back to folders",
                            Mode::Git => "Back to Git",
                            _ => "Back to text",
                        };
                        if tool_button(ui, Icon::Back, destination).clicked() {
                            self.action = Some(TabAction::Return);
                        }
                    }
                    let title = self.mode.title();
                    let width = button_width(ui, title, false) + 16.0;
                    let mode_button = egui::Button::new(title).min_size(vec2(width, 27.0));
                    let mode_menu = egui::menu::menu_custom_button(ui, mode_button, |ui| {
                        for mode in Mode::ALL {
                            if ui
                                .selectable_label(self.mode == mode, mode.name())
                                .clicked()
                            {
                                if self.mode != mode {
                                    if self.has_inputs() {
                                        self.action = Some(TabAction::New(mode));
                                    } else {
                                        self.mode = mode;
                                        self.banner = None;
                                    }
                                }
                                ui.close_menu();
                            }
                        }
                        let can_load_example = match self.mode {
                            Mode::Text => !self.demo,
                            Mode::Images => self.images.iter().all(Option::is_none),
                            Mode::Merge => self.merge_inputs.iter().all(Option::is_none),
                            _ => false,
                        };
                        if can_load_example {
                            ui.separator();
                            if ui.button("Load example").clicked() {
                                self.load_example();
                                ui.close_menu();
                            }
                        }
                    });
                    icon(
                        ui.painter(),
                        mode_menu.response.rect.right_center() - vec2(9.0, 0.0),
                        Icon::Down,
                        MUTED,
                    );
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if tool_button(ui, Icon::Settings, "Settings").clicked() {
                            self.settings_open = true;
                        }
                        let description = if self.mode == Mode::Merge {
                            "Show or hide conflicts"
                        } else {
                            "Show or hide changes"
                        };
                        if self.has_change_index()
                            && tool_button(ui, Icon::Sidebar, description).clicked()
                        {
                            self.show_changes = !self.show_changes;
                        }
                        ui.separator();
                        if matches!(self.mode, Mode::Text | Mode::Images) && !self.shelf.is_empty()
                        {
                            self.file_shelf(ui);
                        }
                        if tool_button(ui, Icon::Plus, "New comparison").clicked() {
                            self.action = Some(TabAction::New(self.mode));
                        }
                        if self.mode == Mode::Text
                            && tool_button(ui, Icon::Text, "Paste text").clicked()
                        {
                            self.open_paste();
                        }
                        let title = match self.mode {
                            Mode::Folders => "Open folder",
                            Mode::Git => "Open repository",
                            _ => "Open files",
                        };
                        if button(ui, title, Some(Icon::Open), true).clicked() {
                            self.choose_files();
                        }
                    });
                });
            });
    }

    fn file_shelf(&mut self, ui: &mut Ui) {
        let image = self.mode == Mode::Images;
        let slots = if image { &self.images } else { &self.text };
        let mut assign = None;
        ui.menu_button("File shelf", |ui| {
            ScrollArea::vertical()
                .id_salt(("file_shelf", self.id))
                .max_height(300.0)
                .show(ui, |ui| {
                    for source in self
                        .shelf
                        .iter()
                        .filter(|source| matches!(source.content, Content::Image(_)) == image)
                    {
                        ui.horizontal(|ui| {
                            for (side, name) in ["A", "B"].into_iter().enumerate() {
                                let selected = slots[side]
                                    .as_ref()
                                    .is_some_and(|item| item.same_item(source));
                                if ui.selectable_label(selected, name).clicked() && !selected {
                                    assign = Some((source.clone(), side));
                                }
                            }
                            let shown =
                                ellipsize(ui, &source.name, FontId::proportional(13.0), 250.0);
                            ui.label(shown).on_hover_text(
                                source
                                    .path
                                    .as_ref()
                                    .map(|p| p.display().to_string())
                                    .unwrap_or_else(|| source.name.clone()),
                            );
                        });
                    }
                });
            if assign.is_some() {
                ui.close_menu();
            }
        });
        if let Some((source, side)) = assign {
            self.open(ComparisonRequest::Source(source, side));
        }
    }

    fn load_example(&mut self) {
        match self.mode {
            Mode::Text => {
                self.open(ComparisonRequest::Pair(sample_text()));
                self.demo = true;
            }
            Mode::Images => {
                self.open(ComparisonRequest::Pair(views::image_sample()));
            }
            Mode::Merge => {
                self.open(ComparisonRequest::Merge(sample_merge().map(Some)));
            }
            _ => {}
        }
    }

    fn open_paste(&mut self) {
        self.paste = Some(Paste {
            values: [String::new(), String::new()],
            targets: [true, true],
        });
    }

    fn pair_inputs(&mut self, ui: &mut Ui, names: [Option<String>; 2], symbol: Icon) {
        let hint = if matches!(symbol, Icon::Folder) {
            "Choose a folder"
        } else {
            "Choose a file"
        };
        Frame::new().fill(PAGE).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 0.0;
                let width = (ui.available_width() - DIVIDER_WIDTH) * 0.5;
                if file_picker(ui, width, "A", names[0].as_deref(), hint, symbol) {
                    self.pick(0);
                }
                if tool_button(ui, Icon::Swap, "Swap A and B").clicked() {
                    self.swap();
                }
                if file_picker(ui, width, "B", names[1].as_deref(), hint, symbol) {
                    self.pick(1);
                }
            });
        });
        line(ui, BORDER);
    }

    fn text_empty(&mut self, ui: &mut Ui, height: f32) {
        let dropping = ui.input(|i| !i.raw.hovered_files.is_empty());
        let (r, _) = ui.allocate_exact_size(vec2(ui.available_width(), height), Sense::hover());
        if dropping {
            ui.painter().rect_stroke(
                r.shrink(8.0),
                6,
                Stroke::new(2.0_f32, ACCENT),
                egui::StrokeKind::Inside,
            );
        }
        let mut content = ui.new_child(
            egui::UiBuilder::new()
                .max_rect(r)
                .layout(Layout::top_down(Align::Center)),
        );
        content.add_space(((height - 136.0) * 0.44).max(0.0));
        let (mark, _) = content.allocate_exact_size(Vec2::splat(39.0), Sense::hover());
        content.painter().rect_filled(mark, 8, SOFT);
        icon(content.painter(), mark.center(), Icon::Split, ACCENT);
        content.add_space(5.0);
        let prompt = if self.text.iter().any(Option::is_some) {
            "Drop a second file to compare"
        } else {
            "Drop two files to compare"
        };
        heading(&mut content, prompt, 20.0);
        content.add_space(4.0);
        content.horizontal(|ui| {
            let controls = button_width(ui, "Open files", true)
                + button_width(ui, "Paste text", false)
                + ui.spacing().item_spacing.x;
            let offset = (ui.available_width() - controls) * 0.5;
            ui.add_space(offset.max(0.0));
            if button(ui, "Open files", Some(Icon::Open), true).clicked() {
                self.choose_files();
            }
            if button(ui, "Paste text", None, false).clicked() {
                self.open_paste();
            }
        });
        if content
            .link(RichText::new("Try an example").size(12.0))
            .clicked()
        {
            self.load_example();
        }
    }

    fn text_ui(&mut self, ui: &mut Ui) {
        let names = self
            .text
            .each_ref()
            .map(|s| s.as_ref().map(|p| p.name.clone()));
        self.pair_inputs(ui, names, Icon::File);
        let text_ready = self
            .text
            .iter()
            .all(|s| s.as_ref().and_then(Source::as_text).is_some());
        let binary_ready = self.text.iter().all(|s| {
            s.as_ref()
                .is_some_and(|s| matches!(s.content, Content::Binary(_)))
        });
        comparison_frame().show(ui, |ui| {
            ui.set_width(ui.available_width());
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.add_enabled_ui(text_ready, |ui| {
                        if group(
                            ui,
                            &mut self.text_view,
                            &[
                                (TextView::Blocks, "Blocks"),
                                (TextView::Fluid, "Fluid"),
                                (TextView::Unified, "Unified"),
                            ],
                        ) && let Some(change) = self.active_change
                        {
                            self.select_change(change, true);
                        }
                    });
                    if tool_button(ui, Icon::Search, "Find text").clicked() {
                        self.search_visible = !self.search_visible;
                        self.search_focus = self.search_visible;
                        if !self.search_visible {
                            self.query.clear();
                            self.match_row = None;
                        }
                    }
                    ui.menu_button("View options", |ui| {
                        if ui.checkbox(&mut self.ignore, "Ignore whitespace").changed() {
                            self.rebuild_text();
                        }
                        ui.checkbox(&mut self.numbers, "Show line numbers");
                        let wrap_changed = ui.checkbox(&mut self.wrap, "Wrap long lines").changed();
                        let collapse_changed = ui
                            .add_enabled_ui(self.text_view != TextView::Fluid, |ui| {
                                ui.checkbox(&mut self.collapse, "Collapse unchanged lines")
                                    .changed()
                            })
                            .inner;
                        if (wrap_changed || collapse_changed)
                            && let Some(change) = self.active_change
                        {
                            self.select_change(change, true);
                        }
                    });
                });
                if self.search_visible {
                    ui.horizontal(|ui| {
                        let edit = ui.add(
                            egui::TextEdit::singleline(&mut self.query)
                                .hint_text("Find in both files")
                                .desired_width(205.0)
                                .id_salt(("text_search", self.id)),
                        );
                        if self.search_focus {
                            edit.request_focus();
                            self.search_focus = false;
                        }
                        if edit.changed() {
                            self.match_row = None;
                            self.find_match(0);
                        }
                        if edit.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter)) {
                            self.find_match(1);
                            edit.request_focus();
                        }
                        if button(ui, "", Some(Icon::Up), false)
                            .on_hover_text("Previous match")
                            .clicked()
                        {
                            self.find_match(-1);
                        }
                        if button(ui, "", Some(Icon::Down), false)
                            .on_hover_text("Next match")
                            .clicked()
                        {
                            self.find_match(1);
                        }
                        if !self.query.is_empty() && self.match_row.is_none() {
                            small(ui, "No matches");
                        }
                    });
                }
            });
            line(ui, BORDER);
            let has_footer = text_ready || binary_ready;
            let footer_height = if has_footer { 38.0 } else { 0.0 };
            let height = (ui.available_height() - footer_height).max(144.0);
            if self.diff_job.is_some() {
                views::empty(ui, Icon::Text, "Finding changes…", "", height);
            } else if text_ready {
                let action = views::text_rows(
                    ui,
                    &self.diff,
                    &mut self.text_layout,
                    TextOptions {
                        view: self.text_view,
                        wrap: self.wrap,
                        numbers: self.numbers,
                        collapse: self.collapse,
                        selected: self.active_change,
                        search: &self.query,
                        search_row: self.match_row,
                        jump: self.jump.take(),
                        height,
                    },
                );
                match action {
                    Some(TextAction::Select(index)) => self.select_change(index, false),
                    Some(TextAction::Expand) => self.collapse = false,
                    None => {}
                }
            } else if binary_ready {
                let [Some(a), Some(b)] = &self.text else {
                    unreachable!()
                };
                let [Content::Binary(a), Content::Binary(b)] = [&a.content, &b.content] else {
                    unreachable!()
                };
                ui.allocate_ui_with_layout(
                    vec2(ui.available_width(), height),
                    Layout::top_down(Align::Center),
                    |ui| views::binary(ui, a, b, height),
                );
            } else {
                let incompatible = self.text.iter().all(Option::is_some);
                if incompatible {
                    views::empty(
                        ui,
                        Icon::Split,
                        "These files are different types",
                        "Open two text files, two images, or two binary files.",
                        height,
                    );
                } else {
                    self.text_empty(ui, height);
                }
            }
            if !has_footer {
                return;
            }
            line(ui, BORDER);
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    if self.diff_job.is_some() {
                        ui.spinner();
                        return;
                    }
                    if !text_ready {
                        if binary_ready {
                            small(ui, "Binary comparison");
                        }
                        return;
                    }
                    if button(ui, "Merge", Some(Icon::Merge), false).clicked() {
                        self.from_text_to_merge();
                    }
                    if tool_button(ui, Icon::Export, "Export patch").clicked() {
                        self.export_patch();
                    }
                    ui.separator();
                    if self.diff.changes.is_empty() {
                        small(ui, "No differences");
                    } else {
                        label(ui, format!("+{}", self.diff.inserted), 12.0, ADD);
                        label(ui, format!("−{}", self.diff.deleted), 12.0, REMOVE);
                    }
                    if self.demo {
                        small(ui, "Example files");
                    }
                    if self.ignore {
                        small(ui, "Whitespace ignored");
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if self.diff.changes.is_empty() {
                            return;
                        }
                        if tool_button(ui, Icon::Down, "Next change (F7)").clicked() {
                            self.navigate(1);
                        }
                        if tool_button(ui, Icon::Up, "Previous change (Shift+F7)").clicked() {
                            self.navigate(-1);
                        }
                        small(
                            ui,
                            format!(
                                "Change {} of {}",
                                self.active_change.unwrap_or(0) + 1,
                                self.diff.changes.len(),
                            ),
                        );
                    });
                });
            });
        });
    }

    fn image_ui(&mut self, ui: &mut Ui) {
        let names = self
            .images
            .each_ref()
            .map(|s| s.as_ref().map(|p| p.name.clone()));
        self.pair_inputs(ui, names, Icon::Image);
        comparison_frame().show(ui, |ui| {
            ui.set_width(ui.available_width());
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    group(
                        ui,
                        &mut self.image.mode,
                        &[
                            (ImageView::Two, "Two Up"),
                            (ImageView::One, "One Up"),
                            (ImageView::Split, "Split"),
                            (ImageView::Difference, "Difference"),
                        ],
                    );
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        ui.checkbox(&mut self.image.inspect, "Inspect pixels");
                        egui::ComboBox::from_id_salt("image_alignment")
                            .selected_text(format!("Align: {}", self.image.alignment.name()))
                            .show_ui(ui, |ui| {
                                for alignment in ImageAlignment::ALL {
                                    ui.selectable_value(
                                        &mut self.image.alignment,
                                        alignment,
                                        alignment.name(),
                                    );
                                }
                            });
                        if button(ui, "Fit", None, false)
                            .on_hover_text("Reset zoom and position")
                            .clicked()
                        {
                            self.image.reset_zoom();
                        }
                    });
                });
            });
            line(ui, BORDER);
            let height = (ui.available_height() - 38.0).max(150.0);
            let images = self.images.each_ref().map(|slot| {
                slot.as_ref().and_then(|s| match &s.content {
                    Content::Image(i) => Some(i),
                    _ => None,
                })
            });
            match images {
                [Some(a), Some(b)] => self.image.render(ui, [a, b], height),
                _ => views::empty(
                    ui,
                    Icon::Image,
                    "Choose two images",
                    "Drop images here or use the file picker.",
                    height,
                ),
            }
            line(ui, BORDER);
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    match self.image.mode {
                        ImageView::One | ImageView::Difference => {
                            group(ui, &mut self.image.side, &[(0, "A"), (1, "B")]);
                        }
                        ImageView::Two | ImageView::Split => {
                            group(
                                ui,
                                &mut self.image.vertical,
                                &[(true, "Vertical"), (false, "Horizontal")],
                            );
                        }
                    }
                    if self.image.mode == ImageView::One {
                        if button(
                            ui,
                            if self.image.blink { "Pause" } else { "Blink" },
                            Some(if self.image.blink {
                                Icon::Pause
                            } else {
                                Icon::Play
                            }),
                            false,
                        )
                        .clicked()
                        {
                            self.image.blink = !self.image.blink;
                        }
                        egui::ComboBox::from_id_salt("blink_interval")
                            .selected_text(format!("{} ms", self.image.blink_ms))
                            .show_ui(ui, |ui| {
                                for speed in [125, 250, 500, 1000, 2000] {
                                    ui.selectable_value(
                                        &mut self.image.blink_ms,
                                        speed,
                                        format!("{speed} ms"),
                                    );
                                }
                            });
                    }
                    if self.image.mode == ImageView::Difference {
                        group(
                            ui,
                            &mut self.image.absolute,
                            &[(true, "Absolute"), (false, "Proportional")],
                        );
                        ui.add(
                            egui::Slider::new(&mut self.image.opacity, 0.0..=1.0)
                                .show_value(false)
                                .text("Opacity"),
                        );
                    }
                    if self.image.mode == ImageView::Split {
                        ui.add(
                            egui::Slider::new(&mut self.image.split, 0.0..=1.0)
                                .show_value(false)
                                .text("Reveal"),
                        );
                    }
                    if self.image.mode == ImageView::Difference
                        && let Some(error) = &self.image.mask_error
                    {
                        label(ui, error, 12.0, REMOVE);
                    } else if let Some(pixel) = &self.image.pixel {
                        small(ui, pixel);
                    } else if self.image.total > 0 {
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            small(
                                ui,
                                format!(
                                    "{:.2}% changed",
                                    self.image.changed as f64 * 100.0 / self.image.total as f64
                                ),
                            );
                        });
                    }
                });
            });
        });
    }
}

fn list_row(
    ui: &mut Ui,
    text: &str,
    kind: Kind,
    symbol: Icon,
    selected: bool,
    note: &str,
) -> egui::Response {
    let (r, response) = ui.allocate_exact_size(vec2(ui.available_width(), 34.0), Sense::click());
    let p = ui.painter();
    if selected || response.hovered() || response.has_focus() {
        p.rect_filled(r, 5, if selected { SOFT } else { PAGE });
    }
    let (status, color, fill) = type_label(kind);
    let status_box = Rect::from_min_size(
        pos2(r.right() - 88.0, r.center().y - 10.0),
        vec2(76.0, 20.0),
    );
    p.rect_filled(status_box, 5, fill);
    p.text(
        status_box.center(),
        Align2::CENTER_CENTER,
        status,
        FontId::proportional(11.5),
        color,
    );
    icon(p, r.left_center() + vec2(15., 0.), symbol, color);
    let reserve = if note.is_empty() { 105. } else { 204. };
    let shown = ellipsize(
        ui,
        text,
        FontId::proportional(13.),
        (r.width() - reserve - 35.).max(45.),
    );
    p.text(
        r.left_center() + vec2(31., 0.),
        Align2::LEFT_CENTER,
        shown,
        FontId::proportional(13.0),
        INK,
    );
    if !note.is_empty() && r.width() > 370.0 {
        p.text(
            r.right_center() - vec2(104., 0.),
            Align2::RIGHT_CENTER,
            note,
            FontId::proportional(11.5),
            ACCENT,
        );
    }
    p.hline(
        r.x_range(),
        r.bottom(),
        Stroke::new(1.0_f32, BORDER.gamma_multiply(0.58)),
    );
    response.widget_info(|| {
        egui::WidgetInfo::selected(
            egui::WidgetType::SelectableLabel,
            true,
            selected,
            format!("{text} {status}"),
        )
    });
    response.on_hover_text(text)
}

fn folder_row(
    ui: &mut Ui,
    row: &FolderRow,
    selected: bool,
    staged: Option<usize>,
) -> egui::Response {
    let (rect, response) = ui.allocate_exact_size(vec2(ui.available_width(), 29.0), Sense::click());
    let painter = ui.painter().with_clip_rect(rect);
    let (status, tint, changed_fill) = type_label(row.kind);
    let gap = Rect::from_center_size(rect.center(), vec2(DIVIDER_WIDTH, rect.height()));
    let left = Rect::from_min_max(rect.min, gap.left_bottom());
    let right = Rect::from_min_max(gap.right_top(), rect.max);
    let name = display_name(&row.path);
    let indent = row.path.components().count().saturating_sub(1).min(6) as f32 * 11.0;
    let font = FontId::proportional(13.0);

    for ((pane, entry), size) in [(left, row.left), (right, row.right)]
        .into_iter()
        .zip(row.sizes)
    {
        let fill = if selected {
            SOFT
        } else if response.hovered() || response.has_focus() {
            TOOLBAR
        } else if entry.is_none() {
            PAGE
        } else {
            changed_fill
        };
        painter.rect_filled(pane, 0, fill);
        painter.hline(
            pane.x_range(),
            pane.bottom(),
            Stroke::new(1.0_f32, BORDER.gamma_multiply(0.72)),
        );
        let Some(entry) = entry else { continue };
        let start = pane.left_center() + vec2(16.0 + indent, 0.0);
        let symbol = if entry == EntryType::Directory {
            Icon::Folder
        } else {
            Icon::File
        };
        icon(&painter, start, symbol, tint);
        let label = ellipsize(
            ui,
            &name,
            font.clone(),
            (pane.right() - start.x - 90.0).max(10.0),
        );
        painter.text(
            start + vec2(13.0, 0.0),
            Align2::LEFT_CENTER,
            label,
            font.clone(),
            INK,
        );
        if let Some(bytes) = size {
            let bytes = match bytes {
                n if n >= 1_000_000 => format!("{:.1} MB", n as f64 / 1_000_000.0),
                n if n >= 1_000 => format!("{:.1} KB", n as f64 / 1_000.0),
                n => format!("{n} B"),
            };
            painter.text(
                pane.right_center() - vec2(11.0, 0.0),
                Align2::RIGHT_CENTER,
                bytes,
                FontId::proportional(11.5),
                MUTED,
            );
        }
    }
    if let Some(from) = staged {
        painter.text(
            gap.center(),
            Align2::CENTER_CENTER,
            if from == 0 { "→" } else { "←" },
            FontId::proportional(15.0),
            ACCENT,
        );
    } else if row.error.is_some() {
        painter.text(
            gap.center(),
            Align2::CENTER_CENTER,
            "!",
            FontId::proportional(13.0),
            REMOVE,
        );
    } else if row.kind != Kind::Same {
        painter.circle_filled(gap.center(), 2.8, tint);
    }
    response.widget_info(|| {
        egui::WidgetInfo::selected(
            egui::WidgetType::SelectableLabel,
            true,
            selected,
            format!("{} {status}", row.path.display()),
        )
    });
    response.on_hover_text(match &row.error {
        Some(error) => format!("{} · {error}", row.path.display()),
        None => format!("{} · {status}", row.path.display()),
    })
}

impl Session {
    fn folder_ui(&mut self, ui: &mut Ui) {
        let names = self
            .folder_paths
            .each_ref()
            .map(|p| p.as_ref().map(|p| display_name(p)));
        self.pair_inputs(ui, names, Icon::Folder);
        comparison_frame().show(ui, |ui| {
            ui.set_width(ui.available_width());
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.add(
                        egui::TextEdit::singleline(&mut self.folder_filter)
                            .hint_text("Filter paths")
                            .desired_width(180.0),
                    );
                    ui.checkbox(&mut self.only_changed, "Changes only");
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if button(ui, "Refresh", None, false).clicked() {
                            self.refresh_folders();
                        }
                    });
                });
            });
            line(ui, BORDER);
            let h = (ui.available_height() - 38.0).max(136.0);
            if let Some(folders) = self.folders.clone() {
                let query = self.folder_filter.to_lowercase();
                let mut selected = self.folder_pick;
                let mut open_tab = false;
                let preview_visible = self.folder_pick.is_some();
                ui.horizontal_top(|ui| {
                    let width = if preview_visible {
                        ui.available_width() * 0.46
                    } else {
                        ui.available_width()
                    };
                    ui.allocate_ui_with_layout(
                        vec2(width, h),
                        Layout::top_down(Align::Min),
                        |ui| {
                            ui.set_width(width);
                            comparison_divider(ui, h);
                            let visible = folders
                                .rows
                                .iter()
                                .enumerate()
                                .filter(|(_, row)| {
                                    (!self.only_changed || row.kind != Kind::Same)
                                        && row
                                            .path
                                            .to_string_lossy()
                                            .to_lowercase()
                                            .contains(&query)
                                })
                                .collect::<Vec<_>>();
                            if visible.is_empty() {
                                views::empty(ui, Icon::Folder, "No matching paths", "", h);
                            } else {
                                ScrollArea::vertical()
                                    .id_salt("folder_tree")
                                    .auto_shrink([false, false])
                                    .max_height(h)
                                    .show_rows(ui, 29.0, visible.len(), |ui, range| {
                                        ui.spacing_mut().item_spacing.y = 0.0;
                                        for (i, row) in &visible[range] {
                                            let action = folder_row(
                                                ui,
                                                row,
                                                selected == Some(*i),
                                                self.staged.get(&row.path).copied(),
                                            );
                                            if action.clicked() || action.double_clicked() {
                                                selected = Some(*i);
                                            }
                                            if action.double_clicked()
                                                && [row.left, row.right].into_iter().all(|side| {
                                                    matches!(side, None | Some(EntryType::File))
                                                })
                                            {
                                                open_tab = true;
                                            }
                                        }
                                    });
                            }
                        },
                    );
                    if preview_visible {
                        pane_separator(ui, h);
                        ui.vertical(|ui| self.review_preview(ui, h));
                    }
                });
                if self.folder_pick != selected {
                    self.folder_pick = selected;
                    self.folder_selection = selected.map(|i| folders.rows[i].path.clone());
                    self.queue_preview();
                }
                if open_tab {
                    self.open_preview();
                }
            } else {
                let (title, help) = if self.folder_job.is_some() {
                    ("Comparing folders…", "")
                } else {
                    (
                        "Choose two folders",
                        "Open both folders to see what was added, removed, or changed.",
                    )
                };
                views::empty(ui, Icon::Folder, title, help, h);
            }
            line(ui, BORDER);
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    let picked = self
                        .folders
                        .as_ref()
                        .and_then(|f| self.folder_pick.and_then(|i| f.rows.get(i)));
                    let allowed = picked.map_or([false, false], |r| {
                        [r.left, r.right]
                            .map(|t| matches!(t, Some(EntryType::File | EntryType::Directory)))
                    });
                    let preview = picked.is_some_and(|r| {
                        [r.left, r.right]
                            .into_iter()
                            .all(|t| matches!(t, None | Some(EntryType::File)))
                    });
                    ui.add_enabled_ui(preview, |ui| {
                        if button(ui, "Compare file", Some(Icon::Split), false).clicked() {
                            self.open_preview();
                        }
                    });
                    ui.add_enabled_ui(allowed[0], |ui| {
                        if button(ui, "Copy A → B", None, false).clicked() {
                            self.stage_copy(0);
                        }
                    });
                    ui.add_enabled_ui(allowed[1], |ui| {
                        if button(ui, "Copy B → A", None, false).clicked() {
                            self.stage_copy(1);
                        }
                    });
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        ui.add_enabled_ui(
                            self.copy_job.is_none()
                                && self.folders.is_some()
                                && !self.staged.is_empty(),
                            |ui| {
                                if button(ui, "Review copies", None, true).clicked() {
                                    self.confirm_copy = true;
                                }
                            },
                        );
                        if self.copy_job.is_some() {
                            ui.spinner();
                            small(ui, "Copying files…");
                        } else if !self.staged.is_empty() {
                            small(ui, format!("{} queued", self.staged.len()));
                        }
                    });
                });
            });
        });
    }

    fn stage_copy(&mut self, from: usize) {
        if self.copy_job.is_some() {
            return;
        }
        let Some(folder) = &self.folders else { return };
        let Some(row) = self.folder_pick.and_then(|i| folder.rows.get(i)) else {
            return;
        };
        let source = if from == 0 { row.left } else { row.right };
        let skip = self.staged.get(&row.path) == Some(&from);
        for candidate in &folder.rows {
            let from_type = if from == 0 {
                candidate.left
            } else {
                candidate.right
            };
            let to_type = if from == 0 {
                candidate.right
            } else {
                candidate.left
            };
            let related = candidate.path == row.path
                || source == Some(EntryType::Directory) && candidate.path.starts_with(&row.path);
            if !related || candidate.kind == Kind::Same {
                continue;
            }
            if matches!(from_type, Some(EntryType::File | EntryType::Directory))
                && to_type.is_none_or(|t| Some(t) == from_type)
            {
                self.copy_errors.remove(&candidate.path);
                if skip {
                    self.staged.remove(&candidate.path);
                } else {
                    self.staged.insert(candidate.path.clone(), from);
                }
            }
        }
    }

    fn copy_dialog(&mut self, ctx: &egui::Context) {
        if !self.confirm_copy {
            return;
        }
        let mut decision = None;
        let mut unstage = None;
        egui::Window::new("Review folder copies")
            .anchor(Align2::CENTER_CENTER, Vec2::ZERO)
            .collapsible(false)
            .resizable(false)
            .fixed_size(vec2(500., 300.))
            .show(ctx, |ui| {
                small(ui, "Existing files at the destination will be replaced.");
                ScrollArea::vertical().max_height(215.0).show(ui, |ui| {
                    for (path, from) in &self.staged {
                        ui.horizontal(|ui| {
                            tag(ui, if *from == 0 { "A → B" } else { "B → A" }, ACCENT, SOFT);
                            let shown = ellipsize(
                                ui,
                                &path.to_string_lossy(),
                                FontId::proportional(13.0),
                                (ui.available_width() - 70.0).max(20.0),
                            );
                            label(ui, shown, 13.0, INK).on_hover_text(path.display().to_string());
                            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                                if ui.small_button("Remove").clicked() {
                                    unstage = Some(path.clone());
                                }
                            });
                        });
                        if let Some(error) = self.copy_errors.get(path) {
                            label(ui, error, 12.0, REMOVE);
                        }
                    }
                });
                ui.horizontal(|ui| {
                    if button(ui, "Cancel", None, false).clicked() {
                        decision = Some(false);
                    }
                    if ui
                        .add_enabled_ui(!self.staged.is_empty(), |ui| {
                            button(ui, "Copy files", Some(Icon::Check), true)
                        })
                        .inner
                        .clicked()
                    {
                        decision = Some(true);
                    }
                });
            });
        if let Some(path) = unstage {
            self.staged.remove(&path);
            self.copy_errors.remove(&path);
        }
        if let Some(copy) = decision {
            self.confirm_copy = false;
            if copy {
                self.apply_staged_copies();
            }
        }
    }

    fn apply_staged_copies(&mut self) {
        if self.copy_job.is_none()
            && !self.staged.is_empty()
            && let Some(folders) = self.folders.clone()
        {
            let staged = self.staged.clone();
            self.copy_job = Some(Job::start(&self.ctx, move || folders.apply_copies(staged)));
        }
    }

    fn merge_ui(&mut self, ui: &mut Ui) {
        let names = self
            .merge_inputs
            .each_ref()
            .map(|s| s.as_ref().map(|p| p.name.clone()));
        Frame::new().fill(PAGE).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 0.0;
                let width = ui.available_width() / 3.0;
                for (index, side) in ["A", "Base", "B"].into_iter().enumerate() {
                    if file_picker(
                        ui,
                        width,
                        side,
                        names[index].as_deref(),
                        "Choose text file",
                        Icon::File,
                    ) {
                        self.pick(index);
                    }
                    if index < 2 {
                        let edge = ui.min_rect().right();
                        ui.painter().vline(
                            edge,
                            ui.min_rect().y_range(),
                            Stroke::new(1.0_f32, BORDER),
                        );
                    }
                }
            });
        });
        line(ui, BORDER);
        comparison_frame().show(ui, |ui| {
            ui.set_width(ui.available_width());
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.add_enabled_ui(self.merge.is_some(), |ui| {
                        group(
                            ui,
                            &mut self.merge_preview,
                            &[(false, "Review changes"), (true, "Merged text")],
                        );
                    });
                    if let Some(merge) = &self.merge {
                        let count = merge.unresolved();
                        if count > 0 {
                            tag(ui, &format!("{count} to review"), REMOVE, REMOVE_BG);
                        } else if self
                            .merge_draft
                            .as_ref()
                            .is_some_and(|draft| draft.needs_review)
                        {
                            tag(ui, "Review output overlap", REMOVE, REMOVE_BG);
                        } else {
                            tag(ui, "Ready to save", ADD, ADD_BG);
                        }
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if self.merge_inputs[1].is_some()
                            && button(ui, "Clear base", None, false).clicked()
                        {
                            self.merge_inputs[1] = None;
                            self.rebuild_merge();
                        }
                    });
                });
            });
            line(ui, BORDER);
            let h = (ui.available_height() - 38.0).max(150.0);
            if self.merge.is_none() {
                views::empty(
                    ui,
                    Icon::Merge,
                    "Choose versions to merge",
                    "Add a base file for a three-way merge.",
                    h,
                );
            } else if self.merge_preview {
                self.merge_output_ui(ui, h);
            } else {
                ui.horizontal_top(|ui| {
                    let width = ui.available_width() * 0.62;
                    ui.allocate_ui_with_layout(
                        vec2(width, h),
                        Layout::top_down(Align::Min),
                        |ui| {
                            ui.set_width(width);
                            self.merge_review(ui, h);
                        },
                    );
                    pane_separator(ui, h);
                    ui.vertical(|ui| self.merge_output_ui(ui, h));
                });
            }
            line(ui, BORDER);
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    if let Some(merge) = &self.merge {
                        let count = merge.unresolved();
                        small(
                            ui,
                            if count > 0 {
                                "Resolve each change before saving."
                            } else {
                                "Save a new file or copy the merged text."
                            },
                        );
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let can_save = self.can_save_merge();
                        ui.add_enabled_ui(can_save, |ui| {
                            if button(ui, "Save merged text", Some(Icon::Export), true).clicked() {
                                self.save_merge();
                            }
                            if button(ui, "Copy text", None, false).clicked() {
                                if let Some(draft) = &self.merge_draft {
                                    ui.ctx().copy_text(draft.text.clone());
                                    self.info("Merged text copied.");
                                }
                            }
                        });
                    });
                });
            });
        });
    }

    fn merge_output_ui(&mut self, ui: &mut Ui, height: f32) {
        let Some(draft) = &mut self.merge_draft else {
            return;
        };
        let editable = self
            .merge
            .as_ref()
            .is_some_and(|merge| merge.unresolved() == 0);
        let mut invalid = false;
        control_bar(ui, |ui| {
            ui.horizontal_wrapped(|ui| {
                heading(ui, "Merged output", 13.0);
                if draft.needs_review && editable {
                    if button(ui, "Confirm edits", None, false).clicked() {
                        invalid = !draft.finish_review();
                    }
                } else if !editable && draft.edited() {
                    small(ui, "Draft retained");
                }
            });
        });
        ScrollArea::vertical()
            .id_salt("merge_output")
            .max_height((height - 35.0).max(80.0))
            .auto_shrink([false, false])
            .show(ui, |ui| {
                Frame::new().inner_margin(Margin::same(10)).show(ui, |ui| {
                    ui.add(
                        egui::TextEdit::multiline(&mut draft.text)
                            .interactive(editable)
                            .font(egui::TextStyle::Monospace)
                            .desired_width(ui.available_width())
                            .min_size(vec2(ui.available_width(), (height - 59.0).max(60.0)))
                            .frame(false),
                    );
                });
            });
        if invalid {
            self.error("Resolve the overlap markers in the output before confirming edits.");
        }
    }

    fn merge_review(&mut self, ui: &mut Ui, h: f32) {
        let Some(merge) = &mut self.merge else { return };
        let Some(i) = self.merge_selected else {
            views::empty(
                ui,
                Icon::Check,
                "No changes to review",
                "Open Merged text to see the result.",
                h,
            );
            return;
        };
        let total = merge
            .parts
            .iter()
            .filter(|p| matches!(p, Part::Review { .. }))
            .count();
        let number = merge.parts[..i]
            .iter()
            .filter(|p| matches!(p, Part::Review { .. }))
            .count()
            + 1;
        let previous = (0..i)
            .rev()
            .find(|&j| matches!(merge.parts[j], Part::Review { .. }));
        let next =
            (i + 1..merge.parts.len()).find(|&j| matches!(merge.parts[j], Part::Review { .. }));
        let Part::Review { a, base, b, choice } = &mut merge.parts[i] else {
            return;
        };
        let mut selected = None;
        let mut nav = None;
        let mut undone = false;
        ScrollArea::vertical()
            .id_salt(("review", i))
            .max_height(h)
            .auto_shrink([false, false])
            .show(ui, |ui| {
                Frame::new().inner_margin(Margin::same(12)).show(ui, |ui| {
                    ui.horizontal(|ui| {
                        heading(ui, format!("Change {number} of {total}"), 18.0);
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            if button(ui, "", Some(Icon::Down), false)
                                .on_hover_text("Next change")
                                .clicked()
                            {
                                nav = next;
                            }
                            if button(ui, "", Some(Icon::Up), false)
                                .on_hover_text("Previous change")
                                .clicked()
                            {
                                nav = previous;
                            }
                        });
                    });
                    ui.add_space(9.0);
                    let count = if base.is_some() { 3 } else { 2 };
                    let column = (ui.available_width() - 10.0 * (count - 1) as f32) / count as f32;
                    ui.horizontal_top(|ui| {
                        let values = [
                            Some((Choice::A, "Version A", a.as_str())),
                            base.as_deref().map(|s| (Choice::Base, "Base", s)),
                            Some((Choice::B, "Version B", b.as_str())),
                        ];
                        for (pick, label, value) in values.into_iter().flatten() {
                            ui.allocate_ui_with_layout(
                                vec2(column, 0.),
                                Layout::top_down(Align::Min),
                                |ui| {
                                    Frame::new()
                                        .fill(if *choice == Some(pick) { SOFT } else { PAGE })
                                        .corner_radius(7)
                                        .inner_margin(Margin::same(10))
                                        .show(ui, |ui| {
                                            ui.set_width(column - 20.);
                                            heading(ui, label, 13.0);
                                            ui.add_space(5.0);
                                            let text = if value.is_empty() {
                                                "(empty)"
                                            } else {
                                                value.trim_end_matches(['\n', '\r'])
                                            };
                                            ui.add(
                                                egui::Label::new(
                                                    RichText::new(text).monospace().size(13.0),
                                                )
                                                .wrap()
                                                .selectable(true),
                                            );
                                            if button(
                                                ui,
                                                if *choice == Some(pick) {
                                                    "Kept"
                                                } else {
                                                    "Keep"
                                                },
                                                Some(Icon::Check),
                                                *choice == Some(pick),
                                            )
                                            .clicked()
                                            {
                                                selected = Some(pick);
                                            }
                                        });
                                },
                            );
                        }
                    });
                    ui.add_space(6.0);
                    ui.horizontal_wrapped(|ui| {
                        for (pick, label) in [
                            (Choice::AThenB, "Keep A then B"),
                            (Choice::BThenA, "Keep B then A"),
                            (Choice::Neither, "Keep neither"),
                        ] {
                            if button(ui, label, None, *choice == Some(pick)).clicked() {
                                selected = Some(pick);
                            }
                        }
                        if *choice != None && button(ui, "Undo choice", None, false).clicked() {
                            *choice = None;
                            undone = true;
                        }
                    });
                });
            });
        if let Some(choice_value) = selected {
            *choice = Some(choice_value);
        }
        if selected.is_some() || undone {
            if self
                .merge_draft
                .as_ref()
                .is_some_and(|draft| !draft.edited())
            {
                self.merge_draft = self.merge.as_ref().map(|m| MergeDraft::new(m.result()));
            } else {
                self.update_merge_draft();
            }
        }
        if let Some(target) = nav {
            self.merge_selected = Some(target);
        }
    }

    fn save_merge(&mut self) {
        if !self.can_save_merge() {
            return;
        }
        let text = self.merge_draft.as_ref().unwrap().text.clone();
        let path = self.merge_output.clone().or_else(|| {
            rfd::FileDialog::new()
                .set_title("Save merged text")
                .set_file_name("merged.txt")
                .save_file()
        });
        if let Some(path) = path {
            match save_atomic(&path, text.as_bytes()) {
                Ok(()) => {
                    self.last_merge_save = Some(text);
                    if self.merge_output.is_some() {
                        *self.merge_saved.lock().unwrap() = true;
                    }
                    self.info(format!("Saved {}", display_name(&path)));
                }
                Err(e) => self.error(format!("Couldn't save {}. {e}", display_name(&path))),
            }
        }
    }
}

impl Session {
    fn git_ui(&mut self, ui: &mut Ui) {
        Frame::new().fill(PAGE).show(ui, |ui| {
            let path = self.git_path.as_ref().map(|p| p.display().to_string());
            let width = ui.available_width();
            if file_picker(
                ui,
                width,
                "Repository",
                path.as_deref(),
                "Choose a Git repository",
                Icon::Git,
            ) {
                self.pick(0);
            }
        });
        line(ui, BORDER);
        comparison_frame().show(ui, |ui| {
            ui.set_width(ui.available_width());
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    small(ui, "A");
                    let edit_a = ui.add(
                        egui::TextEdit::singleline(&mut self.git_a)
                            .hint_text("Commit or branch")
                            .desired_width(118.0),
                    );
                    small(ui, "B");
                    let edit_b = ui.add(
                        egui::TextEdit::singleline(&mut self.git_b)
                            .hint_text("Working tree")
                            .desired_width(118.0),
                    );
                    let compare = button(ui, "Compare", None, true).clicked();
                    if compare
                        || ((edit_a.lost_focus() || edit_b.lost_focus())
                            && ui.input(|i| i.key_pressed(Key::Enter)))
                    {
                        self.refresh_git();
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        ui.add(
                            egui::TextEdit::singleline(&mut self.git_filter)
                                .hint_text("Filter paths")
                                .desired_width(142.0),
                        );
                    });
                });
            });
            line(ui, BORDER);
            let h = (ui.available_height() - 38.0).max(142.0);
            if let Some(repo) = self.repo.clone() {
                let query = self.git_filter.to_lowercase();
                let mut pick = self.git_pick;
                let mut open_tab = false;
                let has_preview = self.git_pick.is_some();
                ui.horizontal_top(|ui| {
                    let full = ui.available_width();
                    let w = if has_preview { (full * 0.29).clamp(186.0, 310.0) } else { full };
                    ui.allocate_ui_with_layout(vec2(w, h), Layout::top_down(Align::Min), |ui| {
                        ui.set_width(w);
                        let rows = repo.rows.iter().enumerate().filter(|(_, row)|
                            row.path().to_string_lossy().to_lowercase().contains(&query)).collect::<Vec<_>>();
                        if rows.is_empty() {
                            views::empty(ui, Icon::Git, "No matching changes", "", h);
                        } else {
                            ScrollArea::vertical().id_salt("git_files")
                                .max_height(h).auto_shrink([false, false])
                                .show_rows(ui, 34.0, rows.len(), |ui, range| {
                                    ui.spacing_mut().item_spacing.y = 0.0;
                                    for (i, row) in &rows[range] {
                                        let name = row.path().to_string_lossy();
                                        let renamed = matches!((&row.a, &row.b), (Some(a), Some(b)) if a != b);
                                        let r = list_row(ui, &name, row.kind, Icon::File, pick == Some(*i),
                                            if renamed { "Renamed" } else { "" });
                                        if r.clicked() || r.double_clicked() { pick = Some(*i); }
                                        if r.double_clicked() { open_tab = true; }
                                    }
                                });
                        }
                    });
                    if has_preview {
                        pane_separator(ui, h);
                        let has_history = !self.history.is_empty() || self.history_job.is_some();
                        let remaining = ui.available_width();
                        let w = if has_history { (remaining - 205.0).max(160.0) } else { remaining };
                        ui.allocate_ui_with_layout(vec2(w, h), Layout::top_down(Align::Min), |ui| {
                            ui.set_width(w);
                            self.review_preview(ui, h);
                        });
                        if has_history {
                            pane_separator(ui, h);
                            ui.vertical(|ui| self.history_panel(ui, h));
                        }
                    }
                });
                if pick != self.git_pick {
                    self.history.clear();
                    self.history_job = None;
                    self.history_pair_job = None;
                    self.history_a = None;
                    self.history_loaded = 0;
                    self.git_pick = pick;
                    self.queue_preview();
                }
                if open_tab { self.open_preview(); }
            } else {
                let (title, help) = if self.repo_job.is_some() {
                    ("Reading Git changes…", "")
                } else {
                    ("Open a Git repository", "Choose a local folder containing a Git project.")
                };
                views::empty(ui, Icon::Git, title, help, h);
            }
            line(ui, BORDER);
            control_bar(ui, |ui| {
                ui.horizontal(|ui| {
                    if let Some(repo) = &self.repo {
                        small(ui, format!("{} changed files", repo.rows.len()));
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let ready = self.repo.is_some() && self.git_pick.is_some();
                        ui.add_enabled_ui(ready, |ui| {
                            if button(ui, "Compare file", Some(Icon::Split), false).clicked() {
                                self.open_preview();
                            }
                            if button(ui, "File history", Some(Icon::Git), false).clicked() {
                                if self.history.is_empty() {
                                    self.load_history();
                                } else {
                                    self.history.clear();
                                    self.history_a = None;
                                }
                            }
                        });
                    });
                });
            });
        });
    }

    fn history_panel(&mut self, ui: &mut Ui, height: f32) {
        heading(ui, "File history", 14.0);
        small(ui, "Choose two commits to compare.");
        let mut extra = false;
        let mut compare = None;
        ScrollArea::vertical()
            .id_salt("history")
            .max_height((height - 70.0).max(90.0))
            .show(ui, |ui| {
                for (i, commit) in self.history.iter().enumerate() {
                    let text = format!(
                        "{}  {}
{}",
                        &commit.id[..commit.id.len().min(8)],
                        commit.date,
                        commit.subject
                    );
                    let button = egui::Button::new(RichText::new(text).size(11.5))
                        .selected(self.history_a == Some(i))
                        .wrap();
                    if ui.add(button).clicked() {
                        match self.history_a.take() {
                            Some(first) if first != i => {
                                compare = Some((first.max(i), first.min(i)))
                            }
                            None => self.history_a = Some(i),
                            _ => {}
                        }
                    }
                }
                if self.history_job.is_some() || self.history_pair_job.is_some() {
                    ui.spinner();
                } else if self.history.len() >= self.history_loaded && self.history_loaded > 0 {
                    extra = button(ui, "Load older", None, false).clicked();
                }
            });
        if extra {
            self.load_history();
        }
        if let Some((a, b)) = compare
            && let Some(repo) = self.repo.clone()
        {
            let (a, b) = (self.history[a].clone(), self.history[b].clone());
            self.history_pair_job =
                Some(Job::start(&self.ctx, move || repo.historical_pair(&a, &b)));
        }
    }

    fn load_history(&mut self) {
        let Some(repo) = self.repo.clone() else {
            return;
        };
        let Some(row) = self.git_pick.and_then(|i| repo.rows.get(i)).cloned() else {
            return;
        };
        self.history_loaded += self.history_limit;
        let limit = self.history_loaded;
        self.history_job = Some(Job::start(&self.ctx, move || repo.history(&row, limit)));
    }

    fn paste_dialog(&mut self, ctx: &egui::Context) {
        let Some(paste) = &mut self.paste else { return };
        let mut apply = false;
        let mut open = true;
        egui::Window::new("Compare pasted text")
            .open(&mut open)
            .anchor(Align2::CENTER_CENTER, Vec2::ZERO)
            .collapsible(false)
            .default_width(640.0)
            .show(ctx, |ui| {
                ui.columns(2, |cols| {
                    for (i, ui) in cols.iter_mut().enumerate() {
                        ui.checkbox(
                            &mut paste.targets[i],
                            if i == 0 {
                                "Replace text A"
                            } else {
                                "Replace text B"
                            },
                        );
                        ScrollArea::vertical()
                            .id_salt(("paste", i))
                            .max_height(270.0)
                            .show(ui, |ui| {
                                ui.add_enabled(
                                    paste.targets[i],
                                    egui::TextEdit::multiline(&mut paste.values[i])
                                        .hint_text("Paste text here")
                                        .desired_width(ui.available_width())
                                        .desired_rows(10)
                                        .font(egui::TextStyle::Monospace),
                                );
                            });
                    }
                });
                if button(ui, "Compare text", Some(Icon::Check), true).clicked() {
                    apply = true;
                }
            });
        if apply {
            let sources = std::array::from_fn(|i| {
                paste.targets[i].then(|| {
                    Source::text(
                        if i == 0 {
                            "Pasted text A"
                        } else {
                            "Pasted text B"
                        },
                        std::mem::take(&mut paste.values[i]),
                    )
                })
            });
            self.paste = None;
            self.open(ComparisonRequest::Pasted(sources));
        } else if !open {
            self.paste = None;
        }
    }

    fn shortcuts(&mut self, ctx: &egui::Context) {
        let (open, find, forward, backward, save, esc) = ctx.input(|i| {
            (
                i.modifiers.command && i.key_pressed(Key::O),
                i.modifiers.command && i.key_pressed(Key::F),
                !i.modifiers.shift && i.key_pressed(Key::F7),
                i.modifiers.shift && i.key_pressed(Key::F7),
                i.modifiers.command && i.key_pressed(Key::S),
                i.key_pressed(Key::Escape),
            )
        });
        if esc {
            if self.paste.take().is_some() {
                return;
            }
            if self.confirm_copy {
                self.confirm_copy = false;
                return;
            }
            if self.search_visible && self.mode == Mode::Text {
                self.search_visible = false;
                self.query.clear();
                self.match_row = None;
            }
        }
        if self.paste.is_some() || self.confirm_copy {
            return;
        }
        if open {
            self.choose_files();
        }
        if self.mode == Mode::Text {
            if find {
                self.search_visible = true;
                self.search_focus = true;
            }
            if forward {
                self.navigate(1);
            }
            if backward {
                self.navigate(-1);
            }
        }
        if self.mode == Mode::Merge && save {
            self.save_merge();
        }
        if self.mode == Mode::Images && !ctx.wants_keyboard_input() {
            let selection = ctx.input(|i| {
                [Key::Num1, Key::Num2, Key::Num3, Key::Num4]
                    .into_iter()
                    .position(|k| i.modifiers.command && i.key_pressed(k))
            });
            if let Some(index) = selection {
                self.image.mode = [
                    ImageView::Two,
                    ImageView::One,
                    ImageView::Split,
                    ImageView::Difference,
                ][index];
            }
        }
        let dropped = ctx.input(|i| {
            i.raw
                .dropped_files
                .iter()
                .filter_map(|d| d.path.clone())
                .collect::<Vec<_>>()
        });
        let target_b = ctx.input(|i| {
            i.pointer.latest_pos().is_some_and(|p| {
                p.x > (i.screen_rect().width()
                    + if self.show_changes && self.has_change_index() {
                        176.0
                    } else {
                        0.0
                    })
                    * 0.5
            })
        });
        if dropped.is_empty() {
            return;
        }
        let side = usize::from(target_b);
        if self.mode == Mode::Git
            && let [path] = dropped.as_slice()
            && path.is_dir()
        {
            self.open(ComparisonRequest::Repository(path.clone()));
        } else if self.mode == Mode::Merge {
            self.open(ComparisonRequest::MergePaths(dropped, side * 2));
        } else {
            let slots = if self.mode == Mode::Images {
                &self.images
            } else {
                &self.text
            };
            let fill_b = dropped.len() == 1
                && if dropped[0].is_dir() {
                    self.folder_paths[0].is_some() && self.folder_paths[1].is_none()
                } else {
                    slots[0].is_some() && slots[1].is_none()
                };
            self.open(ComparisonRequest::Paths(
                dropped,
                if fill_b { 1 } else { side },
            ));
        }
    }

    fn set_folders(&mut self, a: &Path, b: &Path) {
        if self.copy_job.is_some() {
            return;
        }
        self.mode = Mode::Folders;
        self.folder_paths = [Some(a.to_path_buf()), Some(b.to_path_buf())];
        self.refresh_folders();
    }

    fn show_banner(&mut self, ctx: &egui::Context) {
        let Some(banner) = &self.banner else { return };
        let dismissed = egui::TopBottomPanel::bottom("notice")
            .frame(
                Frame::new()
                    .fill(if banner.error { REMOVE_BG } else { ADD_BG })
                    .inner_margin(Margin::symmetric(10, 4)),
            )
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    let text = ellipsize(
                        ui,
                        &banner.text,
                        FontId::proportional(12.),
                        (ui.available_width() - 75.).max(50.),
                    );
                    label(ui, text, 12.0, if banner.error { REMOVE } else { ADD })
                        .on_hover_text(&banner.text);
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        ui.small_button("Dismiss").clicked()
                    })
                    .inner
                })
                .inner
            })
            .inner;
        if dismissed {
            self.banner = None;
        }
    }
}

impl Session {
    fn draw(&mut self, ctx: &egui::Context) {
        self.shortcuts(ctx);
        self.draw_contents(ctx);
    }

    fn draw_contents(&mut self, ctx: &egui::Context) {
        self.toolbar(ctx);
        self.show_banner(ctx);
        self.changes_sidebar(ctx);
        egui::CentralPanel::default()
            .frame(Frame::new().fill(PAPER))
            .show(ctx, |ui| {
                ui.push_id(self.id, |ui| {
                    ui.spacing_mut().item_spacing.y = 0.0;
                    match self.mode {
                        Mode::Text => self.text_ui(ui),
                        Mode::Images => self.image_ui(ui),
                        Mode::Folders => self.folder_ui(ui),
                        Mode::Merge => self.merge_ui(ui),
                        Mode::Git => self.git_ui(ui),
                    }
                });
            });
        self.paste_dialog(ctx);
        self.copy_dialog(ctx);
        ctx.set_zoom_factor(self.font_scale);
        if self.settings_open {
            egui::Window::new("Settings")
                .collapsible(false)
                .resizable(true)
                .default_size([720.0, 500.0])
                .min_size([620.0, 420.0])
                .show(ctx, |ui| {
                    ui.horizontal(|ui| {
                        ui.vertical(|ui| {
                            ui.set_min_width(172.0);
                            heading(ui, "Preferences", 16.0);
                            small(ui, "Configure your workspace");
                            ui.add_space(12.0);
                            for (index, name) in ["General", "Comparison", "Files & History"]
                                .into_iter()
                                .enumerate()
                            {
                                if ui.selectable_label(self.settings_section == index, name).clicked() {
                                    self.settings_section = index;
                                }
                            }
                            ui.with_layout(Layout::bottom_up(Align::Min), |ui| {
                                if button(ui, "About hdiff", None, false).clicked() {
                                    self.about_open = true;
                                }
                                small(ui, "hdiff · Preferences");
                            });
                        });
                        ui.separator();
                        ui.vertical(|ui| {
                            ui.set_min_width(380.0);
                            ScrollArea::vertical().show(ui, |ui| {
                                match self.settings_section {
                                    0 => {
                                        heading(ui, "General", 22.0);
                                        small(ui, "Personalize the hdiff workspace.");
                                        ui.add_space(20.0);
                                        ui.label(RichText::new("Interface scale").strong());
                                        small(ui, "Changes the size of controls and comparison text.");
                                        ui.add_space(6.0);
                                        ui.horizontal(|ui| {
                                            ui.add(egui::Slider::new(&mut self.font_scale, 0.85..=1.3).suffix("×").show_value(true));
                                            if button(ui, "Reset", None, false).clicked() { self.font_scale = 1.0; }
                                        });
                                        ui.add_space(20.0);
                                        ui.separator();
                                        ui.add_space(10.0);
                                        ui.label(RichText::new("About").strong());
                                        small(ui, "hdiff is a focused workspace for comparing and merging files.");
                                    }
                                    1 => {
                                        heading(ui, "Comparison", 22.0);
                                        small(ui, "Choose how differences are displayed and grouped.");
                                        ui.add_space(18.0);
                                        ui.label(RichText::new("Text comparisons").strong());
                                        ui.add_space(6.0);
                                        if ui.checkbox(&mut self.ignore, "Ignore whitespace differences").changed() {
                                            self.rebuild_text();
                                        }
                                        ui.checkbox(&mut self.numbers, "Show line numbers");
                                        ui.checkbox(&mut self.wrap, "Wrap long lines");
                                        ui.add_enabled_ui(self.text_view != TextView::Fluid, |ui| {
                                            ui.checkbox(&mut self.collapse, "Collapse unchanged lines");
                                        });
                                        ui.add_space(18.0);
                                        ui.separator();
                                        ui.add_space(12.0);
                                        ui.label(RichText::new("Comparison layout").strong());
                                        ui.horizontal(|ui| {
                                            ui.radio_value(&mut self.text_view, TextView::Blocks, "Blocks");
                                            ui.radio_value(&mut self.text_view, TextView::Fluid, "Fluid");
                                            ui.radio_value(&mut self.text_view, TextView::Unified, "Unified");
                                        });
                                    }
                                    _ => {
                                        heading(ui, "Files & History", 22.0);
                                        small(ui, "Set how much repository history is loaded when reviewing a file.");
                                        ui.add_space(20.0);
                                        ui.label(RichText::new("Commit history limit").strong());
                                        ui.add_space(6.0);
                                        egui::ComboBox::from_id_salt("settings_history_limit")
                                            .selected_text(format!("{} commits", self.history_limit))
                                            .show_ui(ui, |ui| {
                                                for count in [25, 50, 100, 200] {
                                                    ui.selectable_value(&mut self.history_limit, count, format!("{count} commits"));
                                                }
                                            });
                                        ui.add_space(8.0);
                                        small(ui, "A higher limit may take longer to load in large repositories.");
                                    }
                                }
                            });
                        });
                    });
                    ui.separator();
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if button(ui, "Done", None, true).clicked() { self.settings_open = false; }
                    });
                });
        }
        if self.about_open {
            egui::Window::new("About hdiff")
                .collapsible(false)
                .resizable(false)
                .show(ctx, |ui| {
                    heading(ui, "hdiff", 22.0);
                    ui.label("A focused workspace for comparing and merging files.");
                    small(ui, "Text · Images · Folders · Git");
                    ui.add_space(8.0);
                    small(ui, format!("Version {}", env!("CARGO_PKG_VERSION")));
                    if button(ui, "Close", None, false).clicked() {
                        self.about_open = false;
                    }
                });
        }
    }
}

struct Workbench {
    sessions: Vec<Session>,
    active: usize,
    next_id: u64,
    merge_saved: Arc<Mutex<bool>>,
    confirm_close: Option<u64>,
}

impl Workbench {
    fn new(args: Args, merge_saved: Arc<Mutex<bool>>, ctx: &egui::Context) -> Self {
        let mut first = Session::new(0, Mode::Text, ctx, merge_saved.clone());
        first.merge_output = args.output;
        if args.merge {
            let paths = args.compare;
            first.open(ComparisonRequest::MergePaths(
                vec![paths[1].clone(), paths[0].clone(), paths[2].clone()],
                0,
            ));
        } else if !args.compare.is_empty() {
            first.open(ComparisonRequest::Paths(args.compare, 0));
        }
        Self {
            sessions: vec![first],
            active: 0,
            next_id: 1,
            merge_saved,
            confirm_close: None,
        }
    }

    fn add(
        &mut self,
        ctx: &egui::Context,
        mode: Mode,
        parent: Option<(u64, Mode)>,
        request: Option<ComparisonRequest>,
    ) {
        let current = &self.sessions[self.active];
        let mut tab = Session::new(self.next_id, mode, ctx, self.merge_saved.clone());
        self.next_id += 1;
        tab.parent = parent;
        tab.font_scale = current.font_scale;
        tab.wrap = current.wrap;
        tab.numbers = current.numbers;
        tab.collapse = current.collapse;
        tab.ignore = current.ignore;
        tab.text_view = current.text_view;
        tab.history_limit = current.history_limit;
        if let Some(request) = request {
            tab.open(request);
        }
        self.sessions.push(tab);
        self.active = self.sessions.len() - 1;
    }

    fn close(&mut self, id: u64) {
        let Some(index) = self.sessions.iter().position(|s| s.id == id) else {
            return;
        };
        if self.sessions.len() == 1 {
            return;
        }
        let current = &self.sessions[self.active];
        let target = if current.id == id {
            current.parent.map(|p| p.0)
        } else {
            Some(current.id)
        };
        self.sessions.remove(index);
        for tab in &mut self.sessions {
            if tab.parent.is_some_and(|p| p.0 == id) {
                tab.parent = None;
            }
        }
        self.active = target
            .and_then(|id| self.sessions.iter().position(|s| s.id == id))
            .unwrap_or_else(|| index.min(self.sessions.len() - 1));
    }

    fn tabs(&mut self, ctx: &egui::Context) {
        let mut close = None;
        let active_id = self.sessions[self.active].id;
        let active = &self.sessions[self.active];
        if self.sessions.len() < 2 && !active.has_inputs() {
            return;
        }
        egui::TopBottomPanel::top("comparison_tabs")
            .frame(
                Frame::new()
                    .fill(PAGE)
                    .inner_margin(Margin::symmetric(8, 4)),
            )
            .show(ctx, |ui| {
                ScrollArea::horizontal()
                    .id_salt("open_comparisons")
                    .show(ui, |ui| {
                        ui.horizontal(|ui| {
                            for (index, tab) in self.sessions.iter().enumerate() {
                                let title = tab.title();
                                let shown =
                                    ellipsize(ui, &title, FontId::proportional(13.0), 225.0);
                                if ui
                                    .selectable_label(active_id == tab.id, shown)
                                    .on_hover_text(title)
                                    .clicked()
                                {
                                    self.active = index;
                                }
                                if self.sessions.len() > 1
                                    && ui
                                        .add_enabled_ui(tab.copy_job.is_none(), |ui| {
                                            ui.small_button("×").on_hover_text("Close comparison")
                                        })
                                        .inner
                                        .clicked()
                                {
                                    close = Some(tab.id);
                                }
                                ui.separator();
                            }
                        });
                    });
            });
        if let Some(id) = close {
            if self
                .sessions
                .iter()
                .find(|s| s.id == id)
                .is_some_and(|s| s.merge_dirty())
            {
                self.confirm_close = Some(id);
            } else {
                self.close(id);
            }
        }
    }
}

impl Workbench {
    fn draw(&mut self, ctx: &egui::Context) {
        for tab in &mut self.sessions {
            tab.poll();
        }
        self.tabs(ctx);
        let current = &mut self.sessions[self.active];
        if self.confirm_close.is_some() {
            // The confirmation owns keyboard input until dismissed.
            current.draw_contents(ctx);
        } else {
            current.draw(ctx);
        }
        let parent = (current.id, current.mode);
        let return_to = current.parent;
        let (font_scale, history_limit) = (current.font_scale, current.history_limit);
        let action = current.action.take();
        for tab in &mut self.sessions {
            tab.font_scale = font_scale;
            tab.history_limit = history_limit;
        }
        match action {
            Some(TabAction::New(mode)) => self.add(ctx, mode, None, None),
            Some(TabAction::Open(request)) => {
                self.add(ctx, Mode::Text, Some(parent), Some(request))
            }
            Some(TabAction::Return) => {
                if let Some((id, _)) = return_to
                    && let Some(index) = self.sessions.iter().position(|s| s.id == id)
                {
                    self.active = index;
                }
            }
            None => {}
        }
        if let Some(id) = self.confirm_close {
            let mut keep = true;
            let mut decide = false;
            let modal = egui::Modal::new(Id::new("close_merge_draft")).show(ctx, |ui| {
                heading(ui, "Close merge draft?", 16.0);
                ui.label("This comparison has unsaved merge work.");
                ui.horizontal(|ui| {
                    if ui.button("Keep tab").clicked() {
                        decide = true;
                    }
                    if ui.button("Discard and close").clicked() {
                        keep = false;
                        decide = true;
                    }
                });
            });
            if decide || modal.should_close() {
                self.confirm_close = None;
                if !keep {
                    self.close(id);
                }
            }
        }
    }
}

impl eframe::App for Workbench {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.draw(ctx);
    }
}

#[cfg(test)]
mod workspace_tests {
    use super::*;

    fn temporary_directory() -> tempfile::TempDir {
        let target = Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
        std::fs::create_dir_all(&target).unwrap();
        tempfile::tempdir_in(target).unwrap()
    }

    fn wait_for(session: &mut Session, ready: impl Fn(&Session) -> bool) {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while !ready(session) {
            assert!(
                std::time::Instant::now() < deadline,
                "comparison worker did not finish"
            );
            std::thread::sleep(std::time::Duration::from_millis(2));
            session.poll();
        }
    }

    fn frame(
        ctx: &egui::Context,
        app: &mut Workbench,
        events: Vec<egui::Event>,
    ) -> egui::FullOutput {
        ctx.run(
            egui::RawInput {
                screen_rect: Some(Rect::from_min_size(egui::Pos2::ZERO, vec2(1240.0, 750.0))),
                events,
                ..Default::default()
            },
            |ctx| app.draw(ctx),
        )
    }

    fn label_position(output: &egui::FullOutput, label: &str) -> Option<egui::Pos2> {
        fn in_shape(shape: &egui::epaint::Shape, label: &str) -> Option<egui::Pos2> {
            match shape {
                egui::epaint::Shape::Text(text) if text.galley.text() == label => {
                    Some(text.pos + text.galley.size() * 0.5)
                }
                egui::epaint::Shape::Vec(shapes) => shapes.iter().find_map(|s| in_shape(s, label)),
                _ => None,
            }
        }
        output.shapes.iter().find_map(|s| in_shape(&s.shape, label))
    }

    fn click(ctx: &egui::Context, app: &mut Workbench, label: &str) {
        let output = frame(ctx, app, Vec::new());
        let pos = label_position(&output, label).unwrap_or_else(|| panic!("missing label {label}"));
        let event = |pressed| egui::Event::PointerButton {
            pos,
            button: egui::PointerButton::Primary,
            pressed,
            modifiers: egui::Modifiers::NONE,
        };
        frame(ctx, app, vec![egui::Event::PointerMoved(pos), event(true)]);
        frame(ctx, app, vec![event(false)]);
    }

    #[test]
    fn folder_preview_opens_a_child_tab_and_preserves_both_parent_and_other_comparison() {
        let tmp = temporary_directory();
        let [a, b] = ["left", "right"].map(|name| tmp.path().join(name));
        for (root, text) in [(&a, "old content\n"), (&b, "new content\n")] {
            std::fs::create_dir(root).unwrap();
            std::fs::write(root.join("notes.txt"), text).unwrap();
        }
        let ctx = egui::Context::default();
        install(&ctx);
        let mut app = Workbench::new(
            Args {
                compare: vec![a, b],
                ..Default::default()
            },
            Arc::new(Mutex::new(false)),
            &ctx,
        );
        wait_for(&mut app.sessions[0], |s| s.folders.is_some());
        app.add(
            &ctx,
            Mode::Text,
            None,
            Some(ComparisonRequest::Pair([
                Source::text("independent A", "alpha"),
                Source::text("independent B", "beta"),
            ])),
        );
        let text_id = app.sessions[1].id;
        app.active = 0;
        click(&ctx, &mut app, "notes.txt");
        wait_for(&mut app.sessions[0], |s| s.preview.is_some());
        assert!(label_position(&frame(&ctx, &mut app, Vec::new()), "new content").is_some());
        click(&ctx, &mut app, "Open in tab");
        assert_eq!(app.sessions.len(), 3);
        assert_eq!(app.sessions[app.active].mode, Mode::Text);
        app.sessions[app.active].action = Some(TabAction::Return);
        frame(&ctx, &mut app, Vec::new());
        assert_eq!(app.active, 0);
        assert_eq!(
            app.sessions[0].folder_selection.as_deref(),
            Some(Path::new("notes.txt"))
        );
        assert_eq!(app.sessions[1].id, text_id);
        assert_eq!(
            app.sessions[1].text[0].as_ref().unwrap().as_text(),
            Some("alpha")
        );
    }

    #[test]
    fn folder_copies_keep_only_failed_paths_staged_for_retry() {
        let tmp = temporary_directory();
        let [a, b] = ["a", "b"].map(|name| tmp.path().join(name));
        std::fs::create_dir(&a).unwrap();
        std::fs::create_dir(&b).unwrap();
        for file in ["good.txt", "retry.txt"] {
            std::fs::write(a.join(file), "data").unwrap();
        }
        let mut session = Session::new(
            0,
            Mode::Folders,
            &egui::Context::default(),
            Arc::new(Mutex::new(false)),
        );
        session.set_folders(&a, &b);
        wait_for(&mut session, |s| s.folders.is_some());
        session
            .staged
            .extend(["good.txt", "retry.txt"].map(|file| (PathBuf::from(file), 0)));
        std::fs::remove_file(a.join("retry.txt")).unwrap();
        session.apply_staged_copies();
        wait_for(&mut session, |s| {
            s.copy_job.is_none() && s.folder_job.is_none()
        });
        assert!(b.join("good.txt").exists());
        assert_eq!(
            session.staged.keys().collect::<Vec<_>>(),
            [Path::new("retry.txt")]
        );
        assert!(session.copy_errors.contains_key(Path::new("retry.txt")));
        std::fs::write(a.join("retry.txt"), "retried").unwrap();
        session.apply_staged_copies();
        wait_for(&mut session, |s| {
            s.copy_job.is_none() && s.folder_job.is_none()
        });
        assert_eq!(
            std::fs::read_to_string(b.join("retry.txt")).unwrap(),
            "retried"
        );
        assert!(session.staged.is_empty());
        assert!(session.copy_errors.is_empty());
    }

    #[test]
    fn git_preview_and_file_history_open_independent_comparisons() {
        let tmp = temporary_directory();
        let git = |args: &[&str]| {
            let output = std::process::Command::new("git")
                .current_dir(tmp.path())
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
        };
        let commit = |subject| {
            git(&[
                "-c",
                "user.name=hdiff test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-qm",
                subject,
            ])
        };
        git(&["init", "-q"]);
        std::fs::write(tmp.path().join("before.txt"), "original content\n").unwrap();
        git(&["add", "before.txt"]);
        commit("create");
        git(&["mv", "before.txt", "after.txt"]);
        commit("rename");
        std::fs::write(tmp.path().join("after.txt"), "working content\n").unwrap();

        let ctx = egui::Context::default();
        install(&ctx);
        let mut app = Workbench::new(Args::default(), Arc::new(Mutex::new(false)), &ctx);
        app.sessions[0].open(ComparisonRequest::Repository(tmp.path().to_path_buf()));
        wait_for(&mut app.sessions[0], |s| s.repo.is_some());
        click(&ctx, &mut app, "after.txt");
        wait_for(&mut app.sessions[0], |s| s.preview.is_some());
        assert!(label_position(&frame(&ctx, &mut app, Vec::new()), "working content").is_some());
        click(&ctx, &mut app, "File history");
        wait_for(&mut app.sessions[0], |s| !s.history.is_empty());
        let labels = [0, 1].map(|i| {
            let commit = &app.sessions[0].history[i];
            format!("{}  {}\n{}", &commit.id[..8], commit.date, commit.subject)
        });
        click(&ctx, &mut app, &labels[0]);
        click(&ctx, &mut app, &labels[1]);
        wait_for(&mut app.sessions[0], |s| s.action.is_some());
        frame(&ctx, &mut app, Vec::new());
        let comparison = &app.sessions[app.active];
        assert_eq!(comparison.mode, Mode::Text);
        assert!(
            comparison.text[0]
                .as_ref()
                .unwrap()
                .name
                .starts_with("before.txt @")
        );
        assert!(
            comparison.text[1]
                .as_ref()
                .unwrap()
                .name
                .starts_with("after.txt @")
        );
        assert_eq!(app.sessions[0].git_pick, Some(0));
    }
}
