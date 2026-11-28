use std::{ffi::c_void, ptr::null};

use image::{DynamicImage, Rgba32FImage, RgbaImage, metadata::Orientation};

use super::raster::linear_to_preview;

type Cf = *const c_void;
type Cg = *mut c_void;
const PREMULTIPLIED_LAST: u32 = 1;
const FLOAT_COMPONENTS: u32 = 1 << 8;
const LITTLE_ENDIAN_32: u32 = 2 << 12;
const NUMBER_I32: i32 = 3;
const MAX_FLOAT_BYTES: usize = 384 * 1024 * 1024;

#[repr(C)]
struct Rect {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFBooleanTrue: Cf;
    static kCFTypeDictionaryKeyCallBacks: u8;
    static kCFTypeDictionaryValueCallBacks: u8;
    fn CFRelease(object: Cf);
    fn CFEqual(left: Cf, right: Cf) -> u8;
    fn CFDataCreate(allocator: Cf, bytes: *const u8, count: isize) -> Cf;
    fn CFDictionaryCreate(
        allocator: Cf,
        keys: *const Cf,
        values: *const Cf,
        count: isize,
        key_callbacks: Cf,
        value_callbacks: Cf,
    ) -> Cf;
    fn CFDictionaryGetValue(dictionary: Cf, key: Cf) -> Cf;
    fn CFNumberGetValue(number: Cf, kind: i32, out: *mut i32) -> u8;
    fn CFStringGetCString(string: Cf, out: *mut u8, size: isize, encoding: u32) -> u8;
}

#[link(name = "ImageIO", kind = "framework")]
unsafe extern "C" {
    static kCGImageSourceShouldAllowFloat: Cf;
    static kCGImageSourceDecodeRequest: Cf;
    static kCGImageSourceDecodeToHDR: Cf;
    static kCGImagePropertyOrientation: Cf;
    fn CGImageSourceCreateWithData(data: Cf, options: Cf) -> Cf;
    fn CGImageSourceGetType(source: Cf) -> Cf;
    fn CGImageSourceGetPrimaryImageIndex(source: Cf) -> usize;
    fn CGImageSourceCopyPropertiesAtIndex(source: Cf, index: usize, options: Cf) -> Cf;
    fn CGImageSourceCreateImageAtIndex(source: Cf, index: usize, options: Cf) -> Cf;
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    static kCGColorSpaceExtendedLinearSRGB: Cf;
    static kCGColorSpaceSRGB: Cf;
    fn CGColorSpaceCreateWithName(name: Cf) -> Cf;
    fn CGColorSpaceGetName(space: Cf) -> Cf;
    fn CGImageGetColorSpace(image: Cf) -> Cf;
    fn CGImageGetWidth(image: Cf) -> usize;
    fn CGImageGetHeight(image: Cf) -> usize;
    fn CGImageGetBitsPerComponent(image: Cf) -> usize;
    fn CGImageGetAlphaInfo(image: Cf) -> u32;
    fn CGBitmapContextCreate(
        data: Cg,
        width: usize,
        height: usize,
        bits_per_component: usize,
        bytes_per_row: usize,
        color_space: Cf,
        bitmap_info: u32,
    ) -> Cg;
    fn CGContextDrawImage(context: Cg, rect: Rect, image: Cf);
    fn CGContextFlush(context: Cg);
}

struct Owned(Cf);

impl Owned {
    fn new(pointer: Cf) -> Option<Self> {
        (!pointer.is_null()).then(|| Self(pointer))
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        // Image I/O and Core Graphics use Core Foundation retain/release semantics.
        unsafe { CFRelease(self.0) };
    }
}

pub(super) fn decode(bytes: &[u8]) -> Option<(RgbaImage, Option<Rgba32FImage>)> {
    let count = isize::try_from(bytes.len()).ok()?;
    // All CF/CG values are retained by this call or remain valid through their owner.
    unsafe {
        let data = Owned::new(CFDataCreate(null(), bytes.as_ptr(), count))?;
        let source = Owned::new(CGImageSourceCreateWithData(data.0, null()))?;
        let mut source_type = [0u8; 192];
        let kind = CGImageSourceGetType(source.0);
        if !kind.is_null()
            && CFStringGetCString(
                kind,
                source_type.as_mut_ptr(),
                source_type.len() as isize,
                0x0800_0100,
            ) != 0
            && (source_type.starts_with(b"com.adobe.pdf\0")
                || source_type.starts_with(b"public.svg-image\0"))
        {
            return None;
        }

        let index = CGImageSourceGetPrimaryImageIndex(source.0);
        let keys = [kCGImageSourceShouldAllowFloat, kCGImageSourceDecodeRequest];
        let values = [kCFBooleanTrue, kCGImageSourceDecodeToHDR];
        let options = Owned::new(CFDictionaryCreate(
            null(),
            keys.as_ptr(),
            values.as_ptr(),
            2,
            (&raw const kCFTypeDictionaryKeyCallBacks).cast(),
            (&raw const kCFTypeDictionaryValueCallBacks).cast(),
        ))?;
        let cg = Owned::new(CGImageSourceCreateImageAtIndex(source.0, index, options.0))
            .or_else(|| Owned::new(CGImageSourceCreateImageAtIndex(source.0, index, null())))?;
        let width = CGImageGetWidth(cg.0);
        let height = CGImageGetHeight(cg.0);
        let pixel_count = width.checked_mul(height)?;
        if width == 0
            || height == 0
            || width > 16_384
            || height > 16_384
            || pixel_count > 40 * 1024 * 1024
        {
            return None;
        }
        let dimensions = [width as u32, height as u32];
        let orientation = orientation(source.0, index);
        let source_space = CGImageGetColorSpace(cg.0);
        let color_name = if source_space.is_null() {
            null()
        } else {
            CGColorSpaceGetName(source_space)
        };
        let has_non_srgb_profile = !source_space.is_null()
            && (color_name.is_null() || CFEqual(color_name, kCGColorSpaceSRGB) == 0);
        let has_alpha = matches!(CGImageGetAlphaInfo(cg.0), 1..=4 | 7);
        let needs_float = CGImageGetBitsPerComponent(cg.0) > 8 || has_non_srgb_profile || has_alpha;
        if needs_float && pixel_count * 16 <= MAX_FLOAT_BYTES {
            let mut samples = vec![0.0f32; pixel_count * 4];
            if render(
                cg.0,
                width,
                height,
                &mut samples,
                kCGColorSpaceExtendedLinearSRGB,
                FLOAT_COMPONENTS | LITTLE_ENDIAN_32,
            ) {
                for pixel in samples.chunks_exact_mut(4) {
                    let alpha = pixel[3].clamp(0.0, 1.0);
                    for value in &mut pixel[..3] {
                        *value = if alpha > 0.0 && value.is_finite() {
                            *value / alpha
                        } else {
                            0.0
                        };
                    }
                    pixel[3] = alpha;
                }
                let samples = Rgba32FImage::from_raw(dimensions[0], dimensions[1], samples)?;
                let mut oriented = DynamicImage::ImageRgba32F(samples);
                oriented.apply_orientation(orientation);
                let linear = oriented.into_rgba32f();
                let preview = RgbaImage::from_fn(linear.width(), linear.height(), |x, y| {
                    linear_to_preview(linear.get_pixel(x, y))
                });
                return Some((preview, Some(linear)));
            }
        }

        let mut rgba = vec![0u8; pixel_count * 4];
        if !render(cg.0, width, height, &mut rgba, kCGColorSpaceSRGB, 0) {
            return None;
        }
        for pixel in rgba.chunks_exact_mut(4) {
            let alpha = u32::from(pixel[3]);
            if alpha > 0 && alpha < 255 {
                for value in &mut pixel[..3] {
                    *value = ((u32::from(*value) * 255 + alpha / 2) / alpha).min(255) as u8;
                }
            }
        }
        let rgba = RgbaImage::from_raw(dimensions[0], dimensions[1], rgba)?;
        let mut oriented = DynamicImage::ImageRgba8(rgba);
        oriented.apply_orientation(orientation);
        Some((oriented.into_rgba8(), None))
    }
}

unsafe fn orientation(source: Cf, index: usize) -> Orientation {
    // Image I/O documents this property as a CFNumber with the EXIF orientation.
    unsafe {
        let Some(properties) =
            Owned::new(CGImageSourceCopyPropertiesAtIndex(source, index, null()))
        else {
            return Orientation::NoTransforms;
        };
        let property = CFDictionaryGetValue(properties.0, kCGImagePropertyOrientation);
        let mut value = 1;
        if !property.is_null() {
            CFNumberGetValue(property, NUMBER_I32, &mut value);
        }
        u8::try_from(value)
            .ok()
            .and_then(Orientation::from_exif)
            .unwrap_or(Orientation::NoTransforms)
    }
}

unsafe fn render<T>(
    image: Cf,
    width: usize,
    height: usize,
    target: &mut [T],
    color_space: Cf,
    flags: u32,
) -> bool {
    // The context borrows the live output buffer until it is released at the end of this scope.
    unsafe {
        let Some(color_space) = Owned::new(CGColorSpaceCreateWithName(color_space)) else {
            return false;
        };
        let bytes = std::mem::size_of::<T>();
        let Some(context) = Owned::new(
            CGBitmapContextCreate(
                target.as_mut_ptr().cast(),
                width,
                height,
                bytes * 8,
                width * 4 * bytes,
                color_space.0,
                flags | PREMULTIPLIED_LAST,
            )
            .cast_const(),
        ) else {
            return false;
        };
        CGContextDrawImage(
            context.0.cast_mut(),
            Rect {
                x: 0.0,
                y: 0.0,
                width: width as f64,
                height: height as f64,
            },
            image,
        );
        CGContextFlush(context.0.cast_mut());
        true
    }
}
