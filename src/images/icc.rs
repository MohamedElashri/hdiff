use std::{
    ffi::{c_int, c_void},
    ptr::{NonNull, null_mut},
    sync::OnceLock,
};

use libloading::Library;

type Object = *mut c_void;
type Convert = unsafe extern "C" fn(Object, *const f32, *mut f32, u32);

fn library() -> Option<&'static Library> {
    static LCMS: OnceLock<Option<Library>> = OnceLock::new();
    LCMS.get_or_init(|| unsafe { Library::new("liblcms2.so.2").ok() })
        .as_ref()
}

#[repr(C)]
struct Chromaticity(f64, f64, f64);

struct Profile(NonNull<c_void>, unsafe extern "C" fn(Object) -> c_int);

#[cfg(feature = "bridge")]
type Matrix = [[f32; 3]; 3];

#[cfg(feature = "bridge")]
#[derive(Clone, Copy)]
pub(super) struct LinearRgbGamut {
    to_srgb: Matrix,
    from_srgb: Matrix,
}

#[cfg(feature = "bridge")]
impl LinearRgbGamut {
    fn from_profiles(lib: &Library, source: &Profile, srgb: &Profile) -> Option<Self> {
        let source_to_xyz = colorant_matrix(lib, source)?;
        let srgb_to_xyz = colorant_matrix(lib, srgb)?;
        let xyz_to_srgb = inverse(srgb_to_xyz)?;
        let to_srgb = xyz_to_srgb.map(|row| {
            std::array::from_fn(|column| {
                row[0] * source_to_xyz[0][column]
                    + row[1] * source_to_xyz[1][column]
                    + row[2] * source_to_xyz[2][column]
            })
        });
        Some(Self {
            to_srgb,
            from_srgb: inverse(to_srgb)?,
        })
    }

    pub(super) fn to_srgb(self, rgb: [f32; 3]) -> [f32; 3] {
        self.to_srgb.map(|row| dot(row, rgb))
    }

    pub(super) fn srgb_to_native(self, rgb: [f32; 3]) -> [f32; 3] {
        self.from_srgb.map(|row| dot(row, rgb))
    }
}

#[cfg(feature = "bridge")]
fn colorant_matrix(lib: &Library, profile: &Profile) -> Option<Matrix> {
    unsafe {
        let is_matrix = lib
            .get::<unsafe extern "C" fn(Object) -> c_int>(b"cmsIsMatrixShaper")
            .ok()?;
        if is_matrix(profile.0.as_ptr()) == 0 {
            return None;
        }
        // cmsCIEXYZ consists of three contiguous C doubles. The profile owns the tag.
        let read = lib
            .get::<unsafe extern "C" fn(Object, u32) -> *const [f64; 3]>(b"cmsReadTag")
            .ok()?;
        let colorant = |tag| {
            read(profile.0.as_ptr(), u32::from_be_bytes(tag))
                .as_ref()
                .map(|value| value.map(|v| v as f32))
        };
        let r = colorant(*b"rXYZ")?;
        let g = colorant(*b"gXYZ")?;
        let b = colorant(*b"bXYZ")?;
        Some(std::array::from_fn(|row| [r[row], g[row], b[row]]))
    }
}

#[cfg(feature = "bridge")]
fn dot([x, y, z]: [f32; 3], [a, b, c]: [f32; 3]) -> f32 {
    x * a + y * b + z * c
}

#[cfg(feature = "bridge")]
fn inverse([a, b, c]: Matrix) -> Option<Matrix> {
    let cross =
        |[x, y, z]: [f32; 3], [a, b, c]: [f32; 3]| [y * c - z * b, z * a - x * c, x * b - y * a];
    let rows = [cross(b, c), cross(c, a), cross(a, b)];
    let determinant = dot(a, rows[0]);
    (determinant.is_finite() && determinant.abs() > 1e-6)
        .then(|| std::array::from_fn(|row| std::array::from_fn(|col| rows[col][row] / determinant)))
}

impl Drop for Profile {
    fn drop(&mut self) {
        unsafe { (self.1)(self.0.as_ptr()) };
    }
}

fn linear_srgb(lib: &Library) -> Option<Profile> {
    unsafe {
        let close = *lib.get(b"cmsCloseProfile").ok()?;
        let gamma = lib
            .get::<unsafe extern "C" fn(Object, f64) -> Object>(b"cmsBuildGamma")
            .ok()?;
        let free_curve = lib
            .get::<unsafe extern "C" fn(Object)>(b"cmsFreeToneCurve")
            .ok()?;
        let create = lib
            .get::<unsafe extern "C" fn(
                *const Chromaticity,
                *const [Chromaticity; 3],
                *const Object,
            ) -> Object>(b"cmsCreateRGBProfile")
            .ok()?;
        let curve = NonNull::new(gamma(null_mut(), 1.0))?;
        let white = Chromaticity(0.3127, 0.3290, 1.0);
        let primaries = [
            Chromaticity(0.64, 0.33, 1.0),
            Chromaticity(0.30, 0.60, 1.0),
            Chromaticity(0.15, 0.06, 1.0),
        ];
        let profile = create(&white, &primaries, [curve.as_ptr(); 3].as_ptr());
        free_curve(curve.as_ptr());
        Some(Profile(NonNull::new(profile)?, close))
    }
}

pub(super) struct IccTransform {
    handle: NonNull<c_void>,
    convert: Convert,
    delete: unsafe extern "C" fn(Object),
    #[cfg(feature = "bridge")]
    gamut: Option<LinearRgbGamut>,
}

impl IccTransform {
    pub(super) fn new(bytes: &[u8], gray: bool) -> Option<Self> {
        let length = u32::try_from(bytes.len()).ok()?;
        if !(128..=4 * 1024 * 1024).contains(&length) {
            return None;
        }
        let lib = library()?;
        unsafe {
            let open = lib
                .get::<unsafe extern "C" fn(*const u8, u32) -> Object>(b"cmsOpenProfileFromMem")
                .ok()?;
            let close = *lib.get(b"cmsCloseProfile").ok()?;
            let color_space = lib
                .get::<unsafe extern "C" fn(Object) -> u32>(b"cmsGetColorSpace")
                .ok()?;
            let create = lib
                .get::<unsafe extern "C" fn(Object, u32, Object, u32, u32, u32) -> Object>(
                    b"cmsCreateTransform",
                )
                .ok()?;
            let delete = *lib.get(b"cmsDeleteTransform").ok()?;
            let convert = *lib.get(b"cmsDoTransform").ok()?;
            let source = Profile(NonNull::new(open(bytes.as_ptr(), length))?, close);
            const GRAY_FLOAT: u32 = (1 << 22) | (3 << 16) | (1 << 3) | 4;
            const RGB_FLOAT: u32 = (1 << 22) | (4 << 16) | (3 << 3) | 4;
            let (signature, input) = if gray {
                (u32::from_be_bytes(*b"GRAY"), GRAY_FLOAT)
            } else {
                (u32::from_be_bytes(*b"RGB "), RGB_FLOAT)
            };
            if color_space(source.0.as_ptr()) != signature {
                return None;
            }
            let destination = linear_srgb(lib)?;
            // Relative colorimetric, floating point, with optimization disabled so
            // extended sRGB values remain available to the inspector.
            let handle = NonNull::new(create(
                source.0.as_ptr(),
                input,
                destination.0.as_ptr(),
                RGB_FLOAT,
                1,
                0x0100,
            ))?;
            Some(Self {
                handle,
                convert,
                delete,
                #[cfg(feature = "bridge")]
                gamut: LinearRgbGamut::from_profiles(lib, &source, &destination),
            })
        }
    }

    pub(super) fn to_linear_srgb(&self, rgb: [f32; 3]) -> [f32; 3] {
        let mut result = [0.0; 3];
        unsafe { (self.convert)(self.handle.as_ptr(), rgb.as_ptr(), result.as_mut_ptr(), 1) };
        result
    }

    #[cfg(feature = "bridge")]
    pub(super) fn gamut(&self) -> Option<LinearRgbGamut> {
        self.gamut
    }
}

impl Drop for IccTransform {
    fn drop(&mut self) {
        unsafe { (self.delete)(self.handle.as_ptr()) };
    }
}

#[cfg(all(test, feature = "bridge"))]
pub(super) fn serialize_linear_srgb() -> Option<Vec<u8>> {
    let lib = library()?;
    let profile = linear_srgb(lib)?;
    unsafe {
        let save = lib
            .get::<unsafe extern "C" fn(Object, *mut u8, *mut u32) -> c_int>(b"cmsSaveProfileToMem")
            .ok()?;
        let mut size = 0;
        if save(profile.0.as_ptr(), null_mut(), &mut size) == 0 {
            return None;
        }
        let mut data = vec![0; size as usize];
        (save(profile.0.as_ptr(), data.as_mut_ptr(), &mut size) != 0).then_some(data)
    }
}
