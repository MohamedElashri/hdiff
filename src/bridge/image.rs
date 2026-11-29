use std::io::Cursor;

use ::image::{DynamicImage, ImageFormat, RgbaImage};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use serde_json::{Value, json};

use super::inputs::Pair;
use crate::files::{Content, Source};
use crate::images::{ImageAlignment, ImageAsset, ImageCanvas, ImageWarp};

fn image_pair(sources: &[Source; 2]) -> Result<[&ImageAsset; 2], String> {
    match (&sources[0].content, &sources[1].content) {
        (Content::Image(a), Content::Image(b)) => Ok([a, b]),
        _ => Err("Choose two images.".into()),
    }
}

pub(super) fn png(image: &RgbaImage) -> Result<String, String> {
    let mut data = Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(image.clone())
        .write_to(&mut data, ImageFormat::Png)
        .map_err(|e| e.to_string())?;
    Ok(STANDARD.encode(data.into_inner()))
}

pub(super) fn image_payload(image: &ImageAsset) -> Result<String, String> {
    match image.original() {
        Some(bytes) => Ok(STANDARD.encode(bytes)),
        None => {
            #[cfg(target_os = "linux")]
            {
                let sampler = image.sampler();
                if sampler.has_raster_transform() {
                    let canvas = ImageCanvas::new([image, image], ImageAlignment::Center);
                    return png(&canvas.render_sample(&sampler, None, None)?);
                }
            }
            png(image)
        }
    }
}

#[derive(Deserialize)]
pub(super) struct Query {
    pair: Pair,
    alignment: ImageAlignment,
    #[serde(default)]
    mask: Option<bool>,
    #[serde(default)]
    color: Option<[u8; 3]>,
    #[serde(default)]
    shift: Option<[i32; 2]>,
    #[serde(default)]
    warp: Option<[f64; 9]>,
    #[serde(default)]
    point: Option<[u32; 2]>,
    #[serde(default)]
    render_preview: bool,
    #[serde(default)]
    exposure: Option<f32>,
    #[serde(default)]
    linear_samples: bool,
    #[serde(default)]
    render_linear: bool,
}

pub(super) fn analyze(query: Query) -> Result<Value, String> {
    let Query {
        pair,
        alignment,
        mask,
        color,
        shift,
        warp,
        point,
        render_preview,
        exposure,
        linear_samples,
        render_linear,
    } = query;
    if exposure.is_some_and(|stops| !(-8.0..=8.0).contains(&stops)) {
        return Err("Image exposure must be between −8 and +8 stops.".into());
    }
    let sources = pair.read()?;
    let images = image_pair(&sources)?;
    let previews = images.map(|image| &**image);
    let warp = warp.map(ImageWarp::new).transpose()?;
    let canvas = if warp.is_some() {
        ImageCanvas {
            size: [images[0].width(), images[0].height()],
            offsets: [[0, 0]; 2],
        }
    } else {
        let canvas = ImageCanvas::new(previews, alignment);
        shift.map_or(canvas, |shift| canvas.moved(previews, shift))
    };
    let samplers = images.map(ImageAsset::sampler);
    let samples = point.filter(|_| linear_samples).map(|[x, y]| {
        [0, 1].map(|side| {
            canvas
                .linear_pixel(&samplers[side], side, x, y, warp)
                .filter(|sample| sample.iter().all(|value| value.is_finite()))
        })
    });
    let pixels = point.map(|[x, y]| {
        [0, 1].map(|side| {
            #[cfg(target_os = "linux")]
            return canvas.inspect_preview(&samplers[side], side, [x, y], warp, exposure);
            #[cfg(not(target_os = "linux"))]
            if linear_samples && side == 1 && warp.is_some() {
                canvas
                    .linear_pixel(&samplers[side], side, x, y, warp)
                    .filter(|sample| sample.iter().all(|value| value.is_finite()))
                    .map(ImageCanvas::display_pixel)
            } else {
                canvas.pixel(images[side], side, x, y)
            }
        })
    });
    let mask = mask
        .map(|absolute| {
            canvas.difference_precise(images, absolute, color.unwrap_or([230, 67, 142]), warp)
        })
        .transpose()?;
    let encoded = mask.as_ref().map(|mask| png(&mask.pixels)).transpose()?;
    let mut response = json!({"size":canvas.size,"offsets":canvas.offsets,"pixels":pixels,"mask":encoded,
        "changed":mask.as_ref().map(|m|m.changed),"compared":mask.as_ref().map(|m|m.compared)});
    if linear_samples {
        response["linear_pixels"] = json!(samples);
    }
    #[cfg(target_os = "linux")]
    if linear_samples && let Some([x, y]) = point {
        response["icc_applied"] = json!([0, 1].map(|side| samplers[side].icc_applied()));
        response["decoded_pixels"] = json!([0, 1].map(|side| {
            if side == 1 && warp.is_some() {
                return None;
            }
            let [ox, oy] = canvas.offsets[side];
            images[side].decoded_pixel(x.checked_sub(ox)?, y.checked_sub(oy)?)
        }));
    }
    if render_preview {
        let render = |side: usize, warp| {
            canvas
                .render_preview(images[side], warp, exposure)
                .and_then(|preview| png(&preview))
        };
        let a = exposure.map(|_| render(0, None)).transpose()?;
        let b = if warp.is_some() || exposure.is_some() {
            Some(render(1, warp)?)
        } else {
            None
        };
        response["rendered"] = json!([a, b]);
    }
    if render_linear {
        let sizes = [
            [images[0].width(), images[0].height()],
            if warp.is_some() {
                canvas.size
            } else {
                [images[1].width(), images[1].height()]
            },
        ];
        let bytes = sizes
            .iter()
            .map(|[w, h]| u64::from(*w) * u64::from(*h) * 16)
            .sum::<u64>();
        if bytes > 96 * 1024 * 1024 {
            return Err("These images are too large for native HDR display.".into());
        }
        let mut rendered = Vec::with_capacity(2);
        let gain = exposure.unwrap_or_default().exp2();
        for (side, [width, height]) in sizes.into_iter().enumerate() {
            let surface = ImageCanvas {
                size: [width, height],
                offsets: [[0, 0]; 2],
            };
            let mut pixels = Vec::with_capacity(width as usize * height as usize * 16);
            for y in 0..height {
                for x in 0..width {
                    let rgba = surface
                        .linear_pixel(&samplers[side], side, x, y, warp)
                        .unwrap_or([0.0; 4]);
                    for (channel, value) in rgba.into_iter().enumerate() {
                        let value = if channel == 3 {
                            value.clamp(0.0, 1.0)
                        } else {
                            value * gain
                        };
                        pixels.extend_from_slice(
                            &if value.is_finite() { value } else { 0.0 }.to_le_bytes(),
                        );
                    }
                }
            }
            rendered.push(json!({"size":[width,height],"rgba":STANDARD.encode(pixels)}));
        }
        response["linear_rendered"] = json!(rendered);
    }
    Ok(response)
}
