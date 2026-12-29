// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

pub const DISPOSITION_PARAM_ID: &str = "disposition";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SplitDirection {
    Right,
    Left,
    Down,
    Up,
}

impl SplitDirection {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Right => "right",
            Self::Left => "left",
            Self::Down => "down",
            Self::Up => "up",
        }
    }

    pub fn parse_wire(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "right" => Some(Self::Right),
            "left" => Some(Self::Left),
            "down" => Some(Self::Down),
            "up" => Some(Self::Up),
            _ => None,
        }
    }

    pub fn disposition_kind(self) -> DispositionKind {
        match self {
            Self::Right => DispositionKind::SplitRight,
            Self::Left => DispositionKind::SplitLeft,
            Self::Down => DispositionKind::SplitDown,
            Self::Up => DispositionKind::SplitUp,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DispositionKind {
    CurrentPane,
    NewTab,
    BackgroundTab,
    SplitRight,
    SplitLeft,
    SplitDown,
    SplitUp,
    NewWindow,
    ExternalApp,
}

impl DispositionKind {
    pub const WIRE_KINDS: &'static [DispositionKind] = &[
        Self::CurrentPane,
        Self::NewTab,
        Self::BackgroundTab,
        Self::SplitRight,
        Self::SplitLeft,
        Self::SplitDown,
        Self::SplitUp,
        Self::NewWindow,
    ];

    pub fn wire_value(self) -> &'static str {
        match self {
            Self::CurrentPane => "current",
            Self::NewTab => "new-tab",
            Self::BackgroundTab => "background-tab",
            Self::SplitRight => "split-right",
            Self::SplitLeft => "split-left",
            Self::SplitDown => "split-down",
            Self::SplitUp => "split-up",
            Self::NewWindow => "new-window",
            Self::ExternalApp => "external",
        }
    }

    pub fn parse_wire(raw: &str) -> Option<Self> {
        match raw.trim() {
            "current" => Some(Self::CurrentPane),
            "new-tab" => Some(Self::NewTab),
            "background-tab" => Some(Self::BackgroundTab),
            "split-right" => Some(Self::SplitRight),
            "split-left" => Some(Self::SplitLeft),
            "split-down" => Some(Self::SplitDown),
            "split-up" => Some(Self::SplitUp),
            "new-window" => Some(Self::NewWindow),
            "external" => Some(Self::ExternalApp),
            _ => None,
        }
    }

    pub fn split_direction(self) -> Option<SplitDirection> {
        match self {
            Self::SplitRight => Some(SplitDirection::Right),
            Self::SplitLeft => Some(SplitDirection::Left),
            Self::SplitDown => Some(SplitDirection::Down),
            Self::SplitUp => Some(SplitDirection::Up),
            _ => None,
        }
    }

    pub fn default_disposition(self) -> Disposition {
        match self {
            Self::CurrentPane => Disposition::CurrentPane,
            Self::NewTab => Disposition::NewTab,
            Self::BackgroundTab => Disposition::BackgroundTab,
            Self::SplitRight => Disposition::Split {
                direction: SplitDirection::Right,
                size: None,
            },
            Self::SplitLeft => Disposition::Split {
                direction: SplitDirection::Left,
                size: None,
            },
            Self::SplitDown => Disposition::Split {
                direction: SplitDirection::Down,
                size: None,
            },
            Self::SplitUp => Disposition::Split {
                direction: SplitDirection::Up,
                size: None,
            },
            Self::NewWindow => Disposition::NewWindow,
            Self::ExternalApp => Disposition::ExternalApp,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum SplitPaneSize {
    Fraction(f64),
    Pixels(f64),
}

impl SplitPaneSize {
    pub fn parse(raw: &str) -> Option<Self> {
        let trimmed = raw.trim().to_ascii_lowercase();
        if trimmed.is_empty() {
            return None;
        }
        if let Some(pct_str) = trimmed.strip_suffix('%') {
            let num: f64 = pct_str.parse().ok()?;
            if num.is_finite() && num > 0.0 && num < 100.0 {
                return Some(Self::Fraction(num / 100.0));
            }
            return None;
        }
        let (is_px, cleaned) = match trimmed.strip_suffix("px") {
            Some(rest) => (true, rest),
            None => (false, trimmed.as_str()),
        };
        let num: f64 = cleaned.parse().ok()?;
        if !num.is_finite() || num <= 0.0 {
            return None;
        }
        if !is_px && num < 1.0 {
            return Some(Self::Fraction(num));
        }
        Some(Self::Pixels(num))
    }

    pub fn wire_value(self) -> String {
        match self {
            Self::Fraction(value) => {
                let pct = value * 100.0;
                let rounded = pct.round();
                if (1.0..=99.0).contains(&rounded) && (rounded - pct).abs() < 0.01 {
                    format!("{}%", rounded as i64)
                } else {
                    format!("{}", value)
                }
            }
            Self::Pixels(px) => {
                let rounded = px.round();
                if px >= 1.0 && rounded <= 1e15 && (rounded - px).abs() < 0.01 {
                    format!("{}px", rounded as i64)
                } else {
                    format!("{}px", px)
                }
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Disposition {
    CurrentPane,
    NewTab,
    BackgroundTab,
    NewWindow,
    ExternalApp,
    Split {
        direction: SplitDirection,
        size: Option<SplitPaneSize>,
    },
}

impl Disposition {
    pub fn kind(self) -> DispositionKind {
        match self {
            Self::CurrentPane => DispositionKind::CurrentPane,
            Self::NewTab => DispositionKind::NewTab,
            Self::BackgroundTab => DispositionKind::BackgroundTab,
            Self::NewWindow => DispositionKind::NewWindow,
            Self::ExternalApp => DispositionKind::ExternalApp,
            Self::Split { direction, .. } => direction.disposition_kind(),
        }
    }

    pub fn wire_value(self) -> String {
        match self {
            Self::Split {
                direction,
                size: Some(size),
            } => format!(
                "{}:{}",
                direction.disposition_kind().wire_value(),
                size.wire_value()
            ),
            other => other.kind().wire_value().to_owned(),
        }
    }

    pub fn parse_wire(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }
        if let Some((kind_token, size_token)) = trimmed.split_once(':') {
            let kind = DispositionKind::parse_wire(kind_token)?;
            let direction = kind.split_direction()?;
            let size = SplitPaneSize::parse(size_token)?;
            return Some(Self::Split {
                direction,
                size: Some(size),
            });
        }
        Some(DispositionKind::parse_wire(trimmed)?.default_disposition())
    }
}
