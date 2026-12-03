use std::sync::{Arc, Mutex};

use deckcraft_anim::Timeline;
use deckcraft_model::{Presentation, Shape, ShapeKind};
use deckcraft_pdf::PdfOptions;

const MAX_INPUT: usize = 96 * 1024 * 1024;
static INPUT: Mutex<Vec<u8>> = Mutex::new(Vec::new());
static OUTPUT: Mutex<Vec<u8>> = Mutex::new(Vec::new());
static DECK: Mutex<Option<StudyDeck>> = Mutex::new(None);

struct StudyDeck {
    presentation: Presentation,
    slides: Vec<usize>,
    dpi: f64,
}

#[unsafe(no_mangle)]
pub extern "C" fn reserve_input(size: usize) -> *mut u8 {
    if size == 0 || size > MAX_INPUT {
        return std::ptr::null_mut();
    }
    let mut input = INPUT.lock().unwrap();
    input.resize(size, 0);
    input.as_mut_ptr()
}

#[unsafe(no_mangle)]
pub extern "C" fn prepare(opening_state: u32) -> usize {
    let source = std::mem::take(&mut *INPUT.lock().unwrap());
    let converted = convert(&source, opening_state != 0);
    let count = converted.as_ref().map_or(0, |deck| deck.slides.len());
    *DECK.lock().unwrap() = converted;
    count
}

#[unsafe(no_mangle)]
pub extern "C" fn render(start: usize, count: usize) -> usize {
    let mut output = OUTPUT.lock().unwrap();
    *output = Vec::new();
    let deck = DECK.lock().unwrap();
    let Some(deck) = deck.as_ref() else { return 0 };
    let Some(pages) = deck.slides.get(start..start.saturating_add(count)) else { return 0 };
    if pages.is_empty() || count > 12 {
        return 0;
    }
    *output = deckcraft_pdf::export(&deck.presentation, &PdfOptions {
        dpi: deck.dpi,
        slides: Some(pages.to_vec()),
        ..Default::default()
    }).unwrap_or_default();
    output.len()
}

#[unsafe(no_mangle)]
pub extern "C" fn output_pointer() -> *const u8 {
    OUTPUT.lock().unwrap().as_ptr()
}

fn install_fonts() {
    static INSTALLED: std::sync::Once = std::sync::Once::new();
    INSTALLED.call_once(|| {
        for bytes in [
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-sans/LiberationSans-Regular.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-sans/LiberationSans-Bold.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-sans/LiberationSans-Italic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-sans/LiberationSans-BoldItalic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-serif/LiberationSerif-Regular.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-serif/LiberationSerif-Bold.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-serif/LiberationSerif-Italic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/liberation-serif/LiberationSerif-BoldItalic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/carlito/Carlito-Regular.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/carlito/Carlito-Bold.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/carlito/Carlito-Italic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/carlito/Carlito-BoldItalic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/caladea/Caladea-Regular.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/caladea/Caladea-Bold.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/caladea/Caladea-Italic.ttf")).as_slice(),
            include_bytes!(concat!(env!("NN_SLIDE_FONTS"), "/caladea/Caladea-BoldItalic.ttf")).as_slice(),
        ] {
            deckcraft_fonts::FontDb::global().add_font(bytes.to_vec());
        }
    });
}
fn convert(source: &[u8], opening_state: bool) -> Option<StudyDeck> {
    install_fonts();
    let mut deck = if deckcraft_ppt::sniff(source) {
        deckcraft_ppt::import(source).ok()?
    } else {
        deckcraft_pptx::import(source).ok()?
    };
    let (width, height) = (deck.slide_size.width, deck.slide_size.height);
    if deck.slides.len() > 2_000
        || ![width, height].iter().all(|side| side.is_finite() && (10.0..=7_200.0).contains(side))
    {
        return None;
    }
    if opening_state {
        for slide in &mut deck.slides {
            if slide.animations.is_empty() {
                continue;
            }
            let timeline = Timeline::new(slide, width, height);
            keep_opening_shapes(&mut Arc::make_mut(slide).shapes, &timeline);
        }
    }
    let longest = width.max(height);
    // Keep every slide in its original aspect ratio. Long decks use ~1,300 px
    // per slide so annotation, search and scrolling stay usable on an iPad.
    let pixels = if deck.slides.len() > 100 { 1300.0 } else { 1900.0 };
    let slides = deck.slides.iter().enumerate()
        .filter_map(|(i, slide)| (!slide.hidden).then_some(i))
        .collect();
    Some(StudyDeck { presentation: deck, slides, dpi: (pixels * 72.0 / longest).min(180.0) })
}

fn keep_opening_shapes(shapes: &mut Vec<Shape>, timeline: &Timeline) {
    shapes.retain_mut(|shape| {
        if !timeline.state(shape.id, None, 0, 0.0).visible {
            return false;
        }
        if let ShapeKind::Group { children, .. } = &mut shape.kind {
            keep_opening_shapes(children, timeline);
        }
        true
    });
}
