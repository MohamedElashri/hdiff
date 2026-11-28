use image::{Rgba, RgbaImage};

#[cfg(all(target_os = "macos", feature = "macos-bridge"))]
mod native;
mod raster;
#[cfg(feature = "macos-bridge")]
mod warp;
pub use raster::ImageAsset;
#[cfg(feature = "macos-bridge")]
pub(crate) use warp::ImageWarp;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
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

    #[cfg(feature = "macos-bridge")]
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

    #[cfg(feature = "macos-bridge")]
    pub(crate) fn difference_precise(
        self,
        images: [&ImageAsset; 2],
        absolute: bool,
        color: [u8; 3],
        warp: Option<ImageWarp>,
    ) -> Result<ImageMask, String> {
        self.difference_mask(absolute, color, |x, y| {
            let [a, b] = [0, 1].map(|side| {
                if let Some(warp) = warp.filter(|_| side == 1) {
                    return warp.sample(images[side], x, y);
                }
                let [ox, oy] = self.offsets[side];
                images[side].comparison_pixel(x.checked_sub(ox)?, y.checked_sub(oy)?)
            });
            match (a, b) {
                (Some(a), Some(b)) => Some(
                    a.into_iter()
                        .zip(b)
                        .map(|(a, b)| (a - b).abs())
                        .fold(0.0, f32::max),
                ),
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
