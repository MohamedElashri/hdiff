use image::{Rgba, RgbaImage};

#[cfg(target_os = "linux")]
mod heif;
#[cfg(target_os = "linux")]
mod heif_gain;
#[cfg(all(target_os = "linux", feature = "bridge"))]
mod heif_iso_gain;
#[cfg(target_os = "linux")]
mod icc;
#[cfg(all(target_os = "macos", feature = "bridge"))]
mod native;
mod raster;
#[cfg(feature = "bridge")]
mod warp;
pub use raster::ImageAsset;
#[cfg(feature = "bridge")]
use raster::ImageSampler;
#[cfg(feature = "bridge")]
pub(crate) use warp::ImageWarp;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
#[cfg_attr(feature = "bridge", derive(serde::Serialize, serde::Deserialize))]
pub enum ImageAlignment {
    TopLeft,
    Top,
    TopRight,
    Left,
    #[default]
    Center,
    Right,
    BottomLeft,
    Bottom,
    BottomRight,
}

impl ImageAlignment {
    pub const ALL: [Self; 9] = [
        Self::TopLeft,
        Self::Top,
        Self::TopRight,
        Self::Left,
        Self::Center,
        Self::Right,
        Self::BottomLeft,
        Self::Bottom,
        Self::BottomRight,
    ];

    pub fn name(self) -> &'static str {
        match self {
            Self::TopLeft => "Top left",
            Self::Top => "Top",
            Self::TopRight => "Top right",
            Self::Left => "Left",
            Self::Center => "Center",
            Self::Right => "Right",
            Self::BottomLeft => "Bottom left",
            Self::Bottom => "Bottom",
            Self::BottomRight => "Bottom right",
        }
    }

    fn offset(self, margin: [u32; 2]) -> [u32; 2] {
        let (x, y) = match self {
            Self::TopLeft => (0, 0),
            Self::Top => (1, 0),
            Self::TopRight => (2, 0),
            Self::Left => (0, 1),
            Self::Center => (1, 1),
            Self::Right => (2, 1),
            Self::BottomLeft => (0, 2),
            Self::Bottom => (1, 2),
            Self::BottomRight => (2, 2),
        };
        [margin[0] * x / 2, margin[1] * y / 2]
    }
}

#[derive(Clone, Copy)]
pub struct ImageCanvas {
    pub size: [u32; 2],
    pub offsets: [[u32; 2]; 2],
}

impl ImageCanvas {
    pub fn new(images: [&RgbaImage; 2], alignment: ImageAlignment) -> Self {
        let size = [
            images[0].width().max(images[1].width()),
            images[0].height().max(images[1].height()),
        ];
        let offsets = images
            .map(|image| alignment.offset([size[0] - image.width(), size[1] - image.height()]));
        Self { size, offsets }
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn moved(self, images: [&RgbaImage; 2], shift: [i32; 2]) -> Self {
        let positions = [
            self.offsets[0].map(i64::from),
            std::array::from_fn(|axis| i64::from(self.offsets[1][axis]) + i64::from(shift[axis])),
        ];
        let extent = images.map(|image| [i64::from(image.width()), i64::from(image.height())]);
        let minimum: [i64; 2] =
            std::array::from_fn(|axis| positions[0][axis].min(positions[1][axis]));
        Self {
            size: std::array::from_fn(|axis| {
                let last = (positions[0][axis] + extent[0][axis])
                    .max(positions[1][axis] + extent[1][axis]);
                (last - minimum[axis]) as u32
            }),
            offsets: positions.map(|position| {
                std::array::from_fn(|axis| (position[axis] - minimum[axis]) as u32)
            }),
        }
    }

    pub fn pixel(self, image: &RgbaImage, side: usize, x: u32, y: u32) -> Option<[u8; 4]> {
        let [ox, oy] = self.offsets[side];
        at_pixel(image, x.checked_sub(ox)?, y.checked_sub(oy)?)
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn linear_pixel(
        self,
        image: &ImageSampler<'_>,
        side: usize,
        x: u32,
        y: u32,
        warp: Option<ImageWarp>,
    ) -> Option<[f32; 4]> {
        if let Some(warp) = warp.filter(|_| side == 1) {
            return warp.sample(image, x, y);
        }
        let [ox, oy] = self.offsets[side];
        image.pixel(x.checked_sub(ox)?, y.checked_sub(oy)?)
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn render_preview(
        self,
        image: &ImageAsset,
        warp: Option<ImageWarp>,
        exposure: Option<f32>,
    ) -> Result<RgbaImage, String> {
        self.render_sample(&image.sampler(), warp, exposure)
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn render_sample(
        self,
        image: &ImageSampler<'_>,
        warp: Option<ImageWarp>,
        exposure: Option<f32>,
    ) -> Result<RgbaImage, String> {
        let [width, height] = if warp.is_some() {
            self.size
        } else {
            [image.image.width(), image.image.height()]
        };
        if u64::from(width) * u64::from(height) * 4 > 160 * 1024 * 1024 {
            return Err("This image is too large to render a registered preview.".into());
        }
        let scale = exposure.map(|stops| stops.exp2());
        Ok(RgbaImage::from_fn(width, height, |x, y| {
            Self::display_sample(image, x, y, warp, scale).unwrap_or(Rgba([0; 4]))
        }))
    }

    #[cfg(feature = "bridge")]
    fn display_sample(
        image: &ImageSampler<'_>,
        x: u32,
        y: u32,
        warp: Option<ImageWarp>,
        scale: Option<f32>,
    ) -> Option<Rgba<u8>> {
        #[cfg(target_os = "linux")]
        if scale.is_none() && image.has_authored_sdr() {
            return if let Some(warp) = warp {
                warp.sample_with((image.image.width(), image.image.height()), x, y, |x, y| {
                    Some(image.sdr_pixel(x, y))
                })
                .map(|sample| raster::preview_pixel(sample, None))
            } else {
                image.image.get_pixel_checked(x, y).copied()
            };
        }
        let sample = if let Some(warp) = warp {
            warp.sample(image, x, y)
        } else {
            image.pixel(x, y)
        };
        sample.map(|sample| raster::preview_pixel(sample, scale))
    }

    #[cfg(all(target_os = "linux", feature = "bridge"))]
    pub(crate) fn inspect_preview(
        self,
        image: &ImageSampler<'_>,
        side: usize,
        [x, y]: [u32; 2],
        warp: Option<ImageWarp>,
        exposure: Option<f32>,
    ) -> Option<[u8; 4]> {
        let warp = warp.filter(|_| side == 1);
        let [x, y] = if warp.is_some() {
            [x, y]
        } else {
            let [ox, oy] = self.offsets[side];
            [x.checked_sub(ox)?, y.checked_sub(oy)?]
        };
        if warp.is_none() && exposure.is_none() && !image.has_raster_transform() {
            return at_pixel(image.image, x, y);
        }
        Self::display_sample(image, x, y, warp, exposure.map(f32::exp2)).map(|p| p.0)
    }

    #[cfg(all(feature = "bridge", any(not(target_os = "linux"), test)))]
    pub(crate) fn display_pixel(sample: [f32; 4]) -> [u8; 4] {
        raster::preview_pixel(sample, None).0
    }

    pub fn difference(self, images: [&RgbaImage; 2], absolute: bool) -> Result<ImageMask, String> {
        self.difference_colored(images, absolute, [230, 67, 142])
    }

    pub fn difference_colored(
        self,
        images: [&RgbaImage; 2],
        absolute: bool,
        color: [u8; 3],
    ) -> Result<ImageMask, String> {
        self.difference_mask(absolute, color, |x, y| {
            let a = self.pixel(images[0], 0, x, y);
            let b = self.pixel(images[1], 1, x, y);
            match (a, b) {
                (Some(a), Some(b)) => Some(
                    f32::from(
                        a.into_iter()
                            .zip(b)
                            .map(|(a, b)| a.abs_diff(b))
                            .max()
                            .unwrap_or(0),
                    ) / 255.0,
                ),
                (None, None) => None,
                _ => Some(1.0),
            }
        })
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn difference_precise(
        self,
        images: [&ImageAsset; 2],
        absolute: bool,
        color: [u8; 3],
        warp: Option<ImageWarp>,
    ) -> Result<ImageMask, String> {
        let samples = images.map(ImageAsset::sampler);
        #[cfg(target_os = "linux")]
        let tolerance = if samples
            .iter()
            .any(|image| image.icc_applied() == Some(true))
        {
            0.0000005
        } else {
            0.0
        };
        #[cfg(not(target_os = "linux"))]
        let tolerance = 0.0;
        self.difference_mask(absolute, color, |x, y| {
            let [a, b] = [0, 1].map(|side| self.linear_pixel(&samples[side], side, x, y, warp));
            match (a, b) {
                (Some(a), Some(b)) => {
                    let delta = a
                        .into_iter()
                        .zip(b)
                        .map(|(a, b)| (a - b).abs())
                        .fold(0.0, f32::max);
                    Some(if delta <= tolerance { 0.0 } else { delta })
                }
                (None, None) => None,
                _ => Some(1.0),
            }
        })
    }

    fn difference_mask(
        self,
        absolute: bool,
        [red, green, blue]: [u8; 3],
        mut difference: impl FnMut(u32, u32) -> Option<f32>,
    ) -> Result<ImageMask, String> {
        let [w, h] = self.size;
        let bytes = u64::from(w) * u64::from(h) * 4;
        if bytes > 160 * 1024 * 1024 {
            return Err("The two images span too many pixels for a difference overlay.".into());
        }
        let mut pixels = RgbaImage::new(w, h);
        let mut changed = 0;
        let mut compared = 0;
        for (x, y, pixel) in pixels.enumerate_pixels_mut() {
            let Some(delta) = difference(x, y) else {
                continue;
            };
            compared += 1;
            if delta > 0.0 {
                changed += 1;
                let opacity = if absolute {
                    255
                } else {
                    (delta.min(1.0) * 255.0).round().max(1.0) as u8
                };
                *pixel = Rgba([red, green, blue, opacity]);
            }
        }
        Ok(ImageMask {
            pixels,
            changed,
            compared,
        })
    }
}

pub struct ImageMask {
    pub pixels: RgbaImage,
    pub changed: u64,
    pub compared: u64,
}

fn at_pixel(img: &RgbaImage, x: u32, y: u32) -> Option<[u8; 4]> {
    (x < img.width() && y < img.height()).then(|| img.get_pixel(x, y).0)
}
