//! The preset: which controls exist, what they do, where they sit and when a
//! layer of them shows.
//!
//! One preset is one JSON document (see [`crate::json`]): the options Bedrock's
//! touch controls call "control style", "move method" and so on, then layers of
//! widgets. A widget is a kind (a joystick, a D-pad, an attack button...) plus
//! the properties the editor changes: place, size, opacity, texture, text and
//! what a press does. This file is the whole data model; [`crate::input`] drives
//! it and [`crate::render`] draws it.
use crate::json::{self, Value};

/// How the player moves.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum MoveMethod {
    #[default]
    Joystick,
    Dpad,
}

/// Whether the crosshair aims, or a tap on the world attacks what was tapped.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ControlStyle {
    /// Attack and use act on the crosshair; a drag on the world looks around.
    #[default]
    Crosshair,
    /// A tap on the world attacks (or uses, while sneaking) what it lands on.
    Click,
}

/// Where the sprint button sits, as Bedrock places it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum SprintPlacement {
    #[default]
    Right,
    None,
    RightTop,
}

/// Which art the sprite textures use.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum TextureSet {
    #[default]
    Classic,
    New,
    ClassicExtended,
    NewRegression,
}

impl TextureSet {
    pub const ALL: [Self; 4] = [
        Self::Classic,
        Self::New,
        Self::ClassicExtended,
        Self::NewRegression,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Self::Classic => "classic",
            Self::New => "new",
            Self::ClassicExtended => "classic_extended",
            Self::NewRegression => "new_regression",
        }
    }

    pub fn from_id(id: &str) -> Self {
        Self::ALL
            .into_iter()
            .find(|set| set.id() == id)
            .unwrap_or_default()
    }

    #[allow(dead_code)]
    pub fn label_key(self) -> &'static str {
        match self {
            Self::Classic => "touch_controller.texture_set.classic",
            Self::New => "touch_controller.texture_set.new",
            Self::ClassicExtended => "touch_controller.texture_set.classic_extended",
            Self::NewRegression => "touch_controller.texture_set.new_regression",
        }
    }

    /// The sprites a widget draws with: `(normal, active)`.
    fn sprites(self) -> (&'static str, &'static str) {
        match self {
            Self::Classic => ("gui/sprites/widget/button", "gui/sprites/widget/button_highlighted"),
            Self::New => ("gui/sprites/widget/button", "gui/sprites/widget/button_highlighted"),
            Self::ClassicExtended => (
                "gui/sprites/widget/button_disabled",
                "gui/sprites/widget/button_highlighted",
            ),
            Self::NewRegression => (
                "gui/sprites/widget/button",
                "gui/sprites/widget/button_disabled",
            ),
        }
    }
}

/// What a widget looks like.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Texture {
    /// Nothing but the label: the art is the game's HUD underneath.
    Empty,
    /// A rectangle with a background and a border.
    Fill {
        background: u32,
        border: u32,
        border_width: f32,
    },
    /// One sprite, stretched to the widget.
    Sprite,
}

impl Texture {
    fn to_value(self) -> Value {
        match self {
            Self::Empty => json::object([("type", json::text("empty"))]),
            Self::Fill {
                background,
                border,
                border_width,
            } => json::object([
                ("type", json::text("fill")),
                ("background", Value::Number(f64::from(background))),
                ("border", Value::Number(f64::from(border))),
                ("border_width", json::number(border_width)),
            ]),
            Self::Sprite => json::object([("type", json::text("sprite"))]),
        }
    }

    fn parse(value: &Value, fallback: Self) -> Self {
        match value.get("type").and_then(Value::as_str) {
            Some("empty") => Self::Empty,
            Some("sprite") | Some("fixed") | Some("nine_patch") => Self::Sprite,
            Some("fill") => Self::Fill {
                background: value
                    .get("background")
                    .and_then(Value::as_f64)
                    .map_or(0x6600_0000, |v| v as u32),
                border: value
                    .get("border")
                    .and_then(Value::as_f64)
                    .map_or(0x99FF_FFFF, |v| v as u32),
                border_width: value
                    .get("border_width")
                    .and_then(Value::as_f32)
                    .unwrap_or(1.0),
            },
            _ => fallback,
        }
    }
}

/// What a widget's active state does to its art.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ActiveTexture {
    /// The active sprite, or a brighter copy of the fill.
    #[default]
    Switch,
    /// The same art, drawn brighter while held.
    Gray,
    /// Nothing changes.
    Same,
}

/// What a press does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Action {
    /// Hold a vanilla mapping while the finger is down, and click it once.
    Hold(&'static str),
    /// Click a vanilla mapping once per press.
    Click(&'static str),
    /// Open the game's chat screen, or the command one.
    Chat,
    /// Open this mod's own screen.
    Menu,
    /// Show or hide the HUD (F1).
    HideHud,
    /// Cycle the camera perspective (F5).
    Perspective,
    /// Open the player's inventory.
    Inventory,
    /// Swap the two hands (F).
    SwapHands,
    /// Drop the held stack (Q).
    Drop,
    /// Send `command` as if typed in chat.
    Command(String),
    /// Leave the world.
    Disconnect,
    /// Nothing.
    None,
}

impl Action {
    /// Every action the mod screen offers, in the order it lists them.
    pub const CHOICES: [(&'static str, &'static str); 20] = [
        ("attack", "Attack"),
        ("use", "Use"),
        ("jump", "Jump"),
        ("sneak", "Sneak"),
        ("sprint", "Sprint"),
        ("forward", "Walk forward"),
        ("back", "Walk back"),
        ("left", "Walk left"),
        ("right", "Walk right"),
        ("inventory", "Inventory"),
        ("swap_hands", "Swap hands"),
        ("drop", "Drop item"),
        ("pick", "Pick block"),
        ("chat", "Chat"),
        ("command", "Command"),
        ("menu", "Touch settings"),
        ("hide_hud", "Hide HUD"),
        ("perspective", "Perspective"),
        ("disconnect", "Leave world"),
        ("none", "Nothing"),
    ];

    pub fn id(&self) -> &'static str {
        match self {
            Self::Hold("key.attack") => "attack",
            Self::Hold("key.use") => "use",
            Self::Hold("key.jump") => "jump",
            Self::Hold("key.sneak") => "sneak",
            Self::Hold("key.sprint") => "sprint",
            Self::Hold("key.forward") => "forward",
            Self::Hold("key.back") => "back",
            Self::Hold("key.left") => "left",
            Self::Hold("key.right") => "right",
            Self::Hold("key.swapOffhand") => "swap",
            Self::Hold(_) => "hold",
            Self::Click("key.inventory") => "inventory",
            Self::Click("key.swapOffhand") => "swap_hands",
            Self::Click("key.drop") => "drop",
            Self::Click("key.pickItem") => "pick",
            Self::Click(_) => "click",
            Self::Chat => "chat",
            Self::Menu => "menu",
            Self::HideHud => "hide_hud",
            Self::Perspective => "perspective",
            Self::Inventory => "inventory",
            Self::SwapHands => "swap_hands",
            Self::Drop => "drop",
            Self::Command(_) => "command",
            Self::Disconnect => "disconnect",
            Self::None => "none",
        }
    }

    /// The action the editor's list names `id` stands for, or `None`.
    pub fn from_id(id: &str) -> Option<Self> {
        Some(match id {
            "attack" => Self::Hold("key.attack"),
            "use" => Self::Hold("key.use"),
            "jump" => Self::Hold("key.jump"),
            "sneak" => Self::Hold("key.sneak"),
            "sprint" => Self::Hold("key.sprint"),
            "forward" => Self::Hold("key.forward"),
            "back" => Self::Hold("key.back"),
            "left" => Self::Hold("key.left"),
            "right" => Self::Hold("key.right"),
            "inventory" => Self::Inventory,
            "swap_hands" => Self::SwapHands,
            "drop" => Self::Drop,
            "pick" => Self::Click("key.pickItem"),
            "chat" => Self::Chat,
            "command" => Self::Command(String::new()),
            "menu" => Self::Menu,
            "hide_hud" => Self::HideHud,
            "perspective" => Self::Perspective,
            "disconnect" => Self::Disconnect,
            "none" => Self::None,
            _ => return None,
        })
    }

    fn to_value(&self) -> Value {
        match self {
            Self::Hold(mapping) => {
                json::object([("do", json::text("hold")), ("mapping", json::text(mapping))])
            }
            Self::Click(mapping) => {
                json::object([("do", json::text("click")), ("mapping", json::text(mapping))])
            }
            Self::Command(command) => json::object([
                ("do", json::text("command")),
                ("command", json::text(command)),
            ]),
            other => json::object([("do", json::text(other.id()))]),
        }
    }

    fn parse(value: &Value, fallback: Self) -> Self {
        let Some(do_) = value.get("do").and_then(Value::as_str) else {
            return fallback;
        };
        match do_ {
            "hold" | "click" => {
                let Some(mapping) = value.get("mapping").and_then(Value::as_str) else {
                    return fallback;
                };
                let known: &'static str = match mapping {
                    "key.attack" => "key.attack",
                    "key.use" => "key.use",
                    "key.jump" => "key.jump",
                    "key.sneak" => "key.sneak",
                    "key.sprint" => "key.sprint",
                    "key.forward" => "key.forward",
                    "key.back" => "key.back",
                    "key.left" => "key.left",
                    "key.right" => "key.right",
                    "key.inventory" => "key.inventory",
                    "key.swapOffhand" => "key.swapOffhand",
                    "key.drop" => "key.drop",
                    "key.pickItem" => "key.pickItem",
                    _ => return Self::None,
                };
                if do_ == "hold" {
                    Self::Hold(known)
                } else {
                    Self::Click(known)
                }
            }
            "command" => Self::Command(
                value
                    .get("command")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_owned(),
            ),
            other => Self::from_id(other).unwrap_or(fallback),
        }
    }
}

/// A gesture other than "pressed", and what it does.
#[derive(Clone, Debug, PartialEq)]
pub struct Trigger {
    pub gesture: Gesture,
    pub action: Action,
    /// How long the gesture has to take, for a double click.
    pub interval_ms: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Gesture {
    /// Two presses this close together.
    DoubleClick,
    /// A press that slides this way; `locking` keeps it down after the slide.
    Swipe { dx: i8, dy: i8, locking: bool },
    /// A press held without moving, then dragged.
    Grab,
    /// A press held longer than the hold-detect time.
    Hold,
}

#[allow(dead_code)]
impl Gesture {
    pub fn id(self) -> String {
        match self {
            Self::DoubleClick => "double".to_owned(),
            Self::Swipe { dx, dy, locking } => {
                let mut name = String::from("swipe:");
                name.push(if dx == 0 && dy == 0 { '?' } else { direction(dx, dy) });
                if locking {
                    name.push_str(":locking");
                }
                name
            }
            Self::Grab => "grab".to_owned(),
            Self::Hold => "hold".to_owned(),
        }
    }

    fn to_value(self) -> Value {
        match self {
            Self::DoubleClick => json::object([("gesture", json::text("double"))]),
            Self::Swipe { dx, dy, locking } => json::object([
                ("gesture", json::text("swipe")),
                ("dx", Value::Number(f64::from(dx))),
                ("dy", Value::Number(f64::from(dy))),
                ("locking", Value::Bool(locking)),
            ]),
            Self::Grab => json::object([("gesture", json::text("grab"))]),
            Self::Hold => json::object([("gesture", json::text("hold"))]),
        }
    }

    fn parse(value: &Value) -> Option<Self> {
        Some(match value.get("gesture").and_then(Value::as_str)? {
            "double" => Self::DoubleClick,
            "swipe" => Self::Swipe {
                dx: value.get("dx").and_then(Value::as_f64).unwrap_or(0.0) as i8,
                dy: value.get("dy").and_then(Value::as_f64).unwrap_or(0.0) as i8,
                locking: value.get("locking").and_then(Value::as_bool).unwrap_or(false),
            },
            "grab" => Self::Grab,
            "hold" => Self::Hold,
            _ => return None,
        })
    }
}

#[allow(dead_code)]
fn direction(dx: i8, dy: i8) -> char {
    match (dx.signum(), dy.signum()) {
        (0, -1) => 'u',
        (0, 1) => 'd',
        (-1, 0) => 'l',
        (1, 0) => 'r',
        (0, 0) => '?',
        _ => '?',
    }
}

/// Where a widget sticks when the editor snaps it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Anchor {
    Auto,
    TopLeft,
    TopCenter,
    TopRight,
    CenterLeft,
    Center,
    CenterRight,
    BottomLeft,
    BottomCenter,
    BottomRight,
}

impl Anchor {
    pub const ALL: [Self; 10] = [
        Self::Auto,
        Self::TopLeft,
        Self::TopCenter,
        Self::TopRight,
        Self::CenterLeft,
        Self::Center,
        Self::CenterRight,
        Self::BottomLeft,
        Self::BottomCenter,
        Self::BottomRight,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::TopLeft => "top_left",
            Self::TopCenter => "top_center",
            Self::TopRight => "top_right",
            Self::CenterLeft => "center_left",
            Self::Center => "center",
            Self::CenterRight => "center_right",
            Self::BottomLeft => "bottom_left",
            Self::BottomCenter => "bottom_center",
            Self::BottomRight => "bottom_right",
        }
    }

    pub fn from_id(id: &str) -> Self {
        Self::ALL.into_iter().find(|a| a.id() == id).unwrap_or_default()
    }

    pub fn label_key(self) -> &'static str {
        match self {
            Self::Auto => "touch_controller.anchor.auto",
            Self::TopLeft => "touch_controller.anchor.top_left",
            Self::TopCenter => "touch_controller.anchor.top_center",
            Self::TopRight => "touch_controller.anchor.top_right",
            Self::CenterLeft => "touch_controller.anchor.center_left",
            Self::Center => "touch_controller.anchor.center",
            Self::CenterRight => "touch_controller.anchor.center_right",
            Self::BottomLeft => "touch_controller.anchor.bottom_left",
            Self::BottomCenter => "touch_controller.anchor.bottom_center",
            Self::BottomRight => "touch_controller.anchor.bottom_right",
        }
    }

    /// Where this anchor puts a widget of `size`, as a centre.
    fn snap(self, size: f32, aspect: f32) -> Option<[f32; 2]> {
        let half = size / 2.0;
        let right = 1.0 - half / aspect.max(0.1);
        let bottom = 1.0 - half;
        Some(match self {
            Self::Auto => return None,
            Self::TopLeft => [0.0 + half / aspect.max(0.1), half],
            Self::TopCenter => [0.5, half],
            Self::TopRight => [right, half],
            Self::CenterLeft => [half / aspect.max(0.1), 0.5],
            Self::Center => [0.5, 0.5],
            Self::CenterRight => [right, 0.5],
            Self::BottomLeft => [half / aspect.max(0.1), bottom],
            Self::BottomCenter => [0.5, bottom],
            Self::BottomRight => [right, bottom],
        })
    }
}

impl Default for Anchor {
    fn default() -> Self {
        Self::Auto
    }
}

/// One control on the screen.
#[derive(Clone, Debug, PartialEq)]
pub struct Widget {
    pub kind: Kind,
    pub anchor: Anchor,
    /// Centre across the surface, `0..1`.
    pub cx: f32,
    /// Centre down the surface, `0..1`.
    pub cy: f32,
    /// Square size as a fraction of the surface height.
    pub size: f32,
    pub opacity: f32,
    /// The editor does not move it.
    pub lock: bool,
    /// A name the editor shows; empty draws nothing.
    pub name: String,
    /// The label drawn on it; empty hides the label.
    pub text: String,
    pub text_color: u32,
    pub texture: Texture,
    pub active: ActiveTexture,
    pub action: Action,
    /// Extra gestures.
    pub triggers: Vec<Trigger>,
    /// A joystick's knob, as a fraction of its pad; a D-pad's extra button.
    pub knob: f32,
    /// A joystick that starts sprinting when pushed to the rim.
    pub trigger_sprint: bool,
    /// A D-pad's centre button.
    pub extra: ExtraButton,
    /// Icons this widget draws instead of text, for a custom button.
    pub item: String,
}

/// A D-pad's centre button.
#[derive(Clone, Debug, PartialEq, Default)]
pub struct ExtraButton {
    pub mode: ExtraMode,
    pub action: Option<Action>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum ExtraMode {
    #[default]
    None,
    Normal,
    Swipe,
    SwipeLocking,
}

/// What a widget is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Kind {
    #[default]
    Attack,
    Use,
    Jump,
    Sneak,
    Sprint,
    Inventory,
    Swap,
    Pause,
    Chat,
    Ascend,
    Descend,
    BoatLeft,
    BoatRight,
    HideHud,
    Perspective,
    Forward,
    Custom,
    Dpad,
    Joystick,
}

impl Kind {
    pub const ALL: [Self; 19] = [
        Self::Attack,
        Self::Use,
        Self::Jump,
        Self::Sneak,
        Self::Sprint,
        Self::Inventory,
        Self::Swap,
        Self::Pause,
        Self::Chat,
        Self::Ascend,
        Self::Descend,
        Self::BoatLeft,
        Self::BoatRight,
        Self::HideHud,
        Self::Perspective,
        Self::Forward,
        Self::Custom,
        Self::Dpad,
        Self::Joystick,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Self::Attack => "attack",
            Self::Use => "use",
            Self::Jump => "jump",
            Self::Sneak => "sneak",
            Self::Sprint => "sprint",
            Self::Inventory => "inventory",
            Self::Swap => "swap",
            Self::Pause => "pause",
            Self::Chat => "chat",
            Self::Ascend => "ascend",
            Self::Descend => "descend",
            Self::BoatLeft => "boat_left",
            Self::BoatRight => "boat_right",
            Self::HideHud => "hide_hud",
            Self::Perspective => "perspective",
            Self::Forward => "forward",
            Self::Custom => "custom",
            Self::Dpad => "dpad",
            Self::Joystick => "joystick",
        }
    }

    pub fn from_id(id: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|kind| kind.id() == id)
    }

    pub fn label_key(self) -> &'static str {
        match self {
            Self::Attack => "touch_controller.button.attack",
            Self::Use => "touch_controller.button.use",
            Self::Jump => "touch_controller.button.jump",
            Self::Sneak => "touch_controller.button.sneak",
            Self::Sprint => "touch_controller.button.sprint",
            Self::Inventory => "touch_controller.button.inventory",
            Self::Swap => "touch_controller.button.swap",
            Self::Pause => "touch_controller.button.pause",
            Self::Chat => "touch_controller.button.chat",
            Self::Ascend => "touch_controller.button.ascend",
            Self::Descend => "touch_controller.button.descend",
            Self::BoatLeft => "touch_controller.button.boat_left",
            Self::BoatRight => "touch_controller.button.boat_right",
            Self::HideHud => "touch_controller.button.hide_hud",
            Self::Perspective => "touch_controller.button.perspective",
            Self::Forward => "touch_controller.button.forward",
            Self::Custom => "touch_controller.button.custom",
            Self::Dpad => "touch_controller.button.dpad",
            Self::Joystick => "touch_controller.button.joystick",
        }
    }

    /// What a press of this kind does out of the box.
    pub fn action(self) -> Action {
        match self {
            Self::Attack => Action::Hold("key.attack"),
            Self::Use => Action::Hold("key.use"),
            Self::Jump | Self::Ascend => Action::Hold("key.jump"),
            Self::Sneak | Self::Descend => Action::Hold("key.sneak"),
            Self::Sprint => Action::Hold("key.sprint"),
            Self::Inventory => Action::Inventory,
            Self::Swap => Action::SwapHands,
            Self::Pause => Action::Menu,
            Self::Chat => Action::Chat,
            Self::BoatLeft => Action::Hold("key.left"),
            Self::BoatRight => Action::Hold("key.right"),
            Self::HideHud => Action::HideHud,
            Self::Perspective => Action::Perspective,
            Self::Forward => Action::Hold("key.forward"),
            Self::Custom => Action::None,
            Self::Dpad | Self::Joystick => Action::None,
        }
    }

    /// The short label drawn when a preset gives no text.
    pub fn short_label(self) -> &'static str {
        match self {
            Self::Attack => "A",
            Self::Use => "U",
            Self::Jump => "J",
            Self::Sneak => "S",
            Self::Sprint => "R",
            Self::Inventory => "I",
            Self::Swap => "W",
            Self::Pause => "II",
            Self::Chat => "C",
            Self::Ascend => "^",
            Self::Descend => "v",
            Self::BoatLeft => "<",
            Self::BoatRight => ">",
            Self::HideHud => "H",
            Self::Perspective => "P",
            Self::Forward => "F",
            Self::Custom => "",
            Self::Dpad => "",
            Self::Joystick => "",
        }
    }

    /// Whether it is a stick rather than a button.
    pub fn is_stick(self) -> bool {
        matches!(self, Self::Dpad | Self::Joystick)
    }

    /// Where this kind sits in a fresh preset.
    fn default_place(self) -> (Anchor, f32, f32, f32) {
        match self {
            Self::Attack => (Anchor::BottomRight, 0.855, 0.855, 0.093),
            Self::Use => (Anchor::BottomRight, 0.955, 0.690, 0.078),
            Self::Jump => (Anchor::BottomRight, 0.745, 0.735, 0.081),
            Self::Sneak => (Anchor::CenterRight, 0.090, 0.495, 0.064),
            Self::Sprint => (Anchor::CenterRight, 0.215, 0.560, 0.064),
            Self::Inventory => (Anchor::TopRight, 0.950, 0.105, 0.058),
            Self::Swap => (Anchor::TopRight, 0.845, 0.105, 0.058),
            Self::Pause => (Anchor::TopRight, 0.950, 0.200, 0.058),
            Self::Chat => (Anchor::TopRight, 0.845, 0.200, 0.058),
            Self::Ascend => (Anchor::CenterRight, 0.780, 0.420, 0.070),
            Self::Descend => (Anchor::CenterRight, 0.780, 0.520, 0.070),
            Self::BoatLeft => (Anchor::CenterRight, 0.700, 0.760, 0.078),
            Self::BoatRight => (Anchor::CenterRight, 0.800, 0.860, 0.078),
            Self::HideHud => (Anchor::TopRight, 0.950, 0.295, 0.058),
            Self::Perspective => (Anchor::TopRight, 0.845, 0.295, 0.058),
            Self::Forward => (Anchor::CenterRight, 0.215, 0.660, 0.064),
            Self::Custom => (Anchor::Center, 0.500, 0.300, 0.070),
            Self::Dpad => (Anchor::BottomLeft, 0.170, 0.700, 0.230),
            Self::Joystick => (Anchor::BottomLeft, 0.170, 0.700, 0.230),
        }
    }
}

impl Widget {
    /// A fresh widget of `kind`.
    pub fn new(kind: Kind) -> Self {
        let (anchor, cx, cy, size) = kind.default_place();
        Self {
            kind,
            anchor,
            cx,
            cy,
            size,
            opacity: 0.7,
            lock: false,
            name: String::new(),
            text: String::new(),
            text_color: 0xFFFF_FFFF,
            texture: if kind.is_stick() {
                Texture::Empty
            } else {
                Texture::Fill {
                    background: 0x6600_0000,
                    border: 0x99FF_FFFF,
                    border_width: 1.0,
                }
            },
            active: ActiveTexture::Switch,
            action: kind.action(),
            triggers: Vec::new(),
            knob: 0.40,
            trigger_sprint: false,
            extra: ExtraButton::default(),
            item: String::new(),
        }
    }

    /// This widget as `[x, y, w, h]` in surface fractions, for a surface
    /// `aspect` wide.
    pub fn rect(&self, aspect: f32) -> [f32; 4] {
        let aspect = aspect.max(0.1);
        let w = self.size / aspect;
        [self.cx - w / 2.0, self.cy - self.size / 2.0, w, self.size]
    }

    /// Whether `point` (surface fractions) is on it.
    pub fn contains(&self, point: [f32; 2], aspect: f32) -> bool {
        if self.kind == Kind::Joystick {
            let dx = (point[0] - self.cx) * aspect;
            let dy = point[1] - self.cy;
            let radius = self.size / 2.0;
            return dx * dx + dy * dy <= radius * radius * 1.3;
        }
        let [x, y, w, h] = self.rect(aspect);
        let slop = 0.012;
        point[0] >= x - slop
            && point[0] <= x + w + slop
            && point[1] >= y - slop
            && point[1] <= y + h + slop
    }

    /// The stick's movement for `point`: forward, strafe, each `-1..1`.
    pub fn stick_vector(&self, point: [f32; 2], aspect: f32, deadzone: f32) -> [f32; 2] {
        let aspect = aspect.max(0.1);
        let radius = (self.size / 2.0).max(0.001);
        let dx = (point[0] - self.cx) * aspect / radius;
        let dy = (point[1] - self.cy) / radius;
        let length = (dx * dx + dy * dy).sqrt();
        if length <= deadzone {
            return [0.0, 0.0];
        }
        let scaled = ((length - deadzone) / (1.0 - deadzone)).min(1.0) / length;
        [(-dy * scaled).clamp(-1.0, 1.0), (dx * scaled).clamp(-1.0, 1.0)]
    }

    /// The D-pad's direction for `point`: forward, strafe.
    pub fn dpad_vector(&self, point: [f32; 2], aspect: f32, deadzone: f32) -> [f32; 2] {
        let aspect = aspect.max(0.1);
        let radius = (self.size / 2.0).max(0.001);
        let dx = (point[0] - self.cx) * aspect / radius;
        let dy = (point[1] - self.cy) / radius;
        let axis = |v: f32| {
            if v.abs() < deadzone.max(0.15) {
                0.0
            } else if v > 0.0 {
                1.0
            } else {
                -1.0
            }
        };
        [axis(dy), axis(dx)]
    }

    /// Moves the widget to its anchor's edge.
    pub fn snap(&mut self, aspect: f32) {
        if let Some([cx, cy]) = self.anchor.snap(self.size, aspect) {
            self.cx = cx;
            self.cy = cy;
        }
    }

    fn to_value(&self) -> Value {
        let mut triggers = Vec::new();
        for trigger in &self.triggers {
            let mut value = trigger.gesture.to_value();
            if let Value::Object(map) = &mut value {
                map.insert("action".to_owned(), trigger.action.to_value());
                map.insert(
                    "interval_ms".to_owned(),
                    Value::Number(f64::from(trigger.interval_ms)),
                );
            }
            triggers.push(value);
        }
        let extra = match self.extra.mode {
            ExtraMode::None => Value::Null,
            mode => {
                let mut value = json::object([(
                    "mode",
                    json::text(match mode {
                        ExtraMode::Normal => "normal",
                        ExtraMode::Swipe => "swipe",
                        ExtraMode::SwipeLocking => "swipe_locking",
                        ExtraMode::None => "none",
                    }),
                )]);
                if let Some(action) = &self.extra.action {
                    value.set("action", action.to_value());
                }
                value
            }
        };
        json::object([
            ("kind", json::text(self.kind.id())),
            ("anchor", json::text(self.anchor.id())),
            ("x", json::number(self.cx)),
            ("y", json::number(self.cy)),
            ("size", json::number(self.size)),
            ("opacity", json::number(self.opacity)),
            ("lock", Value::Bool(self.lock)),
            ("name", json::text(&self.name)),
            ("text", json::text(&self.text)),
            ("text_color", Value::Number(f64::from(self.text_color))),
            ("texture", self.texture.to_value()),
            (
                "active",
                json::text(match self.active {
                    ActiveTexture::Switch => "switch",
                    ActiveTexture::Gray => "gray",
                    ActiveTexture::Same => "same",
                }),
            ),
            ("action", self.action.to_value()),
            ("triggers", Value::Array(triggers)),
            ("knob", json::number(self.knob)),
            ("trigger_sprint", Value::Bool(self.trigger_sprint)),
            ("extra", extra),
            ("item", json::text(&self.item)),
        ])
    }

    fn parse(value: &Value) -> Option<Self> {
        let kind = Kind::from_id(value.get("kind").and_then(Value::as_str)?)?;
        let mut widget = Self::new(kind);
        widget.anchor = Anchor::from_id(
            value
                .get("anchor")
                .and_then(Value::as_str)
                .unwrap_or("auto"),
        );
        widget.cx = value.get("x").and_then(Value::as_f32).unwrap_or(widget.cx);
        widget.cy = value.get("y").and_then(Value::as_f32).unwrap_or(widget.cy);
        widget.size = value
            .get("size")
            .and_then(Value::as_f32)
            .unwrap_or(widget.size);
        widget.opacity = value
            .get("opacity")
            .and_then(Value::as_f32)
            .unwrap_or(widget.opacity);
        widget.lock = value.get("lock").and_then(Value::as_bool).unwrap_or(false);
        widget.name = value
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        widget.text = value
            .get("text")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        widget.text_color = value
            .get("text_color")
            .and_then(Value::as_f64)
            .map_or(0xFFFF_FFFF, |v| v as u32);
        if let Some(texture) = value.get("texture") {
            widget.texture = Texture::parse(texture, widget.texture);
        }
        widget.active = match value.get("active").and_then(Value::as_str) {
            Some("gray") => ActiveTexture::Gray,
            Some("same") => ActiveTexture::Same,
            _ => ActiveTexture::Switch,
        };
        if let Some(action) = value.get("action") {
            widget.action = Action::parse(action, widget.action);
        }
        if let Some(triggers) = value.get("triggers").and_then(Value::as_array) {
            for trigger in triggers {
                let Some(gesture) = Gesture::parse(trigger) else {
                    continue;
                };
                let action = trigger
                    .get("action")
                    .map_or(Action::None, |a| Action::parse(a, Action::None));
                let interval_ms = trigger
                    .get("interval_ms")
                    .and_then(Value::as_f64)
                    .map_or(300.0, |v| v) as u32;
                widget.triggers.push(Trigger {
                    gesture,
                    action,
                    interval_ms,
                });
            }
        }
        widget.knob = value
            .get("knob")
            .and_then(Value::as_f32)
            .unwrap_or(0.40)
            .clamp(0.2, 0.9);
        widget.trigger_sprint = value
            .get("trigger_sprint")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        if let Some(extra) = value.get("extra").filter(|v| !matches!(v, Value::Null)) {
            widget.extra.mode = match extra.get("mode").and_then(Value::as_str) {
                Some("normal") => ExtraMode::Normal,
                Some("swipe") => ExtraMode::Swipe,
                Some("swipe_locking") => ExtraMode::SwipeLocking,
                _ => ExtraMode::None,
            };
            widget.extra.action = extra.get("action").map(|a| Action::parse(a, Action::None));
        }
        widget.item = value
            .get("item")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        widget.sanitize();
        Some(widget)
    }

    /// Pulls a value read from a file back onto the screen and into range.
    fn sanitize(&mut self) {
        self.cx = finite_or(self.cx, 0.5).clamp(0.0, 1.0);
        self.cy = finite_or(self.cy, 0.5).clamp(0.0, 1.0);
        self.size = finite_or(self.size, 0.08).clamp(0.03, 0.40);
        self.opacity = finite_or(self.opacity, 0.7).clamp(0.1, 1.0);
        self.knob = finite_or(self.knob, 0.4).clamp(0.2, 0.9);
    }
}

/// When a layer of widgets shows.
#[derive(Clone, Debug, PartialEq, Default)]
pub enum Condition {
    #[default]
    Always,
    Never,
    OnGround,
    NotOnGround,
    Flying,
    CanFly,
    HoldingItem,
    BlockSelected,
    EntitySelected,
    /// Every one of these.
    All(Vec<Condition>),
    /// Any one of these.
    Any(Vec<Condition>),
    Not(Box<Condition>),
}

impl Condition {
    pub const BUILTIN: [Self; 8] = [
        Self::Always,
        Self::OnGround,
        Self::NotOnGround,
        Self::Flying,
        Self::CanFly,
        Self::HoldingItem,
        Self::BlockSelected,
        Self::EntitySelected,
    ];

    pub fn id(&self) -> &'static str {
        match self {
            Self::Always => "always",
            Self::Never => "never",
            Self::OnGround => "on_ground",
            Self::NotOnGround => "not_on_ground",
            Self::Flying => "flying",
            Self::CanFly => "can_fly",
            Self::HoldingItem => "holding_item",
            Self::BlockSelected => "block_selected",
            Self::EntitySelected => "entity_selected",
            Self::All(_) => "all",
            Self::Any(_) => "any",
            Self::Not(_) => "not",
        }
    }

    pub fn label_key(&self) -> &'static str {
        match self {
            Self::Always => "touch_controller.condition.always",
            Self::Never => "touch_controller.condition.never",
            Self::OnGround => "touch_controller.condition.on_ground",
            Self::NotOnGround => "touch_controller.condition.not_on_ground",
            Self::Flying => "touch_controller.condition.flying",
            Self::CanFly => "touch_controller.condition.can_fly",
            Self::HoldingItem => "touch_controller.condition.holding_item",
            Self::BlockSelected => "touch_controller.condition.block_selected",
            Self::EntitySelected => "touch_controller.condition.entity_selected",
            Self::All(_) => "touch_controller.condition.all",
            Self::Any(_) => "touch_controller.condition.any",
            Self::Not(_) => "touch_controller.condition.not",
        }
    }

    fn to_value(&self) -> Value {
        match self {
            Self::All(items) | Self::Any(items) => {
                let mut value = json::object([("condition", json::text(self.id()))]);
                value.set(
                    "of",
                    Value::Array(items.iter().map(Condition::to_value).collect()),
                );
                value
            }
            Self::Not(inner) => {
                let mut value = json::object([("condition", json::text("not"))]);
                value.set("of", inner.to_value());
                value
            }
            other => json::text(other.id()),
        }
    }

    fn parse(value: &Value) -> Self {
        match value {
            Value::Text(id) => Self::BUILTIN
                .into_iter()
                .find(|c| c.id() == id.as_str())
                .unwrap_or_default(),
            Value::Object(_) => match value.get("condition").and_then(Value::as_str) {
                Some("all") | Some("any") => {
                    let items: Vec<Self> = value
                        .get("of")
                        .and_then(Value::as_array)
                        .map(|items| items.iter().map(Condition::parse).collect())
                        .unwrap_or_default();
                    if value.get("condition").and_then(Value::as_str) == Some("all") {
                        Self::All(items)
                    } else {
                        Self::Any(items)
                    }
                }
                Some("not") => Self::Not(Box::new(
                    value.get("of").map_or(Self::Always, Condition::parse),
                )),
                _ => Self::Always,
            },
            _ => Self::Always,
        }
    }
}

/// A named layer of widgets with the condition it shows under.
#[derive(Clone, Debug, PartialEq)]
pub struct Layer {
    pub name: String,
    pub condition: Condition,
    pub widgets: Vec<Widget>,
}

impl Layer {
    fn to_value(&self) -> Value {
        json::object([
            ("name", json::text(&self.name)),
            ("condition", self.condition.to_value()),
            (
                "widgets",
                Value::Array(self.widgets.iter().map(Widget::to_value).collect()),
            ),
        ])
    }

    fn parse(value: &Value) -> Option<Self> {
        Some(Self {
            name: value
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("Layer")
                .to_owned(),
            condition: value.get("condition").map_or(Condition::Always, Condition::parse),
            widgets: value
                .get("widgets")
                .and_then(Value::as_array)
                .map(|items| items.iter().filter_map(Widget::parse).collect())
                .unwrap_or_default(),
        })
    }
}

/// The options a preset keeps besides its widgets.
#[derive(Clone, Debug, PartialEq)]
pub struct Options {
    pub move_method: MoveMethod,
    pub control_style: ControlStyle,
    pub sprint_button: SprintPlacement,
    pub scale: f32,
    pub opacity: f32,
    pub deadzone: f32,
    pub left_handed: bool,
    pub hold_detect_ticks: u32,
    pub hold_detect_threshold: f32,
    pub creative_break_hold_ticks: u32,
    pub double_click_ms: u32,
    pub texture_set: TextureSet,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            move_method: MoveMethod::Joystick,
            control_style: ControlStyle::Crosshair,
            sprint_button: SprintPlacement::Right,
            scale: 1.0,
            opacity: 0.7,
            deadzone: 0.16,
            left_handed: false,
            hold_detect_ticks: 8,
            hold_detect_threshold: 0.02,
            creative_break_hold_ticks: 6,
            double_click_ms: 300,
            texture_set: TextureSet::Classic,
        }
    }
}

impl Options {
    fn to_value(&self) -> Value {
        json::object([
            (
                "move_method",
                json::text(match self.move_method {
                    MoveMethod::Joystick => "joystick",
                    MoveMethod::Dpad => "dpad",
                }),
            ),
            (
                "control_style",
                json::text(match self.control_style {
                    ControlStyle::Crosshair => "crosshair",
                    ControlStyle::Click => "click",
                }),
            ),
            (
                "sprint_button",
                json::text(match self.sprint_button {
                    SprintPlacement::None => "none",
                    SprintPlacement::Right => "right",
                    SprintPlacement::RightTop => "right_top",
                }),
            ),
            ("scale", json::number(self.scale)),
            ("opacity", json::number(self.opacity)),
            ("deadzone", json::number(self.deadzone)),
            ("left_handed", Value::Bool(self.left_handed)),
            (
                "hold_detect_ticks",
                Value::Number(f64::from(self.hold_detect_ticks)),
            ),
            ("hold_detect_threshold", json::number(self.hold_detect_threshold)),
            (
                "creative_break_hold_ticks",
                Value::Number(f64::from(self.creative_break_hold_ticks)),
            ),
            (
                "double_click_ms",
                Value::Number(f64::from(self.double_click_ms)),
            ),
            ("texture_set", json::text(self.texture_set.id())),
        ])
    }

    fn parse(value: &Value) -> Self {
        let mut options = Self::default();
        if let Some(method) = value.get("move_method").and_then(Value::as_str) {
            options.move_method = if method == "dpad" {
                MoveMethod::Dpad
            } else {
                MoveMethod::Joystick
            };
        }
        if let Some(style) = value.get("control_style").and_then(Value::as_str) {
            options.control_style = if style == "click" {
                ControlStyle::Click
            } else {
                ControlStyle::Crosshair
            };
        }
        if let Some(placement) = value.get("sprint_button").and_then(Value::as_str) {
            options.sprint_button = match placement {
                "none" => SprintPlacement::None,
                "right_top" => SprintPlacement::RightTop,
                _ => SprintPlacement::Right,
            };
        }
        let number = |key: &str, fallback: f32| value.get(key).and_then(Value::as_f32).unwrap_or(fallback);
        options.scale = finite_or(number("scale", 1.0), 1.0).clamp(0.5, 2.0);
        options.opacity = finite_or(number("opacity", 0.7), 0.7).clamp(0.1, 1.0);
        options.deadzone = finite_or(number("deadzone", 0.16), 0.16).clamp(0.0, 0.5);
        options.left_handed = value
            .get("left_handed")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        options.hold_detect_ticks = number("hold_detect_ticks", 8.0).max(0.0) as u32;
        options.hold_detect_threshold =
            finite_or(number("hold_detect_threshold", 0.02), 0.02).clamp(0.0, 0.2);
        options.creative_break_hold_ticks =
            number("creative_break_hold_ticks", 6.0).max(0.0) as u32;
        options.double_click_ms = number("double_click_ms", 300.0).clamp(80.0, 1000.0) as u32;
        if let Some(set) = value.get("texture_set").and_then(Value::as_str) {
            options.texture_set = TextureSet::from_id(set);
        }
        options
    }

    /// The sprites a widget's texture draws with.
    pub fn sprites(&self) -> (&'static str, &'static str) {
        self.texture_set.sprites()
    }
}

/// One preset: the options and the layers.
#[derive(Clone, Debug, PartialEq)]
pub struct Layout {
    pub name: String,
    pub options: Options,
    pub layers: Vec<Layer>,
}

impl Layout {
    /// The preset every player starts with: a joystick, the touch buttons a
    /// phone needs, and the top bar's chat and menu.
    pub fn default_preset() -> Self {
        let mut base = Layer {
            name: "Default".to_owned(),
            condition: Condition::Always,
            widgets: [
                Kind::Joystick,
                Kind::Attack,
                Kind::Use,
                Kind::Jump,
                Kind::Sneak,
                Kind::Sprint,
                Kind::Inventory,
                Kind::Swap,
                Kind::Chat,
                Kind::Pause,
            ]
            .into_iter()
            .map(Widget::new)
            .collect(),
        };
        // The sprint button sits where the option says.
        for widget in &mut base.widgets {
            if widget.kind == Kind::Sprint {
                widget.cx = 0.215;
                widget.cy = 0.560;
            }
        }
        let flying = Layer {
            name: "Flying".to_owned(),
            condition: Condition::Flying,
            widgets: vec![Widget::new(Kind::Ascend), Widget::new(Kind::Descend)],
        };
        Self {
            name: "Default".to_owned(),
            options: Options::default(),
            layers: vec![base, flying],
        }
    }

    /// A preset with the D-pad instead of the joystick.
    pub fn classic() -> Self {
        let mut layout = Self::default_preset();
        layout.name = "Classic".to_owned();
        layout.options.move_method = MoveMethod::Dpad;
        for widget in &mut layout.layers[0].widgets {
            if widget.kind == Kind::Joystick {
                *widget = Widget::new(Kind::Dpad);
            }
        }
        layout
    }

    /// A preset that taps the world to interact.
    pub fn click_to_interact() -> Self {
        let mut layout = Self::default_preset();
        layout.name = "Click to interact".to_owned();
        layout.options.control_style = ControlStyle::Click;
        layout
    }

    /// Every preset the mod starts with.
    pub fn builtin() -> Vec<Self> {
        vec![Self::default_preset(), Self::classic(), Self::click_to_interact()]
    }

    /// The layout of a preset file.
    pub fn parse(source: &str) -> Option<Self> {
        let value = json::parse(source).ok()?;
        let name = value
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("Preset")
            .to_owned();
        let options = value.get("options").map_or_else(Options::default, Options::parse);
        let mut layers: Vec<Layer> = value
            .get("layers")
            .and_then(Value::as_array)
            .map(|items| items.iter().filter_map(Layer::parse).collect())
            .unwrap_or_default();
        if layers.is_empty() {
            layers = Self::default_preset().layers;
        }
        let mut layout = Self { name, options, layers };
        layout.sanitize();
        Some(layout)
    }

    /// This preset as a file.
    pub fn to_text(&self) -> String {
        json::write(&json::object([
            ("format", Value::Number(1.0)),
            ("name", json::text(&self.name)),
            ("options", self.options.to_value()),
            (
                "layers",
                Value::Array(self.layers.iter().map(Layer::to_value).collect()),
            ),
        ]))
    }

    /// Applies the options that move widgets around: the scale, the hand.
    pub fn sanitize(&mut self) {
        for layer in &mut self.layers {
            layer.widgets.retain(|w| w.size >= 0.03);
        }
    }

    /// The `(layer, widget)` pairs this preset shows right now, in drawing
    /// order, after the layers' conditions.
    pub fn visible(&self, shown: impl Fn(&Condition) -> bool) -> Vec<(usize, usize)> {
        let mut out = Vec::new();
        for (layer, entry) in self.layers.iter().enumerate() {
            if !shown(&entry.condition) {
                continue;
            }
            out.extend((0..entry.widgets.len()).map(|widget| (layer, widget)));
        }
        out
    }

    /// The widget a press at `point` lands on, topmost first.
    pub fn widget_at(
        &self,
        point: [f32; 2],
        aspect: f32,
        shown: impl Fn(&Condition) -> bool,
    ) -> Option<(usize, usize)> {
        self.visible(shown)
            .into_iter()
            .rev()
            .find(|(layer, widget)| {
                self.layers[*layer].widgets[*widget].contains(point, aspect)
            })
    }

    /// The widget at `(layer, widget)`, if the preset has it.
    pub fn widget(&self, at: (usize, usize)) -> Option<&Widget> {
        self.layers.get(at.0)?.widgets.get(at.1)
    }

    /// The widget at `(layer, widget)`, to change.
    pub fn widget_mut(&mut self, at: (usize, usize)) -> Option<&mut Widget> {
        self.layers.get_mut(at.0)?.widgets.get_mut(at.1)
    }

    /// Moves every widget to the anchor its preset names.
    pub fn snap_all(&mut self, aspect: f32) {
        for layer in &mut self.layers {
            for widget in &mut layer.widgets {
                widget.snap(aspect);
            }
        }
    }

    /// This layout with the scale and the hand applied, for drawing and hits.
    pub fn resolved(&self) -> Self {
        let mut layout = self.clone();
        let scale = layout.options.scale.clamp(0.5, 2.0);
        let mirror = layout.options.left_handed;
        for layer in &mut layout.layers {
            for widget in &mut layer.widgets {
                widget.size = (widget.size * scale).clamp(0.03, 0.4);
                widget.opacity = (widget.opacity * layout.options.opacity).clamp(0.05, 1.0);
                if mirror {
                    widget.cx = 1.0 - widget.cx;
                }
            }
        }
        layout
    }
}

fn finite_or(value: f32, fallback: f32) -> f32 {
    if value.is_finite() { value } else { fallback }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown(_: &Condition) -> bool {
        true
    }

    const PHONE: f32 = 2.16;

    #[test]
    fn a_preset_round_trips_through_its_file() {
        let layout = Layout::default_preset();
        let text = layout.to_text();
        let again = Layout::parse(&text).unwrap();
        assert_eq!(again.name, layout.name);
        assert_eq!(again.options, layout.options);
        assert_eq!(again.layers.len(), layout.layers.len());
        assert_eq!(again.layers[0].widgets.len(), layout.layers[0].widgets.len());
        assert_eq!(again.layers[0].widgets[0].kind, Kind::Joystick);
    }

    #[test]
    fn the_default_preset_keeps_every_widget_on_screen_and_off_the_hotbar() {
        let layout = Layout::default_preset().resolved();
        for layer in &layout.layers {
            for widget in &layer.widgets {
                let [x, y, w, h] = widget.rect(PHONE);
                assert!(x >= -0.001 && y >= -0.001, "{:?} off screen", widget.kind);
                assert!(x + w <= 1.001 && y + h <= 1.001, "{:?} off screen", widget.kind);
                let covers_hotbar = y + h > 0.93 && x < 0.62 && x + w > 0.38;
                assert!(!covers_hotbar, "{:?} covers the hotbar", widget.kind);
            }
        }
    }

    #[test]
    fn each_widget_kind_is_hit_at_its_centre_and_nowhere_else() {
        let layout = Layout::default_preset();
        for at in layout.visible(shown) {
            let widget = layout.widget(at).unwrap();
            assert!(
                widget.contains([widget.cx, widget.cy], PHONE),
                "{:?} misses its own centre",
                widget.kind
            );
        }
        let attack = Widget::new(Kind::Attack);
        assert!(!attack.contains([0.1, 0.1], PHONE));
    }

    #[test]
    fn the_stick_reads_forward_up_and_strafe_right() {
        let stick = Widget::new(Kind::Joystick);
        let radius = stick.size / 2.0;
        let up = [stick.cx, stick.cy - radius];
        let [forward, strafe] = stick.stick_vector(up, PHONE, 0.15);
        assert!(forward > 0.9 && strafe.abs() < 0.01, "{forward} {strafe}");
        let right = [stick.cx + radius / PHONE, stick.cy];
        let [forward, strafe] = stick.stick_vector(right, PHONE, 0.15);
        assert!(strafe > 0.9 && forward.abs() < 0.01, "{forward} {strafe}");
        assert_eq!(stick.stick_vector([stick.cx, stick.cy], PHONE, 0.15), [0.0, 0.0]);
    }

    #[test]
    fn left_handed_mirrors_and_scale_resizes() {
        let mut layout = Layout::default_preset();
        let attack = layout.layers[0]
            .widgets
            .iter()
            .find(|w| w.kind == Kind::Attack)
            .unwrap()
            .clone();
        layout.options.left_handed = true;
        layout.options.scale = 1.5;
        let resolved = layout.resolved();
        let mirrored = resolved.layers[0]
            .widgets
            .iter()
            .find(|w| w.kind == Kind::Attack)
            .unwrap();
        assert!((mirrored.cx - (1.0 - attack.cx)).abs() < 1e-6);
        assert!((mirrored.size - attack.size * 1.5).abs() < 1e-6);
    }

    #[test]
    fn a_broken_preset_file_falls_back_to_the_defaults() {
        let layout = Layout::parse("{\"name\":\"Broken\",\"layers\":[]}").unwrap();
        assert_eq!(layout.layers.len(), 2);
        let layout = Layout::parse("{\"name\":\"Huge\",\"layers\":[{\"widgets\":[{\"kind\":\"attack\",\"x\":9,\"y\":-4,\"size\":5}]}]}").unwrap();
        let widget = &layout.layers[0].widgets[0];
        assert!(widget.cx <= 1.0 && widget.cy >= 0.0 && widget.size <= 0.4);
        assert!(Layout::parse("not json").is_none());
    }

    #[test]
    fn custom_actions_and_gestures_survive_a_file() {
        let mut layout = Layout::default_preset();
        let widget = &mut layout.layers[0].widgets[0];
        widget.kind = Kind::Custom;
        widget.text = "Hi".to_owned();
        widget.action = Action::Command("/spawn".to_owned());
        widget.triggers.push(Trigger {
            gesture: Gesture::Swipe {
                dx: 1,
                dy: 0,
                locking: true,
            },
            action: Action::Hold("key.sprint"),
            interval_ms: 300,
        });
        let again = Layout::parse(&layout.to_text()).unwrap();
        let widget = &again.layers[0].widgets[0];
        assert_eq!(widget.action, Action::Command("/spawn".to_owned()));
        assert_eq!(widget.triggers.len(), 1);
        assert_eq!(
            widget.triggers[0].gesture,
            Gesture::Swipe {
                dx: 1,
                dy: 0,
                locking: true
            }
        );
    }

    #[test]
    fn layer_conditions_round_trip() {
        for condition in [
            Condition::Always,
            Condition::OnGround,
            Condition::Not(Box::new(Condition::Flying)),
            Condition::All(vec![Condition::OnGround, Condition::HoldingItem]),
            Condition::Any(vec![Condition::BlockSelected, Condition::EntitySelected]),
        ] {
            let text = json::write(&condition.to_value());
            assert_eq!(Condition::parse(&json::parse(&text).unwrap()), condition);
        }
    }
}
