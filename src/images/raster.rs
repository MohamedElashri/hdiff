#[cfg(feature = "macos-bridge")]
use std::sync::OnceLock;
use std::{io::Cursor, ops::Deref};

#[cfg(all(target_os = "macos", feature = "macos-bridge"))]
use image::Rgba;
#[cfg(feature = "macos-bridge")]
use image::Rgba32FImage;
use image::{DynamicImage, ImageDecoder, ImageFormat, RgbaImage, metadata::Orientation};

#[cfg(all(target_os = "macos", feature = "macos-bridge"))]
use super::native;

const MAX_DIMENSION: u32 = 16_384;
const MAX_DECODED_BYTES: u64 = 160 * 1024 * 1024;

pub struct ImageAsset {
    preview: RgbaImage,
    #[cfg(feature = "macos-bridge")]
    original: Option<Vec<u8>>,
    #[cfg(feature = "macos-bridge")]
    linear: Option<Rgba32FImage>,
}

impl ImageAsset {
    pub(crate) fn decode(
        bytes: &[u8],
        format: Option<ImageFormat>,
    ) -> Result<Option<Self>, String> {
        #[cfg(all(target_os = "macos", feature = "macos-bridge"))]
        if let Some((preview, linear)) = native::decode(bytes) {
            return Ok(Some(Self {
                preview,
                original: Some(bytes.to_vec()),
                linear,
            }));
        }

        let Some(format) = format else {
            return Ok(None);
        };
        let mut reader = image::ImageReader::with_format(Cursor::new(bytes), format);
        let mut limits = image::Limits::default();
        limits.max_image_width = Some(MAX_DIMENSION);
        limits.max_image_height = Some(MAX_DIMENSION);
        limits.max_alloc = Some(MAX_DECODED_BYTES);
        reader.limits(limits);
        let mut decoder = reader.into_decoder().map_err(|error| error.to_string())?;
        let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
        let mut decoded = DynamicImage::from_decoder(decoder).map_err(|error| error.to_string())?;
        decoded.apply_orientation(orientation);

        #[cfg(feature = "macos-bridge")]
        {
            let linear = match decoded {
                DynamicImage::ImageRgb32F(_) | DynamicImage::ImageRgba32F(_) => {
                    Some(decoded.to_rgba32f())
                }
                _ if decoded.color().bits_per_pixel()
                    > u16::from(decoded.color().channel_count()) * 8 =>
                {
                    let mut linear = decoded.to_rgba32f();
                    for pixel in linear.pixels_mut() {
                        for value in &mut pixel.0[..3] {
                            *value = srgb_to_linear(*value);
                        }
                    }
                    Some(linear)
                }
                _ => None,
            };
            // The portable decoder already applied orientation to the preview.
            // ImageIO can provide the original when it recognizes the format.
            Ok(Some(Self {
                preview: decoded.into_rgba8(),
                original: None,
                linear,
            }))
        }
        #[cfg(not(feature = "macos-bridge"))]
        Ok(Some(Self::from(decoded.into_rgba8())))
    }

    #[cfg(feature = "macos-bridge")]
    pub(crate) fn original(&self) -> Option<&[u8]> {
        self.original.as_deref()
    }

    #[cfg(feature = "macos-bridge")]
    pub(crate) fn comparison_pixel(&self, x: u32, y: u32) -> Option<[f32; 4]> {
        if x >= self.width() || y >= self.height() {
            return None;
        }
        if let Some(linear) = &self.linear {
            return Some(linear.get_pixel(x, y).0);
        }
        static SRGB: OnceLock<[f32; 256]> = OnceLock::new();
        let linear =
            SRGB.get_or_init(|| std::array::from_fn(|index| srgb_to_linear(index as f32 / 255.0)));
        let [r, g, b, a] = self.preview.get_pixel(x, y).0;
        Some([
            linear[usize::from(r)],
            linear[usize::from(g)],
            linear[usize::from(b)],
            f32::from(a) / 255.0,
        ])
    }
}

#[cfg(feature = "macos-bridge")]
fn srgb_to_linear(value: f32) -> f32 {
    if value <= 0.04045 {
        value / 12.92
    } else {
        ((value + 0.055) / 1.055).powf(2.4)
    }
}

#[cfg(all(target_os = "macos", feature = "macos-bridge"))]
pub(super) fn linear_to_preview(pixel: &Rgba<f32>) -> Rgba<u8> {
    let mut encoded = pixel.0;
    for value in &mut encoded[..3] {
        *value = if *value <= 0.003_130_8 {
            12.92 * *value
        } else {
            1.055 * value.powf(1.0 / 2.4) - 0.055
        };
    }
    Rgba(encoded.map(|channel| (channel.clamp(0.0, 1.0) * 255.0).round() as u8))
}

impl From<RgbaImage> for ImageAsset {
    fn from(preview: RgbaImage) -> Self {
        Self {
            preview,
            #[cfg(feature = "macos-bridge")]
            original: None,
            #[cfg(feature = "macos-bridge")]
            linear: None,
        }
    }
}

impl Deref for ImageAsset {
    type Target = RgbaImage;

    fn deref(&self) -> &Self::Target {
        &self.preview
    }
}

#[cfg(all(test, feature = "macos-bridge"))]
mod tests {
    use super::*;
    use crate::images::{ImageAlignment, ImageCanvas};

    #[test]
    fn mask_distinguishes_adjacent_16_bit_samples_with_equal_previews() {
        let encode = |red| {
            let mut bytes = Cursor::new(Vec::new());
            DynamicImage::ImageRgba16(image::ImageBuffer::from_pixel(
                2,
                1,
                image::Rgba([red, 18_000, 48_000, u16::MAX]),
            ))
            .write_to(&mut bytes, ImageFormat::Png)
            .unwrap();
            bytes.into_inner()
        };
        let decode = |value| {
            ImageAsset::decode(&encode(value), Some(ImageFormat::Png))
                .unwrap()
                .unwrap()
        };
        let a = decode(32_768);
        let b = decode(32_769);
        assert_eq!(a.get_pixel(0, 0), b.get_pixel(0, 0));
        assert_ne!(a.comparison_pixel(0, 0), b.comparison_pixel(0, 0));
        let mask = ImageCanvas::new([&a, &b], ImageAlignment::Center)
            .difference_precise([&a, &b], true, [255, 0, 0], None)
            .unwrap();
        assert_eq!((mask.changed, mask.compared), (2, 2));
    }

    #[test]
    fn floating_point_tiff_keeps_brightness_above_sdr() {
        let mut bytes = Cursor::new(Vec::new());
        DynamicImage::ImageRgba32F(Rgba32FImage::from_pixel(
            1,
            1,
            image::Rgba([1.5, 0.25, 0.1, 1.0]),
        ))
        .write_to(&mut bytes, ImageFormat::Tiff)
        .unwrap();
        let asset = ImageAsset::decode(bytes.get_ref(), Some(ImageFormat::Tiff))
            .unwrap()
            .unwrap();
        let pixel = asset.comparison_pixel(0, 0).unwrap();
        assert!(pixel[0] > 1.0, "HDR highlight was clipped: {pixel:?}");
    }

    #[cfg(target_os = "macos")]
    #[test]
    #[ignore = "requires access to the macOS HEVC codec service"]
    fn native_decoding_keeps_heic_original_and_dimensions() {
        let source = include_bytes!("fixtures/solid.heic");
        assert!(image::guess_format(source).is_err());
        let image = ImageAsset::decode(source, None).unwrap().unwrap();
        assert_eq!((image.width(), image.height()), (64, 64));
        assert_eq!(image.original(), Some(source.as_slice()));
        let [r, g, b, a] = image.get_pixel(0, 0).0;
        assert!(
            r > b && b > g && a == 255,
            "unexpected HEIC pixel: {:?}",
            [r, g, b, a]
        );
    }
}
