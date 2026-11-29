#[cfg(feature = "bridge")]
use std::sync::OnceLock;
use std::{io::Cursor, ops::Deref};

#[cfg(any(feature = "bridge", target_os = "linux"))]
use image::Rgba;
#[cfg(feature = "bridge")]
use image::Rgba32FImage;
use image::{DynamicImage, ImageDecoder, ImageFormat, RgbaImage, metadata::Orientation};

#[cfg(all(target_os = "macos", feature = "bridge"))]
use super::native;

pub(super) const MAX_DIMENSION: u32 = 16_384;
pub(super) const MAX_DECODED_BYTES: u64 = 160 * 1024 * 1024;

pub struct ImageAsset {
    preview: RgbaImage,
    #[cfg(feature = "bridge")]
    original: Option<Vec<u8>>,
    #[cfg(feature = "bridge")]
    linear: Option<Rgba32FImage>,
    #[cfg(all(target_os = "linux", feature = "bridge"))]
    decoded_color: Option<image::ColorType>,
    #[cfg(all(target_os = "linux", feature = "bridge"))]
    icc_profile: Option<Vec<u8>>,
    #[cfg(all(target_os = "linux", feature = "bridge"))]
    heif: Option<HeifMetadata>,
}

#[cfg(all(target_os = "linux", feature = "bridge"))]
struct HeifMetadata {
    primary: super::heif::Plane,
    icc: Option<bool>,
    hdr: bool,
    authored_sdr: bool,
}

impl ImageAsset {
    pub(crate) fn decode(
        bytes: &[u8],
        format: Option<ImageFormat>,
    ) -> Result<Option<Self>, String> {
        #[cfg(all(target_os = "macos", feature = "bridge"))]
        if let Some((preview, linear)) = native::decode(bytes) {
            return Ok(Some(Self {
                preview,
                original: Some(bytes.to_vec()),
                linear,
            }));
        }

        #[cfg(target_os = "linux")]
        if super::heif::recognizes(bytes) {
            let decoded = super::heif::decode(bytes)?;
            return Ok(Some(Self {
                preview: decoded.preview,
                #[cfg(feature = "bridge")]
                original: None,
                #[cfg(feature = "bridge")]
                linear: decoded.linear,
                #[cfg(feature = "bridge")]
                decoded_color: None,
                #[cfg(feature = "bridge")]
                icc_profile: None,
                #[cfg(feature = "bridge")]
                heif: Some(HeifMetadata {
                    primary: decoded.primary,
                    icc: decoded.icc,
                    hdr: decoded.hdr,
                    authored_sdr: decoded.authored_sdr,
                }),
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
        #[cfg(all(target_os = "linux", feature = "bridge"))]
        let icc_profile = decoder.icc_profile().ok().flatten().map(|profile| {
            if profile.len() <= 4 * 1024 * 1024 {
                profile
            } else {
                Vec::new()
            }
        });
        let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
        let mut decoded = DynamicImage::from_decoder(decoder).map_err(|error| error.to_string())?;
        decoded.apply_orientation(orientation);

        #[cfg(feature = "bridge")]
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
                #[cfg(target_os = "linux")]
                decoded_color: Some(decoded.color()),
                #[cfg(target_os = "linux")]
                icc_profile,
                #[cfg(target_os = "linux")]
                heif: None,
                preview: decoded.into_rgba8(),
                original: None,
                linear,
            }))
        }
        #[cfg(not(feature = "bridge"))]
        Ok(Some(Self::from(decoded.into_rgba8())))
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn original(&self) -> Option<&[u8]> {
        self.original.as_deref()
    }

    #[cfg(feature = "bridge")]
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

    #[cfg(feature = "bridge")]
    pub(crate) fn sampler(&self) -> ImageSampler<'_> {
        ImageSampler {
            image: self,
            #[cfg(target_os = "linux")]
            profile: self.icc_profile.as_ref().and_then(|profile| {
                let gray = matches!(
                    self.decoded_color,
                    Some(
                        image::ColorType::L8
                            | image::ColorType::La8
                            | image::ColorType::L16
                            | image::ColorType::La16
                    )
                );
                super::icc::IccTransform::new(profile, gray)
            }),
        }
    }

    #[cfg(all(target_os = "linux", feature = "bridge"))]
    fn encoded_pixel(&self, x: u32, y: u32) -> Option<[f32; 4]> {
        use image::ColorType::*;
        let kind = self.decoded_color?;
        if x >= self.width() || y >= self.height() {
            return None;
        }
        if matches!(kind, L8 | La8 | Rgb8 | Rgba8) {
            return Some(
                self.preview
                    .get_pixel(x, y)
                    .0
                    .map(|value| f32::from(value) / 255.0),
            );
        }
        let mut rgba = self.linear.as_ref()?.get_pixel(x, y).0;
        if !matches!(kind, Rgb32F | Rgba32F) {
            for value in &mut rgba[..3] {
                // Undo the comparison transfer to recover the source channels before ICC conversion.
                *value = linear_to_srgb(*value);
            }
        }
        Some(rgba)
    }

    #[cfg(all(target_os = "linux", feature = "bridge"))]
    pub(crate) fn decoded_pixel(&self, x: u32, y: u32) -> Option<serde_json::Value> {
        use image::ColorType::*;

        if let Some(HeifMetadata { primary, .. }) = &self.heif {
            if x >= self.width() || y >= self.height() {
                return None;
            }
            let raw = primary.pixel(x, y);
            let count = if primary.alpha { 4 } else { 3 };
            return Some(serde_json::json!({
                "channels": &["R", "G", "B", "A"][..count], "values": &raw[..count],
                "bits": primary.bits, "position": [x, y],
            }));
        }
        let kind = self.decoded_color?;
        let bits = kind.bits_per_pixel() / u16::from(kind.channel_count());
        let channels = match kind {
            L8 | L16 => &["L"][..],
            La8 | La16 => &["L", "A"][..],
            Rgb8 | Rgb16 | Rgb32F => &["R", "G", "B"][..],
            Rgba8 | Rgba16 | Rgba32F => &["R", "G", "B", "A"][..],
            _ => return None,
        };
        let encoded = self.encoded_pixel(x, y)?;
        let indices = match kind {
            L8 | L16 => &[0][..],
            La8 | La16 => &[0, 3][..],
            _ => &[0, 1, 2, 3][..channels.len()],
        };
        let values: Vec<_> = indices
            .iter()
            .map(|&index| {
                let value = f64::from(encoded[index]);
                match bits {
                    8 => (value * 255.0).round(),
                    16 => (value * 65535.0).round(),
                    _ => value,
                }
            })
            .collect();
        values.iter().all(|value| value.is_finite()).then(|| {
            serde_json::json!({
                "channels": channels, "values": values, "bits": bits, "position": [x, y]
            })
        })
    }

    #[cfg(feature = "bridge")]
    pub(crate) fn extended_range(&self) -> bool {
        #[cfg(target_os = "linux")]
        if self.heif.as_ref().is_some_and(|metadata| !metadata.hdr) {
            return false;
        }
        self.linear.as_ref().is_some_and(|image| {
            image.pixels().any(|pixel| {
                pixel[3] > 0.0
                    && pixel.0[..3]
                        .iter()
                        .any(|&channel| channel.is_finite() && channel > 1.0)
            })
        })
    }
}

#[cfg(feature = "bridge")]
pub(crate) struct ImageSampler<'a> {
    pub(super) image: &'a ImageAsset,
    #[cfg(target_os = "linux")]
    profile: Option<super::icc::IccTransform>,
}

#[cfg(feature = "bridge")]
impl ImageSampler<'_> {
    #[cfg(target_os = "linux")]
    pub(crate) fn has_raster_transform(&self) -> bool {
        self.profile.is_some()
    }

    #[cfg(target_os = "linux")]
    pub(super) fn has_authored_sdr(&self) -> bool {
        self.image
            .heif
            .as_ref()
            .is_some_and(|metadata| metadata.authored_sdr)
    }

    #[cfg(target_os = "linux")]
    pub(super) fn sdr_pixel(&self, x: u32, y: u32) -> [f32; 4] {
        let [r, g, b, a] = self
            .image
            .preview
            .get_pixel(x, y)
            .0
            .map(|code| f32::from(code) / 255.0);
        [srgb_to_linear(r), srgb_to_linear(g), srgb_to_linear(b), a]
    }

    pub(super) fn pixel(&self, x: u32, y: u32) -> Option<[f32; 4]> {
        #[cfg(target_os = "linux")]
        if let Some(profile) = &self.profile {
            let [r, g, b, alpha] = self.image.encoded_pixel(x, y)?;
            let [r, g, b] = profile.to_linear_srgb([r, g, b]);
            let sample = [r, g, b, alpha];
            if sample.iter().all(|channel| channel.is_finite()) {
                return Some(sample);
            }
        }
        self.image.comparison_pixel(x, y)
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn icc_applied(&self) -> Option<bool> {
        if let Some(metadata) = &self.image.heif {
            return metadata.icc;
        }
        self.image
            .icc_profile
            .as_ref()
            .map(|_| self.profile.is_some())
    }
}

#[cfg(feature = "bridge")]
fn srgb_to_linear(value: f32) -> f32 {
    if value <= 0.04045 {
        value / 12.92
    } else {
        ((value + 0.055) / 1.055).powf(2.4)
    }
}

#[cfg(any(feature = "bridge", target_os = "linux"))]
fn linear_to_srgb(value: f32) -> f32 {
    if value <= 0.003_130_8 {
        12.92 * value
    } else {
        1.055 * value.powf(1.0 / 2.4) - 0.055
    }
}

#[cfg(all(target_os = "macos", feature = "bridge"))]
pub(super) fn linear_to_preview(pixel: &Rgba<f32>) -> Rgba<u8> {
    preview_pixel(pixel.0, None)
}

#[cfg(any(feature = "bridge", target_os = "linux"))]
pub(super) fn preview_pixel(mut encoded: [f32; 4], exposure_scale: Option<f32>) -> Rgba<u8> {
    for value in &mut encoded[..3] {
        if let Some(scale) = exposure_scale {
            let linear = value.max(0.0) * scale;
            // Reinhard rolloff with a stable limit for extremely bright samples.
            *value = 1.0 - 1.0 / (1.0 + linear);
        }
        *value = linear_to_srgb(*value);
    }
    Rgba(encoded.map(|channel| (channel.clamp(0.0, 1.0) * 255.0).round() as u8))
}

impl From<RgbaImage> for ImageAsset {
    fn from(preview: RgbaImage) -> Self {
        Self {
            preview,
            #[cfg(feature = "bridge")]
            original: None,
            #[cfg(feature = "bridge")]
            linear: None,
            #[cfg(all(target_os = "linux", feature = "bridge"))]
            decoded_color: None,
            #[cfg(all(target_os = "linux", feature = "bridge"))]
            icc_profile: None,
            #[cfg(all(target_os = "linux", feature = "bridge"))]
            heif: None,
        }
    }
}

impl Deref for ImageAsset {
    type Target = RgbaImage;

    fn deref(&self) -> &Self::Target {
        &self.preview
    }
}

#[cfg(all(test, feature = "bridge"))]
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
        #[cfg(target_os = "linux")]
        {
            let a = a.decoded_pixel(0, 0).unwrap();
            let b = b.decoded_pixel(0, 0).unwrap();
            assert_eq!(a["bits"], 16);
            assert_eq!(a["channels"], serde_json::json!(["R", "G", "B", "A"]));
            assert_eq!(
                a["values"],
                serde_json::json!([32768.0, 18000.0, 48000.0, 65535.0])
            );
            assert_eq!(b["values"][0], 32769.0);
        }
        let mask = ImageCanvas::new([&a, &b], ImageAlignment::Center)
            .difference_precise([&a, &b], true, [255, 0, 0], None)
            .unwrap();
        assert_eq!((mask.changed, mask.compared), (2, 2));
    }

    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "requires the optional Linux Little CMS runtime"]
    fn embedded_icc_converts_inspector_swatch_and_preserves_decoded_values() {
        use image::{ExtendedColorType, ImageEncoder, codecs::png::PngEncoder};

        let profile = super::super::icc::serialize_linear_srgb().expect("Little CMS is required");
        let mut data = Vec::new();
        let mut encoder = PngEncoder::new(&mut data);
        encoder.set_icc_profile(profile).unwrap();
        encoder
            .write_image(
                &[128, 0, 0, 64, 0, 0, 0, 64],
                2,
                1,
                ExtendedColorType::Rgba8,
            )
            .unwrap();
        let asset = ImageAsset::decode(&data, Some(ImageFormat::Png))
            .unwrap()
            .unwrap();
        let canvas = ImageCanvas::new([&asset, &asset], ImageAlignment::Center);
        let sampler = asset.sampler();
        let sample = canvas.linear_pixel(&sampler, 0, 0, 0, None).unwrap();
        assert_eq!(sampler.icc_applied(), Some(true));
        assert!((sample[0] - 128.0 / 255.0).abs() < 0.001, "{sample:?}");
        assert_eq!(ImageCanvas::display_pixel(sample), [188, 0, 0, 64]);
        assert_eq!(
            asset.decoded_pixel(0, 0).unwrap()["values"],
            serde_json::json!([128.0, 0.0, 0.0, 64.0])
        );
        let untagged = ImageAsset::from(asset.preview.clone());
        let mask = canvas
            .difference_precise([&asset, &untagged], true, [255, 0, 255], None)
            .unwrap();
        assert_eq!((mask.changed, mask.compared), (1, 2));
        assert_eq!(
            canvas
                .render_sample(&sampler, None, None)
                .unwrap()
                .get_pixel(0, 0)
                .0,
            [188, 0, 0, 64]
        );
        let identity =
            crate::images::ImageWarp::new([1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]).unwrap();
        assert_eq!(
            canvas
                .linear_pixel(&sampler, 1, 0, 0, Some(identity))
                .unwrap(),
            sample
        );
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
