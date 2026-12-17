//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/host/open-in-app/src/catalog.ts` (macOS entries only).
//!
//! The open-in application catalog: a compile-time table of launchable
//! applications in menu order (file manager, editors and IDEs, Git GUIs,
//! terminals). Data only; resolution lives in `resolver.rs`, icon extraction in
//! `icons.rs`. Windows and Linux entries of the upstream catalog are not
//! ported: Uriel's host is a Mac. A bundle renamed or moved outside
//! `/Applications` and `~/Applications` is not detected.

/// How a resolved application takes the directory.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Launch {
    /// Spawn `command` detached with the directory substituted into (or appended to) `args`.
    Argv { command: String, args: Vec<String> },
    /// Hand the directory to the OS shell's open verb (`open <path>`): the file manager.
    ShellOpen,
}

/// How macOS derives a verified launcher. Every kind resolves to an artifact the
/// host actually holds, never to a bare install record.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Locator {
    /// Ships with the OS: the launch and the `.app` that owns its icon.
    Fixed {
        launch: FixedLaunch,
        icon_path: &'static str,
    },
    /// Checks the known `.app` directories for the named bundles.
    App { fs_names: &'static [&'static str] },
    /// Follows `xcode-select -p` so Beta or renamed installs are found.
    Xcode,
}

/// Static form of [`Launch`] for catalog constants.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FixedLaunch {
    ShellOpen,
    /// `open -a <app>` then the directory.
    OpenApp(&'static str),
}

impl FixedLaunch {
    pub fn to_launch(self) -> Launch {
        match self {
            FixedLaunch::ShellOpen => Launch::ShellOpen,
            FixedLaunch::OpenApp(app) => Launch::Argv {
                command: "open".to_owned(),
                args: vec!["-a".to_owned(), app.to_owned()],
            },
        }
    }
}

/// One launchable application.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AppEntry {
    pub id: &'static str,
    /// Tried in order; the first locator that yields a verified launcher wins.
    pub locators: &'static [Locator],
}

/// A macOS entry resolved from `.app` bundles in the known application directories.
macro_rules! mac_app {
    ($id:expr, [$($name:expr),+ $(,)?]) => {
        AppEntry {
            id: $id,
            locators: &[Locator::App { fs_names: &[$($name),+] }],
        }
    };
}

/// The launch catalog in menu order. Finder and Terminal ship with macOS, so
/// their locators always resolve there.
pub const OPEN_IN_CATALOG: &[AppEntry] = &[
    AppEntry {
        id: "finder",
        locators: &[Locator::Fixed {
            launch: FixedLaunch::ShellOpen,
            icon_path: "/System/Library/CoreServices/Finder.app",
        }],
    },
    mac_app!("cursor", ["Cursor.app"]),
    mac_app!("vscode", ["Visual Studio Code.app"]),
    mac_app!("vscodeinsiders", ["Visual Studio Code - Insiders.app"]),
    mac_app!("windsurf", ["Windsurf.app"]),
    mac_app!("zed", ["Zed.app", "Zed Preview.app"]),
    mac_app!("sublimetext", ["Sublime Text.app"]),
    AppEntry {
        id: "xcode",
        locators: &[Locator::Xcode],
    },
    mac_app!("androidstudio", ["Android Studio.app"]),
    mac_app!(
        "intellij",
        [
            "IntelliJ IDEA.app",
            "IntelliJ IDEA Ultimate.app",
            "IntelliJ IDEA CE.app"
        ]
    ),
    mac_app!(
        "pycharm",
        [
            "PyCharm.app",
            "PyCharm Professional.app",
            "PyCharm CE.app",
            "PyCharm Community.app",
        ]
    ),
    mac_app!("webstorm", ["WebStorm.app"]),
    mac_app!("phpstorm", ["PhpStorm.app"]),
    mac_app!("goland", ["GoLand.app"]),
    mac_app!("rider", ["Rider.app", "JetBrains Rider.app"]),
    mac_app!("rustrover", ["RustRover.app"]),
    mac_app!("fork", ["Fork.app"]),
    mac_app!("sourcetree", ["Sourcetree.app"]),
    mac_app!("github", ["GitHub Desktop.app"]),
    mac_app!("tower", ["Tower.app"]),
    mac_app!("gitkraken", ["GitKraken.app"]),
    mac_app!("smartgit", ["SmartGit.app"]),
    mac_app!("sublimemerge", ["Sublime Merge.app"]),
    mac_app!("ghostty", ["Ghostty.app"]),
    mac_app!("warp", ["Warp.app"]),
    mac_app!("iterm", ["iTerm.app"]),
    mac_app!("kitty", ["kitty.app"]),
    AppEntry {
        id: "terminal",
        locators: &[Locator::Fixed {
            launch: FixedLaunch::OpenApp("Terminal"),
            icon_path: "/System/Applications/Utilities/Terminal.app",
        }],
    },
];

/// Catalog entry by id.
pub fn find_app(id: &str) -> Option<&'static AppEntry> {
    OPEN_IN_CATALOG.iter().find(|entry| entry.id == id)
}
