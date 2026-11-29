use std::{ffi::c_int, ptr::null_mut};

#[cfg(feature = "bridge")]
use std::{
    ffi::{CStr, c_char},
    ptr::null,
};

#[cfg(any(feature = "bridge", test))]
use image::{Rgba, Rgba32FImage, RgbaImage};
use libloading::Library;

use super::heif::{HeifError, Object, Owned};
#[cfg(feature = "bridge")]
use super::heif::{Plane, Release, decode_rgba};
use super::icc::IccTransform;

#[cfg(feature = "bridge")]
const APPLE_GAIN_MAP: &[u8] = b"urn:com:apple:photo:2020:aux:hdrgainmap";
const MAX_METADATA: usize = 2 * 1024 * 1024;

#[cfg(feature = "bridge")]
pub(super) fn decode(
    library: &Library,
    base: &Owned,
    primary: &Plane,
    profile: &ColorProfile,
) -> Option<Rgba32FImage> {
    if u64::from(primary.size.0) * u64::from(primary.size.1) * 16 > 256 * 1024 * 1024 {
        return None;
    }
    // Read only the Apple auxiliary type. Other auxiliary images (depth, masks,
    // alpha, and ISO derived images) do not use Apple's headroom formula.
    unsafe {
        let list = library
            .get::<unsafe extern "C" fn(Object, c_int, *mut u32, c_int) -> c_int>(
                b"heif_image_handle_get_list_of_auxiliary_image_IDs",
            )
            .ok()?;
        let get = library
            .get::<unsafe extern "C" fn(Object, u32, *mut Object) -> HeifError>(
                b"heif_image_handle_get_auxiliary_image_handle",
            )
            .ok()?;
        let get_type = library
            .get::<unsafe extern "C" fn(Object, *mut *const c_char) -> HeifError>(
                b"heif_image_handle_get_auxiliary_type",
            )
            .ok()?;
        let release_type = library
            .get::<unsafe extern "C" fn(Object, *mut *const c_char)>(
                b"heif_image_handle_release_auxiliary_type",
            )
            .or_else(|_| library.get(b"heif_image_handle_free_auxiliary_types"))
            .ok()?;
        let release = *library.get::<Release>(b"heif_image_handle_release").ok()?;
        let mut ids = [0u32; 32];
        let count = list(base.ptr(), 6, ids.as_mut_ptr(), ids.len() as c_int);
        let mut map = None;
        for &id in ids.get(..usize::try_from(count).ok()?)? {
            let mut aux = null_mut();
            if get(base.ptr(), id, &mut aux).check().is_err() {
                continue;
            }
            let Ok(aux) = Owned::new(aux, release) else {
                continue;
            };
            let mut kind = null();
            if get_type(aux.ptr(), &mut kind).check().is_err() || kind.is_null() {
                continue;
            }
            let is_gain_map = CStr::from_ptr(kind).to_bytes() == APPLE_GAIN_MAP;
            release_type(aux.ptr(), &mut kind);
            if is_gain_map {
                map = Some(aux);
                break;
            }
        }
        let map = map?;
        let headroom = metadata(library, &map, c"mime")
            .and_then(|bytes| xmp_headroom(&bytes))
            .or_else(|| {
                metadata(library, base, c"Exif").and_then(|bytes| apple_headroom(&bytes))
            })?;
        if headroom <= 1.0 {
            return None;
        }
        let gain = decode_rgba(library, &map).ok()?;
        Some(apply(
            primary.size,
            |x, y| primary.normalized(x, y),
            &gain,
            headroom,
            profile,
        ))
    }
}

#[cfg(feature = "bridge")]
unsafe fn metadata(library: &Library, handle: &Owned, kind: &CStr) -> Option<Vec<u8>> {
    unsafe {
        let list = library
            .get::<unsafe extern "C" fn(Object, *const c_char, *mut u32, c_int) -> c_int>(
                b"heif_image_handle_get_list_of_metadata_block_IDs",
            )
            .ok()?;
        let size = library
            .get::<unsafe extern "C" fn(Object, u32) -> usize>(
                b"heif_image_handle_get_metadata_size",
            )
            .ok()?;
        let get = library
            .get::<unsafe extern "C" fn(Object, u32, *mut u8) -> HeifError>(
                b"heif_image_handle_get_metadata",
            )
            .ok()?;
        let mut id = 0;
        if list(handle.ptr(), kind.as_ptr(), &mut id, 1) != 1 {
            return None;
        }
        let length = size(handle.ptr(), id);
        if !(12..=MAX_METADATA).contains(&length) {
            return None;
        }
        let mut data = vec![0; length];
        get(handle.ptr(), id, data.as_mut_ptr()).check().ok()?;
        Some(data)
    }
}

#[cfg(any(feature = "bridge", test))]
fn xmp_headroom(bytes: &[u8]) -> Option<f32> {
    let text = std::str::from_utf8(bytes).ok()?;
    if !text.contains("http://ns.apple.com/HDRGainMap/1.0/") {
        return None;
    }
    let field = |key: &str| {
        let element = format!("<HDRGainMap:{key}>");
        let attribute = format!("HDRGainMap:{key}=\"");
        text.split_once(&element)
            .and_then(|(_, value)| value.split_once('<'))
            .or_else(|| {
                text.split_once(&attribute)
                    .and_then(|(_, value)| value.split_once('"'))
            })
            .map(|(value, _)| value.trim())
    };
    field("HDRGainMapVersion")?
        .parse::<u32>()
        .ok()
        .filter(|v| *v != 0)?;
    field("HDRGainMapHeadroom")?
        .parse::<f32>()
        .ok()
        .filter(|value| (1.0..=256.0).contains(value))
}

#[cfg(any(feature = "bridge", test))]
struct Directory<'a> {
    data: &'a [u8],
    little_endian: bool,
}

#[cfg(any(feature = "bridge", test))]
impl<'a> Directory<'a> {
    fn new(data: &'a [u8], byte_order: usize) -> Option<Self> {
        let little_endian = match data.get(byte_order..byte_order + 2)? {
            b"II" => true,
            b"MM" => false,
            _ => return None,
        };
        Some(Self {
            data,
            little_endian,
        })
    }

    fn short(&self, bytes: &[u8]) -> Option<u16> {
        let bytes = bytes.get(..2)?.try_into().ok()?;
        Some(if self.little_endian {
            u16::from_le_bytes(bytes)
        } else {
            u16::from_be_bytes(bytes)
        })
    }

    fn long(&self, bytes: &[u8]) -> Option<u32> {
        let bytes = bytes.get(..4)?.try_into().ok()?;
        Some(if self.little_endian {
            u32::from_le_bytes(bytes)
        } else {
            u32::from_be_bytes(bytes)
        })
    }

    fn find(&self, ifd: usize, tag: u16, kind: u16) -> Option<&'a [u8]> {
        let directory = self.data.get(ifd..)?;
        let count = usize::from(self.short(directory)?);
        directory
            .get(2..2 + count * 12)?
            .chunks_exact(12)
            .find(|field| self.short(field) == Some(tag) && self.short(&field[2..]) == Some(kind))
    }

    fn rational(&self, field: &[u8]) -> Option<f32> {
        if self.long(&field[4..])? != 1 {
            return None;
        }
        let value = self.data.get(self.long(&field[8..])? as usize..)?;
        let numerator = self.long(value)? as i32;
        let denominator = self.long(value.get(4..)?)? as i32;
        (denominator != 0).then(|| numerator as f32 / denominator as f32)
    }
}

#[cfg(any(feature = "bridge", test))]
fn apple_headroom(bytes: &[u8]) -> Option<f32> {
    let offset = usize::try_from(u32::from_be_bytes(bytes.get(..4)?.try_into().ok()?)).ok()?;
    let tiff = Directory::new(bytes.get(offset.checked_add(4)?..)?, 0)?;
    if tiff.short(tiff.data.get(2..)?)? != 42 {
        return None;
    }
    let ifd = tiff.long(tiff.data.get(4..)?)? as usize;
    let exif = tiff.find(ifd, 0x8769, 4)?;
    let note = tiff.find(tiff.long(&exif[8..])? as usize, 0x927c, 7)?;
    let length = tiff.long(&note[4..])? as usize;
    let start = tiff.long(&note[8..])? as usize;
    let note = tiff.data.get(start..start.checked_add(length)?)?;
    if !note.starts_with(b"Apple iOS\0") {
        return None;
    }
    let maker = Directory::new(note, 12)?;
    let headroom = maker.rational(maker.find(14, 33, 10)?)?;
    let gain = maker.rational(maker.find(14, 48, 10)?)?;
    Some(headroom_from_maker_notes(headroom, gain))
}

#[cfg(any(feature = "bridge", test))]
fn headroom_from_maker_notes(headroom: f32, gain: f32) -> f32 {
    let (slope, base) = match (headroom < 1.0, gain <= 0.01) {
        (true, true) => (-20.0, 1.8),
        (true, false) => (-0.101, 1.601),
        (false, true) => (-70.0, 3.0),
        (false, false) => (-0.303, 2.303),
    };
    (gain * slope + base).clamp(0.0, 8.0).exp2()
}

fn srgb(value: f32) -> f32 {
    if value <= 0.04045 {
        value / 12.92
    } else {
        ((value + 0.055) / 1.055).powf(2.4)
    }
}

fn rec709(value: f32) -> f32 {
    if value < 0.081 {
        value / 4.5
    } else {
        ((value + 0.099) / 1.099).powf(1.0 / 0.45)
    }
}

// BT.2100 linear light is expressed relative to HDR reference white (203 cd/m²).
const HDR_WHITE: f32 = 203.0;

#[derive(Clone, Copy)]
pub(super) enum Primaries {
    Srgb,
    P3,
    Rec2020,
    #[cfg(feature = "bridge")]
    Icc(super::icc::LinearRgbGamut),
}

impl Primaries {
    pub(super) fn from_cicp(value: c_int) -> Option<Self> {
        match value {
            1 | 2 => Some(Self::Srgb),
            9 => Some(Self::Rec2020),
            12 => Some(Self::P3),
            _ => None,
        }
    }

    fn luminance(self, rgb: [f32; 3]) -> f32 {
        let [r, g, b] = match self {
            Self::Srgb => [0.2126, 0.7152, 0.0722],
            Self::P3 => [0.228_975, 0.691_739, 0.079_287],
            Self::Rec2020 => [0.2627, 0.6780, 0.0593],
            #[cfg(feature = "bridge")]
            Self::Icc(gamut) => return Self::Srgb.luminance(gamut.to_srgb(rgb)),
        };
        r * rgb[0] + g * rgb[1] + b * rgb[2]
    }

    pub(super) fn to_srgb(self, [r, g, b]: [f32; 3]) -> [f32; 3] {
        match self {
            Self::Srgb => [r, g, b],
            Self::P3 => [
                1.22494 * r - 0.22494 * g,
                -0.04206 * r + 1.04206 * g,
                -0.01964 * r - 0.07864 * g + 1.09828 * b,
            ],
            Self::Rec2020 => [
                1.66049 * r - 0.58764 * g - 0.07285 * b,
                -0.12455 * r + 1.13290 * g - 0.00835 * b,
                -0.01815 * r - 0.10058 * g + 1.11873 * b,
            ],
            #[cfg(feature = "bridge")]
            Self::Icc(gamut) => gamut.to_srgb([r, g, b]),
        }
    }

    #[cfg(feature = "bridge")]
    pub(super) fn srgb_to_rgb(self, [r, g, b]: [f32; 3]) -> [f32; 3] {
        match self {
            Self::Srgb => [r, g, b],
            Self::P3 => [
                0.82246 * r + 0.17754 * g,
                0.03319 * r + 0.96681 * g,
                0.01708 * r + 0.07240 * g + 0.91052 * b,
            ],
            Self::Rec2020 => [
                0.62740 * r + 0.32928 * g + 0.04331 * b,
                0.06910 * r + 0.91954 * g + 0.01136 * b,
                0.01639 * r + 0.08801 * g + 0.89560 * b,
            ],
            Self::Icc(gamut) => gamut.srgb_to_native([r, g, b]),
        }
    }
}

pub(super) enum Transfer {
    Srgb,
    Rec709,
    Linear,
    Pq,
    Hlg,
}

impl Transfer {
    fn from_cicp(value: c_int) -> Option<Self> {
        match value {
            2 | 13 => Some(Self::Srgb),
            1 | 6 | 14 | 15 => Some(Self::Rec709),
            8 => Some(Self::Linear),
            16 => Some(Self::Pq),
            18 => Some(Self::Hlg),
            _ => None,
        }
    }

    fn linearize(&self, rgb: [f32; 3], primaries: Primaries) -> [f32; 3] {
        match self {
            Self::Srgb => rgb.map(srgb),
            Self::Rec709 => rgb.map(rec709),
            Self::Linear => rgb,
            Self::Pq => rgb.map(|value| {
                let e = value.clamp(0.0, 1.0).powf(32.0 / 2523.0);
                let ratio =
                    ((e - 3424.0 / 4096.0).max(0.0)) / (2413.0 / 128.0 - e * 2392.0 / 128.0);
                (10_000.0 / HDR_WHITE) * ratio.powf(16384.0 / 2610.0)
            }),
            Self::Hlg => {
                const A: f32 = 0.178_832_77;
                const B: f32 = 0.284_668_92;
                const C: f32 = 0.559_910_7;
                let scene = rgb.map(|value| {
                    if value <= 0.5 {
                        value * value / 3.0
                    } else {
                        (((value - C) / A).exp() + B) / 12.0
                    }
                });
                // BT.2100 reference display with a 1,000 cd/m² peak and zero black lift.
                let y = primaries.luminance(scene);
                let ootf = (1000.0 / HDR_WHITE) * y.powf(0.2);
                scene.map(|value| ootf * value)
            }
        }
    }
}

pub(super) enum ColorProfile {
    Nclx(Primaries, Transfer),
    Icc(IccTransform),
}

#[repr(C)]
struct Nclx {
    version: u8,
    primaries: c_int,
    transfer: c_int,
}

impl ColorProfile {
    pub(super) const SRGB: Self = Self::Nclx(Primaries::Srgb, Transfer::Srgb);

    pub(super) unsafe fn load(library: &Library, image: &Owned) -> (Option<Self>, Option<bool>) {
        unsafe {
            let codes = read_cicp(library, image);
            let nclx = match codes {
                Some((primaries, transfer)) => Primaries::from_cicp(primaries)
                    .zip(Transfer::from_cicp(transfer))
                    .map(|(primaries, transfer)| Self::Nclx(primaries, transfer)),
                None => Some(Self::SRGB),
            };
            let size = library
                .get::<unsafe extern "C" fn(Object) -> usize>(
                    b"heif_image_handle_get_raw_color_profile_size",
                )
                .map_or(0, |get| get(image.ptr()));
            if size == 0 {
                return (nclx, None);
            }
            // CICP HDR defines the absolute transfer explicitly. Preserve it even if the file also
            // carries an ICC profile for viewers that render the base as SDR.
            if nclx.as_ref().is_some_and(Self::is_hdr) {
                return (nclx, Some(false));
            }
            let icc = (size <= MAX_METADATA)
                .then(|| Self::read_icc(library, image, size))
                .flatten();
            let applied = icc.is_some();
            (icc.or(nclx), Some(applied))
        }
    }

    unsafe fn read_icc(library: &Library, image: &Owned, size: usize) -> Option<Self> {
        unsafe {
            let get = library
                .get::<unsafe extern "C" fn(Object, *mut u8) -> HeifError>(
                    b"heif_image_handle_get_raw_color_profile",
                )
                .ok()?;
            let mut profile = vec![0; size];
            get(image.ptr(), profile.as_mut_ptr()).check().ok()?;
            IccTransform::new(&profile, false)
                .or_else(|| IccTransform::new(&profile, true))
                .map(Self::Icc)
        }
    }

    pub(super) fn is_hdr(&self) -> bool {
        matches!(self, Self::Nclx(_, Transfer::Pq | Transfer::Hlg))
    }

    #[cfg(feature = "bridge")]
    pub(super) fn is_srgb(&self) -> bool {
        matches!(self, Self::Nclx(Primaries::Srgb, Transfer::Srgb))
    }

    #[cfg(feature = "bridge")]
    pub(super) fn primaries(&self) -> Option<Primaries> {
        match self {
            Self::Nclx(primaries, _) => Some(*primaries),
            Self::Icc(transform) => transform.gamut().map(Primaries::Icc),
        }
    }

    pub(super) fn linearize(&self, rgb: [f32; 3]) -> [f32; 3] {
        match self {
            Self::Nclx(primaries, transfer) => {
                primaries.to_srgb(transfer.linearize(rgb, *primaries))
            }
            Self::Icc(transform) => transform.to_linear_srgb(rgb),
        }
    }
}

unsafe fn read_cicp(library: &Library, image: &Owned) -> Option<(c_int, c_int)> {
    unsafe {
        let get = library
            .get::<unsafe extern "C" fn(Object, *mut *mut Nclx) -> HeifError>(
                b"heif_image_handle_get_nclx_color_profile",
            )
            .ok()?;
        let free = library
            .get::<unsafe extern "C" fn(*mut Nclx)>(b"heif_nclx_color_profile_free")
            .ok()?;
        let mut nclx = null_mut();
        get(image.ptr(), &mut nclx).check().ok()?;
        let nclx_ref = nclx.as_ref()?;
        let result = (nclx_ref.primaries, nclx_ref.transfer);
        free(nclx);
        Some(result)
    }
}

#[cfg(any(feature = "bridge", test))]
pub(super) fn sample_map<const N: usize>(
    size: (u32, u32),
    map_size: (u32, u32),
    x: u32,
    y: u32,
    sample: impl Fn(u32, u32) -> [f32; N],
) -> [f32; N] {
    let gx = ((x as f32 + 0.5) * map_size.0 as f32 / size.0 as f32 - 0.5)
        .clamp(0.0, (map_size.0 - 1) as f32);
    let gy = ((y as f32 + 0.5) * map_size.1 as f32 / size.1 as f32 - 0.5)
        .clamp(0.0, (map_size.1 - 1) as f32);
    let (left, top) = (gx as u32, gy as u32);
    let right = (left + 1).min(map_size.0 - 1);
    let bottom = (top + 1).min(map_size.1 - 1);
    let (dx, dy) = (gx.fract(), gy.fract());
    let (tl, tr, bl, br) = (
        sample(left, top),
        sample(right, top),
        sample(left, bottom),
        sample(right, bottom),
    );
    std::array::from_fn(|channel| {
        (1.0 - dy) * ((1.0 - dx) * tl[channel] + dx * tr[channel])
            + dy * ((1.0 - dx) * bl[channel] + dx * br[channel])
    })
}

#[cfg(any(feature = "bridge", test))]
fn apply(
    size: (u32, u32),
    base: impl Fn(u32, u32) -> [f32; 4],
    map: &RgbaImage,
    headroom: f32,
    profile: &ColorProfile,
) -> Rgba32FImage {
    Rgba32FImage::from_fn(size.0, size.1, |x, y| {
        let [factor] = sample_map(size, map.dimensions(), x, y, |x, y| {
            [f32::from(map.get_pixel(x, y)[0]) / 255.0]
        });
        let [r, g, b, a] = base(x, y);
        let gain = 1.0 + (headroom - 1.0) * rec709(factor);
        let [r, g, b] = profile.linearize([r, g, b]);
        Rgba([r * gain, g * gain, b * gain, a])
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn apple_gain_map_preserves_alpha_and_extends_only_mapped_highlights() {
        let base = RgbaImage::from_pixel(2, 1, Rgba([255, 128, 0, 63]));
        let map = RgbaImage::from_fn(2, 1, |x, _| Rgba([if x == 0 { 0 } else { 255 }; 4]));
        let hdr = apply(
            base.dimensions(),
            |x, y| base.get_pixel(x, y).0.map(|value| f32::from(value) / 255.0),
            &map,
            headroom_from_maker_notes(1.0, 0.0),
            &ColorProfile::SRGB,
        );
        assert_eq!(
            hdr.get_pixel(0, 0).0,
            [1.0, srgb(128.0 / 255.0), 0.0, 63.0 / 255.0]
        );
        assert_eq!(hdr.get_pixel(1, 0)[0], 8.0);
        assert_eq!(hdr.get_pixel(1, 0)[3], 63.0 / 255.0);
        assert!(apple_headroom(&[0xff; 12]).is_none());
        let xml = br#"<example xmlns:HDRGainMap="http://ns.apple.com/HDRGainMap/1.0/"
          HDRGainMap:HDRGainMapVersion="131072">
          <HDRGainMap:HDRGainMapHeadroom>4.5</HDRGainMap:HDRGainMapHeadroom>
        </example>"#;
        assert_eq!(xmp_headroom(xml), Some(4.5));
    }
}
