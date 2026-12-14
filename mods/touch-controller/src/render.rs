//! Drawing the controls, and the editor's overlay on top of them.
//!
//! Everything is painted through the hook's `DrawContext` in GUI pixels. What a
//! finger hits is the same rectangle this paints, because both read
//! [`Widget::rect`]; the only measurement this file does not own is text width,
//! which the caller supplies from the game's font.
use crate::model::{ActiveTexture, Kind, Layout, Texture, Widget};
use mod_api::DrawContext;

/// What the frame knows about the fingers.
pub struct View<'a> {
    pub held: &'a [(usize, usize)],
    pub stick: [f32; 2],
    pub stick_target: Option<(usize, usize)>,
    pub opacity: f32,
    /// The widget the editor has selected.
    pub selection: Option<(usize, usize)>,
    /// Whether the editor is open: it outlines widgets the finger cannot see.
    pub editing: bool,
    /// The label one widget draws, already translated.
    pub label: &'a dyn Fn(&Widget) -> String,
    /// How wide a label draws, from the game's font.
    pub measure: &'a dyn Fn(&str) -> f32,
    /// The icon a custom button draws instead of text, if the game knows it.
    pub icon: &'a dyn Fn(&str) -> Option<mod_api::ItemKey>,
}

/// Paints every shown widget, then the editor's outline.
pub fn draw(
    batch: &mut dyn DrawContext,
    layout: &Layout,
    visible: &[(usize, usize)],
    view: &View<'_>,
) {
    let [width, height] = batch.size();
    if width <= 0.0 || height <= 0.0 {
        return;
    }
    let aspect = width / height;
    let (normal_sprite, active_sprite) = layout.options.sprites();
    for at in visible {
        let Some(widget) = layout.widget(*at) else {
            continue;
        };
        let rect = widget.rect(aspect);
        let x = rect[0] * width;
        let y = rect[1] * height;
        let size = rect[3] * height;
        if size < 1.0 {
            continue;
        }
        let held = view.held.contains(at);
        let opacity = (widget.opacity * view.opacity).clamp(0.05, 1.0);
        let alpha = |argb: u32| -> u32 {
            let a = ((argb >> 24) & 0xff) as f32 * opacity;
            (a.clamp(0.0, 255.0) as u32) << 24 | (argb & 0x00ff_ffff)
        };
        match widget.texture {
            Texture::Empty => {}
            Texture::Fill {
                background,
                border,
                border_width,
            } => {
                batch.fill([x, y, size, size], alpha(background));
                let width_px = border_width.clamp(0.0, 6.0);
                if width_px > 0.0 {
                    let color = alpha(if held { 0xFFFF_FFFF } else { border });
                    batch.fill([x, y, size, width_px], color);
                    batch.fill([x, y + size - width_px, size, width_px], color);
                    batch.fill([x, y, width_px, size], color);
                    batch.fill([x + size - width_px, y, width_px, size], color);
                }
            }
            Texture::Sprite => {
                let sprite = match (held, widget.active) {
                    (true, ActiveTexture::Switch) => active_sprite,
                    (true, ActiveTexture::Gray) => normal_sprite,
                    _ => normal_sprite,
                };
                let drawn = batch.sprite(sprite, [0.0, 0.0, 200.0, 20.0], [x, y, size, size], None);
                if !drawn {
                    // No sprite in this resource pack: a plain plate reads the same.
                    batch.fill([x, y, size, size], alpha(0x6600_0000));
                    batch.fill([x, y, size, 1.0], alpha(0x99FF_FFFF));
                }
                if held && widget.active == ActiveTexture::Gray {
                    batch.fill([x, y, size, size], alpha(0x33FF_FFFF));
                }
            }
        }
        match widget.kind {
            Kind::Joystick | Kind::Dpad => {
                draw_stick(batch, widget, x, y, size, view, alpha);
            }
            _ => {
                let icon = if widget.item.is_empty() {
                    None
                } else {
                    (view.icon)(&widget.item)
                };
                if let Some(item) = icon {
                    let inner = size * 0.62;
                    batch.item(item, [x + (size - inner) / 2.0, y + (size - inner) / 2.0], inner);
                } else {
                    let text = (view.label)(widget);
                    if !text.is_empty() {
                        let text_width = (view.measure)(&text);
                        batch.text(
                            &text,
                            [x + (size - text_width) / 2.0, y + size / 2.0 - 4.0],
                            alpha(widget.text_color),
                            true,
                        );
                    }
                }
            }
        }
        if view.editing && view.selection == Some(*at) {
            let color = 0xFFFF_CC00;
            batch.fill([x - 1.0, y - 1.0, size + 2.0, 1.0], color);
            batch.fill([x - 1.0, y + size, size + 2.0, 1.0], color);
            batch.fill([x - 1.0, y - 1.0, 1.0, size + 2.0], color);
            batch.fill([x + size, y - 1.0, 1.0, size + 2.0], color);
        }
    }
}

fn draw_stick(
    batch: &mut dyn DrawContext,
    widget: &Widget,
    x: f32,
    y: f32,
    size: f32,
    view: &View<'_>,
    alpha: impl Fn(u32) -> u32,
) {
    let radius = size / 2.0;
    let (cx, cy) = (x + radius, y + radius);
    disc(batch, cx, cy, radius, alpha(0x4000_0000));
    disc(batch, cx, cy, radius * 0.94, alpha(0x14FF_FFFF));
    let active = view.stick_target.is_some();
    if widget.kind == Kind::Joystick {
        let knob = (radius * widget.knob).max(2.0);
        let kx = cx + view.stick[1] * radius * 0.55;
        let ky = cy - view.stick[0] * radius * 0.55;
        disc(
            batch,
            kx,
            ky,
            knob,
            alpha(if active { 0x99FF_FFFF } else { 0x66FF_FFFF }),
        );
        return;
    }
    // A D-pad: four wedges, lit while their direction is held.
    let wedge = radius * 0.52;
    for (forward, strafe) in [(1.0, 0.0), (-1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
        let lit = if forward > 0.0 {
            view.stick[0] > 0.0
        } else if forward < 0.0 {
            view.stick[0] < 0.0
        } else if strafe > 0.0 {
            view.stick[1] > 0.0
        } else {
            view.stick[1] < 0.0
        };
        let dx = strafe * radius * 0.48;
        let dy = -forward * radius * 0.48;
        let color = if lit { 0x99FF_FFFF } else { 0x44FF_FFFF };
        batch.fill(
            [cx + dx - wedge / 2.0, cy + dy - wedge / 2.0, wedge, wedge],
            alpha(color),
        );
    }
    if widget.extra.mode != crate::model::ExtraMode::None {
        disc(
            batch,
            cx,
            cy,
            radius * 0.22,
            alpha(if view.held.contains(&(0, 0)) { 0x99FF_FFFF } else { 0x66FF_FFFF }),
        );
    }
}

/// A filled circle, as horizontal strips: the GUI batch draws rectangles only.
fn disc(batch: &mut dyn DrawContext, cx: f32, cy: f32, radius: f32, argb: u32) {
    const STRIPS: usize = 16;
    if radius <= 0.0 {
        return;
    }
    let step = 2.0 * radius / STRIPS as f32;
    for strip in 0..STRIPS {
        let t = -1.0 + (strip as f32 + 0.5) * 2.0 / STRIPS as f32;
        let half = radius * (1.0 - t * t).max(0.0).sqrt();
        if half <= 0.0 {
            continue;
        }
        batch.fill(
            [cx - half, cy + radius * t - step * 0.5, half * 2.0, step + 0.5],
            argb,
        );
    }
}
