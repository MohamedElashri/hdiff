use syntect::highlighting::{Color, StyleModifier, Theme, ThemeItem, ThemeSet, ThemeSettings};

// Background, text, string, comment, keyword, number, markup, and type.
type Palette = [u32; 8];

const FAMILIES: &[(&str, Palette, Palette)] = &[
    (
        "Minimal",
        [
            0xffffff, 0x232323, 0x285941, 0x676767, 0x3f4263, 0x65483a, 0x425954, 0x354862,
        ],
        [
            0x212121, 0xe3e3e3, 0xa5ccb4, 0xa4a4a4, 0xc3c0e0, 0xddbaaa, 0xaac5cb, 0xb7c7dd,
        ],
    ),
    (
        "Default",
        [
            0xffffff, 0x202124, 0x9c2727, 0x606d65, 0x813388, 0x3f4eb4, 0x196575, 0x314b8b,
        ],
        [
            0x202124, 0xe8e8ec, 0xfa9994, 0xa0aaa3, 0xe6a2e5, 0xb2b8ff, 0x98d4e2, 0xa6b7f0,
        ],
    ),
    (
        "Vibrant",
        [
            0xfaf8ff, 0x242033, 0xa12e4b, 0x615977, 0x7928aa, 0x1744a4, 0x126777, 0x364396,
        ],
        [
            0x252038, 0xf7ecff, 0xffa5b8, 0xa9a1c4, 0xe7acff, 0xa6baff, 0x8de1de, 0xccc0ff,
        ],
    ),
    (
        "Atom One",
        [
            0xfafafa, 0x383a42, 0x407044, 0x61616a, 0x963f96, 0x92521a, 0x176782, 0x295da0,
        ],
        [
            0x282c34, 0xd8dde8, 0x9ac986, 0x9ca3b2, 0xd6a0e2, 0xefb687, 0x78ccd2, 0x8cc4f0,
        ],
    ),
    (
        "Catppuccin",
        [
            0xeff1f5, 0x34394d, 0x32662c, 0x606378, 0x723aaf, 0x9b4e24, 0x096b73, 0x3157a4,
        ],
        [
            0x1e1e2e, 0xcdd6f4, 0xa6e3a1, 0xa6adc8, 0xcba6f7, 0xfab387, 0x94e2d5, 0x89b4fa,
        ],
    ),
    (
        "Dracula",
        [
            0xf8f6ff, 0x2b2842, 0x6f4f0d, 0x626084, 0xa12c73, 0x633bab, 0x126b78, 0x534597,
        ],
        [
            0x282a36, 0xf8f8f2, 0xf1fa8c, 0xa3abd1, 0xff79c6, 0xbd93f9, 0x8be9fd, 0x50fa7b,
        ],
    ),
    (
        "Edge",
        [
            0xf6f7f8, 0x343b47, 0x366b40, 0x5a6574, 0x7947a0, 0x8f5631, 0x166583, 0x365fa0,
        ],
        [
            0x2b2d3a, 0xdce1ef, 0xa3d19c, 0xa5acc2, 0xd2acee, 0xf0b98b, 0x87cfdd, 0x9bbdf1,
        ],
    ),
    (
        "Equilibrium",
        [
            0xf6f4ee, 0x3b342b, 0x53662e, 0x646052, 0x874276, 0x9b5424, 0x146b67, 0x375887,
        ],
        [
            0x292824, 0xe8e3d4, 0xb3c987, 0xb0a797, 0xe0a8ca, 0xe6b283, 0x8ccac0, 0xa2bdf1,
        ],
    ),
    (
        "Gruvbox Hard",
        [
            0xf9f5d7, 0x3c3836, 0x5b6509, 0x68604c, 0x9b3b52, 0x99480c, 0x266c62, 0x265c73,
        ],
        [
            0x1d2021, 0xebdbb2, 0xb8bb26, 0xb4a488, 0xfb8a86, 0xfeaf52, 0x8ec07c, 0x83a598,
        ],
    ),
    (
        "Harmonic",
        [
            0xf0f5f7, 0x273846, 0x356b57, 0x536979, 0x694790, 0x935733, 0x176979, 0x345d8b,
        ],
        [
            0x202c39, 0xd7e3ed, 0x9cd5b8, 0x96acbd, 0xc4a6e8, 0xedb68e, 0x88d1e1, 0xa7c3f1,
        ],
    ),
    (
        "Kimbie",
        [
            0xfbf1e1, 0x4a372b, 0x606322, 0x6d604d, 0x813a63, 0x9c4625, 0x18625e, 0x3e5c83,
        ],
        [
            0x241b15, 0xede0c9, 0xb4c379, 0xb3a18a, 0xe1a3bf, 0xf6ad7e, 0x91ccbc, 0xa6bde3,
        ],
    ),
    (
        "Material",
        [
            0xf4f7f8, 0x263238, 0x496528, 0x5a6971, 0x82439b, 0x9a5125, 0x086b73, 0x315aa0,
        ],
        [
            0x263238, 0xe1eaf0, 0xc3e88d, 0xa3b6c2, 0xc792ea, 0xf8b98b, 0x89ddff, 0x9ebff1,
        ],
    ),
    (
        "Nord",
        [
            0xeceff4, 0x2e3440, 0x34623d, 0x515e72, 0x634d83, 0x895339, 0x226372, 0x355780,
        ],
        [
            0x2e3440, 0xeceff4, 0xa3be8c, 0xabb6cb, 0xc8aed0, 0xebcb8b, 0x8fbcbb, 0x88c0d0,
        ],
    ),
    (
        "Paraiso",
        [
            0xf7f1f6, 0x3b2938, 0x3b6839, 0x67566a, 0x8b3a85, 0x9b5036, 0x16696a, 0x474e94,
        ],
        [
            0x2f2430, 0xeee4ee, 0xa7ce81, 0xb6a3b2, 0xdea2d8, 0xf3ae96, 0x8fd1cb, 0xb1b8fb,
        ],
    ),
    (
        "Plateau",
        [
            0xf8e8e5, 0x452b31, 0x455b2d, 0x705556, 0x862c54, 0x934528, 0x1e625f, 0x594881,
        ],
        [
            0x42282d, 0xf6e4df, 0xbdcc8f, 0xbda19f, 0xf2a6c3, 0xf8b48e, 0x96cac2, 0xc2b6ed,
        ],
    ),
    (
        "Savanna",
        [
            0xf4f1e5, 0x37382b, 0x4c642b, 0x62614e, 0x824668, 0x8b5526, 0x246963, 0x405984,
        ],
        [
            0x2e3327, 0xece8d0, 0xbbcd82, 0xa8ad96, 0xdba8be, 0xe9b67d, 0x94cabe, 0x9ab9ec,
        ],
    ),
    (
        "Silk",
        [
            0xf5f0f9, 0x393044, 0x3a674a, 0x665875, 0x79438d, 0x91522f, 0x256570, 0x4f5196,
        ],
        [
            0x30283c, 0xeee2f7, 0xa9d7b0, 0xb0a2c0, 0xd8acee, 0xefb68d, 0x9bd2dd, 0xbac1f6,
        ],
    ),
    (
        "Solarized",
        [
            0xfdf6e3, 0x374b52, 0x226e60, 0x616a61, 0x845018, 0x365f99, 0x1f6485, 0x66468d,
        ],
        [
            0x002b36, 0xc4d0ce, 0x70c9ac, 0x96aaa8, 0xe3a64f, 0x84bbe8, 0x72c4dc, 0xbbabed,
        ],
    ),
    (
        "Stackoverflow",
        [
            0xf6f6f6, 0x232629, 0x38622a, 0x60656a, 0x77478c, 0x96501e, 0x196778, 0x285c96,
        ],
        [
            0x1c1e20, 0xe6e6e6, 0xa8ce8c, 0x9ca7b0, 0xd9a8ee, 0xeeb48a, 0x84cddb, 0x93bbf0,
        ],
    ),
    (
        "Sulphurpool",
        [
            0xf2f3fc, 0x333756, 0x3e653d, 0x5b6081, 0x754c96, 0x915632, 0x196578, 0x3c52a4,
        ],
        [
            0x202746, 0xe4e8fc, 0xaecf96, 0xa7b1d2, 0xd1abef, 0xebb38e, 0x89cfe0, 0x9bb3ff,
        ],
    ),
];

const SCOPES: [&str; 6] = [
    "string",
    "comment",
    "keyword, storage",
    "constant",
    "entity.name.tag, markup.heading, support.function",
    "entity.name, support.type, variable.language",
];

pub fn extend(themes: &mut ThemeSet) {
    for (name, light, dark) in FAMILIES {
        for (variant, palette) in [("Light", light), ("Dark", dark)] {
            let key = format!("hdiff {name} {variant}");
            let [background, foreground, ..] = *palette;
            let scopes = SCOPES
                .into_iter()
                .zip(palette[2..].iter().copied())
                .map(|(selector, color)| ThemeItem {
                    scope: selector.parse().expect("built-in syntax scope"),
                    style: StyleModifier {
                        foreground: Some(srgb(color)),
                        ..StyleModifier::default()
                    },
                })
                .collect();
            themes.themes.insert(
                key.clone(),
                Theme {
                    name: Some(key),
                    settings: ThemeSettings {
                        background: Some(srgb(background)),
                        foreground: Some(srgb(foreground)),
                        ..ThemeSettings::default()
                    },
                    scopes,
                    ..Theme::default()
                },
            );
        }
    }
}

fn srgb(value: u32) -> Color {
    let [_, r, g, b] = value.to_be_bytes();
    Color { r, g, b, a: 255 }
}
