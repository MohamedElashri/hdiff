use super::*;
use ::image::{DynamicImage, ImageFormat};
use base64::{Engine, engine::general_purpose::STANDARD};
use std::io::Cursor;

#[cfg(target_os = "linux")]
#[test]
#[ignore = "requires the optional Linux libheif runtime and HEVC decoder"]
fn linux_heic_comparison_emits_png_and_save_preserves_original() {
    let original = include_bytes!("../images/fixtures/solid.heic");
    let input = json!({"kind":"bytes", "name":"test.heic", "data":STANDARD.encode(original)});
    let value = run(serde_json::from_value(json!({
        "op":"compare", "pair":{"kind":"inputs", "a":input, "b":input},
    }))
    .unwrap())
    .unwrap();
    let png = STANDARD
        .decode(value["images"][0].as_str().unwrap())
        .unwrap();
    let image = ::image::load_from_memory_with_format(&png, ImageFormat::Png)
        .unwrap()
        .to_rgba8();
    assert_eq!(image.dimensions(), (64, 64));
    let [r, g, b, a] = image.get_pixel(0, 0).0;
    assert!(r > b && b > g && a == 255);

    let directory = tempfile::tempdir().unwrap();
    let output = directory.path().join("saved.heic");
    run(serde_json::from_value(json!({"op":"save_input","path":output,"input":input})).unwrap())
        .unwrap();
    assert_eq!(&std::fs::read(output).unwrap(), original);
}

#[cfg(target_os = "linux")]
#[test]
#[ignore = "requires the optional Linux libheif runtime and AV1 decoder"]
fn linux_avif_preserves_ten_bit_display_p3_samples() {
    let input = json!({"kind":"bytes", "name":"test.avif", "data":STANDARD.encode(
        include_bytes!("../images/fixtures/display-p3-10bit.avif")
    )});
    let pair = json!({"kind":"inputs", "a":input, "b":input});
    let analysis = run(serde_json::from_value(json!({
        "op":"image", "pair":pair, "alignment":"Center",
        "point":[0,0], "linear_samples":true, "mask":true,
    }))
    .unwrap())
    .unwrap();
    let pixel = &analysis["decoded_pixels"][0];
    assert_eq!(pixel["bits"], 10);
    assert_eq!(pixel["channels"], json!(["R", "G", "B"]));
    let raw = pixel["values"].as_array().unwrap();
    let r = raw[0].as_u64().unwrap() as f32 / 1023.0;
    let managed = analysis["linear_pixels"][0][0].as_f64().unwrap() as f32;
    assert!(r > 0.7 && r < 0.8, "{pixel}");
    assert!(managed > ((r + 0.055) / 1.055).powf(2.4));
    assert_eq!(analysis["linear_pixels"][0][3], 1.0);
    assert_eq!(analysis["changed"], 0);
    let comparison = run(serde_json::from_value(
        json!({"op":"compare", "pair":pair, "image_metadata":true}),
    )
    .unwrap())
    .unwrap();
    assert_eq!(comparison["extended_range"], json!([false, false]));
}

#[cfg(target_os = "linux")]
#[test]
#[ignore = "requires the optional Linux libheif runtime and AV1 decoder"]
fn gain_map_inspector_matches_both_sdr_and_exposure_adjusted_previews() {
    let input = json!({"kind":"bytes", "name":"hdr-base.avif", "data":STANDARD.encode(
        include_bytes!("../images/fixtures/iso-hdr-base.avif")
    )});
    let pair = json!({"kind":"inputs", "a":input, "b":input});
    let inspect = |exposure| {
        run(serde_json::from_value(json!({
            "op":"image", "pair":pair, "alignment":"Center",
            "point":[27,4], "linear_samples":true, "mask":true,
            "warp":[1,0,0, 0,1,0, 0,0,1], "render_preview":true, "exposure":exposure,
        }))
        .unwrap())
        .unwrap()
    };
    let sdr = inspect(None);
    let hdr = inspect(Some(1.0));
    assert_eq!(sdr["changed"], 0);
    assert_eq!(sdr["mask"], hdr["mask"]);
    assert_eq!(sdr["linear_pixels"], hdr["linear_pixels"]);
    assert_eq!(sdr["decoded_pixels"][0]["bits"], 10);
    assert_eq!(sdr["pixels"][0], sdr["pixels"][1]);
    assert_ne!(sdr["pixels"], hdr["pixels"]);
    for value in [sdr, hdr] {
        let png = STANDARD
            .decode(value["rendered"][1].as_str().unwrap())
            .unwrap();
        let image = ::image::load_from_memory_with_format(&png, ImageFormat::Png)
            .unwrap()
            .to_rgba8();
        assert_eq!(value["pixels"][1], json!(image.get_pixel(27, 4).0));
    }
}

#[test]
fn native_bridge_preserves_unicode_and_rust_diff_spans() {
    let input = json!({"op":"compare","pair":{"kind":"inputs",
        "a":{"kind":"text","name":"A","text":"café ☕\n"},
        "b":{"kind":"text","name":"B","text":"café 🌱\n"}}});
    let input = CString::new(input.to_string()).unwrap();
    unsafe {
        let result = hdiff_request(input.as_ptr());
        let value: Value = serde_json::from_slice(CStr::from_ptr(result).to_bytes()).unwrap();
        hdiff_release(result);
        assert_eq!(value["value"]["rows"][0]["left"]["text"], "café ☕\n");
        assert_eq!(value["value"]["changes"][0]["kind"], "Modified");
    }
}

#[test]
fn registered_hdr_preview_and_sampler_share_the_precise_warp() {
    let input = |name, reds: &[f32]| {
        let image = ::image::Rgba32FImage::from_fn(reds.len() as u32, 1, |x, _| {
            ::image::Rgba([reds[x as usize], 0.25, 0.5, 1.0])
        });
        let mut tiff = Cursor::new(Vec::new());
        DynamicImage::ImageRgba32F(image)
            .write_to(&mut tiff, ImageFormat::Tiff)
            .unwrap();
        json!({"kind":"bytes", "name":name, "data":STANDARD.encode(tiff.into_inner())})
    };
    let a = input("A.tiff", &[1.5, 0.25]);
    let b = input("B.tiff", &[4.0, 1.5, 0.25]);
    let pair = json!({"kind":"inputs","a":a,"b":b});
    let comparison = run(serde_json::from_value(json!({
        "op":"compare", "pair":pair, "image_metadata":true
    }))
    .unwrap())
    .unwrap();
    assert_eq!(comparison["extended_range"], json!([true, true]));

    let analyze = |exposure| {
        run(serde_json::from_value(json!({
            "op":"image", "pair":pair, "alignment":"Center", "mask":true,
            "warp":[1,0,1, 0,1,0, 0,0,1], "point":[0,0], "linear_samples":true,
            "render_preview":true, "render_linear":true, "exposure":exposure
        }))
        .unwrap())
        .unwrap()
    };
    let first = analyze(0.0);
    let brighter = analyze(1.0);
    assert_eq!(first["size"], json!([2, 1]));
    assert_eq!(
        first["linear_pixels"],
        json!([[1.5, 0.25, 0.5, 1.0], [1.5, 0.25, 0.5, 1.0]])
    );
    assert_eq!(first["changed"], 0);
    assert_eq!(first["mask"], brighter["mask"]);
    assert_eq!(first["linear_pixels"], brighter["linear_pixels"]);
    assert_eq!(first["rendered"][0], first["rendered"][1]);
    assert_eq!(first["rendered"][0], comparison["hdr_previews"][0]);
    assert_ne!(first["rendered"][1], brighter["rendered"][1]);
    let linear = |response: &Value, side: usize| {
        let texture = &response["linear_rendered"][side];
        assert_eq!(texture["size"], json!([2, 1]));
        let bytes = STANDARD.decode(texture["rgba"].as_str().unwrap()).unwrap();
        bytes
            .chunks_exact(4)
            .map(|bytes| f32::from_le_bytes(bytes.try_into().unwrap()))
            .collect::<Vec<_>>()
    };
    assert_eq!(linear(&first, 0), linear(&first, 1));
    assert_eq!(
        linear(&first, 0),
        [1.5, 0.25, 0.5, 1.0, 0.25, 0.25, 0.5, 1.0]
    );
    assert_eq!(
        linear(&brighter, 1),
        [3.0, 0.5, 1.0, 1.0, 0.5, 0.5, 1.0, 1.0]
    );
}

fn invoke(request: &str) -> Value {
    let request = CString::new(request).unwrap();
    unsafe {
        let response = hdiff_request(request.as_ptr());
        assert!(!response.is_null());
        let result = serde_json::from_slice(CStr::from_ptr(response).to_bytes());
        hdiff_release(response);
        result.unwrap()
    }
}

#[test]
fn malformed_requests_return_an_error_without_a_value() {
    let bad_requests = [
        "{",
        r#"{"op":"unsupported"}"#,
        r#"{"op":"compare"}"#,
        r#"{"op":"folder_paths","roots":[]}"#,
    ];
    for request in bad_requests {
        let response = invoke(request);
        assert!(response["error"].as_str().is_some_and(|s| !s.is_empty()));
        assert!(response.get("value").is_none());
    }
}

#[test]
fn text_source_contract_distinguishes_normalized_and_unavailable_text() {
    let text = json!({"kind":"text","name":"Settings","text":"{\"key\":1}"});
    let sources = |b, normalize_json| {
        invoke(
            &json!({"op":"text_sources","normalize_json":normalize_json,
                      "pair":{"kind":"inputs","a":text,"b":b}})
            .to_string(),
        )
    };
    let plain = sources(text.clone(), false);
    assert_eq!(plain["value"]["texts"][0], "{\"key\":1}");
    let normalized = sources(text.clone(), true);
    assert_eq!(normalized["value"]["texts"][0], "{\n  \"key\": 1\n}\n");

    let binary = sources(
        json!({"kind":"bytes","name":"Binary","data":"AAEC/w=="}),
        true,
    );
    assert_eq!(binary["value"]["names"], json!(["Settings", "Binary"]));
    assert_eq!(binary["value"].get("texts"), Some(&Value::Null));
    assert!(binary.get("error").is_none());
}
