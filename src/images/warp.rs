use super::ImageAsset;

/// Maps an output pixel on A's frame into B's original pixel coordinates.
/// Coordinates refer to pixel edges in top-left raster space.
#[derive(Clone, Copy)]
pub(crate) struct ImageWarp([f64; 9]);

impl ImageWarp {
    pub(crate) fn new(matrix: [f64; 9]) -> Result<Self, String> {
        let [a, b, c, d, e, f, g, h, i] = matrix;
        let determinant = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
        if !matrix.iter().all(|value| value.is_finite())
            || !determinant.is_finite()
            || determinant.abs() <= 1e-12
        {
            return Err("Image alignment transform is singular or invalid.".into());
        }
        Ok(Self(matrix))
    }

    pub(crate) fn sample(self, image: &ImageAsset, x: u32, y: u32) -> Option<[f32; 4]> {
        let [a, b, c, d, e, f, g, h, i] = self.0;
        let x = f64::from(x) + 0.5;
        let y = f64::from(y) + 0.5;
        let w = g * x + h * y + i;
        if w.abs() < 1e-12 {
            return None;
        }
        let sx = (a * x + b * y + c) / w;
        let sy = (d * x + e * y + f) / w;
        let width = f64::from(image.width());
        let height = f64::from(image.height());
        if !(0.0..width).contains(&sx) || !(0.0..height).contains(&sy) {
            return None;
        }

        let sx = (sx - 0.5).clamp(0.0, width - 1.0);
        let sy = (sy - 0.5).clamp(0.0, height - 1.0);
        let x0 = sx.floor() as u32;
        let y0 = sy.floor() as u32;
        let x1 = (x0 + 1).min(image.width() - 1);
        let y1 = (y0 + 1).min(image.height() - 1);
        let dx = sx.fract() as f32;
        let dy = sy.fract() as f32;
        let mut blended = [0.0; 4];
        for (x, y, weight) in [
            (x0, y0, (1.0 - dx) * (1.0 - dy)),
            (x1, y0, dx * (1.0 - dy)),
            (x0, y1, (1.0 - dx) * dy),
            (x1, y1, dx * dy),
        ] {
            let [r, g, b, alpha] = image.comparison_pixel(x, y)?;
            let covered = alpha * weight;
            for (value, sample) in blended.iter_mut().zip([r, g, b]) {
                *value += sample * covered;
            }
            blended[3] += covered;
        }
        let alpha = blended[3];
        if alpha > 0.0 {
            for value in &mut blended[..3] {
                *value /= alpha;
            }
        }
        Some(blended)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn perspective_division_and_clipping_use_the_inverse_mapping() {
        let image = ImageAsset::from(image::RgbaImage::from_fn(4, 2, |x, _| {
            image::Rgba([if x >= 2 { 255 } else { 0 }, 0, 0, 255])
        }));
        let translated = ImageWarp::new([1.0, 0.0, 2.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]).unwrap();
        assert_eq!(translated.sample(&image, 0, 0).unwrap()[0], 1.0);
        assert!(translated.sample(&image, 2, 0).is_none());
        let perspective = ImageWarp::new([1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.1, 0.0, 1.0]).unwrap();
        let red = perspective.sample(&image, 1, 0).unwrap()[0];
        assert!((red - (2.5 / 1.15 - 1.5)).abs() < 0.0001);
        assert!(ImageWarp::new([0.0; 9]).is_err());
    }
}
