use std::{
    ffi::{CStr, c_char, c_int, c_void},
    ptr::{NonNull, null, null_mut},
    slice,
    sync::OnceLock,
};

use image::RgbaImage;
#[cfg(feature = "bridge")]
use image::{Rgba, Rgba32FImage};
use libloading::Library;

use super::heif_gain::ColorProfile;
use super::raster::{MAX_DECODED_BYTES, MAX_DIMENSION};

const RGB: c_int = 1;
const INTERLEAVED_RGBA: c_int = 11;
const INTERLEAVED_RGBA16_LE: c_int = 15;
const INTERLEAVED: c_int = 10;

pub(super) fn recognizes(bytes: &[u8]) -> bool {
    if bytes.get(4..8) != Some(b"ftyp") {
        return false;
    }
    let box_size = u32::from_be_bytes(bytes[..4].try_into().unwrap()) as usize;
    let Some(major_brand) = bytes.get(8..12) else {
        return false;
    };
    let compatible = bytes.get(16..box_size).unwrap_or_default().chunks_exact(4);
    let brands = std::iter::once(major_brand).chain(compatible);
    brands.into_iter().any(|brand| {
        matches!(
            brand,
            b"heic"
                | b"heix"
                | b"hevc"
                | b"hevx"
                | b"heim"
                | b"heis"
                | b"hevm"
                | b"hevs"
                | b"mif1"
                | b"msf1"
                | b"avif"
                | b"avis"
        )
    })
}

#[repr(C)]
pub(super) struct HeifError {
    code: c_int,
    subcode: c_int,
    message: *const c_char,
}

impl HeifError {
    pub(super) fn check(self) -> Result<(), String> {
        if self.code == 0 {
            return Ok(());
        }
        let detail = if self.message.is_null() {
            format!("error {}.{}", self.code, self.subcode)
        } else {
            // libheif supplies a terminated message valid while its context is alive.
            unsafe { CStr::from_ptr(self.message) }
                .to_string_lossy()
                .into_owned()
        };
        Err(format!("HEIF decoder: {detail}"))
    }
}

// libheif's objects are opaque. Keep their owning library loaded for the process.
pub(super) type Object = *mut c_void;
pub(super) type Release = unsafe extern "C" fn(Object);

pub(super) struct Owned(NonNull<c_void>, Release);

impl Owned {
    pub(super) fn new(pointer: Object, release: Release) -> Result<Self, String> {
        NonNull::new(pointer)
            .map(|pointer| Self(pointer, release))
            .ok_or_else(|| "The HEIF decoder returned no image object.".into())
    }

    pub(super) fn ptr(&self) -> Object {
        self.0.as_ptr()
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { (self.1)(self.ptr()) }
    }
}

pub(super) struct Plane {
    pub(super) size: (u32, u32),
    pub(super) bits: u8,
    pub(super) alpha: bool,
    bytes: Vec<u8>,
}

impl Plane {
    pub(super) fn pixel(&self, x: u32, y: u32) -> [u16; 4] {
        let index = (y as usize * self.size.0 as usize + x as usize) * 4;
        if self.bits <= 8 {
            std::array::from_fn(|channel| u16::from(self.bytes[index + channel]))
        } else {
            std::array::from_fn(|channel| {
                let start = (index + channel) * 2;
                u16::from_le_bytes([self.bytes[start], self.bytes[start + 1]])
            })
        }
    }

    pub(super) fn normalized(&self, x: u32, y: u32) -> [f32; 4] {
        let values = self.pixel(x, y);
        let maximum = f32::from(((1u32 << self.bits) - 1) as u16);
        let mut normalized = values.map(|value| f32::from(value) / maximum);
        if !self.alpha {
            normalized[3] = 1.0;
        }
        normalized
    }
}

pub(super) struct Decoded {
    pub(super) preview: RgbaImage,
    #[cfg(feature = "bridge")]
    pub(super) primary: Plane,
    #[cfg(feature = "bridge")]
    pub(super) linear: Option<Rgba32FImage>,
    #[cfg(feature = "bridge")]
    pub(super) icc: Option<bool>,
    #[cfg(feature = "bridge")]
    pub(super) hdr: bool,
    #[cfg(feature = "bridge")]
    pub(super) authored_sdr: bool,
}

pub(super) fn decode(bytes: &[u8]) -> Result<Decoded, String> {
    static LIBRARY: OnceLock<Result<Library, String>> = OnceLock::new();
    let library = LIBRARY
        .get_or_init(|| unsafe {
            let library = Library::new("libheif.so.1").map_err(|_| {
                "HEIF images require libheif and a decoder for the image codec.".to_owned()
            })?;
            let init = library
                .get::<unsafe extern "C" fn(Object) -> HeifError>(b"heif_init")
                .map_err(|err| err.to_string())?;
            init(null_mut()).check()?;
            Ok(library)
        })
        .as_ref()
        .map_err(Clone::clone)?;

    // These signatures use the public libheif 1.x C ABI. The input buffer outlives
    // the context and its handles. The decoded plane remains owned by the image.
    unsafe {
        let symbol_error = |err: libloading::Error| format!("HEIF decoder: {err}");
        let alloc = library
            .get::<unsafe extern "C" fn() -> Object>(b"heif_context_alloc")
            .map_err(symbol_error)?;
        let free = *library
            .get::<Release>(b"heif_context_free")
            .map_err(symbol_error)?;
        let read = library
            .get::<unsafe extern "C" fn(Object, *const u8, usize, *const c_void) -> HeifError>(
                b"heif_context_read_from_memory_without_copy",
            )
            .map_err(symbol_error)?;
        let primary = library
            .get::<unsafe extern "C" fn(Object, *mut Object) -> HeifError>(
                b"heif_context_get_primary_image_handle",
            )
            .map_err(symbol_error)?;
        let release_handle = *library
            .get::<Release>(b"heif_image_handle_release")
            .map_err(symbol_error)?;
        let context = Owned::new(alloc(), free)?;
        read(context.ptr(), bytes.as_ptr(), bytes.len(), null()).check()?;
        let mut handle = null_mut();
        primary(context.ptr(), &mut handle).check()?;
        let handle = Owned::new(handle, release_handle)?;
        let primary = decode_primary_plane(library, &handle)?;
        let (profile, _icc) = ColorProfile::load(library, &handle);
        let (width, height) = primary.size;
        #[cfg(feature = "bridge")]
        let alternate = profile.as_ref().and_then(|profile| {
            super::heif_iso_gain::decode(library, &context, bytes, &primary, profile)
        });
        #[cfg(feature = "bridge")]
        let apple = if alternate.is_none() {
            profile
                .as_ref()
                .filter(|profile| !profile.is_hdr())
                .and_then(|profile| super::heif_gain::decode(library, &handle, &primary, profile))
        } else {
            None
        };
        let profile = profile.unwrap_or(ColorProfile::SRGB);
        #[cfg(feature = "bridge")]
        let authored_sdr = alternate.is_some() || apple.is_some();
        #[cfg(feature = "bridge")]
        let extended = authored_sdr || profile.is_hdr();
        let primary_pixel = |x, y| {
            let [r, g, b, a] = primary.normalized(x, y);
            let [r, g, b] = profile.linearize([r, g, b]);
            [r, g, b, a]
        };
        let preview = RgbaImage::from_fn(width, height, |x, y| {
            #[cfg(feature = "bridge")]
            if let Some(sdr) = alternate.as_ref().filter(|alternate| !alternate.hdr) {
                return super::raster::preview_pixel(sdr.pixel(&primary, &profile, x, y), None);
            }
            let tone_map = !cfg!(feature = "bridge") && profile.is_hdr();
            super::raster::preview_pixel(primary_pixel(x, y), tone_map.then_some(1.0))
        });
        #[cfg(feature = "bridge")]
        let linear = if let Some(hdr) = alternate.as_ref().filter(|alternate| alternate.hdr) {
            Some(Rgba32FImage::from_fn(width, height, |x, y| {
                Rgba(hdr.pixel(&primary, &profile, x, y))
            }))
        } else {
            apple.or_else(|| {
                (primary.bits > 8 || !profile.is_srgb() || alternate.is_some())
                    .then(|| Rgba32FImage::from_fn(width, height, |x, y| Rgba(primary_pixel(x, y))))
            })
        };
        Ok(Decoded {
            preview,
            #[cfg(feature = "bridge")]
            primary,
            #[cfg(feature = "bridge")]
            linear,
            #[cfg(feature = "bridge")]
            icc: _icc,
            #[cfg(feature = "bridge")]
            hdr: extended,
            #[cfg(feature = "bridge")]
            authored_sdr,
        })
    }
}

pub(super) unsafe fn decode_primary_plane(
    library: &Library,
    handle: &Owned,
) -> Result<Plane, String> {
    unsafe {
        let depth = library
            .get::<unsafe extern "C" fn(Object) -> c_int>(
                b"heif_image_handle_get_luma_bits_per_pixel",
            )
            .map_err(|err| format!("HEIF decoder: {err}"))?;
        let alpha = library
            .get::<unsafe extern "C" fn(Object) -> c_int>(b"heif_image_handle_has_alpha_channel")
            .map_err(|err| format!("HEIF decoder: {err}"))?;
        decode_plane(
            library,
            handle,
            depth(handle.ptr()) > 8,
            alpha(handle.ptr()) != 0,
        )
    }
}

#[cfg(feature = "bridge")]
pub(super) unsafe fn decode_rgba(library: &Library, handle: &Owned) -> Result<RgbaImage, String> {
    let plane = unsafe { decode_plane(library, handle, false, false) }?;
    RgbaImage::from_raw(plane.size.0, plane.size.1, plane.bytes)
        .ok_or_else(|| "Invalid HEIF image dimensions.".into())
}

unsafe fn decode_plane(
    library: &Library,
    handle: &Owned,
    wide: bool,
    alpha: bool,
) -> Result<Plane, String> {
    unsafe {
        let symbol_error = |err: libloading::Error| format!("HEIF decoder: {err}");
        let handle_width = library
            .get::<unsafe extern "C" fn(Object) -> c_int>(b"heif_image_handle_get_width")
            .map_err(symbol_error)?;
        let handle_height = library
            .get::<unsafe extern "C" fn(Object) -> c_int>(b"heif_image_handle_get_height")
            .map_err(symbol_error)?;
        let decode = library.get::<unsafe extern "C" fn(Object, *mut Object, c_int, c_int, *const c_void) -> HeifError>(
            b"heif_decode_image",
        ).map_err(symbol_error)?;
        let release_image = *library
            .get::<Release>(b"heif_image_release")
            .map_err(symbol_error)?;
        let width = library
            .get::<unsafe extern "C" fn(Object, c_int) -> c_int>(b"heif_image_get_width")
            .map_err(symbol_error)?;
        let height = library
            .get::<unsafe extern "C" fn(Object, c_int) -> c_int>(b"heif_image_get_height")
            .map_err(symbol_error)?;
        let plane = library
            .get::<unsafe extern "C" fn(Object, c_int, *mut c_int) -> *const u8>(
                b"heif_image_get_plane_readonly",
            )
            .map_err(symbol_error)?;

        let bytes_per_pixel = if wide { 8 } else { 4 };
        dimensions(
            handle_width(handle.ptr()),
            handle_height(handle.ptr()),
            bytes_per_pixel,
        )?;
        let depth = library
            .get::<unsafe extern "C" fn(Object, c_int) -> c_int>(
                b"heif_image_get_bits_per_pixel_range",
            )
            .map_err(symbol_error)?;

        let mut image = null_mut();
        let chroma = if wide {
            INTERLEAVED_RGBA16_LE
        } else {
            INTERLEAVED_RGBA
        };
        decode(handle.ptr(), &mut image, RGB, chroma, null()).check()?;
        let image = Owned::new(image, release_image)?;
        let (width, height) = dimensions(
            width(image.ptr(), INTERLEAVED),
            height(image.ptr(), INTERLEAVED),
            bytes_per_pixel,
        )?;
        let bits = depth(image.ptr(), INTERLEAVED);
        if (wide && !(9..=16).contains(&bits)) || (!wide && bits != 8) {
            return Err("Invalid HEIF sample depth.".into());
        }
        let row_bytes = width as usize * bytes_per_pixel as usize;
        let mut stride = 0;
        let pixels = plane(image.ptr(), INTERLEAVED, &mut stride);
        let stride = usize::try_from(stride).unwrap_or_default();
        let last_row = stride.checked_mul(height as usize - 1);
        if pixels.is_null()
            || stride < row_bytes
            || last_row
                .and_then(|offset| offset.checked_add(row_bytes))
                .is_none_or(|len| len > isize::MAX as usize)
        {
            return Err("Invalid HEIF image plane.".into());
        }
        let mut rgba = Vec::with_capacity(row_bytes * height as usize);
        for y in 0..height as usize {
            rgba.extend_from_slice(slice::from_raw_parts(pixels.add(y * stride), row_bytes));
        }
        Ok(Plane {
            size: (width, height),
            bits: bits as u8,
            alpha,
            bytes: rgba,
        })
    }
}

fn dimensions(width: c_int, height: c_int, bytes_per_pixel: u64) -> Result<(u32, u32), String> {
    if width <= 0
        || height <= 0
        || width as u32 > MAX_DIMENSION
        || height as u32 > MAX_DIMENSION
        || width as u64 * height as u64 * bytes_per_pixel > MAX_DECODED_BYTES
    {
        return Err("HEIF image exceeds the allowed decoded dimensions.".into());
    }
    Ok((width as u32, height as u32))
}

#[cfg(all(test, feature = "bridge"))]
mod tests {
    use super::*;

    #[test]
    #[ignore = "requires the optional Linux libheif runtime and AV1 decoder"]
    fn bt2100_decodes_pq_and_hlg_in_reference_white_units() {
        for (bytes, white_code, brightest) in [
            (
                &include_bytes!("fixtures/bt2100-pq.avif")[..],
                594,
                10_000.0 / 203.0,
            ),
            (
                &include_bytes!("fixtures/bt2100-hlg.avif")[..],
                767,
                1000.0 / 203.0,
            ),
        ] {
            let image = decode(bytes).unwrap();
            assert!(image.hdr);
            assert_eq!(image.primary.bits, 10);
            assert_eq!(image.primary.pixel(10, 4)[0], white_code);
            let linear = image.linear.unwrap();
            let near_white = linear.get_pixel(10, 4)[0];
            assert!((near_white - 1.0).abs() < 0.02, "{near_white}");
            assert!((linear.get_pixel(27, 4)[0] - brightest).abs() < 0.02);
            assert_eq!(linear.get_pixel(0, 4).0, [0.0, 0.0, 0.0, 1.0]);
        }
    }

    #[test]
    #[ignore = "requires the optional Linux libheif runtime and AV1 decoder"]
    fn iso_gain_map_uses_full_hdr_and_keeps_sdr_alternate() {
        let sdr_base = decode(include_bytes!("fixtures/iso-gain-map.avif")).unwrap();
        let hdr_base = decode(include_bytes!("fixtures/iso-hdr-base.avif")).unwrap();
        assert!(sdr_base.hdr, "gain map must expand the SDR primary");
        assert!(hdr_base.hdr);
        assert_eq!(sdr_base.primary.pixel(27, 4)[0], 832);
        let hdr_from_map = sdr_base.linear.unwrap();
        let hdr_from_base = hdr_base.linear.unwrap();
        for x in [2, 10, 18, 27] {
            assert!(
                (hdr_from_map.get_pixel(x, 4)[0] - hdr_from_base.get_pixel(x, 4)[0]).abs() < 0.10,
                "patch {x}: {:?} vs {:?}",
                hdr_from_map.get_pixel(x, 4),
                hdr_from_base.get_pixel(x, 4)
            );
            assert!(
                (i16::from(sdr_base.preview.get_pixel(x, 4)[0])
                    - i16::from(hdr_base.preview.get_pixel(x, 4)[0]))
                .abs()
                    <= 2,
                "patch {x}: {:?} vs {:?}",
                sdr_base.preview.get_pixel(x, 4),
                hdr_base.preview.get_pixel(x, 4)
            );
        }
    }
    #[test]
    #[ignore = "requires the optional Linux libheif runtime and HEVC decoder"]
    fn iso_heic_reads_gain_map_metadata_from_idat() {
        let image = decode(include_bytes!("fixtures/iso-hdr-base.heic")).unwrap();
        assert!(image.hdr && image.authored_sdr);
        let primary = image.primary.pixel(27, 4)[0];
        assert!((i32::from(primary) - 737).abs() < 4, "{primary}");
        let preview = image.preview.get_pixel(27, 4)[0];
        assert!((i32::from(preview) - 207).abs() < 5, "{preview}");
        assert!(image.linear.unwrap().get_pixel(27, 4)[0] > 3.0);
    }

    #[test]
    #[ignore = "requires the optional Linux libheif runtime and AV1 decoder"]
    fn unknown_gain_map_version_leaves_the_primary_available() {
        let mut bytes = include_bytes!("fixtures/iso-gain-map.avif").to_vec();
        let start = bytes.windows(4).position(|data| data == b"mdat").unwrap() + 4;
        bytes[start] = 1;
        let image = decode(&bytes).unwrap();
        assert!(!image.hdr && !image.authored_sdr);
        assert_eq!(image.primary.pixel(27, 4)[0], 832);
        assert_eq!(image.preview.get_pixel(27, 4)[0], 207);
    }
    #[test]
    #[ignore = "requires the optional Linux libheif, AV1 decoder, and Little CMS"]
    fn iso_gain_map_applies_in_the_alternate_icc_color_space() {
        let image = decode(include_bytes!("fixtures/iso-display-p3-icc.avif")).unwrap();
        assert!(image.hdr && image.authored_sdr);
        let linear = image.linear.unwrap();
        let hdr_profile = ColorProfile::Nclx(
            super::super::heif_gain::Primaries::P3,
            super::super::heif_gain::Transfer::Pq,
        );
        for (x, rgb) in [
            (2, [574, 485, 528]),
            (10, [737, 619, 544]),
            (18, [644, 739, 646]),
            (27, [730, 672, 559]),
        ] {
            let expected = hdr_profile.linearize(rgb.map(|value| value as f32 / 1023.0));
            let actual = linear.get_pixel(x, 4);
            for (a, b) in actual.0.into_iter().zip(expected) {
                assert!(
                    (a - b).abs() < 0.08,
                    "patch {x}: {actual:?} vs {expected:?}"
                );
            }
        }
    }
}
