// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

pub const DISPOSITION_PARAM_ID: &str = "disposition";
pub const SPLIT_SIZE_PARAM_ID: &str = "split-size";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OpenDisposition {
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

impl OpenDisposition {
    pub const WIRE_DISPOSITIONS: &'static [OpenDisposition] = &[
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

    pub fn is_split(self) -> bool {
        matches!(
            self,
            Self::SplitRight | Self::SplitLeft | Self::SplitDown | Self::SplitUp
        )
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
                if (pct.round() - pct).abs() < 0.01 {
                    format!("{}%", pct.round() as i64)
                } else {
                    let mut s = format!("{:.4}", value);
                    while s.ends_with('0') {
                        s.pop();
                    }
                    if s.ends_with('.') {
                        s.pop();
                    }
                    s
                }
            }
            Self::Pixels(px) => format!("{}px", px.round() as i64),
        }
    }
}
