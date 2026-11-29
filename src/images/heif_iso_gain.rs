//! ISO 21496-1 gain maps in HEIF/AVIF. libheif decodes both image items.
//! Read the tone-map item and its associations here for libheif versions that
//! expose the images but do not expose the reconstruction metadata.
use std::collections::BTreeSet;

use libloading::Library;

use super::{
    heif::{self, Object, Owned, Plane},
    heif_gain::{ColorProfile, Primaries, sample_map},
};

const MAX_METADATA: usize = 256;

struct BoxReader<'a>(&'a [u8]);

impl<'a> BoxReader<'a> {
    fn take(&mut self, count: usize) -> Option<&'a [u8]> {
        let (head, tail) = self.0.split_at_checked(count)?;
        self.0 = tail;
        Some(head)
    }

    fn uint(&mut self, count: usize) -> Option<usize> {
        let mut value: usize = 0;
        for &byte in self.take(count)? {
            value = value.checked_mul(256)?.checked_add(usize::from(byte))?;
        }
        Some(value)
    }

    fn next_box(&mut self) -> Option<(&'a [u8], &'a [u8])> {
        let size = self.uint(4)?;
        let kind = self.take(4)?;
        let count = match size {
            0 => self.0.len(),
            1 => self.uint(8)?.checked_sub(16)?,
            _ => size.checked_sub(8)?,
        };
        Some((kind, self.take(count)?))
    }

    fn find_box(mut self, kind: &[u8; 4]) -> Option<&'a [u8]> {
        while let Some((name, payload)) = self.next_box() {
            if name == kind {
                return Some(payload);
            }
        }
        None
    }

    fn full_box(&mut self) -> Option<(u8, u8)> {
        let header = self.take(4)?;
        Some((header[0], header[3]))
    }
}

fn tone_map_ids(info: &[u8]) -> Option<BTreeSet<usize>> {
    let mut info = BoxReader(info);
    let (version, _) = info.full_box()?;
    info.take(if version == 0 { 2 } else { 4 })?;
    let mut maps = BTreeSet::new();
    while let Some((b"infe", payload)) = info.next_box() {
        let mut entry = BoxReader(payload);
        let (version, _) = entry.full_box()?;
        let width = match version {
            2 => 2,
            3 => 4,
            _ => continue,
        };
        let item = entry.uint(width)?;
        let protection = entry.uint(2)?;
        if protection == 0 && entry.take(4)? == b"tmap" {
            maps.insert(item);
        }
    }
    Some(maps)
}

fn gain_items(meta: &[u8]) -> Option<(usize, u32)> {
    let mut primary = BoxReader(BoxReader(meta).find_box(b"pitm")?);
    let (version, _) = primary.full_box()?;
    let primary = primary.uint(if version == 0 { 2 } else { 4 })?;
    let mut references = BoxReader(BoxReader(meta).find_box(b"iref")?);
    let (version, _) = references.full_box()?;
    let width = match version {
        0 => 2,
        1 => 4,
        _ => return None,
    };
    let maps = tone_map_ids(BoxReader(meta).find_box(b"iinf")?)?;
    while let Some((kind, payload)) = references.next_box() {
        if kind != b"dimg" {
            continue;
        }
        let mut reference = BoxReader(payload);
        let derived = reference.uint(width)?;
        if maps.contains(&derived) && reference.uint(2)? == 2 && reference.uint(width)? == primary {
            let map = reference.uint(width)?;
            if map != primary && map != derived {
                return Some((derived, map.try_into().ok()?));
            }
        }
    }
    None
}

fn item_data(file: &[u8], meta: &[u8], id: usize) -> Option<Vec<u8>> {
    let mut locations = BoxReader(BoxReader(meta).find_box(b"iloc")?);
    let (version, _) = locations.full_box()?;
    if version > 2 {
        return None;
    }
    let sizes = locations.take(2)?;
    let offset_size = usize::from(sizes[0] >> 4);
    let length_size = usize::from(sizes[0] & 15);
    let base_size = usize::from(sizes[1] >> 4);
    let index_size = if version == 0 {
        0
    } else {
        usize::from(sizes[1] & 15)
    };
    if [offset_size, length_size, base_size, index_size]
        .iter()
        .any(|&size| size > 8)
    {
        return None;
    }
    let id_width = if version == 2 { 4 } else { 2 };
    for _ in 0..locations.uint(id_width)? {
        let item = locations.uint(id_width)?;
        let method = if version == 0 {
            0
        } else {
            locations.uint(2)? & 15
        };
        let data_reference = locations.uint(2)?;
        let offset = locations.uint(base_size)?;
        let extents = locations.uint(2)?;
        if item != id {
            locations.take(extents * (index_size + offset_size + length_size))?;
            continue;
        }
        let source = match (data_reference, method) {
            (0, 0) => file,
            (0, 1) => BoxReader(meta).find_box(b"idat")?,
            _ => return None,
        };
        let mut data = Vec::new();
        for _ in 0..extents {
            locations.take(index_size)?;
            let start = offset.checked_add(locations.uint(offset_size)?)?;
            let length = locations.uint(length_size)?;
            if length == 0 || length > MAX_METADATA - data.len() {
                return None;
            }
            data.extend_from_slice(source.get(start..start.checked_add(length)?)?);
        }
        return Some(data);
    }
    None
}

fn alternate_primaries(meta: &[u8], id: usize) -> Option<Primaries> {
    let properties = BoxReader(meta).find_box(b"iprp")?;
    let definitions = BoxReader(properties).find_box(b"ipco")?;
    let mut nclx = None;
    let mut boxes = BoxReader(properties);
    while let Some((kind, payload)) = boxes.next_box() {
        if kind != b"ipma" {
            continue;
        }
        let mut entries = BoxReader(payload);
        let (version, flags) = entries.full_box()?;
        let id_width = if version == 0 { 2 } else { 4 };
        let width = if flags & 1 == 0 { 1 } else { 2 };
        for _ in 0..entries.uint(4)? {
            let item = entries.uint(id_width)?;
            let count = entries.uint(1)?;
            let mut associations = BoxReader(entries.take(count * width)?);
            if item != id {
                continue;
            }
            for _ in 0..count {
                let index = associations.uint(width)? & (if width == 1 { 0x7f } else { 0x7fff });
                if index == 0 {
                    continue;
                }
                let mut definitions = BoxReader(definitions);
                for _ in 1..index {
                    definitions.next_box()?;
                }
                let (kind, payload) = definitions.next_box()?;
                if kind != b"colr" {
                    continue;
                }
                match payload.get(..4)? {
                    b"nclx" => {
                        let code = u16::from_be_bytes(payload.get(4..6)?.try_into().ok()?);
                        nclx = Primaries::from_cicp(i32::from(code));
                    }
                    b"prof" | b"rICC" => {
                        if let Some(gamut) = super::icc::IccTransform::new(&payload[4..], false)
                            .and_then(|transform| transform.gamut())
                        {
                            return Some(Primaries::Icc(gamut));
                        }
                    }
                    _ => {}
                }
            }
        }
    }
    nclx
}

#[derive(Clone, Copy)]
struct Channel {
    min: f32,
    max: f32,
    inverse_gamma: f32,
    base_offset: f32,
    alternate_offset: f32,
}

struct Metadata {
    base_color: bool,
    to_hdr: bool,
    channels: [Channel; 3],
    monochrome: bool,
}

impl Metadata {
    fn read(payload: &[u8]) -> Option<Self> {
        let mut data = BoxReader(payload);
        if data.uint(1)? != 0 || data.uint(2)? != 0 {
            return None;
        }
        let writer_version = data.uint(2)?;
        let flags = data.uint(1)?;
        let monochrome = flags & 0x80 == 0;
        let base_color = flags & 0x40 != 0;
        let base = fraction(&mut data, false)?;
        let alternate = fraction(&mut data, false)?;
        if base == alternate {
            return None;
        }
        let mut read_channel = || {
            let min = fraction(&mut data, true)?;
            let max = fraction(&mut data, true)?;
            let gamma = fraction(&mut data, false)?;
            let base_offset = fraction(&mut data, true)?;
            let alternate_offset = fraction(&mut data, true)?;
            // Reject metadata that would make exp2 overflow or produce nonfinite samples.
            if !(-32.0..=32.0).contains(&min)
                || !(min..=32.0).contains(&max)
                || gamma <= 0.0
                || base_offset.abs() > 32.0
                || alternate_offset.abs() > 32.0
            {
                return None;
            }
            Some(Channel {
                min,
                max,
                inverse_gamma: gamma.recip(),
                base_offset,
                alternate_offset,
            })
        };
        let first = read_channel()?;
        let channels = if monochrome {
            [first; 3]
        } else {
            [first, read_channel()?, read_channel()?]
        };
        if writer_version == 0 && !data.0.is_empty() {
            return None;
        }
        Some(Self {
            base_color,
            to_hdr: alternate > base,
            channels,
            monochrome,
        })
    }
}

fn fraction(data: &mut BoxReader<'_>, signed: bool) -> Option<f32> {
    let numerator = u32::from_be_bytes(data.take(4)?.try_into().ok()?);
    let denominator = data.uint(4)?;
    if denominator == 0 {
        return None;
    }
    let numerator = if signed {
        (numerator as i32) as f32
    } else {
        numerator as f32
    };
    Some(numerator / denominator as f32)
}

pub(super) struct Alternate {
    metadata: Metadata,
    colors: Primaries,
    map: Plane,
    pub(super) hdr: bool,
}

impl Alternate {
    pub(super) fn pixel(&self, base: &Plane, profile: &ColorProfile, x: u32, y: u32) -> [f32; 4] {
        let [r, g, b, alpha] = base.normalized(x, y);
        let input = self.colors.srgb_to_rgb(profile.linearize([r, g, b]));
        let samples = sample_map(base.size, self.map.size, x, y, |x, y| {
            self.map.normalized(x, y)
        });
        let direction = if self.hdr { 1.0 } else { -1.0 };
        let output = std::array::from_fn(|index| {
            let channel = self.metadata.channels[index];
            let sample = samples[if self.metadata.monochrome { 0 } else { index }].clamp(0.0, 1.0);
            let t = sample.powf(channel.inverse_gamma);
            let log_gain = channel.min + (channel.max - channel.min) * t;
            (input[index] + channel.base_offset) * (direction * log_gain).exp2()
                - channel.alternate_offset
        });
        let [r, g, b] = self.colors.to_srgb(output);
        [r, g, b, alpha]
    }
}

pub(super) fn decode(
    library: &Library,
    context: &Owned,
    file: &[u8],
    base: &Plane,
    profile: &ColorProfile,
) -> Option<Alternate> {
    if u64::from(base.size.0) * u64::from(base.size.1) * 16 > 256 * 1024 * 1024 {
        return None;
    }
    let meta = BoxReader(file).find_box(b"meta")?.get(4..)?;
    let (tone_map, gain_map) = gain_items(meta)?;
    let metadata = Metadata::read(&item_data(file, meta, tone_map)?)?;
    let colors = if metadata.base_color {
        profile.primaries()?
    } else {
        alternate_primaries(meta, tone_map)?
    };
    let map = unsafe {
        let get = library
            .get::<unsafe extern "C" fn(Object, u32, *mut Object) -> heif::HeifError>(
                b"heif_context_get_image_handle",
            )
            .ok()?;
        let release = *library.get(b"heif_image_handle_release").ok()?;
        let mut handle = std::ptr::null_mut();
        get(context.ptr(), gain_map, &mut handle).check().ok()?;
        heif::decode_primary_plane(library, &Owned::new(handle, release).ok()?).ok()?
    };
    Some(Alternate {
        hdr: metadata.to_hdr,
        metadata,
        colors,
        map,
    })
}
