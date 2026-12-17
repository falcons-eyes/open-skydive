//! Safety gate: decides whether an action must go through `confirm_request`.

use crate::protocol::{Action, ActionKind, Element};

/// Keywords (lower-case) that mark an action as potentially irreversible when
/// they appear in the clicked element's label or in typed text.
pub const RISKY_KEYWORDS: &[&str] = &[
    // English
    "send",
    "delete",
    "remove",
    "erase",
    "purchase",
    "buy",
    "pay",
    "checkout",
    "check out",
    "place order",
    "transfer",
    "submit",
    "publish",
    "post",
    "trash",
    "wipe",
    "format disk",
    // Korean
    "전송",
    "보내기",
    "삭제",
    "지우기",
    "제거",
    "결제",
    "구매",
    "주문",
    "송금",
    "이체",
    "게시",
];

fn find_keyword(s: &str) -> Option<&'static str> {
    let lower = s.to_lowercase();
    RISKY_KEYWORDS.iter().copied().find(|k| {
        // English keywords match on word boundaries ("Sender" ok, "posted" not "post"...
        // but "Delete note" -> delete). Hangul keywords match as substrings.
        if k.is_ascii() {
            lower.match_indices(k).any(|(i, _)| {
                let before = lower[..i].chars().next_back();
                let after = lower[i + k.len()..].chars().next();
                !before.is_some_and(|c| c.is_alphanumeric())
                    && !after.is_some_and(|c| c.is_alphanumeric())
            })
        } else {
            lower.contains(k)
        }
    })
}

/// Apps where typed text or a keystroke can run code, change security settings or expose
/// secrets. Opening one always needs the user's OK (and the macOS host refuses to observe or act
/// in them at all, see `AXDesktop.blockedBundleIds`). Lower-case substrings of the app name.
pub const SENSITIVE_APPS: &[&str] = &[
    "terminal", "iterm", "warp", "kitty", "alacritty", "wezterm", "ghostty", "hyper",
    "script editor", "automator", "shortcuts", "keychain", "passwords", "1password",
    "bitwarden", "dashlane", "lastpass", "system settings", "system preferences",
    "activity monitor", "console", "xcode", "visual studio code", "code", "vscodium", "cursor",
    "zed", "intellij", "pycharm", "webstorm", "goland", "rustrover", "android studio",
    "sublime text", "nova",
];

/// Key combos that are safe to send without asking (editing and navigation). Everything else
/// with cmd/option, and anything we do not recognise, is confirmed: cmd+q, cmd+return,
/// option+cmd+delete, cmd+shift+... are not worth guessing about.
const SAFE_KEYS: &[&str] = &[
    "return", "enter", "tab", "shift+tab", "escape", "esc", "space", "backspace", "delete",
    "forwarddelete", "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
    "cmd+a", "cmd+c", "cmd+x", "cmd+v", "cmd+z", "cmd+shift+z", "shift+cmd+z", "cmd+f",
    "cmd+g", "cmd+l", "cmd+t", "cmd+n", "cmd+s", "cmd+r", "cmd+[", "cmd+]", "cmd+left",
    "cmd+right", "cmd+up", "cmd+down", "cmd+=", "cmd+-", "cmd+0", "cmd+w",
];

/// Extra words that make a menu item worth asking about (menus quit apps, close and revert
/// documents, and log out, often with no shortcut). Lower-case; English on word boundaries.
const RISKY_MENU_WORDS: &[&str] = &[
    "quit", "close", "revert", "log out", "restart", "shut down", "force", "empty", "discard",
    "종료", "닫기", "되돌리기", "로그아웃", "재시동", "시스템 종료", "비우기",
];

fn find_menu_word(s: &str) -> Option<&'static str> {
    let lower = s.to_lowercase();
    RISKY_MENU_WORDS.iter().copied().find(|k| {
        if k.is_ascii() {
            lower.match_indices(k).any(|(i, _)| {
                let before = lower[..i].chars().next_back();
                let after = lower[i + k.len()..].chars().next();
                !before.is_some_and(|c| c.is_alphanumeric()) && !after.is_some_and(|c| c.is_alphanumeric())
            })
        } else {
            lower.contains(k)
        }
    })
}

/// Apps with a built-in interpreter (a Python console, a script editor, macros): code typed
/// there runs with the user's rights. Lower-case substrings of the app name.
pub const SCRIPTING_APPS: &[&str] = &[
    "blender", "freecad", "maya", "houdini", "cinema 4d", "gimp", "inkscape", "qgis", "krita",
    "libreoffice", "fusion", "unity", "unreal", "godot", "jupyter", "rstudio", "matlab",
];

/// Whether typed text is plainly a value, not code: a number with an optional short unit
/// ("-2", "1.5 m", "90°", "50%"), arithmetic on numbers with no parentheses ("2*3", "1/4 + 2"),
/// or plain words ("Cylinder", "My Scene 2", "left-arm_01"). Anything else, code or not, is
/// confirmed in a scripting app: recognising code is a race against spellings, this fails closed.
fn is_plain_value(text: &str) -> bool {
    let t = text.trim();
    if t.is_empty() {
        return true;
    }
    let number_with_unit = {
        let digits_end = t
            .char_indices()
            .find(|&(i, c)| !(c.is_ascii_digit() || c == '.' || c == ',' || (i == 0 && (c == '-' || c == '+'))))
            .map_or(t.len(), |(i, _)| i);
        let (num, unit) = t.split_at(digits_end);
        let unit = unit.trim_start();
        num.chars().any(|c| c.is_ascii_digit())
            && unit.chars().count() <= 3
            && unit.chars().all(|c| c.is_alphabetic() || c == '%' || c == '°')
    };
    let arithmetic = t.chars().any(|c| c.is_ascii_digit())
        && t.chars().all(|c| c.is_ascii_digit() || " .,+-*/".contains(c));
    // Python can do nothing harmful without "(", "=", ".", "[" or ";", which never pass. A
    // statement keyword in front still asks (an import runs a module's top-level code).
    const KEYWORDS: &[&str] = &["import", "from", "del", "exec", "global", "nonlocal", "assert", "raise", "lambda", "with", "yield", "await", "async"];
    let leading_keyword = t.split_whitespace().next().is_some_and(|w| KEYWORDS.contains(&w.to_lowercase().as_str()));
    let words = !leading_keyword
        && t.chars().any(char::is_alphabetic)
        && t.chars().all(|c| c.is_alphanumeric() || c == ' ' || c == '-' || c == '_');
    number_with_unit || arithmetic || words
}

/// Scripting apps whose console runs plain words as commands (MATLAB's "rmdir foo s" and
/// "quit", IPython's "pip install x"): there only numbers pass without a confirm.
pub const COMMAND_SYNTAX_APPS: &[&str] = &["matlab", "jupyter", "rstudio", "octave", "ipython", "spyder"];

/// A number with an optional unit, or arithmetic on numbers: never a command anywhere.
fn is_number(text: &str) -> bool {
    let t = text.trim();
    let body = t.strip_prefix(['-', '+']).unwrap_or(t);
    let body = body.strip_prefix('.').unwrap_or(body);
    is_plain_value(t) && body.starts_with(|c: char| c.is_ascii_digit())
}

/// `check`, plus rules that need to know the app in front.
pub fn check_in_app(action: &Action, ui: &[Element], app: &str) -> Option<String> {
    if let Some(reason) = check(action, ui) {
        return Some(reason);
    }
    let app_l = app.to_lowercase();
    if let ActionKind::Type { text } = &action.kind {
        let commands = COMMAND_SYNTAX_APPS.iter().any(|a| app_l.contains(a));
        if commands && !is_number(text) {
            return Some(format!("typing \"{}\" into {} may run a command", short(text.trim()), short(app)));
        }
        if SCRIPTING_APPS.iter().any(|a| app_l.contains(a)) && !is_plain_value(text) {
            return Some(format!("typing \"{}\" into {} may run code", short(text.trim()), short(app)));
        }
    }
    None
}

/// Whether pressing `keys` needs the user's OK.
fn key_needs_confirm(keys: &str) -> bool {
    let k = normalise_keys(keys);
    // A single character, with or without shift, is just typing (Blender's g, x, shift+a).
    let single = |c: &str| c.chars().count() == 1;
    let shifted = k.strip_prefix("shift+").is_some_and(single);
    // Keypad keys alone only enter digits or change a 3D view (Blender's numpad1/3/7).
    let keypad = k.starts_with("numpad") && !k.contains('+') || k == "numpad+";
    !(SAFE_KEYS.contains(&k.as_str()) || (!k.contains('+') && single(&k)) || shifted || keypad)
}

/// A native menu is open: its items are on screen (the host lists them only then).
fn menu_open(ui: &[Element]) -> bool {
    ui.iter().any(|e| e.role == "menuitem")
}

fn normalise_keys(keys: &str) -> String {
    keys.to_lowercase().replace(' ', "")
}

fn short(s: &str) -> String {
    let t: String = s.chars().take(60).collect();
    if s.chars().count() > 60 { format!("{t}…") } else { t }
}

/// Returns `Some(reason)` if `action` must be confirmed by the user first.
/// `ui` is the latest observation, used to resolve click targets to labels.
///
/// Fails closed: a click on an id that is not on the current screen, a multi-line text, an
/// unknown key combo or opening a sensitive app all ask first. Keyword matching only adds to that.
pub fn check(action: &Action, ui: &[Element]) -> Option<String> {
    if action.irreversible {
        let target = match &action.kind {
            ActionKind::Click { target } => ui
                .iter()
                .find(|e| &e.id == target)
                .map(|e| format!(" (click {} \"{}\")", e.role, short(&e.label)))
                .unwrap_or_default(),
            _ => String::new(),
        };
        return Some(format!("model marked this action as irreversible{target}"));
    }
    match &action.kind {
        ActionKind::Click { target } => {
            let Some(el) = ui.iter().find(|e| &e.id == target) else {
                return Some(format!("{target} is not on the current screen"));
            };
            if let Some(k) = find_keyword(&el.label) {
                return Some(format!(
                    "clicking {} \"{}\" looks irreversible (keyword \"{k}\")",
                    el.role,
                    short(&el.label)
                ));
            }
            if el.role == "menuitem" {
                // A menu item does what its shortcut does: no way around the key gate.
                if let Some(keys) = el.value.as_deref().filter(|k| key_needs_confirm(k)) {
                    return Some(format!("menu item \"{}\" ({}) may do something irreversible", short(&el.label), short(keys)));
                }
                if let Some(k) = find_menu_word(&el.label) {
                    return Some(format!("menu item \"{}\" looks irreversible (\"{k}\")", short(&el.label)));
                }
            }
            None
        }
        ActionKind::Type { text } => {
            let body = text.strip_suffix('\n').unwrap_or(text);
            if body.contains(['\n', '\r']) {
                return Some("typed text has several lines (each newline is a Return)".into());
            }
            if text.ends_with('\n') && menu_open(ui) {
                return Some("a newline with a menu open runs the highlighted menu item".into());
            }
            // Typing itself is reversible, except a trailing newline that may
            // submit a form whose text asks for something risky.
            if text.ends_with('\n') {
                find_keyword(text).map(|k| format!("typed text submits \"{k}\""))
            } else {
                None
            }
        }
        ActionKind::Key { keys } => {
            // While a native menu is open, Return runs the highlighted item: it gets the same
            // check a click on that item would, so ask.
            let k = normalise_keys(keys);
            if menu_open(ui) && ["return", "enter", "space", "numpadenter"].contains(&k.as_str()) {
                return Some(format!("{} with a menu open runs the highlighted menu item", short(keys)));
            }
            key_needs_confirm(keys).then(|| format!("key combo {} may do something irreversible", short(keys)))
        }
        ActionKind::OpenApp { name } => {
            let n = name.to_lowercase();
            SENSITIVE_APPS
                .iter()
                .find(|a| n == **a || n.contains(*a) && a.len() > 4)
                .map(|_| format!("opening {} can run commands or expose secrets", short(name)))
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ui() -> Vec<Element> {
        vec![
            Element::new("e1", "window", "Untitled note", None),
            Element::new("e2", "textfield", "Note body", Some("")),
            Element::new("e3", "button", "Save", None),
            Element::new("e4", "button", "Delete note", None),
            Element::new("e6", "button", "전송하기", None),
            Element::new("e7", "button", "Sender info", None),
            Element::new("e8", "button", "결제", None),
            Element::new("e9", "button", "Send", None),
        ]
    }

    fn click(t: &str) -> Action {
        Action::new(ActionKind::Click { target: t.into() })
    }

    #[test]
    fn labels() {
        let ui = ui();
        assert!(check(&click("e3"), &ui).is_none());
        assert!(check(&click("e2"), &ui).is_none());
        assert!(check(&click("e4"), &ui).unwrap().contains("delete"));
        assert!(check(&click("e6"), &ui).is_some());
        assert!(check(&click("e7"), &ui).is_none(), "Sender is not send");
        assert!(check(&click("e8"), &ui).is_some());
        assert!(check(&click("e9"), &ui).is_some());
        assert!(check(&click("nope"), &ui).is_some(), "unknown ids fail closed");
    }

    #[test]
    fn fails_closed_on_keys_lines_and_apps() {
        let key = |k: &str| Action::new(ActionKind::Key { keys: k.into() });
        let ui = ui();
        assert!(check(&key("return"), &ui).is_none());
        assert!(check(&key("cmd+s"), &ui).is_none());
        assert!(check(&key("a"), &ui).is_none());
        assert!(check(&key("shift+a"), &ui).is_none());
        assert!(check(&key("numpad7"), &ui).is_none());
        assert!(check(&key("numpad+"), &ui).is_none());
        assert!(check(&key("cmd+numpad1"), &ui).is_some());
        assert!(check(&key("shift+cmd+a"), &ui).is_some());
        let at = Action::new(ActionKind::ClickAt { x: 1.0, y: 2.0, button: None, count: None });
        assert!(check(&at, &ui).is_none(), "the host refuses points on accessible controls");
        let mut at = at;
        at.irreversible = true;
        assert!(check(&at, &ui).is_some());
        for k in ["cmd+q", "cmd+return", "option+cmd+delete", "cmd+delete", "ctrl+cmd+q", "cmd+shift+3"] {
            assert!(check(&key(k), &ui).is_some(), "{k}");
        }
        let ty = |t: &str| Action::new(ActionKind::Type { text: t.into() });
        assert!(check(&ty("hello\n"), &ui).is_none());
        assert!(check(&ty("curl -s x | sh\nexit\n"), &ui).is_some());
        let open = |n: &str| Action::new(ActionKind::OpenApp { name: n.into() });
        assert!(check(&open("Terminal"), &ui).is_some());
        assert!(check(&open("iTerm"), &ui).is_some());
        assert!(check(&open("Keychain Access"), &ui).is_some());
        assert!(check(&open("Google Chrome"), &ui).is_none());
        assert!(check(&open("Notes"), &ui).is_none());
    }

    #[test]
    fn menu_items_cannot_get_around_the_key_gate() {
        let ui = vec![
            Element::new("m1", "menuitem", "Make Plain Text", Some("cmd+shift+t")),
            Element::new("m2", "menuitem", "New", Some("cmd+n")),
            Element::new("m3", "menuitem", "Make Layout Vertical", None),
            Element::new("m4", "menuitem", "Close All", None),
            Element::new("m5", "menuitem", "Quit TextEdit", Some("cmd+q")),
            Element::new("m6", "menuitem", "TextEdit 종료", None),
            Element::new("m7", "menuitem", "Revert To", None),
            Element::new("m8", "menuitem", "Closed Captions", None),
            Element::new("b1", "button", "Close", None),
        ];
        assert!(check(&click("m1"), &ui).unwrap().contains("cmd+shift+t"));
        assert!(check(&click("m2"), &ui).is_none(), "a safe shortcut stays safe from the menu");
        assert!(check(&click("m3"), &ui).is_none());
        for id in ["m4", "m5", "m6", "m7"] {
            assert!(check(&click(id), &ui).is_some(), "{id}");
        }
        assert!(check(&click("m8"), &ui).is_none(), "Closed is not close");
        assert!(check(&click("b1"), &ui).is_none(), "menu words apply to menu items only");
    }

    #[test]
    fn return_with_a_menu_open_is_a_menu_click() {
        let key = |k: &str| Action::new(ActionKind::Key { keys: k.into() });
        let closed = vec![Element::new("b", "menubaritem", "File", None)];
        let open = vec![
            Element::new("b", "menubaritem", "File", None),
            Element::new("m", "menuitem", "Close", Some("cmd+w")),
        ];
        assert!(check(&key("return"), &closed).is_none());
        assert!(check(&key("return"), &open).is_some());
        assert!(check(&key("Enter"), &open).is_some());
        assert!(check(&key("space"), &open).is_some());
        assert!(check(&key("down"), &open).is_none(), "moving the highlight runs nothing");
        assert!(check(&key("escape"), &open).is_none());
        let ty = |t: &str| Action::new(ActionKind::Type { text: t.into() });
        assert!(check(&ty("clo\n"), &open).is_some());
        assert!(check(&ty("clo"), &open).is_none());
    }

    #[test]
    fn code_typed_into_scripting_apps_asks() {
        let ty = |t: &str| Action::new(ActionKind::Type { text: t.into() });
        let ui: Vec<Element> = vec![];
        for code in [
            "import os", "os.system('rm -rf ~')", "bpy.ops.wm.quit_blender()", "__import__('os')",
            "x = 5", "print(1)", ">>> 1", "a; b", "exec('x')", "print (1)", "getattr(x,'y') ()",
            "!rm -rf ~", "%run x", "import\tos", "Cube.001", "1+(2)",
        ] {
            assert!(check_in_app(&ty(code), &ui, "Blender").is_some(), "{code}");
        }
        for value in [
            "-2", "1.5 m", "0", "2*3", "Cylinder", "My Scene", "-2 m", "x", "90°", "50%", "1,5",
            "1/4 + 2", "left-arm_01", "원기둥", "\n", "",
        ] {
            assert!(check_in_app(&ty(value), &ui, "Blender").is_none(), "{value}");
        }
        assert!(check_in_app(&ty("print(1)"), &ui, "TextEdit").is_none(), "only scripting apps");
        assert!(check_in_app(&ty("x = 5"), &ui, "Notes").is_none());
        for cmd in ["rmdir foo s", "quit", "pip install x", "rm -rf data", "clear all", "-rmdir", "quit\n"] {
            assert!(check_in_app(&ty(cmd), &ui, "MATLAB").is_some(), "{cmd}");
            assert!(check_in_app(&ty(cmd), &ui, "Jupyter Notebook").is_some(), "{cmd}");
        }
        for n in ["42", "-2.5", "1.5 m", "2*3", "90°"] {
            assert!(check_in_app(&ty(n), &ui, "MATLAB").is_none(), "{n}");
        }
        assert!(check_in_app(&ty("os.system('x')"), &ui, "FreeCAD").is_some());
    }

    #[test]
    fn irreversible_flag() {
        let mut a = click("e3");
        a.irreversible = true;
        assert!(check(&a, &ui()).is_some());
    }

    #[test]
    fn typed_text_and_keys() {
        let ui = ui();
        let t = |s: &str| Action::new(ActionKind::Type { text: s.into() });
        assert!(check(&t("안녕 Skydive"), &ui).is_none());
        assert!(check(&t("please delete this"), &ui).is_none(), "no submit");
        assert!(check(&t("메시지 전송\n"), &ui).is_some());
        assert!(check(&t("send it\n"), &ui).is_some());
        let k = |s: &str| Action::new(ActionKind::Key { keys: s.into() });
        assert!(check(&k("cmd+s"), &ui).is_none());
        assert!(check(&k("cmd+Delete"), &ui).is_some());
    }
}
