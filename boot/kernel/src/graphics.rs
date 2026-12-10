//! Native graphical boot orchestration.
//!
//! The BIOS selects a linear VBE mode. The supervisor validates that descriptor,
//! maps only its pages into a ring-3 compositor, and feeds the build-validated
//! Agel vector stream one bounded record at a time. It never draws pixels.

use crate::arch;
use crate::console;
use crate::kprint;
use crate::native_session::{replay as replay_workspace, request as evaluator_request};
#[cfg(target_arch = "x86_64")]
use crate::recovery::{slot_name, Admission, KernelRecovery};
use crate::recovery::{BootPlan, LiveRecovery};
use crate::service::InputEvent;

/// Kernel slots need the BIOS stage: a board has none, and the selector's
/// place in the workshop stays empty.
#[cfg(not(target_arch = "x86_64"))]
#[allow(dead_code)]
struct KernelRecovery;
use crate::memory::PAGE;
use crate::native::{
    EFFECT_BYTES, LOOK_BYTES, LOOK_COLUMNS, LOOK_LINE_BYTES, LOOK_ROWS, LOOK_SHADES_OFFSET,
};
use crate::process::{EBADF, EBUSY, EINVAL, ENOMEM, ENOSPC};
use crate::service::{ServiceDomain, ServiceKind};
use crate::workspace::Workspace;
use crate::world::{shared, Stop, PAYLOAD_BYTES, RECORD_BYTES};
use core::fmt::Write;

#[cfg(target_arch = "x86_64")]
const BOOT_GRAPHICS_MARKER: *const u32 = 0x6ff0 as *const u32;
#[cfg(target_arch = "x86_64")]
const MODE_INFO: usize = 0x7000;
#[cfg(target_arch = "x86_64")]
const BOOT_GRAPHICS_MAGIC: u32 = 0xa6e1_0fb0;
const MAX_FRAMEBUFFER_BYTES: u64 = 16 * 1024 * 1024;
const STREAM_HEADER_BYTES: usize = 16;
const STREAM_MAGIC: &[u8; 4] = b"AGV1";
const VECTOR_STREAM: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/native-desktop.agv"));
const MAX_SCENE_COMMANDS: usize = 224;
const INPUT_BYTES: usize = 4104;
/// The self-documenting command postcard. It must fit one status line, and a
/// longer postcard is a build error rather than a silently truncated `:help`.
const HELP_POSTCARD: &[u8] = b"click the desktop or :workbench | a sentence summons the agent | :load NAME :play/:drive N | :preview FORM :promote :discard | :cell :run :show :cells :save | :exec NAME :close :min/max N | :fs-ls :fs-format | :rollback :shutdown";
const _: () = assert!(HELP_POSTCARD.len() <= PAYLOAD_BYTES);
const DISPLAY_LINE_BYTES: usize = 26;

/// The faces the compositor was given, by slot: regular sans, medium sans,
/// mono. The supervisor lays text out from their metrics.
const FACE_COUNT: usize = shared::SPRITE_SLOT;
static mut FACES: [crate::assets::Face; FACE_COUNT] = [crate::assets::Face::EMPTY; FACE_COUNT];
const FACE_NAMES: [&[u8]; FACE_COUNT] = [b"fira-sans", b"fira-sans-medium", b"fira-mono"];
const SPRITE_SHEET: &[u8] = b"sprites";
/// Sprite ids in the sheet `scripts/build-sprites.py` draws.
const SPRITE_CURSOR: u32 = 0;
const SPRITE_CLOSE: u32 = 10;
const SPRITE_MAXIMIZE: u32 = 9;
const SPRITE_MINIMIZE: u32 = 8;
const SPRITE_COUNT: u32 = 12;
const SPRITE_SIZE: u32 = 32;
pub const FACE_SANS: u32 = 0;
pub const FACE_SANS_MEDIUM: u32 = 1;
pub const FACE_MONO: u32 = 2;

fn faces() -> &'static [crate::assets::Face; FACE_COUNT] {
    // Safety: the supervisor is single-threaded; the faces are written once
    // at boot before any layout reads them.
    unsafe { &*core::ptr::addr_of!(FACES) }
}

/// Map every face and the sprite sheet into `compositor` and remember the
/// faces' metrics. An absent or broken asset is a boot failure: the
/// desktop's text is set in the faces and its icons drawn from the sheet.
fn load_assets(
    machine: &mut arch::Machine,
    storage: &mut ServiceDomain,
    compositor: &mut arch::Domain,
) {
    for (slot, name) in FACE_NAMES.iter().enumerate() {
        match crate::assets::load_face(machine, storage, compositor, name, slot) {
            Ok(face) => {
                // Safety: as in `faces`.
                unsafe { (*core::ptr::addr_of_mut!(FACES))[slot] = face };
                kprint!(
                    "assets: {} {} sizes, {} bytes\n",
                    core::str::from_utf8(name).unwrap_or("?"),
                    face.size_count,
                    face.bytes
                );
            }
            Err(reason) => {
                kprint!(
                    "assets: {} unavailable: {reason}\n",
                    core::str::from_utf8(name).unwrap_or("?")
                );
                failed("a font atlas the desktop needs is missing from the asset region");
            }
        }
    }
    if let Err(reason) = machine.prepare_canvases(compositor) {
        kprint!("canvases unavailable: {reason}\n");
        failed("the compositor's canvas slots could not be built");
    }
    match crate::assets::load_sprites(machine, storage, compositor, SPRITE_SHEET) {
        Ok(count) => kprint!("assets: sprites {count} sprites\n"),
        Err(reason) => {
            kprint!("assets: sprites unavailable: {reason}\n");
            failed("the sprite sheet the desktop needs is missing from the asset region");
        }
    }
}

/// A sprite from the sheet at (x, y), in its own colours when `tint` is
/// zero.
fn sprite_record(x: u32, y: u32, index: u32, tint: u32) -> [u8; RECORD_BYTES] {
    let mut record = [0; RECORD_BYTES];
    for (field, word) in [9, x, y, index, tint, 255].iter().enumerate() {
        put_u32(&mut record, field, *word);
    }
    record
}

/// The width of `text` in `face` at `size`, for layout.
fn measure(face: u32, size: u32, text: &[u8]) -> u32 {
    faces()
        .get(face as usize)
        .map_or(0, |face| face.measure(size as u16, text))
}

/// One line's advance in `face` at `size`.
fn line_height(face: u32, size: u32) -> u32 {
    faces().get(face as usize).map_or(size + size / 4, |face| {
        face.line_height(size as u16).max(size)
    })
}

/// Where a line box of `height` puts a label's top so its baseline sits
/// centred: half the space the ascent leaves.
fn centred_top(face: u32, size: u32, top: u32, height: u32) -> u32 {
    let ascent = faces()
        .get(face as usize)
        .map_or(size, |face| face.ascent(size as u16).max(1));
    top + height.saturating_sub(ascent + size / 4) / 2
}

/// A text record set in a font face: anti-aliased, blended, at most 28 bytes.
fn label_record(
    x: u32,
    y: u32,
    face: u32,
    size: u32,
    color: u32,
    text: &[u8],
) -> [u8; RECORD_BYTES] {
    let mut record = [0; RECORD_BYTES];
    put_u32(&mut record, 0, 6);
    put_u32(&mut record, 1, x);
    put_u32(&mut record, 2, y);
    put_u32(&mut record, 3, face);
    put_u32(&mut record, 4, size);
    put_u32(&mut record, 5, color);
    put_u32(&mut record, 6, 255);
    let length = text.len().min(28);
    put_u32(&mut record, 8, length as u32);
    record[36..36 + length].copy_from_slice(&text[..length]);
    record
}

/// An opaque rectangle with square corners.
fn rect_record(x: u32, y: u32, width: u32, height: u32, color: u32) -> [u8; RECORD_BYTES] {
    let mut record = [0; RECORD_BYTES];
    for (index, word) in [2, x, y, width, height, 0, color].iter().enumerate() {
        put_u32(&mut record, index, *word);
    }
    record
}

/// A rounded box blended over what is below it.
fn surface_record(
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    radius: u32,
    color: u32,
    alpha: u32,
) -> [u8; RECORD_BYTES] {
    let mut record = [0; RECORD_BYTES];
    for (index, word) in [7, x, y, width, height, radius, color, alpha]
        .iter()
        .enumerate()
    {
        put_u32(&mut record, index, *word);
    }
    record
}

const VIOLET: [u32; 3] = [0xe7_9c_fe, 0xcf_7d_ff, 0xe7_9c_fe];
const CYAN: [u32; 3] = [0x63_d0_df, 0x3e_88_ff, 0x63_d0_df];
const AMBER: [u32; 3] = [0xff_ad_00, 0xfe_db_40, 0xff_ad_00];

#[derive(Clone, Copy)]
struct Scene {
    accent: u8,
    workspace: u8,
    title: [u8; 28],
    title_len: u8,
    rectangles: [[u32; 7]; 12],
    rectangle_count: usize,
    previewing: bool,
    inspector: Option<StatusLine>,
    pointer: Option<(u32, u32)>,
    /// What processes wrote, shown in the workshop window.
    terminal: Terminal,
    /// The clock driver's last answer, for the panel.
    clock: Option<Clock>,
    /// What the pointer is over, for the surface under it to say so.
    hover: Hover,
    /// The Applications launcher, when open: the program table's names.
    launcher: Option<Launcher>,
    /// Windows processes asked for, kept after their process ended until
    /// closed; drawn after the workshop and under the launcher.
    windows: [Option<Window>; crate::world::process::WINDOWS],
    /// The window keys go to, while a live process owns it.
    focus: Option<u8>,
    /// The windows back to front: every slot once, the front last.
    order: [u8; crate::world::process::WINDOWS],
    /// A window being moved by its header: the slot, and where in the
    /// window the pointer took hold.
    drag: Option<Drag>,
    /// The window whose content took a press, until the button is released:
    /// motion and the release are its.
    grab: Option<u8>,
    /// The control under a held button, drawn pressed until the release.
    pressed: Hover,
    /// A window being resized by its corner.
    resize: Option<u8>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Drag {
    slot: u8,
    dx: i32,
    dy: i32,
}

/// Bring `slot` to the front of the order.
fn raise(order: &mut [u8; crate::world::process::WINDOWS], slot: u8) {
    if let Some(at) = order.iter().position(|entry| *entry == slot) {
        order[at..].rotate_left(1);
    }
}

const WINDOW_HEADER: u32 = 40;
const WINDOW_RADIUS: u32 = 8;
const WINDOW_SHADOW: u32 = 32;
/// The one-pixel lighter edge around a window and the launcher.
const OUTLINE: u32 = 0x3d_3d_3d;

/// A window a process asked for: its content box on the screen (the
/// header sits above it), its title, and the records the supervisor
/// accepted into it, kept relative to the content so the desktop repaints
/// them with everything else.
#[derive(Clone, Copy)]
struct Window {
    /// Which of the scene's windows this is.
    slot: u8,
    title: [u8; 28],
    title_len: u8,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    records: [[u8; RECORD_BYTES]; crate::world::process::WINDOW_RECORDS],
    count: u8,
    /// The process slot that may draw into it, while its process runs.
    owner: Option<u8>,
    /// Presses in the content and keys while focused, oldest first,
    /// waiting for the owner's `EVENT`; the oldest is dropped when full.
    events: [u64; crate::world::process::WINDOW_EVENTS],
    event_head: u8,
    event_count: u8,
    /// Minimized: kept, not painted, a pill in the panel.
    hidden: bool,
    /// The box a maximized window returns to.
    restore: Option<(u32, u32, u32, u32)>,
    /// The canvas's width and height, while its owner's pages are aliased
    /// into the compositor.
    canvas: Option<(u32, u32)>,
}

/// Where the panel's pills for minimized windows start, and their height.
const PILL_X: u32 = 380;
const PILL_Y: u32 = 6;
const PILL_HEIGHT: u32 = 28;
/// The corner a resize takes hold of: this many pixels inside the content.
const CORNER: u32 = 16;

impl Window {
    /// The header's three controls, left to right: minimize, maximize,
    /// close; each a sprite in a square.
    fn control_bounds(&self, control: u8) -> (u32, u32, u32, u32) {
        (
            self.x + self.width - 40 - 32 * u32::from(control),
            self.y - WINDOW_HEADER + 4,
            SPRITE_SIZE,
            SPRITE_SIZE,
        )
    }

    /// The bottom-right corner of the content, for a resize.
    fn corner_bounds(&self) -> (u32, u32, u32, u32) {
        (
            self.x + self.width - CORNER,
            self.y + self.height - CORNER,
            CORNER,
            CORNER,
        )
    }

    /// The pill a minimized window shows in the panel: its left edge and
    /// width, given the pills before it.
    fn pill_width(&self) -> u32 {
        measure(FACE_SANS, 14, self.title()) + 24
    }

    /// Tell the owner the content's size.
    fn announce_size(&mut self) {
        if self.listens() {
            self.queue(
                crate::world::process::EVENT_RESIZE
                    | (u64::from(self.width) << 32)
                    | (u64::from(self.height) << 16),
            );
        }
    }

    /// Queue an event for the owner; a full queue loses its oldest.
    fn queue(&mut self, event: u64) {
        let capacity = self.events.len();
        if usize::from(self.event_count) == capacity {
            self.event_head = ((usize::from(self.event_head) + 1) % capacity) as u8;
            self.event_count -= 1;
        }
        let at = (usize::from(self.event_head) + usize::from(self.event_count)) % capacity;
        self.events[at] = event;
        self.event_count += 1;
    }

    /// Motion is coalesced: a motion behind another motion replaces it,
    /// so a slow reader sees where the pointer is, not where it was.
    fn queue_motion(&mut self, event: u64) {
        if self.event_count > 0 {
            let capacity = self.events.len();
            let last =
                (usize::from(self.event_head) + usize::from(self.event_count) - 1) % capacity;
            if self.events[last] & (0xff << 56) == crate::world::process::EVENT_MOTION {
                self.events[last] = event;
                return;
            }
        }
        self.queue(event);
    }

    /// A content coordinate of the pointer at (px, py), which may lie
    /// outside the content while the button is held: clamped to sixteen
    /// bits and packed like a press.
    fn packed_position(&self, px: u32, py: u32) -> u64 {
        let x = i64::from(px) - i64::from(self.x);
        let y = i64::from(py) - i64::from(self.y);
        ((x.clamp(0, 0xffff) as u64) << 32) | ((y.clamp(0, 0xffff) as u64) << 16)
    }

    fn take(&mut self) -> Option<u64> {
        if self.event_count == 0 {
            return None;
        }
        let event = self.events[usize::from(self.event_head)];
        self.event_head = ((usize::from(self.event_head) + 1) % self.events.len()) as u8;
        self.event_count -= 1;
        Some(event)
    }

    /// Whether a live process may receive events here.
    fn listens(&self) -> bool {
        self.owner.is_some()
    }

    /// The box the window occupies: header and content.
    fn outer(&self) -> (u32, u32, u32, u32) {
        (
            self.x,
            self.y - WINDOW_HEADER,
            self.width,
            self.height + WINDOW_HEADER,
        )
    }

    /// The close control at the header's right.
    fn title(&self) -> &[u8] {
        &self.title[..usize::from(self.title_len)]
    }

    /// Whether a process may draw `record` here: one of the operations a
    /// window admits, lying wholly inside the content. Colours are 24-bit,
    /// alphas at most 255, as the compositor requires, so a refused record
    /// never reaches it.
    fn permits(&self, record: &[u8; RECORD_BYTES]) -> bool {
        let word = |index: usize| record_u32(record, index);
        let colour = |value: u32| value <= 0xff_ff_ff;
        let inside = |x: u32, y: u32, width: u32, height: u32| {
            width > 0
                && height > 0
                && x.checked_add(width)
                    .is_some_and(|right| right <= self.width)
                && y.checked_add(height)
                    .is_some_and(|bottom| bottom <= self.height)
        };
        let (x, y) = (word(1), word(2));
        match word(0) {
            2 | 3 | 7 => {
                let (width, height, radius) = (word(3), word(4), word(5));
                let second = match word(0) {
                    2 => colour(word(6)),
                    3 => colour(word(6)) && colour(word(7)),
                    _ => colour(word(6)) && word(7) <= 255,
                };
                inside(x, y, width, height) && radius <= width.min(height) / 2 && second
            }
            4 => {
                let (rx, ry) = (word(3), word(4));
                rx > 0
                    && ry > 0
                    && x >= rx
                    && y >= ry
                    && inside(x - rx, y - ry, 2 * rx, 2 * ry)
                    && colour(word(5))
            }
            6 => {
                let (face, size, length) = (word(3), word(4), word(8) as usize);
                face < FACE_COUNT as u32
                    && (1..=64).contains(&size)
                    && colour(word(5))
                    && word(6) <= 255
                    && length <= 28
                    && inside(
                        x,
                        y,
                        measure(face, size, &record[36..36 + length]).max(1),
                        line_height(face, size),
                    )
            }
            9 => {
                word(3) < SPRITE_COUNT
                    && colour(word(4))
                    && word(5) <= 255
                    && inside(x, y, SPRITE_SIZE, SPRITE_SIZE)
            }
            // A blit of the canvas, scaled, wholly inside the content; the
            // window's slot is written into the record when it is drawn.
            11 => {
                let scale = word(3);
                self.canvas.is_some_and(|(width, height)| {
                    (1..=4).contains(&scale) && inside(x, y, width * scale, height * scale)
                })
            }
            _ => false,
        }
    }
}

/// A window's records for the frame: its shadow when asked, its surface
/// and header, the title, the close control, then what the process drew,
/// moved to the content's origin.
fn window_records(
    frame: &mut Frame,
    window: &Window,
    hover: Hover,
    shadow: bool,
) -> Result<(), &'static str> {
    let (x, y, width, height) = window.outer();
    if shadow {
        let mut record = [0; RECORD_BYTES];
        for (field, word) in [8, x, y, width, height, WINDOW_RADIUS, WINDOW_SHADOW, 170]
            .iter()
            .enumerate()
        {
            put_u32(&mut record, field, *word);
        }
        frame.push(record)?;
    }
    // The edge: a lighter box one pixel larger, under the surface, kept
    // on the screen for a window at its edge.
    let left = x.saturating_sub(1);
    let top = y.saturating_sub(1);
    let right = (x + width + 1).min(crate::world::SCENE_WIDTH);
    let bottom = (y + height + 1).min(crate::world::SCENE_HEIGHT);
    frame.push(surface_record(
        left,
        top,
        right - left,
        bottom - top,
        WINDOW_RADIUS + 1,
        OUTLINE,
        255,
    ))?;
    frame.push(surface_record(
        x,
        y,
        width,
        height,
        WINDOW_RADIUS,
        0x1b_1b_1b,
        255,
    ))?;
    frame.push(surface_record(
        x,
        y,
        width,
        WINDOW_HEADER,
        WINDOW_RADIUS,
        0x26_26_26,
        255,
    ))?;
    frame.push(rect_record(
        x,
        y + WINDOW_RADIUS,
        width,
        WINDOW_HEADER - WINDOW_RADIUS,
        0x26_26_26,
    ))?;
    let title_width = measure(FACE_SANS_MEDIUM, 16, window.title());
    frame.push(label_record(
        x + width.saturating_sub(title_width) / 2,
        centred_top(FACE_SANS_MEDIUM, 16, y, WINDOW_HEADER),
        FACE_SANS_MEDIUM,
        16,
        0xde_de_de,
        window.title(),
    ))?;
    // The controls: minimize, maximize, close, the hovered one lit.
    let slot = window.slot;
    let controls = [
        (0, SPRITE_CLOSE, Hover::WindowClose(slot)),
        (1, SPRITE_MAXIMIZE, Hover::WindowMaximize(slot)),
        (2, SPRITE_MINIMIZE, Hover::WindowMinimize(slot)),
    ];
    for (control, sprite, lit) in controls {
        let (cx, cy, _, _) = window.control_bounds(control);
        let hovered = hover == lit;
        if hovered {
            frame.push(surface_record(
                cx,
                cy,
                SPRITE_SIZE,
                SPRITE_SIZE,
                16,
                0xff_ff_ff,
                40,
            ))?;
        }
        frame.push(sprite_record(
            cx,
            cy,
            sprite,
            if hovered { 0xde_de_de } else { 0x9e_9e_9e },
        ))?;
    }
    // What the process drew, where it still fits: a window made smaller
    // keeps its records, and shows those inside its content.
    for record in &window.records[..usize::from(window.count)] {
        if !window.permits(record) {
            continue;
        }
        let mut moved = *record;
        put_u32(&mut moved, 1, record_u32(record, 1) + window.x);
        put_u32(&mut moved, 2, record_u32(record, 2) + window.y);
        if record_u32(record, 0) == 11 {
            put_u32(&mut moved, 4, u32::from(window.slot));
        }
        frame.push(moved)?;
    }
    Ok(())
}

/// The desktop as a process sees it through `WINDOW` and `DRAW`: the
/// windows of the scene, painted as they change. What a process may draw
/// is decided here and nowhere else.
struct Desk<'a, 'b> {
    compositor: &'a mut arch::Domain,
    inputs: Option<&'a mut Inputs<'b>>,
    windows: &'a mut [Option<Window>; crate::world::process::WINDOWS],
    focus: &'a mut Option<u8>,
    order: &'a mut [u8; crate::world::process::WINDOWS],
    pointer: Option<(u32, u32)>,
}

impl Desk<'_, '_> {
    /// Repaint one window where it is: with its shadow when it is new,
    /// otherwise only its box, so the shadow is never blended twice.
    fn paint(&mut self, slot: usize, shadow: bool) {
        let Some(window) = self.windows[slot] else {
            return;
        };
        let mut frame = Frame::empty();
        if window_records(&mut frame, &window, Hover::Nothing, shadow).is_err() {
            return;
        }
        let (x, y, width, height) = window.outer();
        let region = if shadow {
            (
                x.saturating_sub(WINDOW_SHADOW),
                y.saturating_sub(WINDOW_SHADOW),
                width + 2 * WINDOW_SHADOW,
                height + 2 * WINDOW_SHADOW,
            )
        } else {
            (x, y, width, height)
        };
        if let Some((px, py)) = self.pointer {
            let _ = frame.push(sprite_record(px, py, SPRITE_CURSOR, 0));
        }
        let _ = render_region(self.compositor, self.inputs.as_deref_mut(), &frame, region);
    }

    /// Repaint only a window's canvas, inside its content: what a game
    /// asks for fifty times a second, without the surface under it.
    fn paint_blit(&mut self, slot: usize) {
        let Some(window) = self.windows[slot] else {
            return;
        };
        let record = window.records[0];
        if !window.permits(&record) {
            return;
        }
        let mut frame = Frame::empty();
        let mut moved = record;
        put_u32(&mut moved, 1, record_u32(&record, 1) + window.x);
        put_u32(&mut moved, 2, record_u32(&record, 2) + window.y);
        put_u32(&mut moved, 4, u32::from(window.slot));
        if frame.push(moved).is_err() {
            return;
        }
        if let Some((px, py)) = self.pointer {
            let _ = frame.push(sprite_record(px, py, SPRITE_CURSOR, 0));
        }
        let _ = render_region(
            self.compositor,
            self.inputs.as_deref_mut(),
            &frame,
            (window.x, window.y, window.width, window.height),
        );
    }
}

impl crate::process::Display for Desk<'_, '_> {
    #[inline(never)]
    fn open(&mut self, owner: usize, width: u32, height: u32, title: &[u8]) -> i64 {
        use crate::world::process::{WINDOW_MAX, WINDOW_MIN};
        if width < WINDOW_MIN.0
            || height < WINDOW_MIN.1
            || width > WINDOW_MAX.0
            || height > WINDOW_MAX.1
        {
            return -EINVAL;
        }
        if self
            .windows
            .iter()
            .flatten()
            .any(|window| window.owner == Some(owner as u8))
        {
            return -EBUSY;
        }
        let Some(slot) = self.windows.iter().position(Option::is_none) else {
            return -EBUSY;
        };
        // Cascaded from the workshop's upper left, kept on the screen.
        let step = 64 * slot as u32;
        let x = (560 + step).min(crate::world::SCENE_WIDTH - width - WINDOW_SHADOW);
        let y = (120 + WINDOW_HEADER + step)
            .min(crate::world::SCENE_DRAWABLE_HEIGHT - height - WINDOW_SHADOW)
            .max(WINDOW_HEADER + 48);
        let mut window = Window {
            slot: slot as u8,
            title: [0; 28],
            title_len: title.len().min(28) as u8,
            x,
            y,
            width,
            height,
            records: [[0; RECORD_BYTES]; crate::world::process::WINDOW_RECORDS],
            count: 0,
            owner: Some(owner as u8),
            events: [0; crate::world::process::WINDOW_EVENTS],
            event_head: 0,
            event_count: 0,
            hidden: false,
            restore: None,
            canvas: None,
        };
        window.title[..usize::from(window.title_len)]
            .copy_from_slice(&title[..usize::from(window.title_len)]);
        self.windows[slot] = Some(window);
        // A new window is in front and has the keyboard.
        raise(self.order, slot as u8);
        *self.focus = Some(slot as u8);
        self.paint(slot, true);
        slot as i64
    }

    fn draw(
        &mut self,
        owner: usize,
        window: u64,
        flags: u64,
        records: &[[u8; RECORD_BYTES]],
    ) -> i64 {
        let slot = window as usize;
        let Some(Some(target)) = self.windows.get_mut(slot) else {
            return -EBADF;
        };
        if target.owner != Some(owner as u8) {
            return -EBADF;
        }
        if records.iter().any(|record| !target.permits(record)) {
            return -EINVAL;
        }
        let kept = if flags & crate::world::process::DRAW_CLEAR != 0 {
            0
        } else {
            usize::from(target.count)
        };
        if kept + records.len() > target.records.len() {
            return -ENOSPC;
        }
        target.records[kept..kept + records.len()].copy_from_slice(records);
        target.count = (kept + records.len()) as u8;
        // A canvas frame alone, on the window in front: only the blit is
        // painted, so no moment shows the window's surface without its
        // picture between two of the frames a game draws.
        let blit_only = target.canvas.is_some()
            && !target.hidden
            && target.count == 1
            && record_u32(&target.records[0], 0) == 11
            && self.order.last() == Some(&(slot as u8));
        if blit_only {
            self.paint_blit(slot);
        } else {
            self.paint(slot, false);
        }
        i64::from(self.windows[slot].map_or(0, |window| window.count))
    }

    fn event(&mut self, owner: usize, window: u64) -> Result<Option<u64>, i64> {
        match self.windows.get_mut(window as usize) {
            Some(Some(target)) if target.owner == Some(owner as u8) => Ok(target.take()),
            _ => Err(EBADF),
        }
    }

    fn canvas(
        &mut self,
        owner: usize,
        window: u64,
        width: u32,
        height: u32,
        frames: &[u64],
    ) -> i64 {
        use crate::world::process::{CANVAS_BYTES, CANVAS_MAX};
        let slot = window as usize;
        let Some(Some(target)) = self.windows.get_mut(slot) else {
            return -EBADF;
        };
        if target.owner != Some(owner as u8) {
            return -EBADF;
        }
        if target.canvas.is_some() {
            return -EBUSY;
        }
        if width > CANVAS_MAX.0
            || height > CANVAS_MAX.1
            || frames.len() as u64 != (u64::from(width) * u64::from(height) * 4).div_ceil(PAGE)
        {
            return -EINVAL;
        }
        let base = arch::CANVAS_BASE + slot as u64 * CANVAS_BYTES;
        for (page, frame) in frames.iter().enumerate() {
            if self
                .compositor
                .alias(base + page as u64 * PAGE, *frame)
                .is_err()
            {
                for undo in 0..page {
                    self.compositor.unmap(base + undo as u64 * PAGE);
                }
                return -ENOMEM;
            }
        }
        let core = self.compositor.core();
        core.write_shared(shared::CANVAS_WORDS + 2 * slot, base);
        core.write_shared(
            shared::CANVAS_WORDS + 2 * slot + 1,
            (u64::from(width) << 16) | u64::from(height),
        );
        target.canvas = Some((width, height));
        // Safety: a single supervisor; the table is read only while the
        // window keeps this canvas.
        unsafe {
            let table = &mut *core::ptr::addr_of_mut!(CANVAS_FRAMES);
            table[slot][..frames.len()].copy_from_slice(frames);
        }
        0
    }

    fn release(&mut self, owner: usize) {
        for window in self.windows.iter_mut().flatten() {
            if window.owner == Some(owner as u8) {
                window.owner = None;
                drop_canvas(self.compositor, window);
            }
        }
    }
}

/// The frames of each window's canvas, by slot, for the observation the
/// play loop takes: the process's pages, identity-mapped for the kernel like
/// every pool frame, valid while the window's `canvas` is set.
const CANVAS_PAGES: usize = (crate::world::process::CANVAS_BYTES / PAGE) as usize;
static mut CANVAS_FRAMES: [[u64; CANVAS_PAGES]; crate::world::process::WINDOWS] =
    [[0; CANVAS_PAGES]; crate::world::process::WINDOWS];

/// What the language may look at: the played window's canvas as a grid of
/// shades, one pixel sampled at each cell's centre, and the program's last
/// console line, in the layout `native::LOOK_*` describes.
#[inline(never)]
fn observe(window: &Window, terminal: &Terminal, out: &mut [u8; LOOK_BYTES]) {
    out.fill(0);
    let length = usize::from(terminal.last_length);
    out[0] = length as u8;
    out[1..1 + length].copy_from_slice(&terminal.last[..length]);
    let Some((width, height)) = window.canvas else {
        return;
    };
    // Safety: the supervisor's table, read while the window keeps its canvas
    // and the process its pages.
    let frames = unsafe { &(*core::ptr::addr_of!(CANVAS_FRAMES))[usize::from(window.slot)] };
    let (width, height) = (width as usize, height as usize);
    for row in 0..LOOK_ROWS {
        for column in 0..LOOK_COLUMNS {
            let x = (2 * column * width + width) / (2 * LOOK_COLUMNS);
            let y = (2 * row * height + height) / (2 * LOOK_ROWS);
            let offset = (y * width + x) * 4;
            let frame = frames[offset / PAGE as usize];
            if frame == 0 {
                continue;
            }
            // Safety: a pool frame the process owns, identity-mapped, and the
            // offset is inside the canvas the process asked for.
            let pixel = unsafe {
                ((frame as usize + offset % PAGE as usize) as *const u32).read_volatile()
            };
            let (r, g, b) = ((pixel >> 16) & 0xff, (pixel >> 8) & 0xff, pixel & 0xff);
            out[LOOK_SHADES_OFFSET + row * LOOK_COLUMNS + column] =
                ((r * 77 + g * 150 + b * 29) >> 8) as u8;
        }
    }
}

/// The keys the play loop can hold, by the names the language uses: the
/// set-1 scan code, whether it is extended, and the character it means when
/// it means one. What the window sees is what a keyboard would have sent.
const PLAY_KEYS: &[(&[u8], u8, bool, Option<u8>)] = &[
    (b"up", 0x48, true, None),
    (b"down", 0x50, true, None),
    (b"left", 0x4b, true, None),
    (b"right", 0x4d, true, None),
    (b"ctrl", 0x1d, false, None),
    (b"alt", 0x38, false, None),
    (b"shift", 0x2a, false, None),
    (b"space", 0x39, false, Some(b' ')),
    (b"comma", 0x33, false, Some(b',')),
    (b"period", 0x34, false, Some(b'.')),
    (b"enter", 0x1c, false, Some(b'\n')),
    (b"escape", 0x01, false, Some(27)),
    (b"tab", 0x0f, false, Some(b'\t')),
    (b"p", 0x19, false, Some(b'p')),
    (b"y", 0x15, false, Some(b'y')),
    (b"n", 0x31, false, Some(b'n')),
];
const PLAY_KEYS_HELD: usize = 4;

#[inline(never)]
fn play_key(name: &[u8]) -> Option<usize> {
    PLAY_KEYS.iter().position(|(key, ..)| *key == name)
}

#[inline(never)]
fn inject(window: &mut Window, key: usize, pressed: bool) {
    use crate::world::process::{EVENT_KEY, EVENT_KEY_DOWN, EVENT_KEY_UP};
    let (_, code, extended, byte) = PLAY_KEYS[key];
    let kind = if pressed {
        EVENT_KEY_DOWN
    } else {
        EVENT_KEY_UP
    };
    window.queue(kind | (u64::from(extended) << 8) | u64::from(code));
    if let (true, Some(byte)) = (pressed, byte) {
        window.queue(EVENT_KEY | u64::from(byte));
    }
}

/// The keys an evaluated form names: symbols in a list, or one symbol;
/// anything else names none.
#[inline(never)]
fn keys_named(form: &[u8], out: &mut [usize; PLAY_KEYS_HELD]) -> usize {
    let mut count = 0;
    for word in form.split(|byte| matches!(byte, b'(' | b')' | b' ' | b'\'')) {
        if let Some(key) = play_key(word) {
            if count < PLAY_KEYS_HELD {
                out[count] = key;
                count += 1;
            }
        }
    }
    count
}

/// Withdraw a window's canvas from the compositor: its pages unmapped and
/// its words cleared, so no record can reach them; the blit records the
/// window keeps are no longer permitted and are skipped.
#[inline(never)]
fn drop_canvas(compositor: &mut arch::Domain, window: &mut Window) {
    let Some((width, height)) = window.canvas.take() else {
        return;
    };
    let slot = usize::from(window.slot);
    let base = arch::CANVAS_BASE + slot as u64 * crate::world::process::CANVAS_BYTES;
    let pages = (u64::from(width) * u64::from(height) * 4).div_ceil(PAGE);
    for page in 0..pages {
        compositor.unmap(base + page * PAGE);
    }
    let core = compositor.core();
    core.write_shared(shared::CANVAS_WORDS + 2 * slot, 0);
    core.write_shared(shared::CANVAS_WORDS + 2 * slot + 1, 0);
}

/// The terminal panel's box on the screen, for repainting it alone.
const TERMINAL_REGION: (u32, u32, u32, u32) = (452, 292, 1360, 508);

/// Where the desktop's run lives: a run is four domains and four pipes,
/// too large for the supervisor's stack beside the frames, and it
/// outlasts the command that started it when a program listens; every
/// later `:exec` joins it while it lives.
static mut RUN_SLOT: crate::process::RunSlot = crate::process::RunSlot::UNINIT;

/// A fresh, empty run in the desktop's slot. Called only while no run is
/// in flight: the reference the last run held is gone by then.
fn prepare_run() -> &'static mut crate::process::Run {
    // Safety: a single supervisor, and the caller holds no run.
    unsafe { (*core::ptr::addr_of_mut!(RUN_SLOT)).prepare() }
}

/// Passes over a running process's table between two inputs: enough to
/// keep it moving, few enough that the next key is not kept waiting.
const PASSES_PER_IDLE: usize = 16;
/// Passes an `:exec` runs before handing the prompt back to a program
/// that keeps computing: a game renders without ever listening or
/// sleeping, and the desktop must still take keys for it.
const PASSES_PER_COMMAND: usize = 256;

/// Minutes and the date, as the panel shows them.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Clock {
    hours: u8,
    minutes: u8,
    day: u8,
    month: u8,
}

impl Clock {
    #[cfg(target_arch = "x86_64")]
    fn from_packed(packed: u64) -> Self {
        Self {
            minutes: (packed >> 8) as u8,
            hours: (packed >> 16) as u8,
            day: (packed >> 24) as u8,
            month: (packed >> 32) as u8,
        }
    }
}

const MONTHS: [&[u8]; 12] = [
    b"January",
    b"February",
    b"March",
    b"April",
    b"May",
    b"June",
    b"July",
    b"August",
    b"September",
    b"October",
    b"November",
    b"December",
];

/// What the pointer is over. Each has bounds, for the hover highlight and
/// for the click that does what the surface says.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Hover {
    Nothing,
    Applications,
    Dock(u8),
    Launcher(u8),
    /// A window's body: a click there is the window's, not the desktop's.
    Window(u8),
    /// A window's header: a press there takes hold of the window.
    WindowHeader(u8),
    WindowClose(u8),
    WindowMaximize(u8),
    WindowMinimize(u8),
    /// The content's bottom-right corner: a press there resizes.
    WindowCorner(u8),
    /// A minimized window's pill in the panel.
    Pill(u8),
}

const DOCK_TILES: u32 = 7;

impl Hover {
    /// The rectangle a hover covers, for redrawing when it changes.
    fn bounds(self, scene: &Scene) -> Option<(u32, u32, u32, u32)> {
        match self {
            Hover::Nothing => None,
            Hover::Applications => Some((8, 0, 120, 40)),
            Hover::Dock(tile) => Some((712 + u32::from(tile) * 72, 932, 64, 64)),
            Hover::Launcher(entry) => scene.launcher.map(|_| {
                (
                    LAUNCHER_X,
                    LAUNCHER_Y + 56 + u32::from(entry) * 48,
                    LAUNCHER_WIDTH,
                    48,
                )
            }),
            Hover::Window(_) | Hover::WindowHeader(_) | Hover::WindowCorner(_) => None,
            Hover::WindowClose(slot) => scene.windows[usize::from(slot)]
                .as_ref()
                .map(|window| window.control_bounds(0)),
            Hover::WindowMaximize(slot) => scene.windows[usize::from(slot)]
                .as_ref()
                .map(|window| window.control_bounds(1)),
            Hover::WindowMinimize(slot) => scene.windows[usize::from(slot)]
                .as_ref()
                .map(|window| window.control_bounds(2)),
            Hover::Pill(slot) => scene.pill(slot),
        }
    }

    /// What is under (x, y) in this scene.
    fn at(scene: &Scene, x: u32, y: u32) -> Self {
        if let Some(launcher) = scene.launcher {
            if (LAUNCHER_X..LAUNCHER_X + LAUNCHER_WIDTH).contains(&x)
                && (LAUNCHER_Y + 56..LAUNCHER_Y + 56 + launcher.count as u32 * 48).contains(&y)
            {
                return Hover::Launcher(((y - LAUNCHER_Y - 56) / 48) as u8);
            }
        }
        let inside = |bounds: (u32, u32, u32, u32)| {
            (bounds.0..bounds.0 + bounds.2).contains(&x)
                && (bounds.1..bounds.1 + bounds.3).contains(&y)
        };
        // Front to back.
        for slot in scene.order.iter().rev() {
            let Some(window) = scene.windows[usize::from(*slot)] else {
                continue;
            };
            if window.hidden {
                continue;
            }
            if inside(window.control_bounds(0)) {
                return Hover::WindowClose(*slot);
            }
            if inside(window.control_bounds(1)) {
                return Hover::WindowMaximize(*slot);
            }
            if inside(window.control_bounds(2)) {
                return Hover::WindowMinimize(*slot);
            }
            if inside(window.corner_bounds()) {
                return Hover::WindowCorner(*slot);
            }
            if inside(window.outer()) {
                return if y < window.y {
                    Hover::WindowHeader(*slot)
                } else {
                    Hover::Window(*slot)
                };
            }
        }
        for slot in 0..crate::world::process::WINDOWS as u8 {
            if scene.pill(slot).is_some_and(inside) {
                return Hover::Pill(slot);
            }
        }
        if y < 40 && (8..128).contains(&x) {
            return Hover::Applications;
        }
        if (932..996).contains(&y) && x >= 712 {
            let tile = (x - 712) / 72;
            if tile < DOCK_TILES && (x - 712) % 72 < 64 {
                return Hover::Dock(tile as u8);
            }
        }
        Hover::Nothing
    }
}

const LAUNCHER_X: u32 = 24;
const LAUNCHER_Y: u32 = 48;
const LAUNCHER_WIDTH: u32 = 360;
const LAUNCHER_ENTRIES: usize = 8;

/// The launcher's contents: the program region's names at the moment it
/// was opened.
#[derive(Clone, Copy)]
struct Launcher {
    names: [[u8; crate::region::NAME_BYTES]; LAUNCHER_ENTRIES],
    lengths: [u8; LAUNCHER_ENTRIES],
    count: usize,
}

impl Launcher {
    fn name(&self, entry: usize) -> &[u8] {
        &self.names[entry][..usize::from(self.lengths[entry])]
    }

    fn height(&self) -> u32 {
        56 + self.count.max(1) as u32 * 48 + 16
    }
}

/// The terminal panel: a bounded scrollback of what processes and the file
/// commands wrote, one process's console on the desktop. Carriage returns
/// are ignored, newlines end a row, and the oldest row scrolls away.
#[derive(Clone, Copy)]
struct Terminal {
    rows: [[u8; Terminal::COLUMNS]; Terminal::ROWS],
    lengths: [u8; Terminal::ROWS],
    /// Rows holding text, oldest first; the last is the one being written.
    used: usize,
    /// The last byte was a newline: the next byte opens a row.
    line_ended: bool,
    /// Written since the panel was last painted.
    dirty: bool,
    /// Lines remaining in a byte carrier frame sent to serial.
    carrier_lines: u8,
    /// The line being written and the last one finished, whole where the
    /// panel would wrap them: what the language looks at.
    line: [u8; LOOK_LINE_BYTES],
    line_length: u8,
    last: [u8; LOOK_LINE_BYTES],
    last_length: u8,
    /// Lines finished so far; the play loop waits for it to move.
    lines: u32,
}

impl Terminal {
    const ROWS: usize = 16;
    const COLUMNS: usize = 84;

    const EMPTY: Self = Self {
        rows: [[0; Self::COLUMNS]; Self::ROWS],
        lengths: [0; Self::ROWS],
        used: 0,
        line_ended: false,
        dirty: false,
        carrier_lines: 0,
        line: [0; LOOK_LINE_BYTES],
        line_length: 0,
        last: [0; LOOK_LINE_BYTES],
        last_length: 0,
        lines: 0,
    };

    fn is_empty(&self) -> bool {
        self.used == 0
    }

    fn newline(&mut self) {
        if self.used < Self::ROWS {
            self.used += 1;
        } else {
            self.rows.copy_within(1.., 0);
            self.lengths.copy_within(1.., 0);
        }
        let last = self.used - 1;
        self.rows[last] = [0; Self::COLUMNS];
        self.lengths[last] = 0;
    }

    /// A newline ends the row; the next row opens when something is written
    /// on it, so a line a process finished does not leave a blank one.
    #[inline(never)]
    fn push(&mut self, bytes: &[u8]) {
        self.dirty = true;
        for byte in bytes {
            match *byte {
                b'\r' => {}
                b'\n' => {
                    self.line_ended = true;
                    self.last = self.line;
                    self.last_length = self.line_length;
                    self.line_length = 0;
                    self.lines = self.lines.wrapping_add(1);
                }
                byte => {
                    let shown = if byte.is_ascii_graphic() || byte == b' ' {
                        byte
                    } else {
                        b'?'
                    };
                    if usize::from(self.line_length) < LOOK_LINE_BYTES {
                        self.line[usize::from(self.line_length)] = shown;
                        self.line_length += 1;
                    }
                    if self.used == 0 || self.line_ended {
                        self.newline();
                        self.line_ended = false;
                    }
                    let last = self.used - 1;
                    let length = usize::from(self.lengths[last]);
                    if length >= Self::COLUMNS {
                        self.newline();
                    }
                    let last = self.used - 1;
                    let length = usize::from(self.lengths[last]);
                    self.rows[last][length] = if byte.is_ascii_graphic() || byte == b' ' {
                        byte
                    } else {
                        b'?'
                    };
                    self.lengths[last] = (length + 1) as u8;
                }
            }
        }
    }

    fn push_process_output(&mut self, mut bytes: &[u8]) {
        if self.carrier_lines == 0 {
            if let Some(header) = bytes.strip_prefix(b"byte-request ") {
                if let Some(end) = header.iter().position(|byte| *byte == b'\n') {
                    if let Some(id) = header[..end].strip_suffix(b":\r") {
                        if !id.is_empty()
                            && id.iter().all(u8::is_ascii_digit)
                            && header[end + 1..].starts_with(b"AGEL-BYTES/1 ")
                        {
                            self.carrier_lines = 3;
                        }
                    }
                }
            }
        }
        while self.carrier_lines > 0 {
            let Some(end) = bytes.iter().position(|byte| *byte == b'\n') else {
                return;
            };
            bytes = &bytes[end + 1..];
            self.carrier_lines -= 1;
        }
        if !bytes.is_empty() {
            self.push(bytes);
        }
    }
}

/// A console that writes to the serial console driver and to the terminal
/// panel: what the harness reads, and what the desktop shows.
struct Tee<'a> {
    serial: &'a mut ServiceDomain,
    terminal: &'a mut Terminal,
}

impl crate::process::Console for Tee<'_> {
    #[inline(never)]
    fn write(&mut self, bytes: &[u8]) {
        crate::process::Console::write(self.serial, bytes);
        self.terminal.push_process_output(bytes);
    }

    fn lines(&self) -> u32 {
        self.terminal.lines
    }
}

impl Scene {
    /// The panel pill of minimized window `slot`, if it is minimized: the
    /// pills sit left to right in slot order.
    fn pill(&self, slot: u8) -> Option<(u32, u32, u32, u32)> {
        let mut x = PILL_X;
        for (index, window) in self.windows.iter().enumerate() {
            let Some(window) = window else {
                continue;
            };
            if !window.hidden {
                continue;
            }
            let width = window.pill_width();
            if index == usize::from(slot) {
                return Some((x, PILL_Y, width, PILL_HEIGHT));
            }
            x += width + 8;
        }
        None
    }

    fn initial() -> Self {
        let mut title = [0; 28];
        let text = b"MOLD THE SYSTEM AS IT RUNS";
        title[..text.len()].copy_from_slice(text);
        Self {
            accent: 0,
            workspace: 1,
            title,
            title_len: text.len() as u8,
            rectangles: [[0; 7]; 12],
            rectangle_count: 0,
            previewing: false,
            inspector: None,
            pointer: None,
            terminal: Terminal::EMPTY,
            clock: None,
            hover: Hover::Nothing,
            launcher: None,
            windows: [None; crate::world::process::WINDOWS],
            focus: None,
            order: [0, 1],
            drag: None,
            grab: None,
            pressed: Hover::Nothing,
            resize: None,
        }
    }
}

#[derive(Clone, Copy)]
struct Frame {
    records: [[u8; RECORD_BYTES]; MAX_SCENE_COMMANDS],
    count: usize,
}

impl Frame {
    fn empty() -> Self {
        Self {
            records: [[0; RECORD_BYTES]; MAX_SCENE_COMMANDS],
            count: 0,
        }
    }

    fn push(&mut self, record: [u8; RECORD_BYTES]) -> Result<(), &'static str> {
        let slot = self
            .records
            .get_mut(self.count)
            .ok_or("live scene command budget exceeded")?;
        *slot = record;
        self.count += 1;
        Ok(())
    }
}

enum Intent {
    Accent(u8),
    Workspace(u8),
    Title([u8; 28], u8),
    Rollback,
    Inspect,
    Help,
}

/// A key event from the machine's keyboard, as the desktop routes it.
#[derive(Clone, Copy)]
struct Scan {
    /// The set-1 code, without its release bit.
    code: u8,
    /// Prefixed by `e0`: the arrows, the right control, the keypad's enter.
    extended: bool,
    pressed: bool,
    /// What the key means on the workshop's line, when pressed and it
    /// means something.
    byte: Option<u8>,
}

struct Keyboard {
    shifts: u8,
    controls: u8,
    caps: bool,
    extended: bool,
}

impl Keyboard {
    const fn new() -> Self {
        Self {
            shifts: 0,
            controls: 0,
            caps: false,
            extended: false,
        }
    }

    /// One scan code: which key went which way, and the byte it means to
    /// the workshop's line, if any. The `e0` prefix alone is nothing yet.
    fn decode(&mut self, scan: u8) -> Option<Scan> {
        if scan == 0xe0 {
            self.extended = true;
            return None;
        }
        let extended = self.extended;
        let pressed = scan & 0x80 == 0;
        let code = scan & 0x7f;
        let byte = self.decode_byte(scan);
        Some(Scan {
            code,
            extended,
            pressed,
            byte,
        })
    }

    fn decode_byte(&mut self, scan: u8) -> Option<u8> {
        let extended = self.extended;
        self.extended = false;
        let released = scan & 0x80 != 0;
        let code = scan & 0x7f;
        if code == 0x1d {
            let mask = if extended { 2 } else { 1 };
            if released {
                self.controls &= !mask;
            } else {
                self.controls |= mask;
            }
            return None;
        }
        if extended {
            return if !released && code == 0x1c {
                Some(b'\n')
            } else {
                None
            };
        }
        if code == 0x2a || code == 0x36 {
            let mask = if code == 0x2a { 1 } else { 2 };
            if released {
                self.shifts &= !mask;
            } else {
                self.shifts |= mask;
            }
            return None;
        }
        if released {
            return None;
        }
        if code == 0x3a {
            self.caps = !self.caps;
            return None;
        }
        if self.controls != 0 {
            return match code {
                0x16 | 0x2e => Some(0x1b), // Ctrl-U/C: clear input
                0x23 => Some(0x08),        // Ctrl-H: backspace
                _ => None,
            };
        }
        let shift = self.shifts != 0;
        let letter = match code {
            0x10..=0x19 => Some(b"qwertyuiop"[(code - 0x10) as usize]),
            0x1e..=0x26 => Some(b"asdfghjkl"[(code - 0x1e) as usize]),
            0x2c..=0x32 => Some(b"zxcvbnm"[(code - 0x2c) as usize]),
            _ => None,
        };
        if let Some(letter) = letter {
            return Some(if shift ^ self.caps {
                letter.to_ascii_uppercase()
            } else {
                letter
            });
        }
        Some(match code {
            0x01 => 0x1b,
            0x0f => b'\t',
            0x0e => 0x08,
            0x1c => b'\n',
            0x39 => b' ',
            0x02..=0x0b => {
                const PLAIN: &[u8; 10] = b"1234567890";
                const SHIFTED: &[u8; 10] = b"!@#$%^&*()";
                let table = if shift { SHIFTED } else { PLAIN };
                table[(code - 0x02) as usize]
            }
            0x0c => {
                if shift {
                    b'_'
                } else {
                    b'-'
                }
            }
            0x0d => {
                if shift {
                    b'+'
                } else {
                    b'='
                }
            }
            0x1a => {
                if shift {
                    b'{'
                } else {
                    b'['
                }
            }
            0x1b => {
                if shift {
                    b'}'
                } else {
                    b']'
                }
            }
            0x27 => {
                if shift {
                    b':'
                } else {
                    b';'
                }
            }
            0x28 => {
                if shift {
                    b'"'
                } else {
                    b'\''
                }
            }
            0x29 => {
                if shift {
                    b'~'
                } else {
                    b'`'
                }
            }
            0x2b => {
                if shift {
                    b'|'
                } else {
                    b'\\'
                }
            }
            0x33 => {
                if shift {
                    b'<'
                } else {
                    b','
                }
            }
            0x34 => {
                if shift {
                    b'>'
                } else {
                    b'.'
                }
            }
            0x35 => {
                if shift {
                    b'?'
                } else {
                    b'/'
                }
            }
            0x56 => {
                if shift {
                    b'>'
                } else {
                    b'<'
                }
            }
            _ => return None,
        })
    }
}

#[derive(Clone, Copy)]
struct Framebuffer {
    physical: u64,
    width: u32,
    height: u32,
    pitch: u32,
    bytes: u64,
}

/// The Bochs display interface QEMU's standard VGA exposes: an index port
/// and a data port through which the resolution can be set directly, with
/// the linear framebuffer staying where the BIOS mode put it.
#[cfg(target_arch = "x86_64")]
const DISPI_INDEX: u16 = 0x1ce;
#[cfg(target_arch = "x86_64")]
const DISPI_DATA: u16 = 0x1cf;
#[cfg(target_arch = "x86_64")]
const DISPI_ID: u16 = 0;
#[cfg(target_arch = "x86_64")]
const DISPI_XRES: u16 = 1;
#[cfg(target_arch = "x86_64")]
const DISPI_YRES: u16 = 2;
#[cfg(target_arch = "x86_64")]
const DISPI_BPP: u16 = 3;
#[cfg(target_arch = "x86_64")]
const DISPI_ENABLE: u16 = 4;
#[cfg(target_arch = "x86_64")]
const DISPI_VIRT_WIDTH: u16 = 6;
#[cfg(target_arch = "x86_64")]
const DISPI_ENABLED_LFB: u16 = 0x41;

#[cfg(target_arch = "x86_64")]
fn dispi_write(index: u16, value: u16) {
    // Safety: the Bochs interface's two ports; writing them configures the
    // emulated display and nothing else.
    unsafe {
        arch::hal::out16(DISPI_INDEX, index);
        arch::hal::out16(DISPI_DATA, value);
    }
}

#[cfg(target_arch = "x86_64")]
fn dispi_read(index: u16) -> u16 {
    // Safety: as in `dispi_write`; reading has no side effect.
    unsafe {
        arch::hal::out16(DISPI_INDEX, index);
        arch::hal::in16(DISPI_DATA)
    }
}

impl Framebuffer {
    /// The framebuffer this machine gives: on x86-64 the BIOS mode's
    /// linear framebuffer, switched to the scene's size through the display
    /// interface when there is one; on a board, what the firmware's mailbox
    /// answers for the scene's size.
    #[cfg(target_arch = "x86_64")]
    fn acquire() -> Option<Self> {
        let framebuffer = Self::discover()?;
        Some(framebuffer.native().unwrap_or(framebuffer))
    }

    #[cfg(target_arch = "aarch64")]
    fn acquire() -> Option<Self> {
        let width = crate::world::SCENE_WIDTH;
        let height = crate::world::SCENE_HEIGHT;
        let (physical, pitch, bytes) = arch::framebuffer(width, height)?;
        if bytes > MAX_FRAMEBUFFER_BYTES {
            return None;
        }
        Some(Self {
            physical,
            width,
            height,
            pitch,
            bytes,
        })
    }
}

#[cfg(target_arch = "x86_64")]
impl Framebuffer {
    /// The display at the scene's native size, when the Bochs interface is
    /// there to set it: the mode the BIOS stage chose is replaced by
    /// 1920×1080×32 at the same linear framebuffer. Without the interface
    /// (real firmware, another card) the BIOS mode stays and the scene is
    /// scaled into it.
    fn native(self) -> Option<Self> {
        if !(0xb0c0..=0xb0cf).contains(&dispi_read(DISPI_ID)) {
            return None;
        }
        let width = crate::world::SCENE_WIDTH;
        let height = crate::world::SCENE_HEIGHT;
        dispi_write(DISPI_ENABLE, 0);
        dispi_write(DISPI_XRES, width as u16);
        dispi_write(DISPI_YRES, height as u16);
        dispi_write(DISPI_BPP, 32);
        dispi_write(DISPI_VIRT_WIDTH, width as u16);
        dispi_write(DISPI_ENABLE, DISPI_ENABLED_LFB);
        if dispi_read(DISPI_XRES) != width as u16 || dispi_read(DISPI_YRES) != height as u16 {
            return None;
        }
        let pitch = width * 4;
        let bytes = u64::from(pitch) * u64::from(height);
        if bytes > MAX_FRAMEBUFFER_BYTES {
            return None;
        }
        Some(Self {
            physical: self.physical,
            width,
            height,
            pitch,
            bytes,
        })
    }

    fn discover() -> Option<Self> {
        // Safety: the 512-byte BIOS stage owns this fixed low-memory handoff.
        if unsafe { BOOT_GRAPHICS_MARKER.read_volatile() } != BOOT_GRAPHICS_MAGIC {
            return None;
        }
        let attributes = read_u16(MODE_INFO);
        let pitch = u32::from(read_u16(MODE_INFO + 0x10));
        let width = u32::from(read_u16(MODE_INFO + 0x12));
        let height = u32::from(read_u16(MODE_INFO + 0x14));
        let bits_per_pixel = read_u8(MODE_INFO + 0x19);
        let memory_model = read_u8(MODE_INFO + 0x1b);
        let red = (read_u8(MODE_INFO + 0x1f), read_u8(MODE_INFO + 0x20));
        let green = (read_u8(MODE_INFO + 0x21), read_u8(MODE_INFO + 0x22));
        let blue = (read_u8(MODE_INFO + 0x23), read_u8(MODE_INFO + 0x24));
        let physical = u64::from(read_u32(MODE_INFO + 0x28));
        if attributes & 0x91 != 0x91
            || bits_per_pixel != 32
            || memory_model != 6
            || red != (8, 16)
            || green != (8, 8)
            || blue != (8, 0)
            || width == 0
            || height == 0
            || width > 4096
            || height > 4096
            || pitch < width.checked_mul(4)?
            || physical == 0
        {
            return None;
        }
        let bytes = u64::from(pitch).checked_mul(u64::from(height))?;
        if bytes == 0 || bytes > MAX_FRAMEBUFFER_BYTES {
            return None;
        }
        Some(Self {
            physical,
            width,
            height,
            pitch,
            bytes,
        })
    }
}

#[cfg(target_arch = "x86_64")]
fn read_u8(address: usize) -> u8 {
    // Safety: the VBE mode block is a fixed BIOS handoff in low memory.
    unsafe { (address as *const u8).read_volatile() }
}

#[cfg(target_arch = "x86_64")]
fn read_u16(address: usize) -> u16 {
    u16::from_le_bytes([read_u8(address), read_u8(address + 1)])
}

#[cfg(target_arch = "x86_64")]
fn read_u32(address: usize) -> u32 {
    u32::from_le_bytes([
        read_u8(address),
        read_u8(address + 1),
        read_u8(address + 2),
        read_u8(address + 3),
    ])
}

fn stream_u32(offset: usize) -> Option<u32> {
    Some(u32::from_le_bytes(
        VECTOR_STREAM.get(offset..offset + 4)?.try_into().ok()?,
    ))
}

fn record_u32(record: &[u8; RECORD_BYTES], word: usize) -> u32 {
    let offset = word * 4;
    u32::from_le_bytes(record[offset..offset + 4].try_into().unwrap_or([0; 4]))
}

fn put_u32(record: &mut [u8; RECORD_BYTES], word: usize, value: u32) {
    let offset = word * 4;
    record[offset..offset + 4].copy_from_slice(&value.to_le_bytes());
}

fn panel_record() -> [u8; RECORD_BYTES] {
    // Opaque: keystrokes redraw only this field and what is on it.
    surface_record(60, 1012, 1800, 60, 12, 0x26_26_26, 255)
}

fn palette(accent: u8) -> [u32; 3] {
    match accent {
        1 => CYAN,
        2 => AMBER,
        _ => VIOLET,
    }
}

fn replace_accent(record: &mut [u8; RECORD_BYTES], accent: [u32; 3]) {
    let fields: &[usize] = match record_u32(record, 0) {
        1 => &[1, 2],
        2 => &[6],
        3 => &[6, 7],
        4 => &[5],
        5 => &[4],
        6 => &[5],
        7 => &[6],
        _ => &[],
    };
    for field in fields {
        let color = record_u32(record, *field);
        if let Some(index) = VIOLET.iter().position(|candidate| *candidate == color) {
            put_u32(record, *field, accent[index]);
        }
    }
}

fn record_text(record: &[u8; RECORD_BYTES]) -> &[u8] {
    if record_u32(record, 0) != 5 {
        return &[];
    }
    let length = (record_u32(record, 8) as usize).min(28);
    &record[36..36 + length]
}

fn replace_text(record: &mut [u8; RECORD_BYTES], text: &[u8]) {
    record[36..64].fill(0);
    let length = text.len().min(28);
    record[36..36 + length].copy_from_slice(&text[..length]);
    put_u32(record, 8, length as u32);
}

#[inline(never)]
fn materialize(scene: Scene, line: Option<&[u8]>, status: &[u8]) -> Result<Frame, &'static str> {
    let mut frame = Frame::empty();
    let (commands, remainder) = VECTOR_STREAM[STREAM_HEADER_BYTES..].as_chunks::<RECORD_BYTES>();
    if !remainder.is_empty() {
        return Err("compiled vector stream has a partial record");
    }
    let accent = palette(scene.accent);
    for source in commands {
        let mut record = *source;
        replace_accent(&mut record, accent);
        if record_text(&record) == b"Workspace 1" {
            record[46] = b'0' + scene.workspace;
        } else if record_text(&record) == b"MOLD THE SYSTEM AS IT RUNS" {
            replace_text(&mut record, &scene.title[..scene.title_len as usize]);
        }
        frame.push(record)?;
    }
    for rectangle in &scene.rectangles[..scene.rectangle_count] {
        let mut record = [0; RECORD_BYTES];
        for (index, word) in rectangle.iter().enumerate() {
            put_u32(&mut record, index, *word);
        }
        frame.push(record)?;
    }
    // The panel's centre: the clock, or the workspace's name until the
    // clock driver has answered.
    let mut text = crate::process::Line::new();
    if let Some(clock) = scene.clock {
        let month = MONTHS
            .get(usize::from(clock.month).wrapping_sub(1))
            .copied()
            .unwrap_or(b"?");
        let _ = write!(
            text,
            "{} {}, {:02}:{:02}",
            core::str::from_utf8(month).unwrap_or("?"),
            clock.day,
            clock.hours,
            clock.minutes
        );
    } else {
        let _ = write!(text, "Workspace {}", scene.workspace);
    }
    let width = measure(FACE_SANS_MEDIUM, 16, text.get());
    frame.push(label_record(
        (crate::world::SCENE_WIDTH.saturating_sub(width)) / 2,
        10,
        FACE_SANS_MEDIUM,
        16,
        0xde_de_de,
        text.get(),
    ))?;
    // The surface under the pointer says so.
    match scene.hover {
        Hover::Applications => {
            frame.push(surface_record(8, 4, 120, 32, 8, 0xff_ff_ff, 28))?;
        }
        Hover::Dock(tile) => {
            let x = 716 + u32::from(tile) * 72;
            frame.push(surface_record(x, 936, 56, 56, 14, 0xff_ff_ff, 60))?;
        }
        Hover::Pill(slot) => {
            if let Some((x, y, width, height)) = scene.pill(slot) {
                frame.push(surface_record(x, y, width, height, 8, 0xff_ff_ff, 28))?;
            }
        }
        Hover::Launcher(_)
        | Hover::Window(_)
        | Hover::WindowHeader(_)
        | Hover::WindowClose(_)
        | Hover::WindowMaximize(_)
        | Hover::WindowMinimize(_)
        | Hover::WindowCorner(_)
        | Hover::Nothing => {}
    }
    // Minimized windows: pills in the panel, their titles.
    for slot in 0..crate::world::process::WINDOWS as u8 {
        let Some((x, y, width, height)) = scene.pill(slot) else {
            continue;
        };
        let Some(window) = &scene.windows[usize::from(slot)] else {
            continue;
        };
        frame.push(surface_record(x, y, width, height, 8, 0x33_33_33, 255))?;
        frame.push(label_record(
            x + 12,
            centred_top(FACE_SANS, 14, y, height),
            FACE_SANS,
            14,
            0xde_de_de,
            window.title(),
        ))?;
    }
    // The control under a held button darkens, as COSMIC's do.
    match scene.pressed {
        Hover::Applications => {
            frame.push(surface_record(8, 4, 120, 32, 8, 0x00_00_00, 80))?;
        }
        Hover::Dock(tile) => {
            let x = 716 + u32::from(tile) * 72;
            frame.push(surface_record(x, 936, 56, 56, 14, 0x00_00_00, 80))?;
        }
        _ => {}
    }
    // The terminal panel: processes' output, or a hint when nothing ran.
    frame.push(surface_record(452, 292, 1360, 508, 16, 0x1b_1b_1b, 255))?;
    frame.push(label_record(
        476,
        308,
        FACE_SANS_MEDIUM,
        14,
        0x80_80_80,
        b"TERMINAL",
    ))?;
    if scene.terminal.is_empty() {
        frame.push(label_record(
            476,
            340,
            FACE_MONO,
            16,
            0x63_63_63,
            b":exec NAME runs a program here",
        ))?;
    } else {
        let spacing = line_height(FACE_MONO, 16).max(24);
        for row in 0..scene.terminal.used {
            let text = &scene.terminal.rows[row][..usize::from(scene.terminal.lengths[row])];
            let y = 340 + row as u32 * spacing;
            for (piece, chunk) in text.chunks(28).enumerate() {
                let x = 476 + measure(FACE_MONO, 16, &text[..piece * 28]);
                frame.push(label_record(x, y, FACE_MONO, 16, 0xde_de_de, chunk))?;
            }
        }
    }
    // Back to front, so the front window covers the others.
    for slot in scene.order {
        if let Some(window) = &scene.windows[usize::from(slot)] {
            if window.hidden {
                continue;
            }
            window_records(&mut frame, window, scene.hover, true)?;
        }
    }
    if let Some(launcher) = scene.launcher {
        let height = launcher.height();
        let mut shadow = [0; RECORD_BYTES];
        for (field, word) in [
            8,
            LAUNCHER_X,
            LAUNCHER_Y,
            LAUNCHER_WIDTH,
            height,
            16,
            WINDOW_SHADOW,
            170,
        ]
        .iter()
        .enumerate()
        {
            put_u32(&mut shadow, field, *word);
        }
        frame.push(shadow)?;
        frame.push(surface_record(
            LAUNCHER_X - 1,
            LAUNCHER_Y - 1,
            LAUNCHER_WIDTH + 2,
            height + 2,
            17,
            OUTLINE,
            255,
        ))?;
        frame.push(surface_record(
            LAUNCHER_X,
            LAUNCHER_Y,
            LAUNCHER_WIDTH,
            height,
            16,
            0x1b_1b_1b,
            250,
        ))?;
        frame.push(label_record(
            LAUNCHER_X + 24,
            LAUNCHER_Y + 18,
            FACE_SANS_MEDIUM,
            16,
            0xde_de_de,
            b"Applications",
        ))?;
        if launcher.count == 0 {
            frame.push(label_record(
                LAUNCHER_X + 24,
                LAUNCHER_Y + 70,
                FACE_SANS,
                14,
                0x80_80_80,
                b"no programs installed",
            ))?;
        }
        for entry in 0..launcher.count {
            let y = LAUNCHER_Y + 56 + entry as u32 * 48;
            if scene.hover == Hover::Launcher(entry as u8) {
                let pressed = scene.pressed == scene.hover;
                frame.push(surface_record(
                    LAUNCHER_X + 8,
                    y,
                    LAUNCHER_WIDTH - 16,
                    48,
                    8,
                    if pressed { 0x11_11_11 } else { 0x33_33_33 },
                    255,
                ))?;
            }
            frame.push(sprite_record(LAUNCHER_X + 24, y + 8, 2, 0x9e_9e_9e))?;
            frame.push(label_record(
                LAUNCHER_X + 72,
                y + 14,
                FACE_SANS_MEDIUM,
                16,
                0xde_de_de,
                launcher.name(entry),
            ))?;
        }
    }
    if let Some(text) = scene.inspector {
        frame.push(surface_record(560, 300, 800, 400, 16, 0x1b_1b_1b, 250))?;
        frame.push(label_record(
            588,
            320,
            FACE_SANS_MEDIUM,
            20,
            0xde_de_de,
            b"Agent source",
        ))?;
        frame.push(label_record(
            740,
            325,
            FACE_SANS,
            14,
            0x80_80_80,
            b"Esc closes",
        ))?;
        let spacing = line_height(FACE_MONO, 16);
        for (index, chunk) in text.get().chunks(28).enumerate() {
            frame.push(label_record(
                588,
                364 + index as u32 * spacing,
                FACE_MONO,
                16,
                0x9e_9e_9e,
                chunk,
            ))?;
        }
    }
    if let Some(line) = line {
        let mut prompt = [b' '; 28];
        prompt[..2].copy_from_slice(b"> ");
        let shown = if line.len() > DISPLAY_LINE_BYTES {
            &line[line.len() - DISPLAY_LINE_BYTES..]
        } else {
            line
        };
        let length = shown.len();
        prompt[2..2 + length].copy_from_slice(shown);
        frame.push(panel_record())?;
        frame.push(label_record(
            84,
            centred_top(FACE_MONO, 16, 1012, 32),
            FACE_MONO,
            16,
            accent[2],
            &prompt[..2 + length],
        ))?;
        frame.push(label_record(
            84,
            centred_top(FACE_SANS, 14, 1042, 28),
            FACE_SANS,
            14,
            0x9e_9e_9e,
            status,
        ))?;
    }
    if let Some((x, y)) = scene.pointer {
        frame.push(sprite_record(
            x.min(crate::world::SCENE_WIDTH - 1),
            y.min(crate::world::SCENE_HEIGHT - 1),
            SPRITE_CURSOR,
            0,
        ))?;
    }
    Ok(frame)
}

fn parse_intent(line: &[u8]) -> Result<Intent, &'static str> {
    let line = trim(line);
    if line.eq_ignore_ascii_case(b"(help)") {
        return Ok(Intent::Help);
    }
    if line.eq_ignore_ascii_case(b"(inspect)") {
        return Ok(Intent::Inspect);
    }
    if line.eq_ignore_ascii_case(b"(rollback)") {
        return Ok(Intent::Rollback);
    }
    if let Some(value) = argument(line, b"(accent ", b")") {
        if value.eq_ignore_ascii_case(b"violet") {
            return Ok(Intent::Accent(0));
        }
        if value.eq_ignore_ascii_case(b"cyan") {
            return Ok(Intent::Accent(1));
        }
        if value.eq_ignore_ascii_case(b"amber") {
            return Ok(Intent::Accent(2));
        }
        return Err("ACCENT VIOLET CYAN AMBER");
    }
    if let Some(value) = argument(line, b"(workspace ", b")") {
        return match value {
            b"1" => Ok(Intent::Workspace(1)),
            b"2" => Ok(Intent::Workspace(2)),
            b"3" => Ok(Intent::Workspace(3)),
            _ => Err("WORKSPACE MUST BE 1 2 OR 3"),
        };
    }
    if let Some(value) = argument(line, b"(title \"", b"\")") {
        if value.is_empty() || value.len() > 28 {
            return Err("TITLE NEEDS 1 TO 28 CHARS");
        }
        let mut title = [0; 28];
        for (slot, byte) in title.iter_mut().zip(value) {
            let byte = byte.to_ascii_uppercase();
            if !(byte.is_ascii_alphanumeric() || byte == b' ' || byte == b'-') {
                return Err("TITLE USES LETTERS NUMBERS -");
            }
            *slot = byte;
        }
        return Ok(Intent::Title(title, value.len() as u8));
    }
    Err("TRY (HELP)")
}

#[inline(never)]
fn trim(mut value: &[u8]) -> &[u8] {
    while value.first().is_some_and(u8::is_ascii_whitespace) {
        value = &value[1..];
    }
    while value.last().is_some_and(u8::is_ascii_whitespace) {
        value = &value[..value.len() - 1];
    }
    value
}

fn argument<'a>(line: &'a [u8], prefix: &[u8], suffix: &[u8]) -> Option<&'a [u8]> {
    if line.len() < prefix.len() + suffix.len()
        || !line[..prefix.len()].eq_ignore_ascii_case(prefix)
        || !line.ends_with(suffix)
    {
        return None;
    }
    Some(&line[prefix.len()..line.len() - suffix.len()])
}

/// The compositor's budget for one command, in 100 Hz timer ticks. The
/// Raspberry Pi 4 paints 1920×1080 through QEMU's slower raspi4b model,
/// which on a CI runner emulating AArch64 on x86 takes longer than 2.5 s
/// for the first frame; every other board keeps the original bound.
#[cfg(feature = "board-raspi4")]
const DISPLAY_TICKS: u32 = 3000;
#[cfg(not(feature = "board-raspi4"))]
const DISPLAY_TICKS: u32 = 250;

#[inline(never)]
fn failed(reason: &str) -> ! {
    console::write("AGEL_GRAPHICS_FAILED: ");
    console::write(reason);
    console::write("\n");
    arch::exit(false)
}

fn configure(
    domain: &mut arch::Domain,
    device_address: u64,
    framebuffer: Framebuffer,
    logical_width: u32,
    logical_height: u32,
) {
    let core = domain.core();
    core.write_shared(shared::DISPLAY_ADDRESS, device_address);
    core.write_shared(shared::DISPLAY_WIDTH, u64::from(framebuffer.width));
    core.write_shared(shared::DISPLAY_HEIGHT, u64::from(framebuffer.height));
    core.write_shared(shared::DISPLAY_PITCH, u64::from(framebuffer.pitch));
    core.write_shared(shared::DISPLAY_LOGICAL_WIDTH, u64::from(logical_width));
    core.write_shared(shared::DISPLAY_LOGICAL_HEIGHT, u64::from(logical_height));
}

#[inline(never)]
fn request(domain: &mut arch::Domain, command: u64) -> Result<(), &'static str> {
    domain.core().stage_command(command);
    match domain.run() {
        Stop::Replied if domain.core().read_shared(shared::STATUS) == 0 => Ok(()),
        Stop::Replied => Err("compositor rejected a command"),
        Stop::Faulted(_) => Err("compositor faulted while drawing"),
        Stop::BudgetExhausted => Err("compositor exhausted its tick budget"),
    }
}

fn checksum(domain: &mut arch::Domain) -> Result<u64, &'static str> {
    request(domain, shared::COMMAND_DISPLAY_CHECKSUM)?;
    Ok(domain.core().read_shared(shared::VALUES))
}

#[inline(never)]
fn render(
    domain: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    frame: &Frame,
) -> Result<(), &'static str> {
    emit_records(domain, inputs.as_deref_mut(), &frame.records[..frame.count])?;
    present(domain, inputs)
}

/// The compositor copies the clip of its back buffer — all of it when no
/// clip is set — to the device: one record, kind 12.
#[inline(never)]
fn present(domain: &mut arch::Domain, inputs: Option<&mut Inputs<'_>>) -> Result<(), &'static str> {
    let mut record = [0_u8; RECORD_BYTES];
    record[..4].copy_from_slice(&12_u32.to_le_bytes());
    emit_records(domain, inputs, &[record])
}

/// A back buffer for the compositor: pool frames mapped into it at
/// `BACK_BASE`, drawn into by every record and presented to the device a
/// clip at a time, so a frame is never seen half-drawn. Without the
/// memory the compositor draws straight to the device, as before.
#[inline(never)]
fn attach_back_buffer(
    machine: &mut arch::Machine,
    compositor: &mut arch::Domain,
    framebuffer: Framebuffer,
) {
    let pages = framebuffer.bytes.div_ceil(PAGE);
    for page in 0..pages {
        if machine
            .map_process_page(
                compositor,
                arch::BACK_BASE + page * PAGE,
                crate::memory::Access::UserData,
            )
            .is_err()
        {
            kprint!("compositor: no memory for a back buffer; drawing to the device\n");
            return;
        }
    }
    compositor
        .core()
        .write_shared(shared::DISPLAY_BACK, arch::BACK_BASE);
}

/// Hand the compositor each record in turn, draining the input queue
/// between them so a slow paint loses no keystroke.
fn emit_records(
    domain: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    records: &[[u8; RECORD_BYTES]],
) -> Result<(), &'static str> {
    for command in records {
        for (offset, byte) in command.iter().enumerate() {
            domain.core().write_payload(offset, *byte);
        }
        domain
            .core()
            .write_shared(shared::ARGUMENTS, RECORD_BYTES as u64);
        request(domain, shared::COMMAND_DISPLAY_DRAW)?;
        if let Some(inputs) = inputs.as_deref_mut() {
            inputs.drain();
        }
    }
    Ok(())
}

/// Redraw the whole frame, but only the pixels inside `region`: what a
/// pointer that moved or a widget that changed needs, at the cost of that
/// area rather than the screen.
#[inline(never)]
fn render_region(
    domain: &mut arch::Domain,
    inputs: Option<&mut Inputs<'_>>,
    frame: &Frame,
    region: (u32, u32, u32, u32),
) -> Result<(), &'static str> {
    let (x, y, width, height) = region;
    let core = domain.core();
    core.write_shared(shared::CLIP_X, u64::from(x));
    core.write_shared(shared::CLIP_Y, u64::from(y));
    core.write_shared(shared::CLIP_WIDTH, u64::from(width.max(1)));
    core.write_shared(shared::CLIP_HEIGHT, u64::from(height.max(1)));
    let outcome = render(domain, inputs, frame);
    domain.core().write_shared(shared::CLIP_WIDTH, 0);
    outcome
}

fn render_overlay(
    domain: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    frame: &Frame,
) -> Result<(), &'static str> {
    // A pointer, when visible, follows the three command-bar records. The
    // bar and the pointer's own box are drawn and presented on their own,
    // never the screen between them.
    let has_pointer = frame.count > 0 && record_u32(&frame.records[frame.count - 1], 0) == 9;
    let start = frame.count.saturating_sub(if has_pointer { 4 } else { 3 });
    let records = &frame.records[start..frame.count];
    let bar_top = crate::world::SCENE_DRAWABLE_HEIGHT;
    render_records_in(
        domain,
        inputs.as_deref_mut(),
        records,
        (
            0,
            bar_top,
            crate::world::SCENE_WIDTH,
            crate::world::SCENE_HEIGHT - bar_top,
        ),
    )?;
    if has_pointer {
        let pointer = &frame.records[frame.count - 1];
        let (x, y) = (record_u32(pointer, 1), record_u32(pointer, 2));
        render_records_in(
            domain,
            inputs,
            records,
            (x.saturating_sub(2), y.saturating_sub(2), 40, 44),
        )?;
    }
    Ok(())
}

/// Some records drawn and presented inside one clip.
fn render_records_in(
    domain: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    records: &[[u8; RECORD_BYTES]],
    region: (u32, u32, u32, u32),
) -> Result<(), &'static str> {
    let (x, y, width, height) = region;
    let core = domain.core();
    core.write_shared(shared::CLIP_X, u64::from(x));
    core.write_shared(shared::CLIP_Y, u64::from(y));
    core.write_shared(shared::CLIP_WIDTH, u64::from(width.max(1)));
    core.write_shared(shared::CLIP_HEIGHT, u64::from(height.max(1)));
    let outcome =
        emit_records(domain, inputs.as_deref_mut(), records).and_then(|_| present(domain, inputs));
    domain.core().write_shared(shared::CLIP_WIDTH, 0);
    outcome
}

#[derive(Clone, Copy)]
struct StatusLine {
    bytes: [u8; PAYLOAD_BYTES],
    len: usize,
}

impl StatusLine {
    #[inline(never)]
    fn new(text: &[u8]) -> Self {
        let mut status = Self {
            bytes: [0; PAYLOAD_BYTES],
            len: 0,
        };
        status.push(text);
        status
    }

    #[inline(never)]
    fn push(&mut self, text: &[u8]) {
        let count = text.len().min(self.bytes.len() - self.len);
        self.bytes[self.len..self.len + count].copy_from_slice(&text[..count]);
        self.len += count;
    }

    fn number(&mut self, value: u8) {
        if self.len < self.bytes.len() {
            self.bytes[self.len] = b'0' + value.min(9);
            self.len += 1;
        }
    }

    #[inline(never)]
    fn number_u64(&mut self, value: u64) {
        let mut digits = [0_u8; 20];
        let mut cursor = digits.len();
        let mut remaining = value;
        loop {
            cursor -= 1;
            digits[cursor] = b'0' + (remaining % 10) as u8;
            remaining /= 10;
            if remaining == 0 {
                break;
            }
        }
        self.push(&digits[cursor..]);
    }

    fn get(&self) -> &[u8] {
        &self.bytes[..self.len]
    }
}

/// The kernel's own A/B state on the serial log at boot.
#[cfg(target_arch = "x86_64")]
fn report_kernel_slot(kernel: &KernelRecovery) {
    let Some(booted) = kernel.booted() else {
        kprint!("kernel: boot stage has no slot selector; slot A loaded\n");
        return;
    };
    let selector = kernel.selector();
    if kernel.rolled_back() {
        kprint!(
            "watchdog fault: candidate kernel slot {} failed {} boots; booted trusted slot {}\n",
            slot_name(selector.candidate),
            selector.attempts,
            slot_name(selector.trusted)
        );
    }
    kprint!(
        "kernel: running slot {}; trusted slot {}",
        slot_name(booted),
        slot_name(selector.trusted)
    );
    if selector.candidate == crate::workspace::NO_CANDIDATE {
        kprint!("; no candidate\n");
    } else if !selector.admitted {
        kprint!(
            "; candidate slot {} (staged, not admitted)\n",
            slot_name(selector.candidate)
        );
    } else {
        kprint!(
            "; candidate slot {} ({}, boots {})\n",
            slot_name(selector.candidate),
            if selector.verified {
                "verified"
            } else {
                "unverified"
            },
            selector.attempts
        );
    }
}

fn restore_from_disk(
    evaluator: &mut arch::Domain,
    storage: &mut ServiceDomain,
    recovery: Option<&mut LiveRecovery>,
) -> Result<(Workspace, u64, u64), &'static str> {
    let candidates = crate::workspace::load(storage)?;
    let newest = candidates
        .iter()
        .flatten()
        .map(|loaded| loaded.generation)
        .max()
        .unwrap_or(0);
    if let Some(recovery) = recovery {
        if let BootPlan::Rollback {
            trusted,
            candidate,
            attempts,
        } = recovery.plan_boot(storage, newest)?
        {
            kprint!(
                "watchdog fault: candidate generation {} failed {} boots; rolling back to generation {}\n",
                candidate,
                attempts,
                trusted
            );
            if let Some(loaded) = candidates
                .iter()
                .flatten()
                .find(|loaded| loaded.generation == trusted)
            {
                if let Ok(revision) = replay_workspace(evaluator, &loaded.workspace) {
                    recovery.note_rollback();
                    return Ok((loaded.workspace, loaded.generation, revision));
                }
            }
            kprint!("trusted generation unavailable; trying the newest generation instead\n");
        }
    }
    let mut highest_generation = 0;
    for loaded in candidates.into_iter().flatten() {
        highest_generation = highest_generation.max(loaded.generation);
        if let Ok(revision) = replay_workspace(evaluator, &loaded.workspace) {
            return Ok((loaded.workspace, loaded.generation, revision));
        }
    }
    let empty = Workspace::new();
    let revision = replay_workspace(evaluator, &empty).map_err(|failure| failure.message())?;
    Ok((empty, highest_generation, revision))
}

#[inline(never)]
fn command_argument<'a>(line: &'a [u8], prefix: &[u8]) -> Option<&'a [u8]> {
    line.strip_prefix(prefix).map(trim)
}

fn cell_definition(line: &[u8]) -> Option<(&[u8], &[u8])> {
    let body = line.strip_prefix(b":cell ")?;
    let split = body.iter().position(u8::is_ascii_whitespace)?;
    let name = trim(&body[..split]);
    let source = trim(&body[split + 1..]);
    Some((name, source))
}

fn scene_command(line: &[u8]) -> bool {
    let line = trim(line);
    line.eq_ignore_ascii_case(b"(help)")
        || line.eq_ignore_ascii_case(b"(inspect)")
        || line.eq_ignore_ascii_case(b"(rollback)")
        || line
            .get(..8)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"(accent "))
        || line
            .get(..11)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"(workspace "))
        || line
            .get(..8)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"(title \""))
}

/// A desktop program, with one source form per cell. Optional applications
/// supply these fields in the disk catalog.
struct Program<'a> {
    name: &'a [u8],
    prefix: &'a [u8],
    file: &'a [u8],
    ready: &'a [u8],
}

const PROGRAMS: &[Program<'static>] = &[
    Program {
        name: b"workbench",
        prefix: b"wb-",
        file: b"/data/wb.agel",
        ready: b"WORKBENCH READY - CLICK OR TAB",
    },
    Program {
        name: b"builder",
        prefix: b"bd-",
        file: b"/data/bd.agel",
        ready: b"BUILDER AGENT READY - :AGENTS STEPS",
    },
];

const APP_CATALOG_BYTES: usize = 1024;

#[inline(never)]
fn find_program<'a>(
    name: &[u8],
    host: &mut EffectHost<'_>,
    catalog: &'a mut [u8; APP_CATALOG_BYTES],
) -> Result<Option<Program<'a>>, &'static [u8]> {
    if let Some(program) = PROGRAMS.iter().find(|program| program.name == name) {
        return Ok(Some(Program { ..*program }));
    }
    let length = match host.read_file(b"/data/apps.cfg", catalog) {
        Ok(length) if length < catalog.len() => length,
        Ok(_) => return Err(b"APP CATALOG IS TOO LONG"),
        Err(2 | 38) => return Ok(None),
        Err(_) => return Err(b"APP CATALOG COULD NOT BE READ"),
    };
    for row in catalog[..length].split(|byte| *byte == b'\n') {
        let mut fields = row.split(|byte| *byte == b'|');
        if fields.next() != Some(name) {
            continue;
        }
        if let (Some(prefix), Some(file), Some(ready), None) =
            (fields.next(), fields.next(), fields.next(), fields.next())
        {
            if !prefix.is_empty() && file.starts_with(b"/data/") && !ready.is_empty() {
                return Ok(Some(Program {
                    name: &row[..name.len()],
                    prefix,
                    file,
                    ready,
                }));
            }
        }
        return Err(b"INVALID APP CATALOG ENTRY");
    }
    Ok(None)
}

/// How long the play loop holds a step's keys, in passes of the run, unless
/// `:play STEPS HOLD` says otherwise; how long it waits for the program to
/// answer a pause with a line; and how many times it asks the serial console
/// for a model's answer before giving up on one.
const PLAY_HOLD_PASSES: usize = 24_000;
const PLAY_PAUSE_PASSES: usize = 60_000;
const PLAY_REPLY_POLLS: usize = 60_000_000;

/// Run the desktop's programs for up to `passes` passes, or until one prints
/// a whole line when `until_line` asks; whether every program ended.
#[allow(clippy::too_many_arguments)]
#[inline(never)]
fn play_passes(
    machine: &mut arch::Machine,
    compositor: &mut arch::Domain,
    inputs: Option<&mut Inputs<'_>>,
    storage: &mut ServiceDomain,
    filesystem: Option<&mut ServiceDomain>,
    serial: &mut ServiceDomain,
    current: &mut Scene,
    run: &mut crate::process::Run,
    passes: usize,
    until_line: bool,
) -> bool {
    let lines = current.terminal.lines;
    let mut tee = Tee {
        serial,
        terminal: &mut current.terminal,
    };
    let mut desk = Desk {
        compositor,
        inputs,
        windows: &mut current.windows,
        focus: &mut current.focus,
        order: &mut current.order,
        pointer: current.pointer,
    };
    let mut services = crate::process::Services {
        storage,
        console: &mut tee,
        filesystem,
        display: Some(&mut desk as &mut dyn crate::process::Display),
    };
    for _ in 0..passes {
        if let crate::process::Progress::Ended =
            crate::process::step_run(machine, &mut services, run)
        {
            crate::process::finish(machine, run, services.console);
            return true;
        }
        if until_line && services.console.lines() != lines {
            break;
        }
    }
    crate::process::collect(run, services.console);
    false
}

/// A line typed on the serial console while the play loop waits for a
/// model's answer, bounded: none when nothing whole arrives in time.
#[inline(never)]
fn serial_line(serial: &mut ServiceDomain, out: &mut [u8]) -> Option<usize> {
    let handle = serial.handle();
    let mut length = 0;
    for _ in 0..PLAY_REPLY_POLLS {
        match serial.read_console(handle) {
            Ok(Some(b'\n')) | Ok(Some(b'\r')) => {
                if length > 0 {
                    return Some(length);
                }
            }
            Ok(Some(byte)) => {
                if length < out.len() {
                    out[length] = byte;
                    length += 1;
                }
            }
            Ok(None) => core::hint::spin_loop(),
            Err(_) => return None,
        }
    }
    None
}

/// A request the step made goes out on the serial console with what the
/// language saw — `model-request N TEXT`, the look line, the shades, and
/// `model-request end` — and the answer is read back as `:model-reply N
/// TEXT` and delivered. None when the step made no request; otherwise
/// whether an answer was delivered, `model-reply: none` said when not.
#[inline(never)]
fn relay_request(
    evaluator: &mut arch::Domain,
    serial: &mut ServiceDomain,
    storage: &mut ServiceDomain,
    mut filesystem: Option<&mut ServiceDomain>,
    look: &[u8; LOOK_BYTES],
    task: &[u8],
) -> Option<bool> {
    let request = evaluator_request(evaluator, shared::COMMAND_EVALUATOR_REQUEST, b"").ok()?;
    if request.length == 0 {
        return None;
    }
    let request = &request.bytes[..request.length];
    let number = request
        .iter()
        .take_while(|byte| byte.is_ascii_digit())
        .fold(0_u64, |n, byte| n * 10 + u64::from(byte - b'0'));
    // The request is one serial line: a newline in its text (a file's
    // lines a program embedded in a question) becomes a space.
    let mut text = StatusLine::new(b"model-request ");
    for byte in request {
        text.push(if matches!(*byte, b'\n' | b'\r') {
            b" "
        } else {
            core::slice::from_ref(byte)
        });
    }
    text.push(b"\n");
    crate::process::Console::write(serial, text.get());
    let mut shown = StatusLine::new(b"look-line: ");
    shown.push(&look[1..1 + usize::from(look[0])]);
    shown.push(b"\n");
    crate::process::Console::write(serial, shown.get());
    if !task.is_empty() {
        // The operator's sentence, for the judge on the other side.
        let mut wanted = StatusLine::new(b"task: ");
        wanted.push(task);
        wanted.push(b"\n");
        crate::process::Console::write(serial, wanted.get());
    }
    for row in 0..LOOK_ROWS {
        let mut shades = [b' '; LOOK_COLUMNS + 7];
        shades[..6].copy_from_slice(b"look: ");
        for (column, cell) in shades[6..6 + LOOK_COLUMNS].iter_mut().enumerate() {
            let shade = look[LOOK_SHADES_OFFSET + row * LOOK_COLUMNS + column];
            *cell = b" .:-=+*#%@"[usize::from(shade) * 10 / 256];
        }
        shades[LOOK_COLUMNS + 6] = b'\n';
        crate::process::Console::write(serial, &shades);
    }
    crate::process::Console::write(serial, b"model-request end\n");
    let mut answer = [0_u8; 2048];
    let mut delivered = false;
    while let Some(length) = serial_line(serial, &mut answer) {
        if relay_ledger(
            &answer[..length],
            serial,
            storage,
            filesystem.as_deref_mut(),
        ) {
            continue;
        }
        if relay_audit(
            &answer[..length],
            serial,
            storage,
            filesystem.as_deref_mut(),
        ) {
            continue;
        }
        let Some(rest) = answer[..length].strip_prefix(b":model-reply ") else {
            // A page the bridge delivers ahead of its reply, line by line,
            // is kept for the loop to write to a file once the step is
            // done; a sentence said meanwhile is kept to be heard.
            let line = trim(&answer[..length]);
            if let Some(page) = line.strip_prefix(b":page ") {
                keep_page_line(page);
            } else if is_prose(line) {
                set_heard(line);
            }
            continue;
        };
        let digits = rest.iter().take_while(|byte| byte.is_ascii_digit()).count();
        let given = rest[..digits]
            .iter()
            .fold(0_u64, |n, byte| n * 10 + u64::from(byte - b'0'));
        if digits == 0 || given != number {
            continue;
        }
        let text = trim(&rest[digits..]);
        let text = &text[..text.len().min(crate::native::REQUEST_BYTES)];
        evaluator.core().write_shared(shared::ARGUMENTS + 1, number);
        delivered =
            evaluator_request(evaluator, shared::COMMAND_EVALUATOR_MODEL_RESULT, text).is_ok();
        break;
    }
    if !delivered {
        crate::process::Console::write(serial, b"model-reply: none\n");
    }
    Some(delivered)
}

/// The desktop as a program driving it sees it: the look line names the
/// windows (slot, title, hidden, maximized, ended), the focus, whether a
/// process runs, and the last line the terminal finished; the shades are
/// the focused window's canvas when there is one, dark otherwise.
#[inline(never)]
fn observe_desktop(current: &Scene, running: bool, out: &mut [u8; LOOK_BYTES]) {
    out.fill(0);
    if let Some(window) = current
        .focus
        .and_then(|slot| current.windows[usize::from(slot)].as_ref())
    {
        observe(window, &current.terminal, out);
    }
    let mut line = StatusLine::new(b"win ");
    line.number_u64(
        current
            .windows
            .iter()
            .filter(|window| window.is_some())
            .count() as u64,
    );
    line.push(b" focus ");
    match current.focus {
        Some(slot) => line.number_u64(u64::from(slot)),
        None => line.push(b"none"),
    }
    for (slot, window) in current.windows.iter().enumerate() {
        let Some(window) = window else {
            continue;
        };
        line.push(b" | ");
        line.number_u64(slot as u64);
        line.push(b" ");
        line.push(window.title());
        if window.hidden {
            line.push(b" hidden");
        }
        if window.restore.is_some() {
            line.push(b" max");
        }
        if window.owner.is_none() {
            line.push(b" ended");
        }
    }
    line.push(if running {
        b" | run yes | last: "
    } else {
        b" | run no | last: "
    });
    line.push(&current.terminal.last[..usize::from(current.terminal.last_length)]);
    let text = line.get();
    let length = text.len().min(LOOK_LINE_BYTES - 1);
    out[0] = length as u8;
    out[1..1 + length].copy_from_slice(&text[..length]);
}

/// The commands a driving program may not type: the loops that would nest
/// this one, and the one that halts the machine.
#[inline(never)]
fn drive_refuses(line: &[u8]) -> bool {
    [&b":drive"[..], b":play", b":agents", b":shutdown"]
        .iter()
        .any(|word| line.starts_with(word))
}

/// The process slot that owns window `slot`, or one no run has, so a window
/// whose owner went away reads as ended.
/// Load one of the programs the desktop carries into a fresh empty world,
/// each form a cell, the status it names when in.
/// The longest source a program the desktop carries may have: a few
/// kilobytes, on the stack of a loop that is already deep.
const PROGRAM_SOURCE_BYTES: usize = 8192;

/// A program's source, read from its file in the data region.
#[inline(never)]
fn program_source(
    program: &Program<'_>,
    host: &mut EffectHost<'_>,
    source: &mut [u8; PROGRAM_SOURCE_BYTES],
) -> Result<usize, &'static [u8]> {
    match host.read_file(program.file, source) {
        // A file that fills the buffer may go on past it, and a program
        // cut mid-cell would load as something else: refuse it whole.
        Ok(length) if length >= PROGRAM_SOURCE_BYTES => {
            Err(b"THE PROGRAM IS TOO LONG FOR THE LOADER")
        }
        Ok(length) => Ok(length),
        Err(2) => Err(b"THE PROGRAM IS NOT IN THE IMAGE - REBUILD IT"),
        Err(38) => Err(b"NO FILESYSTEM SERVICE"),
        Err(_) => Err(b"THE PROGRAM COULD NOT BE READ"),
    }
}

#[inline(never)]
fn load_program(
    program: &Program<'_>,
    evaluator: &mut arch::Domain,
    evaluator_revision: &mut u64,
    workspace: &mut Workspace,
    dirty: &mut bool,
    host: &mut EffectHost<'_>,
) -> StatusLine {
    // A fresh empty world, or a world holding nothing but programs the
    // desktop carries: those are replaced, since nothing of the operator's
    // is in them; a world with the operator's own cells is kept.
    let fresh = workspace.count() == 0 && *evaluator_revision == 0;
    if !fresh && !program_cells_only(workspace) {
        return StatusLine::new(b"A PROGRAM NEEDS A FRESH EMPTY WORLD");
    }
    let mut source = [0_u8; PROGRAM_SOURCE_BYTES];
    let length = match program_source(program, host, &mut source) {
        Ok(length) => length,
        Err(message) => return StatusLine::new(message),
    };
    let mut candidate = Workspace::new();
    for (index, source) in source[..length]
        .split(|byte| *byte == b'\n')
        .filter(|line| line.starts_with(b"("))
        .enumerate()
    {
        let mut cell = StatusLine::new(program.prefix);
        cell.number_u64(index as u64);
        if let Err(reason) = candidate.upsert(cell.get(), source) {
            return StatusLine::new(reason.as_bytes());
        }
    }
    match replay_workspace(evaluator, &candidate) {
        Ok(revision) => {
            *workspace = candidate;
            *evaluator_revision = revision;
            *dirty = true;
            StatusLine::new(program.ready)
        }
        Err(failure) => {
            let _ = replay_workspace(evaluator, workspace);
            StatusLine::new(failure.message().as_bytes())
        }
    }
}

/// Whether every cell in the workspace came from a program the desktop
/// carries, by its prefix: such a world holds nothing of the operator's.
#[inline(never)]
fn program_cells_only(workspace: &Workspace) -> bool {
    // A program's cell is named `NAME-N`: a carried program's, or one
    // joined from a file; the operator's cells are named otherwise.
    (0..workspace.count()).all(|ordinal| {
        workspace.cell(ordinal).is_some_and(|cell| {
            let name = cell.name();
            match name.iter().rposition(|byte| *byte == b'-') {
                Some(dash) => {
                    dash > 0
                        && name[dash + 1..].iter().all(u8::is_ascii_digit)
                        && name.len() > dash + 1
                }
                None => false,
            }
        })
    })
}

/// A second program joins the world the first is in: its cells are added
/// under its prefix and the whole workspace replays. The workbench and
/// the desktop agent share no names, which is what makes the agent
/// summonable beside the workbench; a program already joined is ready.
#[inline(never)]
fn join_program(
    program: &Program<'_>,
    evaluator: &mut arch::Domain,
    evaluator_revision: &mut u64,
    workspace: &mut Workspace,
    dirty: &mut bool,
    host: &mut EffectHost<'_>,
) -> StatusLine {
    let mut first = StatusLine::new(program.prefix);
    first.push(b"0");
    if workspace.find(first.get()).is_some() {
        return StatusLine::new(program.ready);
    }
    let mut source = [0_u8; PROGRAM_SOURCE_BYTES];
    let length = match program_source(program, host, &mut source) {
        Ok(length) => length,
        Err(message) => return StatusLine::new(message),
    };
    // Each form evaluated into the live world and appended as a cell: a
    // join replays nothing, so agents already running keep their state.
    for (index, source) in source[..length]
        .split(|byte| *byte == b'\n')
        .filter(|line| line.starts_with(b"("))
        .enumerate()
    {
        let mut cell = StatusLine::new(program.prefix);
        cell.number_u64(index as u64);
        let before = *evaluator_revision;
        let reply = evaluate_status(
            evaluator,
            evaluator_revision,
            shared::COMMAND_EVALUATE,
            source,
            host,
        );
        if *evaluator_revision == before {
            let mut report = StatusLine::new(b"JOIN FAILED AT CELL ");
            report.number_u64(index as u64);
            report.push(b": ");
            report.push(reply.get());
            return report;
        }
        if let Err(reason) = workspace.upsert(cell.get(), source) {
            return StatusLine::new(reason.as_bytes());
        }
        *dirty = true;
    }
    StatusLine::new(program.ready)
}

/// The operator's intent: a sentence typed at the prompt, kept for the
/// agent that drives the desktop, and carried out with each request the
/// drive loop relays as its `task:` line.
static mut INTENT: [u8; crate::native::EXEC_BYTES] = [0; crate::native::EXEC_BYTES];
static mut INTENT_LEN: usize = 0;

/// A question the desktop itself asks the judge, as a program would: the
/// request goes out numbered past any program's, and the yes/no answer
/// comes back on the line the bridge answers programs on. None when no
/// answer came.
#[inline(never)]
fn judge_fact(
    serial: &mut ServiceDomain,
    storage: &mut ServiceDomain,
    mut filesystem: Option<&mut ServiceDomain>,
    number: u64,
    question: &[u8],
) -> Option<bool> {
    let mut text = StatusLine::new(b"model-request ");
    text.number_u64(number);
    text.push(b" (judge (noul fact \"");
    for byte in question {
        text.push(match *byte {
            b'"' => b"'",
            b'\n' | b'\r' => b" ",
            _ => core::slice::from_ref(byte),
        });
    }
    text.push(b"\"))\nlook-line: desktop\nmodel-request end\n");
    crate::process::Console::write(serial, text.get());
    let mut answer = [0_u8; 2048];
    while let Some(length) = serial_line(serial, &mut answer) {
        if relay_ledger(
            &answer[..length],
            serial,
            storage,
            filesystem.as_deref_mut(),
        ) {
            continue;
        }
        if relay_audit(
            &answer[..length],
            serial,
            storage,
            filesystem.as_deref_mut(),
        ) {
            continue;
        }
        let Some(rest) = answer[..length].strip_prefix(b":model-reply ") else {
            continue;
        };
        let digits = rest.iter().take_while(|byte| byte.is_ascii_digit()).count();
        let given = rest[..digits]
            .iter()
            .fold(0_u64, |n, byte| n * 10 + u64::from(byte - b'0'));
        if digits == 0 || given != number {
            continue;
        }
        let mut words = trim(&rest[digits..]).split(|byte| *byte == b' ');
        let (Some(b"fact"), Some(b"noul"), Some(probability)) =
            (words.next(), words.next(), words.next())
        else {
            return None;
        };
        let probability = probability
            .iter()
            .take_while(|byte| byte.is_ascii_digit())
            .fold(0_u64, |n, byte| n * 10 + u64::from(byte - b'0'));
        return Some(probability > 500);
    }
    None
}

fn ledger_number(bytes: &[u8]) -> Option<u64> {
    if bytes.is_empty() {
        return None;
    }
    bytes.iter().try_fold(0_u64, |n, byte| {
        if byte.is_ascii_digit() {
            n.checked_mul(10)?.checked_add(u64::from(byte - b'0'))
        } else {
            None
        }
    })
}

fn relay_ledger(
    line: &[u8],
    serial: &mut ServiceDomain,
    storage: &mut ServiceDomain,
    filesystem: Option<&mut ServiceDomain>,
) -> bool {
    use crate::world::fs;
    if !line.starts_with(b":ledger") {
        return false;
    }
    let mut fields = line.splitn(4, |byte| *byte == b' ');
    let (Some(command), Some(id), Some(argument)) = (fields.next(), fields.next(), fields.next())
    else {
        return true;
    };
    if ledger_number(id).is_none() {
        return true;
    }
    let mut host = EffectHost {
        storage,
        filesystem,
        console: serial,
        clock: None,
    };
    let outcome = (|| -> Result<u64, u64> {
        let number = ledger_number(argument).ok_or(fs::EINVAL)?;
        let result = if command == b":ledger-reserve" {
            if fields.next().is_some() {
                return Err(fs::EINVAL);
            }
            host.filesystem(fs::COMMAND_RESERVE, [number, 0, 0])?
        } else if command == b":ledger-release" {
            if fields.next().is_some() {
                return Err(fs::EINVAL);
            }
            host.filesystem(fs::COMMAND_RELEASE, [number, 0, 0])?
        } else if command == b":ledger" {
            if number == 0 || number >= fs::RESERVED_OFFSET {
                return Err(fs::EINVAL);
            }
            let packet = fields.next().ok_or(fs::EINVAL)?;
            if packet.len() != 511 || !packet.iter().all(|byte| (32..=126).contains(byte)) {
                return Err(fs::EINVAL);
            }
            let filesystem = host.filesystem.as_deref_mut().ok_or(38_u64)?;
            for (index, byte) in packet.iter().enumerate() {
                filesystem.write_block(index, *byte);
            }
            filesystem.write_block(511, b'\n');
            host.filesystem(
                fs::COMMAND_WRITE,
                [fs::LEDGER_ENTRY as u64, fs::RESERVED_OFFSET | number, 512],
            )?
        } else {
            return Err(fs::EINVAL);
        };
        Ok(result[0])
    })();
    let mut reply = StatusLine::new(b"ledger ");
    reply.push(id);
    match outcome {
        Ok(value) => {
            reply.push(b" ok ");
            reply.number_u64(value);
        }
        Err(error) => {
            reply.push(b" error ");
            reply.number_u64(error);
        }
    }
    reply.push(b"\n");
    crate::process::Console::write(serial, reply.get());
    true
}

fn relay_audit(
    line: &[u8],
    serial: &mut ServiceDomain,
    storage: &mut ServiceDomain,
    filesystem: Option<&mut ServiceDomain>,
) -> bool {
    let Some(rest) = line.strip_prefix(b":audit ") else {
        return false;
    };
    let Some(space) = rest.iter().position(|byte| *byte == b' ') else {
        return true;
    };
    let (id, hex) = (&rest[..space], &rest[space + 1..]);
    let mut bytes = [0_u8; 256];
    let mut count = 0;
    let valid = !id.is_empty()
        && id.iter().all(u8::is_ascii_digit)
        && hex.len() <= 512
        && hex.len() % 2 == 0;
    let mut decoded = valid;
    if valid {
        for pair in hex.as_chunks::<2>().0 {
            let digit = |byte: u8| match byte {
                b'0'..=b'9' => Some(byte - b'0'),
                b'a'..=b'f' => Some(byte - b'a' + 10),
                _ => None,
            };
            let (Some(high), Some(low)) = (digit(pair[0]), digit(pair[1])) else {
                decoded = false;
                break;
            };
            bytes[count] = high * 16 + low;
            count += 1;
        }
    }
    let stored = if decoded {
        let mut host = EffectHost {
            storage,
            filesystem,
            console: serial,
            clock: None,
        };
        host.file_write(b"judge-log", &bytes[..count], true)
            .is_ok_and(|(written, _)| written == count as u64)
    } else {
        false
    };
    let mut reply = StatusLine::new(b"audit ");
    reply.push(id);
    reply.push(if stored { b" ok\n" } else { b" error\n" });
    crate::process::Console::write(serial, reply.get());
    true
}

/// The number the desktop's own questions start at, past any program's.
static mut GATE_NUMBER: u64 = 900_000;

/// A page the bridge delivered ahead of a reply (`:page NAME TEXT` lines),
/// kept until the loop can write it to the file NAME in the filesystem
/// region: how a lookup through the host lands where a program reads.
const PAGE_BYTES: usize = 3072;
const PAGE_NAME_BYTES: usize = 16;
static mut PAGE_TEXT: [u8; PAGE_BYTES] = [0; PAGE_BYTES];
static mut PAGE_LEN: usize = 0;
static mut PAGE_NAME: [u8; PAGE_NAME_BYTES] = [0; PAGE_NAME_BYTES];
static mut PAGE_NAME_LEN: usize = 0;

#[inline(never)]
fn keep_page_line(line: &[u8]) {
    let (name, text) = match line.iter().position(|byte| *byte == b' ') {
        Some(space) => (&line[..space], &line[space + 1..]),
        None => (line, &b""[..]),
    };
    let name = &name[..name.len().min(PAGE_NAME_BYTES)];
    // Safety: the desktop loop is the only writer and the only reader.
    unsafe {
        let kept_name = &mut *core::ptr::addr_of_mut!(PAGE_NAME);
        let kept_length = core::ptr::read(core::ptr::addr_of!(PAGE_NAME_LEN));
        let mut length = core::ptr::read(core::ptr::addr_of!(PAGE_LEN));
        if &kept_name[..kept_length] != name {
            // A new page starts; the old one, if any, was flushed or is dropped.
            kept_name[..name.len()].copy_from_slice(name);
            core::ptr::write(core::ptr::addr_of_mut!(PAGE_NAME_LEN), name.len());
            length = 0;
        }
        let page = &mut *core::ptr::addr_of_mut!(PAGE_TEXT);
        let take = text.len().min(PAGE_BYTES.saturating_sub(length + 1));
        page[length..length + take].copy_from_slice(&text[..take]);
        length += take;
        if length < PAGE_BYTES {
            page[length] = b'\n';
            length += 1;
        }
        core::ptr::write(core::ptr::addr_of_mut!(PAGE_LEN), length);
    }
}

/// Write the kept page to its file and say so; nothing when none is kept.
#[inline(never)]
fn flush_page(
    serial: &mut ServiceDomain,
    current: &mut Scene,
    storage: &mut ServiceDomain,
    filesystem: Option<&mut ServiceDomain>,
    clock: Option<&mut ServiceDomain>,
) {
    // Safety: as for `keep_page_line`; the page is read then cleared.
    let (name, length) = unsafe {
        let name_length = core::ptr::read(core::ptr::addr_of!(PAGE_NAME_LEN));
        let length = core::ptr::read(core::ptr::addr_of!(PAGE_LEN));
        core::ptr::write(core::ptr::addr_of_mut!(PAGE_LEN), 0);
        core::ptr::write(core::ptr::addr_of_mut!(PAGE_NAME_LEN), 0);
        (name_length, length)
    };
    if length == 0 || name == 0 {
        return;
    }
    let mut tee = Tee {
        serial,
        terminal: &mut current.terminal,
    };
    let mut host = EffectHost {
        storage,
        filesystem,
        console: &mut tee,
        clock,
    };
    // Safety: the statics are read while nothing writes them.
    let (page, name) = unsafe {
        let page: &[u8; PAGE_BYTES] = &*core::ptr::addr_of!(PAGE_TEXT);
        let kept: &[u8; PAGE_NAME_BYTES] = &*core::ptr::addr_of!(PAGE_NAME);
        (&page[..length], &kept[..name])
    };
    let mut said = StatusLine::new(b"page: ");
    said.push(name);
    match host.file_write(name, page, false) {
        Ok(_) => {
            said.push(b" ");
            said.number_u64(length as u64);
            said.push(b" bytes\n");
        }
        Err(_) => said.push(b" could not be written\n"),
    }
    crate::process::Console::write(&mut tee, said.get());
}

/// A sentence that arrived while a reply was awaited, kept until the loop
/// is between steps.
static mut HEARD: [u8; crate::native::EXEC_BYTES] = [0; crate::native::EXEC_BYTES];
static mut HEARD_LEN: usize = 0;

fn set_heard(line: &[u8]) {
    let length = line.len().min(crate::native::EXEC_BYTES);
    // Safety: the desktop loop is the only writer and the only reader.
    unsafe {
        let heard = &mut *core::ptr::addr_of_mut!(HEARD);
        heard[..length].copy_from_slice(&line[..length]);
        core::ptr::write(core::ptr::addr_of_mut!(HEARD_LEN), length);
    }
}

/// The kept sentence, once; empty when none.
#[inline(never)]
fn take_heard(out: &mut [u8; PAYLOAD_BYTES]) -> usize {
    // Safety: as for `set_heard`.
    unsafe {
        let length = core::ptr::read(core::ptr::addr_of!(HEARD_LEN));
        let heard: &[u8; crate::native::EXEC_BYTES] = &*core::ptr::addr_of!(HEARD);
        out[..length].copy_from_slice(&heard[..length]);
        core::ptr::write(core::ptr::addr_of_mut!(HEARD_LEN), 0);
        length
    }
}

#[inline(never)]
fn set_intent(line: &[u8]) {
    let length = line.len().min(crate::native::EXEC_BYTES);
    // Safety: the desktop loop is the only writer and the only reader.
    unsafe {
        let intent = &mut *core::ptr::addr_of_mut!(INTENT);
        intent[..length].copy_from_slice(&line[..length]);
        core::ptr::write(core::ptr::addr_of_mut!(INTENT_LEN), length);
    }
}

fn intent() -> &'static [u8] {
    // Safety: as for `set_intent`; the slice is read between writes.
    unsafe {
        let length = core::ptr::read(core::ptr::addr_of!(INTENT_LEN));
        let intent: &[u8; crate::native::EXEC_BYTES] = &*core::ptr::addr_of!(INTENT);
        &intent[..length]
    }
}

/// A line that reads as a sentence — it opens with a letter and has a
/// space in it — is the operator's intent, not a form or a command.
#[inline(never)]
fn is_prose(line: &[u8]) -> bool {
    line.first().is_some_and(u8::is_ascii_alphabetic) && line.contains(&b' ')
}

/// How many steps a summoned agent drives for one sentence.
const SUMMON_STEPS: usize = 8;

/// The scene under the command bar, digested, so that a repaint that
/// would change nothing but the bar is drawn as the bar alone.
static mut LAST_SCENE: u64 = 0;

#[inline(never)]
fn scene_digest(frame: &Frame) -> u64 {
    let has_pointer = frame.count > 0 && record_u32(&frame.records[frame.count - 1], 0) == 9;
    let end = frame.count.saturating_sub(if has_pointer { 4 } else { 3 });
    let mut digest: u64 = 0xcbf2_9ce4_8422_2325;
    for record in &frame.records[..end] {
        for byte in record {
            digest ^= u64::from(*byte);
            digest = digest.wrapping_mul(0x0100_0000_01b3);
        }
    }
    digest ^ end as u64
}

#[inline(never)]
fn slot_owner(current: &Scene, slot: usize) -> usize {
    current.windows[slot]
        .and_then(|window| window.owner)
        .map_or(usize::MAX, usize::from)
}

#[allow(clippy::too_many_arguments)]
fn execute_workshop(
    machine: &mut arch::Machine,
    compositor: &mut arch::Domain,
    inputs: Option<&mut Inputs<'_>>,
    evaluator: &mut arch::Domain,
    storage: &mut ServiceDomain,
    mut filesystem: Option<&mut ServiceDomain>,
    serial: &mut ServiceDomain,
    mut clock: Option<&mut ServiceDomain>,
    recovery: &mut Option<LiveRecovery>,
    kernel: &mut Option<KernelRecovery>,
    current: &mut Scene,
    previous: &mut Scene,
    scene_revision: &mut u8,
    evaluator_revision: &mut u64,
    workspace: &mut Workspace,
    committed_workspace: &mut Workspace,
    generation: &mut u64,
    dirty: &mut bool,
    running: &mut Option<&'static mut crate::process::Run>,
    line: &[u8],
) -> StatusLine {
    let line = trim(line);
    if line.is_empty() {
        return StatusLine::new(b"READY");
    }
    if scene_command(line) {
        return execute(compositor, inputs, current, previous, scene_revision, line);
    }
    if line == b":shutdown" {
        arch::exit(true);
    }
    // The programs the desktop carries as Agel source, each form a cell:
    // the workbench, and the agent that plays a game in a window.
    let program = if line == b":workbench" {
        Some(&b"workbench"[..])
    } else {
        command_argument(line, b":load ")
    };
    // `:join NAME`: a program the desktop carries joins the world beside
    // what is in it, under its own prefix, as a sentence joins the agent.
    if let Some(name) = command_argument(line, b":join ") {
        let mut tee = Tee {
            serial: &mut *serial,
            terminal: &mut current.terminal,
        };
        let mut host = EffectHost {
            storage: &mut *storage,
            filesystem: filesystem.as_deref_mut(),
            console: &mut tee,
            clock: clock.as_deref_mut(),
        };
        let mut catalog = [0; APP_CATALOG_BYTES];
        let program = match find_program(name, &mut host, &mut catalog) {
            Ok(Some(program)) => program,
            Ok(None) => return StatusLine::new(b"NO SUCH PROGRAM TO JOIN"),
            Err(message) => return StatusLine::new(message),
        };
        return join_program(
            &program,
            evaluator,
            evaluator_revision,
            workspace,
            dirty,
            &mut host,
        );
    }
    // `:join-file NAME`: the forms of the file NAME join the world as cells
    // `NAME-N`, each having passed the judged gate first: the desktop asks
    // the judge, per form, whether it may run here, and one no refuses
    // the whole file. A program a model wrote lands this way, and if it
    // defines `NAME-step` it is an agent like any other.
    if let Some(name) = command_argument(line, b":join-file ") {
        let name = &name[..name.len().min(AGENT_NAME_BYTES)];
        let path = StatusLine::new(name);
        let mut source = [0_u8; PROGRAM_FILE_BYTES];
        let length = {
            let mut tee = Tee {
                serial: &mut *serial,
                terminal: &mut current.terminal,
            };
            let mut host = EffectHost {
                storage: &mut *storage,
                filesystem: filesystem.as_deref_mut(),
                console: &mut tee,
                clock: clock.as_deref_mut(),
            };
            match host.read_file(path.get(), &mut source) {
                Ok(length) => length,
                Err(2) => return StatusLine::new(b"NO SUCH FILE"),
                Err(_) => return StatusLine::new(b"THE FILE COULD NOT BE READ"),
            }
        };
        // The gate first, over every form; then the forms are evaluated
        // into the live world one by one and appended as cells, so the
        // agents already running keep their state: a join replays nothing.
        let mut from = 0;
        let mut count = 0_u64;
        while let Some((start, end)) = next_form(&source[..length], from) {
            from = end;
            let form = &source[start..end];
            if form.len() > crate::workspace::MAX_CELL_SOURCE {
                let mut report = StatusLine::new(b"FORM ");
                report.number_u64(count + 1);
                report.push(b" EXCEEDS A CELL");
                return report;
            }
            // Safety: the desktop loop is the only user of the counter.
            let number = unsafe {
                let next = core::ptr::read(core::ptr::addr_of!(GATE_NUMBER)) + 1;
                core::ptr::write(core::ptr::addr_of_mut!(GATE_NUMBER), next);
                next
            };
            let mut question = StatusLine::new(
                b"May this Agel cell run on the desktop, where a program can read and write files and paint rectangles, and nothing else? ",
            );
            question.push(&form[..form.len().min(700)]);
            if judge_fact(
                serial,
                storage,
                filesystem.as_deref_mut(),
                number,
                question.get(),
            ) != Some(true)
            {
                let mut report = StatusLine::new(b"GATE REFUSED FORM ");
                report.number_u64(count + 1);
                report.push(b" OF ");
                report.push(name);
                return report;
            }
            count += 1;
        }
        let mut from = 0;
        let mut joined = 0_u64;
        while let Some((start, end)) = next_form(&source[..length], from) {
            from = end;
            let form = &source[start..end];
            let mut cell = StatusLine::new(name);
            cell.push(b"-");
            cell.number_u64(joined);
            let before = *evaluator_revision;
            let reply = {
                let mut tee = Tee {
                    serial: &mut *serial,
                    terminal: &mut current.terminal,
                };
                let mut host = EffectHost {
                    storage: &mut *storage,
                    filesystem: filesystem.as_deref_mut(),
                    console: &mut tee,
                    clock: clock.as_deref_mut(),
                };
                evaluate_status(
                    evaluator,
                    evaluator_revision,
                    shared::COMMAND_EVALUATE,
                    form,
                    &mut host,
                )
            };
            if *evaluator_revision == before {
                let mut report = StatusLine::new(name);
                report.push(b" JOINED ");
                report.number_u64(joined);
                report.push(b" CELLS THEN FORM ");
                report.number_u64(joined + 1);
                report.push(b" FAILED: ");
                report.push(reply.get());
                return report;
            }
            if let Err(reason) = workspace.upsert(cell.get(), form) {
                return StatusLine::new(reason.as_bytes());
            }
            *dirty = true;
            joined += 1;
        }
        let mut report = StatusLine::new(name);
        report.push(b" JOINED ");
        report.number_u64(joined);
        report.push(b" CELLS THROUGH THE GATE");
        return report;
    }
    // A program to load from a file: `:load-file PATH`, or `:load NAME` for a
    // name the desktop does not carry, read as `/NAME.agel`.
    let mut load_path: Option<StatusLine> =
        command_argument(line, b":load-file ").map(StatusLine::new);
    if let Some(name) = program {
        {
            let mut tee = Tee {
                serial: &mut *serial,
                terminal: &mut current.terminal,
            };
            let mut host = EffectHost {
                storage: &mut *storage,
                filesystem: filesystem.as_deref_mut(),
                console: &mut tee,
                clock: clock.as_deref_mut(),
            };
            let mut catalog = [0; APP_CATALOG_BYTES];
            match find_program(name, &mut host, &mut catalog) {
                Ok(Some(program)) => {
                    return load_program(
                        &program,
                        evaluator,
                        evaluator_revision,
                        workspace,
                        dirty,
                        &mut host,
                    )
                }
                Ok(None) => {}
                Err(message) => return StatusLine::new(message),
            }
        }
        let mut path = StatusLine::new(b"/");
        path.push(name);
        path.push(b".agel");
        load_path = Some(path);
    }
    if let Some(rest) = command_argument(line, b":play ") {
        let mut words = rest
            .split(|byte| *byte == b' ')
            .filter(|word| !word.is_empty());
        let number = |word: Option<&[u8]>, default: usize| {
            word.and_then(|word| core::str::from_utf8(word).ok()?.parse::<usize>().ok())
                .unwrap_or(default)
        };
        let steps = number(words.next(), 1).clamp(1, 999);
        let hold = number(words.next(), PLAY_HOLD_PASSES).clamp(1, 100_000);
        return agents(
            LoopMode::Play,
            machine,
            compositor,
            inputs,
            evaluator,
            storage,
            filesystem,
            serial,
            clock,
            recovery,
            kernel,
            current,
            previous,
            scene_revision,
            evaluator_revision,
            workspace,
            committed_workspace,
            generation,
            dirty,
            running,
            line,
            steps,
            hold,
        );
    }
    // `:handover NAME STEPS`: load NAME over a world of programs and play
    // it for STEPS. The desktop's console loop performs it after this
    // command returns, so a driving program can ask for it too.
    if let Some(rest) = command_argument(line, b":handover ") {
        return perform_handover(
            machine,
            compositor,
            inputs,
            evaluator,
            storage,
            filesystem,
            serial,
            clock,
            recovery,
            kernel,
            current,
            previous,
            scene_revision,
            evaluator_revision,
            workspace,
            committed_workspace,
            generation,
            dirty,
            running,
            rest,
        );
    }
    // `:agents STEPS [HOLD]`: every program in the world that defines
    // `NAME-step` is an agent; each step, those whose needs are met step.
    if let Some(rest) = command_argument(line, b":agents ") {
        let mut words = rest
            .split(|byte| *byte == b' ')
            .filter(|word| !word.is_empty());
        let number = |word: Option<&[u8]>, default: usize| {
            word.and_then(|word| core::str::from_utf8(word).ok()?.parse::<usize>().ok())
                .unwrap_or(default)
        };
        let steps = number(words.next(), 1).clamp(1, 999);
        let hold = number(words.next(), PLAY_HOLD_PASSES).clamp(1, 100_000);
        return agents(
            LoopMode::Agents,
            machine,
            compositor,
            inputs,
            evaluator,
            storage,
            filesystem,
            serial,
            clock,
            recovery,
            kernel,
            current,
            previous,
            scene_revision,
            evaluator_revision,
            workspace,
            committed_workspace,
            generation,
            dirty,
            running,
            line,
            steps,
            hold,
        );
    }
    if let Some(rest) = command_argument(line, b":drive ") {
        let mut words = rest
            .split(|byte| *byte == b' ')
            .filter(|word| !word.is_empty());
        let number = |word: Option<&[u8]>, default: usize| {
            word.and_then(|word| core::str::from_utf8(word).ok()?.parse::<usize>().ok())
                .unwrap_or(default)
        };
        let steps = number(words.next(), 1).clamp(1, 999);
        let hold = number(words.next(), PLAY_HOLD_PASSES).clamp(1, 100_000);
        return agents(
            LoopMode::Drive,
            machine,
            compositor,
            inputs,
            evaluator,
            storage,
            filesystem,
            serial,
            clock,
            recovery,
            kernel,
            current,
            previous,
            scene_revision,
            evaluator_revision,
            workspace,
            committed_workspace,
            generation,
            dirty,
            running,
            line,
            steps,
            hold,
        );
    }
    // Programs and files, answered on the serial console and in the
    // terminal panel; the frame is repainted after, as after any command.
    // A program runs to its end here, as in the serial workshop, unless it
    // waits for an event in a window: then the desktop takes the input
    // back and runs it between inputs, until it ends. A program started
    // while others live joins their run.
    if let Some(rest) = line.strip_prefix(b":exec ") {
        let mut filesystem = filesystem;
        let mut tee = Tee {
            serial,
            terminal: &mut current.terminal,
        };
        let mut desk = Desk {
            compositor,
            inputs,
            windows: &mut current.windows,
            focus: &mut current.focus,
            order: &mut current.order,
            pointer: current.pointer,
        };
        let run = match running.take() {
            Some(run) => run,
            None => prepare_run(),
        };
        let Some(slot) = crate::workshop::start_program(
            machine,
            storage,
            filesystem.as_deref_mut(),
            &mut tee,
            Some(&mut desk),
            rest,
            run,
        ) else {
            if run.live() {
                *running = Some(run);
            }
            return StatusLine::new(b"PROCESS NOT STARTED");
        };
        let mut services = crate::process::Services {
            storage,
            console: &mut tee,
            filesystem,
            display: Some(&mut desk as &mut dyn crate::process::Display),
        };
        let mut passes = 0;
        loop {
            let waiting = match crate::process::step_run(machine, &mut services, run) {
                crate::process::Progress::Running => {
                    passes += 1;
                    if passes < PASSES_PER_COMMAND {
                        continue;
                    }
                    &b"PROCESS RUNNING"[..]
                }
                crate::process::Progress::Listening => &b"PROCESS LISTENING"[..],
                crate::process::Progress::Sleeping => &b"PROCESS SLEEPING"[..],
                crate::process::Progress::Reading => &b"PROCESS READING"[..],
                crate::process::Progress::Ended => {
                    crate::process::finish(machine, run, services.console);
                    return StatusLine::new(b"PROCESS ENDED");
                }
            };
            // Others wait; the one just started may already be done.
            crate::process::collect(run, services.console);
            let status = if run.alive(slot) {
                waiting
            } else {
                &b"PROCESS ENDED"[..]
            };
            *running = Some(run);
            return StatusLine::new(status);
        }
    }
    // The header's other controls, and the pills, as typed commands.
    for (prefix, action) in [
        (&b":maximize "[..], 0_u8),
        (&b":minimize "[..], 1),
        (&b":restore "[..], 2),
    ] {
        let Some(rest) = line.strip_prefix(prefix) else {
            continue;
        };
        let slot = match trim(rest) {
            [digit @ b'0'..=b'9'] => usize::from(digit - b'0'),
            _ => return StatusLine::new(b"USAGE :maximize|:minimize|:restore N"),
        };
        let Some(Some(window)) = current.windows.get_mut(slot) else {
            return StatusLine::new(b"NO SUCH WINDOW");
        };
        match action {
            0 => {
                if let Some((x, y, width, height)) = window.restore.take() {
                    window.x = x;
                    window.y = y;
                    window.width = width;
                    window.height = height;
                } else {
                    window.restore = Some((window.x, window.y, window.width, window.height));
                    window.x = 0;
                    window.y = 40 + WINDOW_HEADER;
                    window.width = crate::world::SCENE_WIDTH;
                    window.height = crate::world::SCENE_DRAWABLE_HEIGHT - window.y;
                }
                window.hidden = false;
                window.announce_size();
            }
            1 => {
                window.hidden = true;
                if current.focus == Some(slot as u8) {
                    current.focus = None;
                }
            }
            _ => {
                window.hidden = false;
                raise(&mut current.order, slot as u8);
                current.focus = Some(slot as u8);
            }
        }
        let mut status = StatusLine::new(match action {
            0 if current.windows[slot].is_some_and(|window| window.restore.is_some()) => {
                b"WINDOW MAXIMIZED "
            }
            0 => b"WINDOW RESTORED ",
            1 => b"WINDOW MINIMIZED ",
            _ => b"WINDOW RESTORED ",
        });
        status.number(slot as u8);
        return status;
    }
    if let Some(rest) = line.strip_prefix(b":close ") {
        let slot = match trim(rest) {
            [digit @ b'0'..=b'9'] => usize::from(digit - b'0'),
            _ => return StatusLine::new(b"USAGE :close N"),
        };
        return match current.windows.get_mut(slot) {
            Some(window) if window.is_some() => {
                if let Some(closing) = window.as_mut() {
                    drop_canvas(compositor, closing);
                }
                *window = None;
                if current.focus == Some(slot as u8) {
                    current.focus = None;
                }
                if current.grab == Some(slot as u8) {
                    current.grab = None;
                }
                if current.drag.is_some_and(|drag| drag.slot == slot as u8) {
                    current.drag = None;
                }
                if current.resize == Some(slot as u8) {
                    current.resize = None;
                }
                let mut status = StatusLine::new(b"WINDOW CLOSED ");
                status.number(slot as u8);
                status
            }
            _ => StatusLine::new(b"NO SUCH WINDOW"),
        };
    }
    if line == b":fs-format"
        || line == b":fs-ls"
        || line.starts_with(b":fs-ls ")
        || line.starts_with(b":fs-mkdir ")
    {
        let command = if line == b":fs-format" {
            crate::workshop::FilesystemCommand::Format
        } else if let Some(path) = line.strip_prefix(b":fs-mkdir ") {
            crate::workshop::FilesystemCommand::MakeDirectory(path)
        } else {
            crate::workshop::FilesystemCommand::List(line.strip_prefix(b":fs-ls ").unwrap_or(b"/"))
        };
        let mut tee = Tee {
            serial,
            terminal: &mut current.terminal,
        };
        crate::workshop::filesystem_command(Some(storage), filesystem, &mut tee, command);
        return StatusLine::new(b"FILESYSTEM");
    }
    // A program installed from a file: `:install NAME PATH`, hex text the
    // OS can read (the data region's files included) into the program
    // region, where `:exec NAME` finds it.
    if let Some(rest) = command_argument(line, b":install ") {
        let mut words = rest
            .split(|byte| *byte == b' ')
            .filter(|word| !word.is_empty());
        let (Some(name), Some(path)) = (words.next(), words.next()) else {
            return StatusLine::new(b"usage: :install NAME PATH");
        };
        let mut tee = Tee {
            serial,
            terminal: &mut current.terminal,
        };
        let mut host = EffectHost {
            storage: &mut *storage,
            filesystem: filesystem.as_deref_mut(),
            console: &mut tee,
            clock: clock.as_deref_mut(),
        };
        let mut source = InstallSource {
            host: &mut host,
            path,
            missing: false,
        };
        return match crate::process::REGION.install(&mut source, name) {
            Ok(entry) => {
                let mut report = StatusLine::new(b"INSTALLED ");
                report.push(name);
                report.push(b": ");
                report.number_u64(u64::from(entry.length));
                report.push(b" BYTES AT SECTOR ");
                report.number_u64(u64::from(entry.start));
                report
            }
            Err(_) if source.missing => StatusLine::new(b"NO SUCH FILE"),
            Err(reason) => StatusLine::new(reason.as_bytes()),
        };
    }
    if line == b":fs-restart" {
        let mut tee = Tee {
            serial,
            terminal: &mut current.terminal,
        };
        let Some(service) = filesystem else {
            crate::workshop::line(&mut tee, b"denied: no filesystem service");
            return StatusLine::new(b"FILESYSTEM");
        };
        match service.restart(machine) {
            Ok(()) => {
                let mut out = crate::process::Line::new();
                let _ = write!(
                    out,
                    "filesystem restarted: generation {}",
                    service.generation()
                );
                crate::workshop::line(&mut tee, out.get());
            }
            Err(reason) => {
                crate::workshop::text(&mut tee, b"filesystem restart failed: ", reason.as_bytes())
            }
        }
        return StatusLine::new(b"FILESYSTEM");
    }
    if line == b":help" {
        return StatusLine::new(HELP_POSTCARD);
    }
    if line == b":revision" {
        let mut status = StatusLine::new(b"EVAL REV ");
        status.number_u64(*evaluator_revision);
        return status;
    }
    if let Some(source) = line.strip_prefix(b":preview ") {
        return evaluator_status(
            evaluator,
            evaluator_revision,
            shared::COMMAND_EVALUATOR_PREVIEW,
            source,
        );
    }
    if let Some(id) = line.strip_prefix(b":source ") {
        if let Some(id) = core::str::from_utf8(id)
            .ok()
            .and_then(|s| s.parse::<u8>().ok())
        {
            return evaluator_status(
                evaluator,
                evaluator_revision,
                shared::COMMAND_EVALUATOR_SOURCE,
                &[id],
            );
        }
        return StatusLine::new(b"SOURCE EXPECTS AGENT ID");
    }
    if line == b":cells" {
        let mut status = StatusLine::new(b"CELLS ");
        status.number_u64(workspace.count() as u64);
        for ordinal in 0..workspace.count() {
            if let Some(cell) = workspace.cell(ordinal) {
                status.push(b" ");
                status.push(cell.name());
            }
        }
        return status;
    }
    if line == b":workspace" {
        let mut status = StatusLine::new(b"GEN ");
        status.number_u64(*generation);
        status.push(b" CELLS ");
        status.number_u64(workspace.count() as u64);
        status.push(if *dirty { b" DIRTY" } else { b" CLEAN" });
        return status;
    }
    if line == b":save" {
        let protect = recovery
            .as_ref()
            .map_or(0, |recovery| recovery.record().trusted);
        return match crate::native_session::save(
            evaluator,
            Some(storage),
            workspace,
            *generation,
            protect,
        ) {
            Ok((next, revision)) => {
                *generation = next;
                *committed_workspace = *workspace;
                *evaluator_revision = revision;
                *dirty = false;
                if let Some(recovery) = recovery.as_mut() {
                    if recovery.on_saved(storage, next).is_err() {
                        console::write("recovery record not updated\n");
                    }
                }
                let mut status = StatusLine::new(b"SAVED GENERATION ");
                status.number_u64(next);
                status
            }
            Err(reason) => StatusLine::new(reason.as_bytes()),
        };
    }
    if line == b":recovery" {
        let Some(recovery) = recovery.as_ref() else {
            return StatusLine::new(b"RECOVERY RECORD UNAVAILABLE");
        };
        let record = recovery.record();
        let mut status = StatusLine::new(b"TRUSTED GEN ");
        status.number_u64(record.trusted);
        if record.candidate != 0 {
            status.push(b" CANDIDATE GEN ");
            status.number_u64(record.candidate);
            status.push(b" BOOTS ");
            status.number_u64(u64::from(record.attempts));
            status.push(if record.verified {
                b" VERIFIED"
            } else {
                b" UNVERIFIED"
            });
        }
        if recovery.rolled_back() {
            status.push(b" ROLLED BACK");
        }
        return status;
    }
    #[cfg(target_arch = "x86_64")]
    if line == b":kernel" {
        let Some(kernel) = kernel.as_ref() else {
            return StatusLine::new(b"KERNEL SELECTOR UNAVAILABLE");
        };
        let Some(booted) = kernel.booted() else {
            return StatusLine::new(b"KERNEL SLOT A NO SELECTOR IN BOOT STAGE");
        };
        let selector = kernel.selector();
        let mut status = StatusLine::new(b"KERNEL SLOT ");
        status.push(slot_name(booted).as_bytes());
        status.push(b" TRUSTED ");
        status.push(slot_name(selector.trusted).as_bytes());
        if selector.candidate != crate::workspace::NO_CANDIDATE && !selector.admitted {
            status.push(b" STAGED ");
            status.push(slot_name(selector.candidate).as_bytes());
        } else if selector.candidate != crate::workspace::NO_CANDIDATE {
            status.push(b" CANDIDATE ");
            status.push(slot_name(selector.candidate).as_bytes());
            status.push(b" BOOTS ");
            status.number_u64(u64::from(selector.attempts));
            status.push(if selector.verified {
                b" VERIFIED"
            } else {
                b" UNVERIFIED"
            });
        }
        if kernel.rolled_back() {
            status.push(b" ROLLED BACK");
        }
        return status;
    }
    if line == b":reload" {
        return match restore_from_disk(evaluator, storage, None) {
            Ok((restored, restored_generation, revision)) => {
                *workspace = restored;
                *committed_workspace = restored;
                *generation = restored_generation;
                *evaluator_revision = revision;
                *dirty = false;
                StatusLine::new(b"WORKSPACE RELOADED")
            }
            Err(reason) => StatusLine::new(reason.as_bytes()),
        };
    }
    if let Some((name, source)) = cell_definition(line) {
        return match workspace.upsert(name, source) {
            Ok(()) => {
                *dirty = *workspace != *committed_workspace;
                StatusLine::new(b"CELL STAGED - RUN OR SAVE")
            }
            Err(reason) => StatusLine::new(reason.as_bytes()),
        };
    }
    // A cell run by name is evaluated as a typed form is, below.
    let mut cell_source = [0_u8; PAYLOAD_BYTES];
    let mut cell_length = None;
    if let Some(name) = command_argument(line, b":run ") {
        let Some(cell) = workspace.find(name) else {
            return StatusLine::new(b"NO SUCH CELL");
        };
        let source = cell.source();
        cell_source[..source.len()].copy_from_slice(source);
        cell_length = Some(source.len());
    }
    if let Some(name) = command_argument(line, b":show ") {
        return workspace
            .find(name)
            .map(|cell| StatusLine::new(cell.source()))
            .unwrap_or_else(|| StatusLine::new(b"NO SUCH CELL"));
    }
    if let Some(name) = command_argument(line, b":delete ") {
        return match workspace.delete(name) {
            Ok(()) => {
                *dirty = *workspace != *committed_workspace;
                StatusLine::new(b"CELL DELETED - SAVE")
            }
            Err(reason) => StatusLine::new(reason.as_bytes()),
        };
    }
    // A sentence is the operator's intent: the agent is summoned — the
    // workbench loaded first when the world is empty, the desktop agent
    // joined beside whatever is loaded — and drives the desktop for it,
    // the sentence going out with every question it asks.
    if is_prose(line) && cell_length.is_none() && load_path.is_none() {
        set_intent(line);
        if workspace.find(b"dk-0").is_none() {
            let mut tee = Tee {
                serial: &mut *serial,
                terminal: &mut current.terminal,
            };
            let mut host = EffectHost {
                storage: &mut *storage,
                filesystem: filesystem.as_deref_mut(),
                console: &mut tee,
                clock: clock.as_deref_mut(),
            };
            if workspace.count() == 0 && *evaluator_revision == 0 {
                let loaded = load_program(
                    &PROGRAMS[0],
                    evaluator,
                    evaluator_revision,
                    workspace,
                    dirty,
                    &mut host,
                );
                if !loaded.get().starts_with(b"WORKBENCH READY") {
                    return loaded;
                }
            }
            let mut catalog = [0; APP_CATALOG_BYTES];
            let agent = match find_program(b"desktop-agent", &mut host, &mut catalog) {
                Ok(Some(program)) => program,
                Ok(None) => return StatusLine::new(b"NO AGENT IN THE IMAGE"),
                Err(message) => return StatusLine::new(message),
            };
            let joined = join_program(
                &agent,
                evaluator,
                evaluator_revision,
                workspace,
                dirty,
                &mut host,
            );
            if !joined.get().starts_with(b"DESKTOP AGENT READY") {
                return joined;
            }
        }
        return agents(
            LoopMode::Drive,
            machine,
            compositor,
            inputs,
            evaluator,
            storage,
            filesystem,
            serial,
            clock,
            recovery,
            kernel,
            current,
            previous,
            scene_revision,
            evaluator_revision,
            workspace,
            committed_workspace,
            generation,
            dirty,
            running,
            line,
            SUMMON_STEPS,
            PLAY_HOLD_PASSES,
        );
    }
    let command = match line {
        _ if cell_length.is_some() || load_path.is_some() => shared::COMMAND_EVALUATE,
        b":promote" => shared::COMMAND_EVALUATOR_PROMOTE,
        b":discard" => shared::COMMAND_EVALUATOR_DISCARD,
        b":rollback" => shared::COMMAND_EVALUATOR_ROLLBACK,
        b":defs" => shared::COMMAND_EVALUATOR_DEFS,
        b":limits" => shared::COMMAND_EVALUATOR_LIMITS,
        _ if line.starts_with(b":") => return StatusLine::new(b"UNKNOWN COMMAND - :HELP"),
        _ => shared::COMMAND_EVALUATE,
    };
    let source: &[u8] = match cell_length {
        Some(length) => &cell_source[..length],
        None if command == shared::COMMAND_EVALUATE => line,
        None => b"",
    };
    let before = *evaluator_revision;
    // The desktop answers the language's effects while the form runs:
    // files in the filesystem region, the clock, the console.
    let mut status = {
        let mut tee = Tee {
            serial: &mut *serial,
            terminal: &mut current.terminal,
        };
        let mut host = EffectHost {
            storage: &mut *storage,
            filesystem: filesystem.as_deref_mut(),
            console: &mut tee,
            clock: clock.as_deref_mut(),
        };
        match load_path.as_ref() {
            Some(path) => load_file(evaluator, evaluator_revision, path.get(), &mut host),
            None => evaluate_status(evaluator, evaluator_revision, command, source, &mut host),
        }
    };
    // A lone word that names nothing is more likely a person than a form.
    if command == shared::COMMAND_EVALUATE
        && status.get().starts_with(b"error: unbound")
        && line.first().is_some_and(u8::is_ascii_alphabetic)
        && !line.contains(&b' ')
    {
        status =
            StatusLine::new(b"UNBOUND WORD - A SENTENCE SUMMONS THE AGENT, :HELP LISTS COMMANDS");
    }
    // A program the form asked for starts now that the form has committed,
    // as `:exec` would start it, and both are reported.
    if command == shared::COMMAND_EVALUATE {
        if let Ok(reply) = evaluator_request(evaluator, shared::COMMAND_EVALUATOR_EXEC, b"") {
            if reply.length > 0 {
                let mut exec_line = StatusLine::new(b":exec ");
                exec_line.push(&reply.bytes[..reply.length]);
                let started = execute_workshop(
                    machine,
                    compositor,
                    inputs,
                    evaluator,
                    storage,
                    filesystem,
                    serial,
                    clock,
                    recovery,
                    kernel,
                    current,
                    previous,
                    scene_revision,
                    evaluator_revision,
                    workspace,
                    committed_workspace,
                    generation,
                    dirty,
                    running,
                    exec_line.get(),
                );
                let mut both = StatusLine::new(status.get());
                both.push(b" | ");
                both.push(started.get());
                status = both;
            }
        }
    }
    // A form evaluated after boot is the health oracle every generation gets
    // for free: the desktop reached an interactive, working state.
    if command == shared::COMMAND_EVALUATE && *evaluator_revision > before {
        if let Some(recovery) = recovery.as_mut() {
            if let Ok(Some(verified)) = recovery.healthy(storage, *generation) {
                kprint!(
                    "candidate generation {} verified by a healthy boot\n",
                    verified
                );
            }
        }
        #[cfg(target_arch = "x86_64")]
        if let Some(kernel) = kernel.as_mut() {
            if let Ok(Some(slot)) = kernel.healthy(storage) {
                kprint!(
                    "kernel slot {} verified by a healthy boot\n",
                    slot_name(slot)
                );
            }
        }
        #[cfg(not(target_arch = "x86_64"))]
        let _ = &kernel;
    }
    status
}

/// What the desktop lends the language while a form runs: the filesystem
/// region through its service, the console, and the clock where the
/// machine has one. Each effect request the evaluator yields with is
/// answered in its page, and the world goes on.
struct EffectHost<'a> {
    storage: &'a mut ServiceDomain,
    filesystem: Option<&'a mut ServiceDomain>,
    console: &'a mut dyn crate::process::Console,
    clock: Option<&'a mut ServiceDomain>,
}

impl EffectHost<'_> {
    /// Answer the effect request in the evaluator's page.
    fn answer(&mut self, evaluator: &mut arch::Domain) {
        use crate::native::{
            EFFECT_BYTES, EFFECT_CLOCK, EFFECT_FILE_APPEND, EFFECT_FILE_LIST, EFFECT_FILE_READ,
            EFFECT_FILE_WRITE, EFFECT_LOG,
        };
        let core = evaluator.core();
        let kind = core.read_shared(shared::VALUES);
        let words = [
            core.read_shared(shared::ARGUMENTS),
            core.read_shared(shared::ARGUMENTS + 1),
            core.read_shared(shared::ARGUMENTS + 2),
        ];
        let length = (core.read_shared(shared::VALUES + 1) as usize).min(EFFECT_BYTES);
        let mut text = [0_u8; EFFECT_BYTES];
        for (offset, byte) in text.iter_mut().take(length).enumerate() {
            *byte = core.read_observation(offset);
        }
        let mut reply = [0_u8; EFFECT_BYTES];
        let outcome = match kind {
            EFFECT_FILE_READ => self.file_read(&text[..length], words, &mut reply),
            EFFECT_FILE_WRITE | EFFECT_FILE_APPEND => {
                let path_length = (words[0] as usize).min(length);
                let (path, content) = text[..length].split_at(path_length);
                self.file_write(path, content, kind == EFFECT_FILE_APPEND)
            }
            EFFECT_FILE_LIST => self.file_list(&text[..length], &mut reply),
            EFFECT_CLOCK => self.clock(),
            EFFECT_LOG => {
                self.console.write(&text[..length]);
                self.console.write(b"\n");
                Ok((0, 0))
            }
            _ => Err(38),
        };
        let core = evaluator.core();
        match outcome {
            Ok((value, reply_length)) => {
                for (offset, byte) in reply.iter().take(reply_length).enumerate() {
                    core.write_observation(offset, *byte);
                }
                core.write_shared(shared::STATUS, 0);
                core.write_shared(shared::VALUES + 1, value);
                core.write_shared(shared::VALUES + 2, reply_length as u64);
            }
            Err(number) => {
                core.write_shared(shared::STATUS, number);
                core.write_shared(shared::VALUES + 1, 0);
                core.write_shared(shared::VALUES + 2, 0);
            }
        }
    }

    /// The filesystem's answer as the service gave it, or an error number:
    /// the service's own, or `EIO` when the service itself failed.
    fn filesystem(&mut self, command: u64, arguments: [u64; 3]) -> Result<[u64; 3], u64> {
        let Some(filesystem) = self.filesystem.as_deref_mut() else {
            return Err(38);
        };
        let handle = filesystem.handle();
        match filesystem.filesystem_request(handle, self.storage, command, arguments) {
            Ok((0, values)) => Ok(values),
            Ok((status, _)) => Err(status),
            Err(_) => Err(5),
        }
    }

    fn open(&mut self, path: &[u8], flags: u64) -> Result<[u64; 3], u64> {
        let Some(filesystem) = self.filesystem.as_deref_mut() else {
            return Err(38);
        };
        filesystem.write_payload(path);
        self.filesystem(
            crate::world::fs::COMMAND_OPEN,
            [0, flags, path.len() as u64],
        )
    }

    fn file_read(
        &mut self,
        path: &[u8],
        words: [u64; 3],
        out: &mut [u8; EFFECT_BYTES],
    ) -> Result<(u64, usize), u64> {
        let offset = words[1] as usize;
        let from = if words[2] == 1 {
            // From the end: the file's length less the offset asked.
            let [_, length, _] = self.open(path, 0)?;
            (length as usize).saturating_sub(offset)
        } else {
            offset
        };
        let read = self.read_file_from(path, from, out)?;
        Ok((read as u64, read))
    }

    /// A file's bytes into `out`, as many as it holds: the effect word's
    /// read, and the loader's.
    fn read_file(&mut self, path: &[u8], out: &mut [u8]) -> Result<usize, u64> {
        self.read_file_from(path, 0, out)
    }

    /// Bytes of a file from `from`, at most `out`'s length: how many, 0 at
    /// the end; a reader of a file too large to hold walks it this way.
    #[inline(never)]
    fn read_file_from(&mut self, path: &[u8], from: usize, out: &mut [u8]) -> Result<usize, u64> {
        use crate::world::fs;
        let [entry, length, kind] = self.open(path, 0)?;
        if kind == fs::KIND_DIRECTORY {
            return Err(21);
        }
        let wanted = (length as usize).min(from.saturating_add(out.len()));
        let mut offset = from;
        while offset < wanted {
            let chunk = (wanted - offset).min(crate::world::BLOCK_BYTES);
            let [count, _, _] =
                self.filesystem(fs::COMMAND_READ, [entry, offset as u64, chunk as u64])?;
            let count = (count as usize).min(chunk);
            if count == 0 {
                break;
            }
            let filesystem = self.filesystem.as_deref_mut().ok_or(38_u64)?;
            for index in 0..count {
                out[offset - from + index] = filesystem.read_block(index);
            }
            offset += count;
        }
        Ok(offset - from)
    }

    fn file_write(
        &mut self,
        path: &[u8],
        content: &[u8],
        append: bool,
    ) -> Result<(u64, usize), u64> {
        use crate::world::fs;
        let [entry, length, kind] = self.open(path, fs::O_CREAT_BIT | fs::O_WRONLY_BIT)?;
        if kind == fs::KIND_DIRECTORY {
            return Err(21);
        }
        let mut offset = if append {
            length
        } else {
            self.filesystem(fs::COMMAND_TRUNCATE, [entry, 0, 0])?;
            0
        };
        let mut written = 0;
        while written < content.len() {
            let chunk = (content.len() - written).min(crate::world::BLOCK_BYTES);
            let filesystem = self.filesystem.as_deref_mut().ok_or(38_u64)?;
            for (index, byte) in content[written..written + chunk].iter().enumerate() {
                filesystem.write_block(index, *byte);
            }
            let [count, end, _] = self.filesystem(
                fs::COMMAND_WRITE,
                [
                    entry,
                    if append { fs::APPEND_OFFSET } else { offset },
                    chunk as u64,
                ],
            )?;
            if count == 0 {
                break;
            }
            written += count as usize;
            offset = end;
        }
        Ok((written as u64, 0))
    }

    fn file_list(
        &mut self,
        path: &[u8],
        out: &mut [u8; EFFECT_BYTES],
    ) -> Result<(u64, usize), u64> {
        use crate::world::fs;
        let path = if path.is_empty() { &b"/"[..] } else { path };
        let [directory, _, _] = self.open(path, fs::O_DIRECTORY_BIT)?;
        let mut position = 0;
        let mut length = 0;
        while self
            .filesystem(fs::COMMAND_LIST, [directory, position, 0])
            .is_ok()
        {
            let filesystem = self.filesystem.as_deref_mut().ok_or(38_u64)?;
            let name_length = (filesystem.name_length() as usize).min(32);
            if length + name_length + 1 > EFFECT_BYTES {
                break;
            }
            for offset in 0..name_length {
                out[length + offset] = filesystem.read_payload(offset);
            }
            length += name_length;
            out[length] = b'\n';
            length += 1;
            position += 1;
        }
        Ok((position, length))
    }

    /// Seconds into the day, from the clock driver where there is one:
    /// x86-64 has it; a board has no clock driver and answers "no service".
    fn clock(&mut self) -> Result<(u64, usize), u64> {
        let Some(clock) = self.clock.as_deref_mut() else {
            return Err(38);
        };
        #[cfg(not(target_arch = "x86_64"))]
        {
            let _ = clock;
            Err(38)
        }
        #[cfg(target_arch = "x86_64")]
        {
            let handle = clock.handle();
            match clock.read_clock(handle) {
                Ok(Some(packed)) => {
                    let seconds = packed & 0xff;
                    let minutes = (packed >> 8) & 0xff;
                    let hours = (packed >> 16) & 0xff;
                    Ok((hours * 3600 + minutes * 60 + seconds, 0))
                }
                _ => Err(5),
            }
        }
    }
}

/// The most agents the world can hold at once, and the longest name (a
/// cell prefix without its dash).
const MAX_AGENTS: usize = 8;
const AGENT_NAME_BYTES: usize = 24;
/// Spins to wait for a line at the prompt between steps: a sentence typed
/// while agents run is heard, and `:stop` ends the run.
const AGENTS_PROMPT_POLLS: usize = 20_000;
/// The loop's three shapes: `:drive` steps one program as the desktop's
/// driver, `:play` steps one program as a window's player, `:agents`
/// steps every agent whose needs are met.
#[derive(Clone, Copy, PartialEq)]
enum LoopMode {
    Drive,
    Play,
    Agents,
}

/// A line at the prompt if one is waiting, without holding the loop.
#[inline(never)]
fn serial_peek_line(serial: &mut ServiceDomain, out: &mut [u8; PAYLOAD_BYTES]) -> Option<usize> {
    let handle = serial.handle();
    let mut length = 0;
    for _ in 0..AGENTS_PROMPT_POLLS {
        match serial.read_console(handle) {
            Ok(Some(b'\n')) | Ok(Some(b'\r')) => {
                if length > 0 {
                    return Some(length);
                }
            }
            Ok(Some(byte)) => {
                if length < out.len() {
                    out[length] = byte;
                    length += 1;
                }
            }
            Ok(None) => {
                if length == 0 {
                    return None;
                }
                core::hint::spin_loop();
            }
            Err(_) => return None,
        }
    }
    None
}

/// The forms of a needs list: `(file "NAME")`, `(window)`, `(process)`,
/// `(done NAME)`, `(after SECONDS)`. Each yields
/// its head word and its argument (quotes stripped).
#[inline(never)]
fn needs_forms(text: &[u8]) -> impl Iterator<Item = (&[u8], &[u8])> {
    text.split(|byte| *byte == b'(').skip(1).map(|form| {
        let form = form.split(|byte| *byte == b')').next().unwrap_or(b"");
        let form = trim(form);
        let (head, rest) = match form.iter().position(|byte| *byte == b' ') {
            Some(space) => (&form[..space], trim(&form[space + 1..])),
            None => (form, &b""[..]),
        };
        let rest = rest
            .strip_prefix(b"\"")
            .and_then(|rest| rest.strip_suffix(b"\""))
            .unwrap_or(rest);
        (head, rest)
    })
}

/// Whether a file is present, and the clock's seconds: the facts the
/// loop checks through the desktop's own effect host.
#[inline(never)]
fn file_present(
    serial: &mut ServiceDomain,
    current: &mut Scene,
    storage: &mut ServiceDomain,
    filesystem: Option<&mut ServiceDomain>,
    clock: Option<&mut ServiceDomain>,
    path: &[u8],
) -> bool {
    let mut tee = Tee {
        serial,
        terminal: &mut current.terminal,
    };
    let mut host = EffectHost {
        storage,
        filesystem,
        console: &mut tee,
        clock,
    };
    host.open(path, 0).is_ok()
}

#[inline(never)]
fn seconds_now(
    serial: &mut ServiceDomain,
    current: &mut Scene,
    storage: &mut ServiceDomain,
    filesystem: Option<&mut ServiceDomain>,
    clock: Option<&mut ServiceDomain>,
) -> u64 {
    let mut tee = Tee {
        serial,
        terminal: &mut current.terminal,
    };
    let mut host = EffectHost {
        storage,
        filesystem,
        console: &mut tee,
        clock,
    };
    host.clock().map(|(seconds, _)| seconds).unwrap_or(0)
}

/// `:handover NAME STEPS`, performed: NAME is loaded over the world of
/// programs, the game it plays is given time to draw its first frame,
/// the front-most window a live process owns takes the keyboard, and the
/// program plays for STEPS. A drive loop that decides on a handover ends
/// and performs it; one loop never runs inside another.
#[allow(clippy::too_many_arguments)]
#[inline(never)]
fn perform_handover(
    machine: &mut arch::Machine,
    compositor: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    evaluator: &mut arch::Domain,
    storage: &mut ServiceDomain,
    mut filesystem: Option<&mut ServiceDomain>,
    serial: &mut ServiceDomain,
    mut clock: Option<&mut ServiceDomain>,
    recovery: &mut Option<LiveRecovery>,
    kernel: &mut Option<KernelRecovery>,
    current: &mut Scene,
    previous: &mut Scene,
    scene_revision: &mut u8,
    evaluator_revision: &mut u64,
    workspace: &mut Workspace,
    committed_workspace: &mut Workspace,
    generation: &mut u64,
    dirty: &mut bool,
    running: &mut Option<&'static mut crate::process::Run>,
    rest: &[u8],
) -> StatusLine {
    let mut words = rest
        .split(|byte| *byte == b' ')
        .filter(|word| !word.is_empty());
    let name = words.next().unwrap_or(b"");
    let steps = words.next().unwrap_or(b"1");
    let mut wait_prefix = None;
    let mut companion = None;
    for option in words {
        if let Some(prefix) = option.strip_prefix(b"wait=") {
            wait_prefix = Some(prefix);
        } else if let Some(name) = option.strip_prefix(b"join=") {
            companion = Some(name);
        } else {
            return StatusLine::new(b"USE :HANDOVER NAME STEPS [WAIT=PREFIX] [JOIN=NAME]");
        }
    }
    let with_agents = companion.is_some();
    let mut play_line = StatusLine::new(if with_agents { b":agents " } else { b":play " });
    play_line.push(steps);
    {
        let mut tee = Tee {
            serial: &mut *serial,
            terminal: &mut current.terminal,
        };
        let mut host = EffectHost {
            storage: &mut *storage,
            filesystem: filesystem.as_deref_mut(),
            console: &mut tee,
            clock: clock.as_deref_mut(),
        };
        let mut catalog = [0; APP_CATALOG_BYTES];
        let program = match find_program(name, &mut host, &mut catalog) {
            Ok(Some(program)) => program,
            Ok(None) => return StatusLine::new(b"NO SUCH PROGRAM TO HAND OVER TO"),
            Err(message) => return StatusLine::new(message),
        };
        let status = load_program(
            &program,
            evaluator,
            evaluator_revision,
            workspace,
            dirty,
            &mut host,
        );
        if status.get() != program.ready {
            return status;
        }
    }
    if let (Some(prefix), Some(run)) = (wait_prefix, running.as_deref_mut()) {
        let mut waited = 0;
        while waited < 200
            && !current.terminal.last[..usize::from(current.terminal.last_length)]
                .starts_with(prefix)
        {
            if play_passes(
                machine,
                compositor,
                inputs.as_deref_mut(),
                storage,
                filesystem.as_deref_mut(),
                serial,
                current,
                run,
                PLAY_PAUSE_PASSES,
                true,
            ) {
                break;
            }
            waited += 1;
        }
    }
    let listening =
        |slot: &u8| current.windows[usize::from(*slot)].is_some_and(|window| window.listens());
    if !current.focus.as_ref().is_some_and(listening) {
        current.focus = current
            .order
            .iter()
            .rev()
            .copied()
            .find(|slot| listening(slot));
    }
    if let Some(name) = companion {
        let mut tee = Tee {
            serial: &mut *serial,
            terminal: &mut current.terminal,
        };
        let mut host = EffectHost {
            storage: &mut *storage,
            filesystem: filesystem.as_deref_mut(),
            console: &mut tee,
            clock: clock.as_deref_mut(),
        };
        let mut catalog = [0; APP_CATALOG_BYTES];
        let program = match find_program(name, &mut host, &mut catalog) {
            Ok(Some(program)) => program,
            Ok(None) => return StatusLine::new(b"NO SUCH PROGRAM TO JOIN"),
            Err(message) => return StatusLine::new(message),
        };
        let joined = join_program(
            &program,
            evaluator,
            evaluator_revision,
            workspace,
            dirty,
            &mut host,
        );
        if joined.get() != program.ready {
            return joined;
        }
    }
    execute_workshop(
        machine,
        compositor,
        inputs,
        evaluator,
        storage,
        filesystem,
        serial,
        clock,
        recovery,
        kernel,
        current,
        previous,
        scene_revision,
        evaluator_revision,
        workspace,
        committed_workspace,
        generation,
        dirty,
        running,
        play_line.get(),
    )
}

/// `:agents STEPS [HOLD]`: every program in the world that defines
/// `NAME-step` (NAME its cell prefix without the dash) is an agent. Each
/// step, each agent's `(NAME-needs)` is read — a list of facts the desktop
/// checks without asking anyone: a file present, a listening window
/// focused, a process running, another agent done, seconds passed; a
/// fact only the judge can settle is one the program asks in its own
/// step and defines as a need, so the loop never waits on a reply — and an
/// agent whose needs are met steps once: with `(window)` among them as
/// the play loop steps (the game paused, the window looked at, keys held
/// for `hold` passes), otherwise as the drive loop steps (the desktop
/// looked at, a command line typed). Between steps a line at the prompt
/// is heard: a sentence becomes the task the requests carry, and `:stop`
/// ends the run. The run ends when every agent has said `done`.
#[allow(clippy::too_many_arguments)]
fn agents(
    mode: LoopMode,
    machine: &mut arch::Machine,
    compositor: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    evaluator: &mut arch::Domain,
    storage: &mut ServiceDomain,
    mut filesystem: Option<&mut ServiceDomain>,
    serial: &mut ServiceDomain,
    mut clock: Option<&mut ServiceDomain>,
    recovery: &mut Option<LiveRecovery>,
    kernel: &mut Option<KernelRecovery>,
    current: &mut Scene,
    previous: &mut Scene,
    scene_revision: &mut u8,
    evaluator_revision: &mut u64,
    workspace: &mut Workspace,
    committed_workspace: &mut Workspace,
    generation: &mut u64,
    dirty: &mut bool,
    running: &mut Option<&'static mut crate::process::Run>,
    line: &[u8],
    steps: usize,
    hold: usize,
) -> StatusLine {
    macro_rules! evaluate {
        ($form:expr) => {{
            let mut tee = Tee {
                serial: &mut *serial,
                terminal: &mut current.terminal,
            };
            let mut host = EffectHost {
                storage: &mut *storage,
                filesystem: filesystem.as_deref_mut(),
                console: &mut tee,
                clock: clock.as_deref_mut(),
            };
            evaluate_form(evaluator, evaluator_revision, $form, &mut host)
        }};
    }
    macro_rules! say {
        ($text:expr) => {{
            let mut tee = Tee {
                serial: &mut *serial,
                terminal: &mut current.terminal,
            };
            crate::process::Console::write(&mut tee, $text);
        }};
    }
    // The agents: for `:agents`, the programs whose first cell is in the
    // world and whose step function is bound; for `:drive` and `:play`,
    // the one program named by its step function.
    let mut names = [[0_u8; AGENT_NAME_BYTES]; MAX_AGENTS];
    let mut lengths = [0_usize; MAX_AGENTS];
    let mut count = 0;
    let mut add = |name: &[u8],
                   names: &mut [[u8; AGENT_NAME_BYTES]; MAX_AGENTS],
                   lengths: &mut [usize; MAX_AGENTS]| {
        if count < MAX_AGENTS && name.len() <= AGENT_NAME_BYTES {
            names[count][..name.len()].copy_from_slice(name);
            lengths[count] = name.len();
            count += 1;
        }
    };
    match mode {
        LoopMode::Drive => {
            if evaluate!(b"drive-step").is_none_or(|value| value.get() == b"nil") {
                return StatusLine::new(b"NO PROGRAM TO DRIVE - :LOAD DESKTOP-AGENT");
            }
            add(b"drive", &mut names, &mut lengths);
        }
        LoopMode::Play => {
            if running.is_none() {
                return StatusLine::new(b"NO PROGRAM TO PLAY - :EXEC ONE");
            }
            if !current.focus.is_some_and(|slot| {
                current.windows[usize::from(slot)].is_some_and(|window| window.listens())
            }) {
                return StatusLine::new(b"NO WINDOW TO PLAY - CLICK ONE");
            }
            add(b"play", &mut names, &mut lengths);
        }
        LoopMode::Agents => {
            // Every program in the world, carried or joined from a file: a
            // cell `NAME-0` names it, and `NAME-step` bound makes it an agent.
            for ordinal in 0..workspace.count() {
                let Some(cell) = workspace.cell(ordinal) else {
                    continue;
                };
                let Some(name) = cell.name().strip_suffix(b"-0") else {
                    continue;
                };
                let mut step_name = StatusLine::new(name);
                step_name.push(b"-step");
                if evaluate!(step_name.get()).is_none_or(|value| value.get() == b"nil") {
                    continue;
                }
                add(name, &mut names, &mut lengths);
            }
            if count == 0 {
                return StatusLine::new(b"NO AGENTS - :LOAD OR :JOIN A PROGRAM WITH NAME-STEP");
            }
        }
    }
    let label: &[u8] = match mode {
        LoopMode::Drive => b"drive: ",
        LoopMode::Play => b"play: ",
        LoopMode::Agents => b"agents: ",
    };
    let mut ended = false;
    let mut handover: Option<StatusLine> = None;
    let mut done = [false; MAX_AGENTS];
    let started = seconds_now(
        serial,
        current,
        storage,
        filesystem.as_deref_mut(),
        clock.as_deref_mut(),
    );
    let mut ran = 0;
    let mut all_done = false;
    for step in 1..=steps {
        // A line at the prompt between steps, when agents run beside it: one
        // kept from a reply's wait, or one waiting now.
        let mut heard = [0_u8; PAYLOAD_BYTES];
        let kept = take_heard(&mut heard);
        let waiting = if kept > 0 {
            Some(kept)
        } else if mode == LoopMode::Agents {
            serial_peek_line(serial, &mut heard)
        } else {
            None
        };
        if mode == LoopMode::Agents
            && waiting.is_some_and(|length| {
                let heard = trim(&heard[..length]);
                if heard == b":stop" {
                    true
                } else {
                    if is_prose(heard) {
                        // A sentence is a fact: the task the requests carry,
                        // and the file `task` any agent's needs can wait on
                        // and any step can read.
                        set_intent(heard);
                        let mut tee = Tee {
                            serial: &mut *serial,
                            terminal: &mut current.terminal,
                        };
                        let mut host = EffectHost {
                            storage: &mut *storage,
                            filesystem: filesystem.as_deref_mut(),
                            console: &mut tee,
                            clock: clock.as_deref_mut(),
                        };
                        let _ = host.file_write(b"task", heard, false);
                        let mut said = StatusLine::new(b"agents: heard ");
                        said.push(heard);
                        said.push(b"\n");
                        say!(said.get());
                    }
                    false
                }
            })
        {
            say!(b"agents: stopped\n");
            break;
        }
        for index in 0..count {
            if done[index] {
                continue;
            }
            let name = &names[index][..lengths[index]];
            // The needs, and whether each is met.
            let mut needs_name = StatusLine::new(b"(");
            needs_name.push(name);
            needs_name.push(b"-needs)");
            let needs = if mode == LoopMode::Agents {
                evaluate!(needs_name.get())
            } else {
                None
            };
            let needs_text = needs.as_ref().map(|value| value.get()).unwrap_or(b"nil");
            let mut window_step = mode == LoopMode::Play;
            let mut unmet: Option<StatusLine> = None;
            for (head, argument) in needs_forms(needs_text) {
                let met = match head {
                    b"file" => file_present(
                        serial,
                        current,
                        storage,
                        filesystem.as_deref_mut(),
                        clock.as_deref_mut(),
                        argument,
                    ),
                    b"window" => {
                        window_step = true;
                        current.focus.is_some_and(|slot| {
                            current.windows[usize::from(slot)]
                                .is_some_and(|window| window.listens())
                        })
                    }
                    b"process" => running.is_some(),
                    b"done" => (0..count)
                        .any(|other| &names[other][..lengths[other]] == argument && done[other]),
                    b"after" => {
                        let seconds = argument
                            .iter()
                            .take_while(|byte| byte.is_ascii_digit())
                            .fold(0_u64, |n, byte| n * 10 + u64::from(byte - b'0'));
                        let now = seconds_now(
                            serial,
                            current,
                            storage,
                            filesystem.as_deref_mut(),
                            clock.as_deref_mut(),
                        );
                        now.wrapping_sub(started) >= seconds
                    }
                    _ => true,
                };
                if !met && unmet.is_none() {
                    let mut waits = StatusLine::new(head);
                    if !argument.is_empty() {
                        waits.push(b" ");
                        waits.push(argument);
                    }
                    unmet = Some(waits);
                }
            }
            if let Some(waits) = unmet {
                let mut said = StatusLine::new(b"agents: step ");
                said.number_u64(step as u64);
                said.push(b" ");
                said.push(name);
                said.push(b" waits ");
                said.push(waits.get());
                said.push(b"\n");
                say!(said.get());
                continue;
            }
            // Look, then step; a request the step made is relayed and the
            // step asked again with the answer.
            let mut step_name = StatusLine::new(b"(");
            step_name.push(name);
            step_name.push(b"-step)");
            let mut look = [0_u8; LOOK_BYTES];
            let slot = current.focus.map(usize::from);
            if window_step {
                if let (Some(pause), Some(slot)) = (
                    evaluate!(b"(play-pause)").and_then(|key| play_key(key.get())),
                    slot,
                ) {
                    if let Some(run) = running.as_deref_mut() {
                        let window = current.windows[slot].as_mut().expect("the focused window");
                        inject(window, pause, true);
                        inject(window, pause, false);
                        if play_passes(
                            machine,
                            compositor,
                            inputs.as_deref_mut(),
                            storage,
                            filesystem.as_deref_mut(),
                            serial,
                            current,
                            run,
                            PLAY_PAUSE_PASSES,
                            true,
                        ) {
                            *running = None;
                            ended = true;
                        }
                    }
                }
                match slot.and_then(|slot| current.windows[slot].as_ref()) {
                    Some(window) => observe(window, &current.terminal, &mut look),
                    None => observe_desktop(current, running.is_some(), &mut look),
                }
            } else {
                observe_desktop(current, running.is_some(), &mut look);
            }
            for (offset, byte) in look.iter().enumerate() {
                evaluator.core().write_observation(offset, *byte);
            }
            if evaluator_request(evaluator, shared::COMMAND_EVALUATOR_OBSERVE, b"").is_err() {
                return StatusLine::new(b"THE EVALUATOR COULD NOT LOOK");
            }
            let Some(mut decision) = evaluate!(step_name.get()) else {
                return StatusLine::new(match mode {
                    LoopMode::Drive => b"DRIVE-STEP FAILED - LOAD A DRIVE AGENT",
                    LoopMode::Play => b"PLAY-STEP FAILED - LOAD A PLAY AGENT",
                    LoopMode::Agents => b"STEP FAILED - :LOAD THE AGENT AGAIN",
                });
            };
            // A request the step made is relayed and the step asked again
            // with the answer; a step that asks again on the answer (a
            // second question that depends on the first) is served within
            // the same step, up to a bound, since the world holds one
            // pending request and another agent's step would overwrite it.
            // The operator's sentence goes with every request, a window's
            // too: the judge reads it beside the picture.
            let task = intent();
            for _ in 0..4 {
                if relay_request(
                    evaluator,
                    serial,
                    storage,
                    filesystem.as_deref_mut(),
                    &look,
                    task,
                ) != Some(true)
                {
                    break;
                }
                flush_page(
                    serial,
                    current,
                    storage,
                    filesystem.as_deref_mut(),
                    clock.as_deref_mut(),
                );
                if let Some(again) = evaluate!(step_name.get()) {
                    decision = again;
                }
            }
            let text = decision.get();
            let text = text
                .strip_prefix(b"\"")
                .and_then(|rest| rest.strip_suffix(b"\""))
                .unwrap_or(text);
            let mut command = StatusLine::new(trim(text));
            let mut report = StatusLine::new(label);
            report.push(b"step ");
            report.number_u64(step as u64);
            if mode == LoopMode::Agents {
                report.push(b" ");
                report.push(name);
            }
            report.push(if window_step { b" keys " } else { b" do " });
            report.push(command.get());
            let mut reason_name = StatusLine::new(name);
            reason_name.push(b"-reason");
            if let Some(reason) = evaluate!(reason_name.get()).filter(|r| r.get() != b"nil") {
                report.push(b" reason ");
                report.push(reason.get());
            }
            report.push(b"\n");
            say!(report.get());
            ran = step;
            let typed = command.get();
            if typed == b"done" {
                done[index] = true;
                continue;
            }
            // A handover ends a drive: the desktop loads the named program
            // and plays it after the loop returns, since one loop cannot
            // run inside another.
            if let Some(rest) = command_argument(typed, b":handover ") {
                let mut status = StatusLine::new(b"HANDOVER ");
                status.push(rest);
                handover = Some(status);
                break;
            }
            if window_step {
                let mut keys = [0; PLAY_KEYS_HELD];
                let held = keys_named(typed, &mut keys);
                let pause = evaluate!(b"(play-pause)").and_then(|key| play_key(key.get()));
                if let Some(slot) = slot {
                    if let Some(window) = current.windows[slot].as_mut() {
                        for key in &keys[..held] {
                            inject(window, *key, true);
                        }
                        if let Some(key) = pause {
                            inject(window, key, true);
                            inject(window, key, false);
                        }
                    }
                }
                if let Some(run) = running.as_deref_mut() {
                    if play_passes(
                        machine,
                        compositor,
                        inputs.as_deref_mut(),
                        storage,
                        filesystem.as_deref_mut(),
                        serial,
                        current,
                        run,
                        hold,
                        false,
                    ) {
                        *running = None;
                        ended = true;
                    } else if let Some(slot) = slot {
                        if !run.alive(slot_owner(current, slot)) {
                            ended = true;
                        }
                    }
                }
                if let Some(window) = slot.and_then(|slot| current.windows[slot].as_mut()) {
                    for key in &keys[..held] {
                        inject(window, *key, false);
                    }
                }
            } else if typed.is_empty() || typed == b"wait" || typed == b"nil" {
                command = StatusLine::new(b"WAITED");
            } else if drive_refuses(typed) {
                command = StatusLine::new(b"REFUSED");
            } else {
                let status = execute_workshop(
                    machine,
                    compositor,
                    inputs.as_deref_mut(),
                    evaluator,
                    storage,
                    filesystem.as_deref_mut(),
                    serial,
                    clock.as_deref_mut(),
                    recovery,
                    kernel,
                    current,
                    previous,
                    scene_revision,
                    evaluator_revision,
                    workspace,
                    committed_workspace,
                    generation,
                    dirty,
                    running,
                    typed,
                );
                command = status;
            }
            if !window_step {
                // What the command said is the last line the program sees
                // next; a running process goes on meanwhile.
                let mut said = StatusLine::new(label);
                said.push(command.get());
                said.push(b"\n");
                say!(said.get());
                if let Some(run) = running.as_deref_mut() {
                    if play_passes(
                        machine,
                        compositor,
                        inputs.as_deref_mut(),
                        storage,
                        filesystem.as_deref_mut(),
                        serial,
                        current,
                        run,
                        hold,
                        false,
                    ) {
                        *running = None;
                    }
                }
            }
            if ended {
                break;
            }
        }
        current.terminal.dirty = false;
        // What the programs painted this step: the world's scene, pulled
        // and shown whole when it changed, so a tool an agent runs is seen
        // as it runs.
        let painted = current.rectangles;
        if mode == LoopMode::Agents {
            let _ =
                synchronize_language_scene(evaluator, compositor, inputs.as_deref_mut(), current);
        }
        let frame = materialize(
            *current,
            Some(line),
            match mode {
                LoopMode::Drive => b"DRIVING",
                LoopMode::Play => b"PLAYING",
                LoopMode::Agents => b"AGENTS",
            },
        )
        .unwrap_or_else(|reason| failed(reason));
        if painted != current.rectangles {
            render(compositor, inputs.as_deref_mut(), &frame)
                .unwrap_or_else(|reason| failed(reason));
        } else {
            render_region(compositor, inputs.as_deref_mut(), &frame, TERMINAL_REGION)
                .unwrap_or_else(|reason| failed(reason));
        }
        if ended || handover.is_some() {
            break;
        }
        if (0..count).all(|index| done[index]) {
            all_done = true;
            break;
        }
    }
    if let Some(status) = handover {
        let mut rest = [0_u8; PAYLOAD_BYTES];
        let asked = status.get();
        let asked = asked.strip_prefix(b"HANDOVER ").unwrap_or(asked);
        rest[..asked.len()].copy_from_slice(asked);
        return perform_handover(
            machine,
            compositor,
            inputs,
            evaluator,
            storage,
            filesystem,
            serial,
            clock,
            recovery,
            kernel,
            current,
            previous,
            scene_revision,
            evaluator_revision,
            workspace,
            committed_workspace,
            generation,
            dirty,
            running,
            &rest[..asked.len()],
        );
    }
    if ended {
        return StatusLine::new(b"PROCESS ENDED");
    }
    let mut status = StatusLine::new(match (mode, all_done) {
        (LoopMode::Drive, true) => &b"DRIVE DONE AFTER "[..],
        (LoopMode::Drive, false) => b"DROVE ",
        (LoopMode::Play, _) => b"PLAYED ",
        (LoopMode::Agents, true) => b"AGENTS DONE AFTER ",
        (LoopMode::Agents, false) => b"AGENTS RAN ",
    });
    status.number_u64(ran as u64);
    status.push(b" STEPS");
    status
}

/// The most a program file may hold; the supervisor reads it whole.
const PROGRAM_FILE_BYTES: usize = 16384;

/// The next top-level form of a program from `from`: its byte range. Space
/// and `;` comments are skipped; a list runs to its matching parenthesis,
/// with strings and their escapes respected; anything else is an atom to
/// the next space. An unbalanced list runs to the end and the evaluator
/// says what is wrong with it.
fn next_form(source: &[u8], mut from: usize) -> Option<(usize, usize)> {
    loop {
        while from < source.len() && source[from].is_ascii_whitespace() {
            from += 1;
        }
        if from >= source.len() {
            return None;
        }
        if source[from] != b';' {
            break;
        }
        while from < source.len() && source[from] != b'\n' {
            from += 1;
        }
    }
    let start = from;
    let list =
        source[from] == b'(' || (source[from] == b'\'' && source.get(from + 1) == Some(&b'('));
    if !list {
        let mut at = from;
        while at < source.len() && !source[at].is_ascii_whitespace() {
            at += 1;
        }
        return Some((start, at));
    }
    let (mut depth, mut in_string, mut escaped, mut at) = (0_usize, false, false, from);
    while at < source.len() {
        let byte = source[at];
        if in_string {
            if escaped {
                escaped = false;
            } else if byte == b'\\' {
                escaped = true;
            } else if byte == b'"' {
                in_string = false;
            }
        } else if byte == b'"' {
            in_string = true;
        } else if byte == b';' {
            while at < source.len() && source[at] != b'\n' {
                at += 1;
            }
            continue;
        } else if byte == b'(' {
            depth += 1;
        } else if byte == b')' {
            depth = depth.saturating_sub(1);
            if depth == 0 {
                return Some((start, at + 1));
            }
        }
        at += 1;
    }
    Some((start, source.len()))
}

/// Load a program from a file in the filesystem region: every top-level
/// form evaluated in order, each its own transaction with the desktop
/// answering its effects. The first form that fails stops the load and
/// says so; the forms before it stay. A form is still one shared-page
/// payload, so a form longer than that is refused by size, not parsed.
/// The install's I/O: the file through the effect host's filesystem
/// service, the region's sectors through its storage driver.
struct InstallSource<'a, 'b> {
    host: &'a mut EffectHost<'b>,
    path: &'a [u8],
    missing: bool,
}

impl crate::region::InstallIo for InstallSource<'_, '_> {
    fn read_sector(&mut self, lba: u32, sector: &mut [u8; 512]) -> Result<(), &'static str> {
        crate::workspace::read_sector(self.host.storage, lba, sector)
    }

    fn write_sector(&mut self, lba: u32, sector: &[u8; 512]) -> Result<(), &'static str> {
        crate::workspace::write_sector(self.host.storage, lba, sector)
    }

    fn flush(&mut self) -> Result<(), &'static str> {
        crate::workspace::flush(self.host.storage)
    }

    fn read_source(&mut self, offset: usize, out: &mut [u8]) -> Result<usize, &'static str> {
        match self.host.read_file_from(self.path, offset, out) {
            Ok(count) => Ok(count),
            Err(2) => {
                self.missing = true;
                Err("no such file")
            }
            Err(38) => Err("no filesystem service"),
            Err(_) => Err("the file could not be read"),
        }
    }
}

fn load_file(
    evaluator: &mut arch::Domain,
    evaluator_revision: &mut u64,
    path: &[u8],
    host: &mut EffectHost<'_>,
) -> StatusLine {
    let mut source = [0_u8; PROGRAM_FILE_BYTES];
    let length = match host.read_file(path, &mut source) {
        Ok(length) => length,
        Err(2) => return StatusLine::new(b"NO SUCH FILE"),
        Err(38) => return StatusLine::new(b"NO FILESYSTEM SERVICE"),
        Err(_) => return StatusLine::new(b"THE FILE COULD NOT BE READ"),
    };
    let mut from = 0;
    let mut count = 0_u64;
    while let Some((start, end)) = next_form(&source[..length], from) {
        from = end;
        let mut report = StatusLine::new(b"LOADED ");
        report.number_u64(count);
        if end - start > PAYLOAD_BYTES {
            report.push(b" FORMS THEN FORM ");
            report.number_u64(count + 1);
            report.push(b" EXCEEDS 256 BYTES");
            return report;
        }
        let before = *evaluator_revision;
        let reply = evaluate_status(
            evaluator,
            evaluator_revision,
            shared::COMMAND_EVALUATE,
            &source[start..end],
            host,
        );
        if *evaluator_revision == before {
            report.push(b" FORMS THEN ");
            report.push(reply.get());
            return report;
        }
        count += 1;
    }
    let mut report = StatusLine::new(b"LOADED ");
    report.number_u64(count);
    report.push(b" FORMS FROM ");
    report.push(path);
    report
}

/// Evaluate one form with the desktop answering its effects: the rendered
/// value, or none when the form failed or the evaluator could not run.
fn evaluate_form(
    evaluator: &mut arch::Domain,
    revision: &mut u64,
    form: &[u8],
    host: &mut EffectHost<'_>,
) -> Option<StatusLine> {
    let reply = crate::native_session::request_with(
        evaluator,
        shared::COMMAND_EVALUATE,
        form,
        &mut |evaluator| host.answer(evaluator),
    )
    .ok()?;
    *revision = reply.revision;
    (!reply.error).then(|| StatusLine::new(&reply.bytes[..reply.length]))
}

/// `evaluator_status`, with the desktop answering effects.
fn evaluate_status(
    evaluator: &mut arch::Domain,
    revision: &mut u64,
    command: u64,
    source: &[u8],
    host: &mut EffectHost<'_>,
) -> StatusLine {
    match crate::native_session::request_with(evaluator, command, source, &mut |evaluator| {
        host.answer(evaluator)
    }) {
        Ok(reply) => {
            *revision = reply.revision;
            let status = StatusLine::new(&reply.bytes[..reply.length]);
            if reply.error {
                console::write("evaluator transaction rolled back\n");
            }
            status
        }
        Err(reason) => StatusLine::new(reason.as_bytes()),
    }
}

fn evaluator_status(
    evaluator: &mut arch::Domain,
    revision: &mut u64,
    command: u64,
    source: &[u8],
) -> StatusLine {
    match evaluator_request(evaluator, command, source) {
        Ok(reply) => {
            *revision = reply.revision;
            let status = StatusLine::new(&reply.bytes[..reply.length]);
            if reply.error {
                console::write("evaluator transaction rolled back\n");
            }
            status
        }
        Err(reason) => StatusLine::new(reason.as_bytes()),
    }
}

fn inspect_status(scene: Scene, revision: u8) -> StatusLine {
    let mut status = StatusLine::new(b"REV ");
    status.number(revision);
    status.push(b" WS ");
    status.number(scene.workspace);
    status.push(b" ");
    status.push(match scene.accent {
        1 => b"CYAN",
        2 => b"AMBER",
        _ => b"VIOLET",
    });
    status
}

fn commit_scene(
    compositor: &mut arch::Domain,
    inputs: Option<&mut Inputs<'_>>,
    current: &mut Scene,
    previous: &mut Scene,
    revision: &mut u8,
    candidate: Scene,
) -> Result<u64, &'static str> {
    let frame = materialize(candidate, None, b"")?;
    render(compositor, inputs, &frame)?;
    let digest = checksum(compositor)?;
    if digest == 0 {
        return Err("candidate rendered an empty digest");
    }
    *previous = *current;
    *current = candidate;
    *revision = revision.saturating_add(1);
    Ok(digest)
}

fn execute(
    compositor: &mut arch::Domain,
    inputs: Option<&mut Inputs<'_>>,
    current: &mut Scene,
    previous: &mut Scene,
    revision: &mut u8,
    line: &[u8],
) -> StatusLine {
    let intent = match parse_intent(line) {
        Ok(intent) => intent,
        Err(reason) => return StatusLine::new(reason.as_bytes()),
    };
    if matches!(intent, Intent::Help) {
        return StatusLine::new(b"ACCENT WORKSPACE TITLE ROLLBACK");
    }
    if matches!(intent, Intent::Inspect) {
        return inspect_status(*current, *revision);
    }
    let mut candidate = *current;
    match intent {
        Intent::Accent(accent) => candidate.accent = accent,
        Intent::Workspace(workspace) => candidate.workspace = workspace,
        Intent::Title(title, length) => {
            candidate.title = title;
            candidate.title_len = length;
        }
        Intent::Rollback => {
            candidate = *previous;
            // What processes made is not part of the scene transaction.
            candidate.windows = current.windows;
            candidate.terminal = current.terminal;
        }
        Intent::Inspect | Intent::Help => unreachable!(),
    }
    match commit_scene(compositor, inputs, current, previous, revision, candidate) {
        Ok(_) => {
            let mut status = StatusLine::new(b"COMMITTED REV ");
            status.number(*revision);
            status
        }
        Err(_) => StatusLine::new(b"TRANSACTION ABORTED"),
    }
}

enum Input {
    /// A byte from the serial console.
    Byte(u8),
    /// A key from the machine's keyboard.
    Key(Scan),
    Pointer(bool),
}

/// The input driver, and a queue of what it produced while the compositor
/// was painting. A frame takes long enough under emulation that keys typed
/// meanwhile would overrun the controller's buffer if nobody read them, so
/// painting drains the driver between records and the session reads the
/// queue first.
const INPUT_QUEUE: usize = 256;

struct Inputs<'a> {
    /// The 8042 driver domain; a board without one has an empty queue.
    driver: Option<&'a mut ServiceDomain>,
    queue: [InputEvent; INPUT_QUEUE],
    head: usize,
    length: usize,
}

impl<'a> Inputs<'a> {
    fn new(driver: Option<&'a mut ServiceDomain>) -> Self {
        Self {
            driver,
            queue: [InputEvent::Byte {
                auxiliary: false,
                byte: 0,
            }; INPUT_QUEUE],
            head: 0,
            length: 0,
        }
    }

    /// Read whatever the driver has, up to a bounded burst, into the queue.
    fn drain(&mut self) {
        #[cfg(not(target_arch = "x86_64"))]
        let _ = &self.driver;
        #[cfg(target_arch = "x86_64")]
        let Some(driver) = self.driver.as_deref_mut() else {
            return;
        };
        #[cfg(target_arch = "x86_64")]
        for _ in 0..32 {
            let handle = driver.handle();
            match driver.read_input(handle) {
                Ok(Some(pair)) => {
                    if self.length == INPUT_QUEUE {
                        return;
                    }
                    self.queue[(self.head + self.length) % INPUT_QUEUE] = pair;
                    self.length += 1;
                }
                _ => return,
            }
        }
    }

    /// The next queued event, without taking it.
    fn peek(&mut self) -> Option<InputEvent> {
        if self.length == 0 {
            self.drain();
        }
        (self.length > 0).then(|| self.queue[self.head])
    }

    fn pop(&mut self) -> Option<InputEvent> {
        if self.length == 0 {
            return None;
        }
        let pair = self.queue[self.head];
        self.head = (self.head + 1) % INPUT_QUEUE;
        self.length -= 1;
        Some(pair)
    }
}

fn next_input(
    console: &mut ServiceDomain,
    inputs: &mut Inputs<'_>,
    keyboard: &mut Keyboard,
    pointer: &mut crate::pointer::Pointer,
) -> Option<Input> {
    if let Ok(Some(byte)) = console.read_console(console.handle()) {
        return Some(Input::Byte(byte));
    }
    if inputs.length == 0 {
        inputs.drain();
    }
    match inputs.pop()? {
        InputEvent::Byte {
            auxiliary: true,
            byte,
        } => pointer.feed(byte).map(Input::Pointer),
        InputEvent::Byte { byte, .. } => keyboard.decode(byte).map(Input::Key),
        InputEvent::Absolute { x, y, buttons } => {
            Some(Input::Pointer(pointer.absolute(x, y, buttons & 0x20 != 0)))
        }
    }
}

/// Pull committed language data through the bounded evaluator page. Validate
/// the complete candidate before any command reaches the display domain.
fn synchronize_language_scene(
    evaluator: &mut arch::Domain,
    compositor: &mut arch::Domain,
    mut inputs: Option<&mut Inputs<'_>>,
    current: &mut Scene,
) -> Result<(), &'static str> {
    let mut candidate = *current;
    candidate.rectangles = [[0; 7]; 12];
    let mut count = 0;
    let mut revision = 0;
    for index in 0..12 {
        let reply = evaluator_request(
            evaluator,
            shared::COMMAND_EVALUATOR_SCENE,
            &[index as u8 | if current.previewing { 128 } else { 0 }],
        )?;
        if index == 0 {
            count = reply.bytes[0] as usize;
            revision = reply.revision;
        }
        if reply.error
            || count > 12
            || reply.bytes[0] as usize != count
            || reply.revision != revision
        {
            return Err("invalid native scene envelope");
        }
        if count == 0 && reply.length == 1 {
            break;
        }
        if reply.length != 29 {
            return Err("invalid native scene record length");
        }
        let mut rect = [0_u32; 7];
        for (field, value) in rect.iter_mut().enumerate() {
            let start = 1 + field * 4;
            *value = u32::from_le_bytes(reply.bytes[start..start + 4].try_into().unwrap());
        }
        let [opcode, x, y, width, height, radius, rgb] = rect;
        if opcode != 2
            || x > crate::world::SCENE_WIDTH
            || y > crate::world::SCENE_DRAWABLE_HEIGHT
            || width == 0
            || height == 0
            || width > crate::world::SCENE_WIDTH - x
            || height > crate::world::SCENE_DRAWABLE_HEIGHT - y
            || radius > width / 2
            || radius > height / 2
            || rgb > 0xffffff
        {
            return Err("native scene rectangle rejected");
        }
        candidate.rectangles[index] = rect;
        if index + 1 == count {
            break;
        }
    }
    candidate.rectangle_count = count;
    if current.rectangle_count == count && current.rectangles == candidate.rectangles {
        return Ok(());
    }
    let frame = materialize(candidate, None, b"")?;
    if let Err(reason) = render(compositor, inputs.as_deref_mut(), &frame) {
        let old = materialize(*current, None, b"")?;
        let _ = render(compositor, inputs, &old);
        return Err(reason);
    }
    *current = candidate;
    Ok(())
}

fn interactive(
    machine: &mut arch::Machine,
    compositor: &mut arch::Domain,
    mut storage: ServiceDomain,
    mut current: Scene,
    mut previous: Scene,
) -> ! {
    let evaluator_entry = crate::user::agel_evaluator_main as *const () as usize as u64;
    let mut evaluator = machine
        .create_evaluator_world(evaluator_entry, 20)
        .unwrap_or_else(|reason| failed(reason));
    let mut recovery = match LiveRecovery::load(&mut storage) {
        Ok(recovery) => Some(recovery),
        Err(reason) => {
            kprint!("recovery record unavailable: {}\n", reason);
            None
        }
    };
    #[cfg(not(target_arch = "x86_64"))]
    let mut kernel: Option<KernelRecovery> = None;
    #[cfg(target_arch = "x86_64")]
    let mut kernel = match KernelRecovery::load(&mut storage) {
        Ok(mut kernel) => {
            match kernel.admit(&mut storage) {
                Ok(Admission::Nothing) => {}
                Ok(Admission::Admitted(slot)) => kprint!(
                    "candidate kernel slot {} admitted: signature verified against the kernel's trust key; next boot tries it\n",
                    slot_name(slot)
                ),
                Ok(Admission::Refused(slot, reason)) => kprint!(
                    "candidate kernel slot {} refused: {}; slot cleared\n",
                    slot_name(slot),
                    reason
                ),
                Err(reason) => kprint!("candidate kernel could not be checked: {}\n", reason),
            }
            report_kernel_slot(&kernel);
            Some(kernel)
        }
        Err(reason) => {
            kprint!("kernel selector unavailable: {}\n", reason);
            None
        }
    };
    let (mut workspace, mut generation, mut evaluator_revision) =
        restore_from_disk(&mut evaluator, &mut storage, recovery.as_mut())
            .unwrap_or_else(|reason| failed(reason));
    let mut committed_workspace = workspace;
    let mut dirty = false;
    let mut scene_revision = 0_u8;
    // Input leaves the supervisor: serial bytes come through the console
    // driver domain and keyboard/pointer bytes through the 8042 driver domain,
    // each granted only its own ports. The input driver comes before the
    // first frame is painted, so painting can drain it.
    let console_entry = crate::user::agel_world_main as *const () as usize as u64;
    let mut console_driver = machine
        .create_console_world(console_entry, 8)
        .map(|domain| ServiceDomain::new(domain, ServiceKind::Console, console_entry, 8))
        .unwrap_or_else(|reason| failed(reason));
    // The keyboard and pointer: an 8042 driver domain on x86-64; a board
    // has no such controller, and its keyboard is the serial console.
    #[cfg(target_arch = "x86_64")]
    let input_entry = crate::user::agel_input_main as *const () as usize as u64;
    #[cfg(target_arch = "x86_64")]
    let mut input_driver = machine
        .create_input_world(input_entry, 50)
        .map(|domain| ServiceDomain::new(domain, ServiceKind::Input, input_entry, 50))
        .unwrap_or_else(|reason| failed(reason));
    #[cfg(target_arch = "x86_64")]
    match input_driver.enable_pointer(input_driver.handle()) {
        Ok(2) => console::write("pointer: absolute, the host's own over the window\n"),
        Ok(1) => {}
        Ok(_) => console::write("pointer unavailable; keyboard remains active\n"),
        Err(_) => failed("the input driver domain stopped during pointer enable"),
    }
    // The filesystem service, as the serial workshop has it: an unprivileged
    // world owning a region of the disk through relayed sector requests.
    let mut filesystem = {
        let entry = crate::user::agel_fs_main as *const () as usize as u64;
        match machine.create_filesystem_world(entry, crate::world::fs::TICKS) {
            Ok(domain) => Some(ServiceDomain::new(
                domain,
                ServiceKind::Filesystem,
                entry,
                crate::world::fs::TICKS,
            )),
            Err(reason) => {
                kprint!("filesystem service unavailable: {reason}\n");
                None
            }
        }
    };
    // The clock driver: the CMOS clock behind two ports, read at boot and
    // then while idle, so the panel's time is the machine's.
    #[cfg(target_arch = "x86_64")]
    let clock_entry = crate::user::agel_clock_main as *const () as usize as u64;
    #[cfg(target_arch = "x86_64")]
    let mut clock_driver = machine
        .create_clock_world(clock_entry, 8)
        .map(|domain| ServiceDomain::new(domain, ServiceKind::Clock, clock_entry, 8))
        .ok();
    #[cfg(not(target_arch = "x86_64"))]
    kprint!("clock: none on this board; the panel shows the workspace\n");
    #[cfg(target_arch = "x86_64")]
    if let Some(driver) = clock_driver.as_mut() {
        let handle = driver.handle();
        match driver.read_clock(handle) {
            Ok(Some(packed)) => {
                let clock = Clock::from_packed(packed);
                current.clock = Some(clock);
                previous.clock = Some(clock);
                kprint!(
                    "clock: 20{:02}-{:02}-{:02} {:02}:{:02}\n",
                    (packed >> 40) as u8,
                    clock.month,
                    clock.day,
                    clock.hours,
                    clock.minutes
                );
            }
            _ => kprint!("clock: unavailable\n"),
        }
    }
    // A program the operator left at `/init.agel` runs now, form by form,
    // with the desktop answering its effects: the desktop's own behaviour
    // extended from its own disk, before the first prompt.
    if filesystem.is_some() {
        // A blank region is formatted before anything reads it, so a
        // fresh disk is usable at once; a formatted one is left alone.
        let blank = {
            let mut tee = Tee {
                serial: &mut console_driver,
                terminal: &mut current.terminal,
            };
            let mut probe = EffectHost {
                storage: &mut storage,
                filesystem: filesystem.as_mut(),
                console: &mut tee,
                clock: None,
            };
            probe.open(b"/init.agel", 0) == Err(crate::world::fs::EIO)
        };
        if blank {
            // Reported on the serial console only: the terminal panel
            // starts empty on every boot, formatted or not.
            crate::workshop::filesystem_command(
                Some(&mut storage),
                filesystem.as_mut(),
                &mut console_driver,
                crate::workshop::FilesystemCommand::Format,
            );
            kprint!("filesystem: a blank region formatted\n");
        }
        let mut tee = Tee {
            serial: &mut console_driver,
            terminal: &mut current.terminal,
        };
        #[cfg(target_arch = "x86_64")]
        let clock = clock_driver.as_mut();
        #[cfg(not(target_arch = "x86_64"))]
        let clock: Option<&mut ServiceDomain> = None;
        let mut host = EffectHost {
            storage: &mut storage,
            filesystem: filesystem.as_mut(),
            console: &mut tee,
            clock,
        };
        if host.open(b"/init.agel", 0).is_ok() {
            let report = load_file(
                &mut evaluator,
                &mut evaluator_revision,
                b"/init.agel",
                &mut host,
            );
            kprint!(
                "init.agel: {}\n",
                core::str::from_utf8(report.get()).unwrap_or("?")
            );
        }
    }
    #[cfg(target_arch = "x86_64")]
    let mut inputs = Inputs::new(Some(&mut input_driver));
    #[cfg(not(target_arch = "x86_64"))]
    let mut inputs = Inputs::new(None);
    synchronize_language_scene(&mut evaluator, compositor, Some(&mut inputs), &mut current)
        .unwrap_or_else(|reason| failed(reason));
    let mut line = [0; INPUT_BYTES];
    let mut length = 0;
    let mut byte_frame = [0; 4096];
    let mut byte_frame_length = 0;
    let mut byte_frame_active = false;
    let mut byte_frame_overflow = false;
    let mut keyboard = Keyboard::new();
    let mut pointer = crate::pointer::Pointer::new(
        crate::world::SCENE_WIDTH as i32,
        crate::world::SCENE_HEIGHT as i32,
    );
    let mut status = if generation == 0 {
        StatusLine::new(b"AGEL READY - TYPE :HELP")
    } else {
        let mut status = StatusLine::new(b"RESTORED GEN ");
        status.number_u64(generation);
        status
    };
    let frame = materialize(current, Some(&line[..length]), status.get())
        .unwrap_or_else(|reason| failed(reason));
    render_overlay(compositor, Some(&mut inputs), &frame).unwrap_or_else(|reason| failed(reason));
    console::write("live-desktop> ");

    let mut idle: u32 = 0;
    // A process that waits for its window's events, run between inputs.
    let mut running: Option<&'static mut crate::process::Run> = None;
    // The pointer's button as of the last packet, for releases.
    let mut held = false;
    loop {
        let Some(input) = next_input(
            &mut console_driver,
            &mut inputs,
            &mut keyboard,
            &mut pointer,
        ) else {
            if let Some(run) = running.as_mut() {
                let ended = {
                    let mut tee = Tee {
                        serial: &mut console_driver,
                        terminal: &mut current.terminal,
                    };
                    let mut desk = Desk {
                        compositor,
                        inputs: Some(&mut inputs),
                        windows: &mut current.windows,
                        focus: &mut current.focus,
                        order: &mut current.order,
                        pointer: current.pointer,
                    };
                    let mut services = crate::process::Services {
                        storage: &mut storage,
                        console: &mut tee,
                        filesystem: filesystem.as_mut(),
                        display: Some(&mut desk as &mut dyn crate::process::Display),
                    };
                    // Whether everything ended, and whether some program
                    // did: each is reported, and either gets the operator
                    // a fresh prompt under the report.
                    let mut ended = false;
                    for _ in 0..PASSES_PER_IDLE {
                        match crate::process::step_run(machine, &mut services, run) {
                            crate::process::Progress::Running => {}
                            crate::process::Progress::Listening
                            | crate::process::Progress::Sleeping
                            | crate::process::Progress::Reading => break,
                            crate::process::Progress::Ended => {
                                ended = true;
                                break;
                            }
                        }
                    }
                    if ended {
                        crate::process::finish(machine, run, services.console);
                        Some(true)
                    } else if crate::process::collect(run, services.console) > 0 {
                        Some(false)
                    } else {
                        None
                    }
                };
                if let Some(all) = ended {
                    if all {
                        running = None;
                    }
                    status = StatusLine::new(b"PROCESS ENDED");
                    current.terminal.dirty = false;
                    let frame = materialize(current, Some(&line[..length]), status.get())
                        .unwrap_or_else(|reason| failed(reason));
                    render(compositor, Some(&mut inputs), &frame)
                        .unwrap_or_else(|reason| failed(reason));
                    console::write_bytes(status.get());
                    console::write("\nlive-desktop> ");
                } else if current.terminal.dirty {
                    current.terminal.dirty = false;
                    let frame = materialize(current, Some(&line[..length]), status.get())
                        .unwrap_or_else(|reason| failed(reason));
                    render_region(compositor, Some(&mut inputs), &frame, TERMINAL_REGION)
                        .unwrap_or_else(|reason| failed(reason));
                }
            }
            idle = idle.wrapping_add(1);
            #[cfg(target_arch = "x86_64")]
            if idle.is_multiple_of(200_000) {
                // While idle, the clock: repainted only when its minute turns.
                if let Some(driver) = clock_driver.as_mut() {
                    let handle = driver.handle();
                    if let Ok(Some(packed)) = driver.read_clock(handle) {
                        let clock = Clock::from_packed(packed);
                        if current.clock != Some(clock) {
                            current.clock = Some(clock);
                            previous.clock = Some(clock);
                            let frame = materialize(current, Some(&line[..length]), status.get())
                                .unwrap_or_else(|reason| failed(reason));
                            render_region(compositor, Some(&mut inputs), &frame, (600, 0, 720, 40))
                                .unwrap_or_else(|reason| failed(reason));
                        }
                    }
                }
            }
            core::hint::spin_loop();
            continue;
        };
        let byte = match input {
            Input::Byte(byte) => {
                // A window with the keyboard and a live owner takes the key,
                // except a line that opens with `:`, which is the workshop's
                // however the window is focused: the operator can still
                // command the desktop from the serial console while a game
                // holds the keyboard.
                if let Some(window) = current
                    .focus
                    .and_then(|slot| current.windows[usize::from(slot)].as_mut())
                    .filter(|window| window.listens() && running.is_some())
                    .filter(|_| !byte_frame_active && byte != 0x1d)
                    .filter(|_| length == 0 && byte != b':' || length > 0 && line[0] != b':')
                {
                    window.queue(crate::world::process::EVENT_KEY | u64::from(byte));
                    continue;
                }
                byte
            }
            Input::Key(scan) => {
                // The window with the keyboard learns which key went which
                // way, and the character it means when it means one; the
                // workshop's line sees only the character.
                if let Some(window) = current
                    .focus
                    .and_then(|slot| current.windows[usize::from(slot)].as_mut())
                    .filter(|window| window.listens() && running.is_some())
                {
                    use crate::world::process::{EVENT_KEY, EVENT_KEY_DOWN, EVENT_KEY_UP};
                    let kind = if scan.pressed {
                        EVENT_KEY_DOWN
                    } else {
                        EVENT_KEY_UP
                    };
                    window.queue(kind | (u64::from(scan.extended) << 8) | u64::from(scan.code));
                    if let (true, Some(byte)) = (scan.pressed, scan.byte) {
                        window.queue(EVENT_KEY | u64::from(byte));
                    }
                    continue;
                }
                match scan.byte {
                    Some(byte) => byte,
                    None => continue,
                }
            }
            Input::Pointer(pressed) => {
                let before = current.pointer;
                // Motion queued behind this packet moves the pointer before
                // anything is painted: one redraw for the whole path, so a
                // burst of packets never waits on a paint per packet. A
                // press ends the run and is handled where it landed.
                let mut pressed = pressed;
                while !pressed {
                    match inputs.peek() {
                        Some(InputEvent::Byte {
                            auxiliary: true,
                            byte,
                        }) => {
                            inputs.pop();
                            if let Some(press) = pointer.feed(byte) {
                                pressed = press;
                            }
                        }
                        Some(InputEvent::Absolute { x, y, buttons }) => {
                            inputs.pop();
                            pressed = pointer.absolute(x, y, buttons & 0x20 != 0);
                        }
                        _ => break,
                    }
                }
                let (px, py) = (pointer.x as u32, pointer.y as u32);
                current.pointer = Some((px, py));
                let released = held && !pointer.down();
                held = pointer.down();
                let pressed_before = current.pressed;
                if released {
                    current.pressed = Hover::Nothing;
                }
                // A window taken hold of by its header follows the pointer
                // while the button is held; the old and new places are
                // repainted together.
                if let Some(drag) = current.drag {
                    if let Some(window) = current.windows[usize::from(drag.slot)].as_mut() {
                        let (ox, oy, width, height) = window.outer();
                        let x = (i64::from(px) - i64::from(drag.dx))
                            .clamp(0, i64::from(crate::world::SCENE_WIDTH - width));
                        let y = (i64::from(py) - i64::from(drag.dy)).clamp(
                            i64::from(WINDOW_HEADER + 40),
                            i64::from(crate::world::SCENE_DRAWABLE_HEIGHT - window.height),
                        );
                        window.x = x as u32;
                        window.y = y as u32;
                        let (nx, ny, _, _) = window.outer();
                        if released {
                            current.drag = None;
                        }
                        let left = ox.min(nx).saturating_sub(WINDOW_SHADOW);
                        let top = oy.min(ny).saturating_sub(WINDOW_SHADOW);
                        let right = (ox.max(nx) + width + WINDOW_SHADOW + 32)
                            .min(crate::world::SCENE_WIDTH);
                        let bottom = (oy.max(ny) + height + WINDOW_SHADOW + 40)
                            .min(crate::world::SCENE_HEIGHT);
                        current.hover = Hover::at(&current, px, py);
                        let frame = materialize(current, Some(&line[..length]), status.get())
                            .unwrap_or_else(|reason| failed(reason));
                        render_region(
                            compositor,
                            Some(&mut inputs),
                            &frame,
                            (left, top, right - left, bottom - top),
                        )
                        .unwrap_or_else(|reason| failed(reason));
                        continue;
                    }
                    current.drag = None;
                }
                // A window taken hold of by its corner grows and shrinks
                // with the pointer; the release tells its owner the size.
                if let Some(slot) = current.resize {
                    if let Some(window) = current.windows[usize::from(slot)].as_mut() {
                        let (ox, oy, ow, oh) = window.outer();
                        let (min_width, min_height) = crate::world::process::WINDOW_MIN;
                        let width = (i64::from(px) - i64::from(window.x) + i64::from(CORNER) / 2)
                            .clamp(
                                i64::from(min_width),
                                i64::from(crate::world::SCENE_WIDTH - window.x),
                            );
                        let height = (i64::from(py) - i64::from(window.y) + i64::from(CORNER) / 2)
                            .clamp(
                                i64::from(min_height),
                                i64::from(crate::world::SCENE_DRAWABLE_HEIGHT - window.y),
                            );
                        window.width = width as u32;
                        window.height = height as u32;
                        window.restore = None;
                        if released {
                            current.resize = None;
                            window.announce_size();
                        }
                        let left = ox.saturating_sub(WINDOW_SHADOW);
                        let top = oy.saturating_sub(WINDOW_SHADOW);
                        let right = (ox + ow.max(window.width) + WINDOW_SHADOW + 32)
                            .min(crate::world::SCENE_WIDTH);
                        let bottom =
                            (oy + oh.max(window.height + WINDOW_HEADER) + WINDOW_SHADOW + 40)
                                .min(crate::world::SCENE_HEIGHT);
                        current.hover = Hover::at(&current, px, py);
                        let frame = materialize(current, Some(&line[..length]), status.get())
                            .unwrap_or_else(|reason| failed(reason));
                        render_region(
                            compositor,
                            Some(&mut inputs),
                            &frame,
                            (left, top, right - left, bottom - top),
                        )
                        .unwrap_or_else(|reason| failed(reason));
                        continue;
                    }
                    current.resize = None;
                }
                // A window whose content took the press has the pointer
                // until the release: motion and the release are its.
                if let Some(slot) = current.grab {
                    if let Some(window) = current.windows[usize::from(slot)].as_mut() {
                        let position = window.packed_position(px, py);
                        if released {
                            window.queue(crate::world::process::EVENT_RELEASE | position);
                        } else if !pressed {
                            window.queue_motion(crate::world::process::EVENT_MOTION | position);
                        }
                    }
                    if released {
                        current.grab = None;
                    }
                }
                let over = Hover::at(&current, px, py);
                let hovered_before = current.hover;
                current.hover = over;
                if pressed && over != Hover::Nothing && length == 0 {
                    // A click on something the desktop itself owns: it runs
                    // as a typed command, so the console shows it too.
                    let mut command = StatusLine::new(b"");
                    let mut close_launcher = true;
                    if matches!(
                        over,
                        Hover::Applications | Hover::Dock(_) | Hover::Launcher(_)
                    ) {
                        current.pressed = over;
                    }
                    match over {
                        Hover::Applications | Hover::Dock(0) | Hover::Dock(5) => {
                            if current.launcher.is_none() {
                                let listing = crate::region::Region {
                                    table: crate::process::TABLE_SECTOR,
                                    last: crate::process::LAST_SECTOR,
                                    magic: b"AGELPR1\0",
                                }
                                .list::<LAUNCHER_ENTRIES>(&mut storage);
                                current.launcher = listing.ok().map(|listing| Launcher {
                                    names: listing.names,
                                    lengths: listing.lengths,
                                    count: listing.count,
                                });
                                close_launcher = false;
                            }
                        }
                        Hover::Launcher(entry) => {
                            if let Some(launcher) = current.launcher {
                                command.push(b":exec ");
                                command.push(launcher.name(usize::from(entry)));
                            }
                        }
                        Hover::Dock(1) => current.terminal = Terminal::EMPTY,
                        Hover::Dock(2) => command.push(b":fs-ls /"),
                        Hover::Dock(4) => command.push(match current.accent {
                            0 => b"(accent cyan)",
                            1 => b"(accent amber)",
                            _ => b"(accent violet)",
                        }),
                        Hover::Dock(6) => command.push(b":help"),
                        Hover::WindowClose(slot) => {
                            command.push(b":close ");
                            command.number(slot);
                        }
                        Hover::WindowMaximize(slot) => {
                            command.push(b":maximize ");
                            command.number(slot);
                        }
                        Hover::WindowMinimize(slot) => {
                            command.push(b":minimize ");
                            command.number(slot);
                        }
                        Hover::Pill(slot) => {
                            command.push(b":restore ");
                            command.number(slot);
                        }
                        Hover::WindowCorner(slot) => {
                            raise(&mut current.order, slot);
                            current.focus = Some(slot);
                            current.resize = Some(slot);
                            continue;
                        }
                        Hover::Window(slot) | Hover::WindowHeader(slot) => {
                            // The window's: it comes to the front and takes
                            // the keyboard; a press in its content is an
                            // event for its owner, and the pointer is the
                            // window's until the release; a press in its
                            // header takes hold of it.
                            let was_front = current.order[current.order.len() - 1] == slot;
                            raise(&mut current.order, slot);
                            current.focus = Some(slot);
                            if let Some(window) = current.windows[usize::from(slot)].as_mut() {
                                if over == Hover::WindowHeader(slot) {
                                    current.drag = Some(Drag {
                                        slot,
                                        dx: px as i32 - window.x as i32,
                                        dy: py as i32 - window.y as i32,
                                    });
                                } else if window.listens() && px >= window.x && py >= window.y {
                                    let (x, y) = (px - window.x, py - window.y);
                                    window.queue(
                                        crate::world::process::EVENT_PRESS
                                            | (u64::from(x) << 32)
                                            | (u64::from(y) << 16),
                                    );
                                    current.grab = Some(slot);
                                }
                                if !was_front {
                                    let (x, y, width, height) = window.outer();
                                    let frame =
                                        materialize(current, Some(&line[..length]), status.get())
                                            .unwrap_or_else(|reason| failed(reason));
                                    render_region(
                                        compositor,
                                        Some(&mut inputs),
                                        &frame,
                                        (
                                            x.saturating_sub(WINDOW_SHADOW),
                                            y.saturating_sub(WINDOW_SHADOW),
                                            width + 2 * WINDOW_SHADOW,
                                            height + 2 * WINDOW_SHADOW,
                                        ),
                                    )
                                    .unwrap_or_else(|reason| failed(reason));
                                }
                            }
                            continue;
                        }
                        Hover::Dock(_) | Hover::Nothing => {}
                    }
                    if close_launcher {
                        current.launcher = None;
                        current.hover = Hover::Nothing;
                    }
                    if command.len > 0 {
                        // Echoed as if typed, so the console shows the
                        // command a click became.
                        console::write_bytes(command.get());
                        line[..command.len].copy_from_slice(command.get());
                        length = command.len;
                        b'\n'
                    } else {
                        let frame = materialize(current, Some(&line[..length]), status.get())
                            .unwrap_or_else(|reason| failed(reason));
                        render(compositor, Some(&mut inputs), &frame)
                            .unwrap_or_else(|reason| failed(reason));
                        continue;
                    }
                } else if pressed
                    && (pointer.y as u32) < crate::world::SCENE_DRAWABLE_HEIGHT
                    && current.inspector.is_none()
                    && length == 0
                {
                    // The workshop has the keyboard again.
                    current.focus = None;
                    if workspace.find(b"wb-0").is_some() {
                        let mut command = StatusLine::new(b"(point ");
                        command.number_u64(pointer.x as u64);
                        command.push(b" ");
                        command.number_u64(pointer.y as u64);
                        command.push(b")");
                        console::write_bytes(command.get());
                        line[..command.len].copy_from_slice(command.get());
                        length = command.len;
                        b'\n'
                    } else {
                        // Nothing answers clicks: an empty world gets the
                        // workbench, as a desktop should start with one;
                        // another program is left to say what it does.
                        status = if workspace.count() == 0 && evaluator_revision == 0 {
                            let mut tee = Tee {
                                serial: &mut console_driver,
                                terminal: &mut current.terminal,
                            };
                            let mut host = EffectHost {
                                storage: &mut storage,
                                filesystem: filesystem.as_mut(),
                                console: &mut tee,
                                clock: None,
                            };
                            load_program(
                                &PROGRAMS[0],
                                &mut evaluator,
                                &mut evaluator_revision,
                                &mut workspace,
                                &mut dirty,
                                &mut host,
                            )
                        } else {
                            StatusLine::new(b"THE LOADED PROGRAM DOES NOT ANSWER CLICKS - :HELP")
                        };
                        if let Err(reason) = synchronize_language_scene(
                            &mut evaluator,
                            compositor,
                            Some(&mut inputs),
                            &mut current,
                        ) {
                            status = StatusLine::new(reason.as_bytes());
                        }
                        let frame = materialize(current, Some(&line[..length]), status.get())
                            .unwrap_or_else(|reason| failed(reason));
                        render(compositor, Some(&mut inputs), &frame)
                            .unwrap_or_else(|reason| failed(reason));
                        console::write_bytes(status.get());
                        console::write("\nlive-desktop> ");
                        continue;
                    }
                } else {
                    let frame = materialize(current, Some(&line[..length]), status.get())
                        .unwrap_or_else(|reason| failed(reason));
                    // Only where the pointer was and where it is now, and
                    // the surfaces whose hover changed.
                    let (nx, ny) = (pointer.x as u32, pointer.y as u32);
                    let (ox, oy) = before.unwrap_or((nx, ny));
                    let mut left = nx.min(ox).saturating_sub(2);
                    let mut top = ny.min(oy).saturating_sub(2);
                    let mut right = nx.max(ox) + 26;
                    let mut bottom = ny.max(oy) + 34;
                    if hovered_before != over || pressed_before != current.pressed {
                        for hover in [hovered_before, over, pressed_before] {
                            if let Some((x, y, width, height)) = hover.bounds(&current) {
                                left = left.min(x);
                                top = top.min(y);
                                right = right.max(x + width);
                                bottom = bottom.max(y + height);
                            }
                        }
                    }
                    render_region(
                        compositor,
                        Some(&mut inputs),
                        &frame,
                        (left, top, right - left, bottom - top),
                    )
                    .unwrap_or_else(|reason| failed(reason));
                    continue;
                }
            }
        };
        if byte == 0x1d {
            byte_frame_active = true;
            byte_frame_length = 0;
            byte_frame_overflow = false;
            continue;
        }
        if byte_frame_active {
            if byte == b'\n' {
                let payload = &byte_frame[..byte_frame_length];
                let ledger_handled = !byte_frame_overflow
                    && relay_ledger(
                        payload,
                        &mut console_driver,
                        &mut storage,
                        filesystem.as_mut(),
                    );
                let accepted = !byte_frame_overflow
                    && (ledger_handled
                        || (core::str::from_utf8(payload).is_ok()
                            && running
                                .as_mut()
                                .is_some_and(|run| run.feed_console(payload))));
                if !accepted {
                    console::write("byte-input refused\n");
                }
                byte_frame_active = false;
            } else if byte_frame_length < byte_frame.len() {
                byte_frame[byte_frame_length] = byte;
                byte_frame_length += 1;
            } else {
                byte_frame_overflow = true;
            }
            continue;
        }
        let mut prompt_pending = false;
        match byte {
            b'\t' if workspace.find(b"wb-0").is_none() => {
                status =
                    StatusLine::new(b"NOTHING TO FOCUS - CLICK THE DESKTOP TO OPEN THE WORKBENCH");
                prompt_pending = true;
            }
            b'\t' => {
                status = evaluator_status(
                    &mut evaluator,
                    &mut evaluator_revision,
                    shared::COMMAND_EVALUATE,
                    b"(focus-next)",
                );
                current.previewing = false;
                if let Err(reason) = synchronize_language_scene(
                    &mut evaluator,
                    compositor,
                    Some(&mut inputs),
                    &mut current,
                ) {
                    status = StatusLine::new(reason.as_bytes());
                }
            }
            b'\r' | b'\n' => {
                if length == 0 && workspace.find(b"wb-0").is_some() {
                    line[..10].copy_from_slice(b"(activate)");
                    length = 10;
                }
                console::write("\n");
                if core::str::from_utf8(&line[..length]).is_err() {
                    length = 0;
                    console::write("INVALID UTF-8\nlive-desktop> ");
                    continue;
                }
                // A program reading the console owns the line, as a
                // terminal's foreground program does; `:eof` alone ends
                // its input, the way a terminal's end-of-file key does.
                let queued = line[..length].strip_prefix(b":stdin ");
                let fed = if let Some(payload) = queued {
                    status = match running.as_mut() {
                        Some(run) => {
                            if run.feed_console(payload) {
                                StatusLine::new(b"INPUT QUEUED")
                            } else {
                                StatusLine::new(b"THE PROGRAM'S INPUT IS FULL OR CLOSED")
                            }
                        }
                        None => StatusLine::new(b"NO RUNNING PROGRAM"),
                    };
                    true
                } else {
                    match running.as_mut().filter(|run| run.reading_console()) {
                        Some(run) => {
                            status = if trim(&line[..length]) == b":eof" {
                                run.end_console();
                                StatusLine::new(b"END OF INPUT")
                            } else if run.feed_console(&line[..length]) {
                                StatusLine::new(b"LINE GIVEN TO THE PROGRAM")
                            } else {
                                StatusLine::new(b"THE PROGRAM'S INPUT IS FULL")
                            };
                            true
                        }
                        None => false,
                    }
                };
                #[cfg(target_arch = "x86_64")]
                let clock = clock_driver.as_mut();
                #[cfg(not(target_arch = "x86_64"))]
                let clock: Option<&mut ServiceDomain> = None;
                if !fed && length > PAYLOAD_BYTES {
                    status = StatusLine::new(b"WORKSHOP INPUT LIMIT 896 BYTES");
                } else if !fed {
                    status = execute_workshop(
                        machine,
                        compositor,
                        Some(&mut inputs),
                        &mut evaluator,
                        &mut storage,
                        filesystem.as_mut(),
                        &mut console_driver,
                        clock,
                        &mut recovery,
                        &mut kernel,
                        &mut current,
                        &mut previous,
                        &mut scene_revision,
                        &mut evaluator_revision,
                        &mut workspace,
                        &mut committed_workspace,
                        &mut generation,
                        &mut dirty,
                        &mut running,
                        &line[..length],
                    );
                }
                current.terminal.dirty = false;
                current.previewing = trim(&line[..length]).starts_with(b":preview ")
                    && status.get().starts_with(b"CANDIDATE VALIDATED");
                if trim(&line[..length]).starts_with(b":source ") {
                    current.inspector = Some(status);
                } else {
                    // Source is a snapshot; never label it as current after an edit.
                    current.inspector = None;
                }
                if let Err(reason) = synchronize_language_scene(
                    &mut evaluator,
                    compositor,
                    Some(&mut inputs),
                    &mut current,
                ) {
                    status = StatusLine::new(reason.as_bytes());
                }
                prompt_pending = true;
                length = 0;
            }
            0x08 | 0x7f if length > 0 => {
                length -= 1;
                while length > 0 && line[length] & 0xc0 == 0x80 {
                    length -= 1;
                }
                console::write("\x08 \x08");
            }
            0x1b => {
                length = 0;
                current.inspector = None;
                status = StatusLine::new(b"INPUT CLEARED");
            }
            byte if byte.is_ascii_graphic() || byte == b' ' || byte >= 0x80 => {
                if length < line.len() {
                    line[length] = byte;
                    length += 1;
                    console::write_byte(byte);
                } else {
                    status = StatusLine::new(b"INPUT LIMIT 4104 BYTES");
                }
            }
            _ => {}
        }
        if line[..length].starts_with(b":stdin ")
            || (line[..length].starts_with(b":ledger")
                && running.as_ref().is_some_and(|run| run.reading_console()))
        {
            continue;
        }
        let frame = materialize(current, Some(&line[..length]), status.get())
            .unwrap_or_else(|reason| failed(reason));
        // A whole frame only when the scene under the command bar changed
        // since the last one drawn: a click that only moved the status
        // repaints the bar, not the desktop.
        let digest = scene_digest(&frame);
        // Safety: the desktop loop is the only reader and writer.
        let unchanged = unsafe { core::ptr::read(core::ptr::addr_of!(LAST_SCENE)) } == digest;
        if (prompt_pending || byte == 0x1b || byte == b'\t') && !unchanged {
            render(compositor, Some(&mut inputs), &frame).unwrap_or_else(|reason| failed(reason));
            // Safety: as above.
            unsafe { core::ptr::write(core::ptr::addr_of_mut!(LAST_SCENE), digest) };
        } else {
            render_overlay(compositor, Some(&mut inputs), &frame)
                .unwrap_or_else(|reason| failed(reason));
        }
        if prompt_pending {
            console::write_bytes(status.get());
            console::write("\nlive-desktop> ");
        }
    }
}

/// Draw the Agel-authored desktop in a contained compositor domain.
pub fn run() -> ! {
    let framebuffer =
        Framebuffer::acquire().unwrap_or_else(|| failed("no framebuffer on this machine"));
    if VECTOR_STREAM.get(0..4) != Some(STREAM_MAGIC) {
        failed("native vector stream has the wrong magic");
    }
    let logical_width = stream_u32(4).unwrap_or_else(|| failed("truncated vector viewport"));
    let logical_height = stream_u32(8).unwrap_or_else(|| failed("truncated vector viewport"));
    let count = stream_u32(12).unwrap_or_else(|| failed("truncated vector command count")) as usize;
    let expected = STREAM_HEADER_BYTES
        .checked_add(count.saturating_mul(RECORD_BYTES))
        .unwrap_or_else(|| failed("native vector stream size overflow"));
    if count == 0 || count > 256 || VECTOR_STREAM.len() != expected {
        failed("native vector stream violates its bounds");
    }

    let mut machine = arch::Machine::bring_up().unwrap_or_else(|reason| failed(reason));
    // The storage driver comes first: the compositor's fonts are on the disk.
    let storage_entry = crate::user::agel_storage_main as *const () as usize as u64;
    let mut storage = machine
        .create_storage_world(storage_entry, crate::world::STORAGE_TICKS)
        .map(|domain| {
            ServiceDomain::new(
                domain,
                ServiceKind::Storage,
                storage_entry,
                crate::world::STORAGE_TICKS,
            )
        })
        .unwrap_or_else(|reason| failed(reason));
    let entry = crate::display_user::agel_compositor_main as *const () as usize as u64;
    if !arch::user_text_range().contains(&entry) {
        failed("compositor entry is outside user-executable text");
    }
    let (mut compositor, device_address) = machine
        .create_display_world(
            entry,
            DISPLAY_TICKS,
            framebuffer.physical,
            framebuffer.bytes,
        )
        .unwrap_or_else(|reason| failed(reason));
    configure(
        &mut compositor,
        device_address,
        framebuffer,
        logical_width,
        logical_height,
    );
    attach_back_buffer(&mut machine, &mut compositor, framebuffer);
    load_assets(&mut machine, &mut storage, &mut compositor);
    let initial = Scene::initial();
    let frame = materialize(initial, None, b"").unwrap_or_else(|reason| failed(reason));
    // The frame is the compiled scene plus what the supervisor adds for the
    // terminal panel; the compiled records must all be there.
    if frame.count < count {
        failed("compiled vector command count disagrees");
    }
    render(&mut compositor, None, &frame).unwrap_or_else(|reason| failed(reason));
    let stable = checksum(&mut compositor).unwrap_or_else(|reason| failed(reason));
    if stable == 0 {
        failed("compositor produced an empty framebuffer digest");
    }

    // Prove that semantic Lisp input creates a new complete frame, rejection
    // leaves it unchanged, and rollback returns to the exact original pixels.
    let mut current = initial;
    let mut previous = initial;
    let mut revision = 0;
    let mut candidate = initial;
    candidate.accent = 1;
    candidate.workspace = 2;
    let changed = commit_scene(
        &mut compositor,
        None,
        &mut current,
        &mut previous,
        &mut revision,
        candidate,
    )
    .unwrap_or_else(|reason| failed(reason));
    if changed == stable || revision != 1 {
        failed("live scene transaction did not change the frame");
    }
    if parse_intent(b"(workspace 99)").is_ok()
        || checksum(&mut compositor).unwrap_or_else(|reason| failed(reason)) != changed
    {
        failed("rejected live scene transaction changed the frame");
    }
    let rollback = execute(
        &mut compositor,
        None,
        &mut current,
        &mut previous,
        &mut revision,
        b"(rollback)",
    );
    if !rollback.get().starts_with(b"COMMITTED")
        || revision != 2
        || checksum(&mut compositor).unwrap_or_else(|reason| failed(reason)) != stable
    {
        failed("live scene rollback did not restore the stable frame");
    }

    // A malformed display record is rejected without changing the last frame.
    for offset in 0..RECORD_BYTES {
        compositor.core().write_payload(offset, 0);
    }
    compositor
        .core()
        .write_shared(shared::ARGUMENTS, RECORD_BYTES as u64);
    compositor
        .core()
        .stage_command(shared::COMMAND_DISPLAY_DRAW);
    if !matches!(compositor.run(), Stop::Replied)
        || compositor.core().read_shared(shared::STATUS) == 0
    {
        failed("compositor accepted a malformed vector command");
    }
    if checksum(&mut compositor).unwrap_or_else(|reason| failed(reason)) != stable {
        failed("rejected vector command changed the framebuffer");
    }

    // Lose the compositor deliberately. Its device pages are not supervisor
    // pages, so the fault is contained and the last good pixels remain.
    compositor
        .core()
        .stage_command(shared::COMMAND_DISPLAY_FAULT);
    match compositor.run() {
        Stop::Faulted(fault) if fault.name() == "page-fault" => {}
        _ => failed("display fault escaped containment"),
    }
    let (mut replacement, replacement_address) = machine
        .create_display_world(
            entry,
            DISPLAY_TICKS,
            framebuffer.physical,
            framebuffer.bytes,
        )
        .unwrap_or_else(|reason| failed(reason));
    configure(
        &mut replacement,
        replacement_address,
        framebuffer,
        logical_width,
        logical_height,
    );
    attach_back_buffer(&mut machine, &mut replacement, framebuffer);
    load_assets(&mut machine, &mut storage, &mut replacement);
    if checksum(&mut replacement).unwrap_or_else(|reason| failed(reason)) != stable {
        failed("replacement compositor did not inherit the last good frame");
    }

    kprint!(
        "graphics[x86_64]: {}x{}x32, {} Agel vector commands, digest {stable:#018x}\n",
        framebuffer.width,
        framebuffer.height,
        count
    );
    console::write("graphics[x86_64]: malformed frame rejected; last good frame retained\n");
    console::write("graphics[x86_64]: compositor fault contained and replaced\n");
    console::write("graphics[x86_64]: live Lisp scene commit/reject/rollback [ok]\n");
    console::write("AGEL_GRAPHICS_OK\n");

    // Keep the production entry type-checked in the selftest build as well.
    if cfg!(feature = "graphics-selftest") {
        arch::exit(true);
    }
    interactive(&mut machine, &mut replacement, storage, initial, initial)
}
