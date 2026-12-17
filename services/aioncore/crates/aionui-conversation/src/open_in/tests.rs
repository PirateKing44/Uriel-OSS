//! Tests adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/host/open-in-app/tests/resolver.spec.ts` (macOS cases),
//! `icons.spec.ts` (macOS bundle icons) and `host-routes.spec.ts` (resolve once,
//! stale-launcher refresh, failed launcher), plus workspace-restriction cases
//! that are Uriel's own.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;

use super::catalog::{FixedLaunch, Launch, Locator, OPEN_IN_CATALOG, find_app};
use super::icons::extract_bundle_icon_png;
use super::resolver::{
    HostProbe, LaunchError, LaunchOutcome, Launcher, ResolvedLaunch, credential_env_names, launch_args,
    launch_resolved, resolve_catalog, resolve_launch,
};
use super::{OpenInError, OpenInService, TargetError, resolve_target};

const T: Duration = Duration::from_millis(50);

/// Probe over a set of "installed" directories and canned command answers.
#[derive(Default)]
struct FakeProbe {
    dirs: Vec<PathBuf>,
    commands: Mutex<Vec<(String, Vec<String>)>>,
    answers: HashMap<String, Option<String>>,
    /// Files `sips` "writes": its `--out` target receives these bytes.
    sips_output: Option<Vec<u8>>,
}

#[async_trait]
impl HostProbe for FakeProbe {
    async fn is_dir(&self, path: &Path) -> bool {
        self.dirs.iter().any(|d| d == path)
    }

    async fn run(&self, command: &str, args: &[String], _timeout: Duration) -> Option<String> {
        self.commands.lock().unwrap().push((command.to_owned(), args.to_vec()));
        if command == "sips" {
            let out = args.iter().position(|a| a == "--out").and_then(|i| args.get(i + 1))?;
            let bytes = self.sips_output.clone()?;
            tokio::fs::write(out, bytes).await.ok()?;
            return Some(String::new());
        }
        self.answers.get(command).cloned().flatten()
    }
}

/// Launcher recording calls and answering from a script.
struct FakeLauncher {
    calls: Mutex<Vec<(String, Vec<String>)>>,
    script: Mutex<Vec<Result<(), LaunchError>>>,
}

impl FakeLauncher {
    fn new(script: Vec<Result<(), LaunchError>>) -> Arc<Self> {
        Arc::new(Self {
            calls: Mutex::new(Vec::new()),
            script: Mutex::new(script),
        })
    }
}

#[async_trait]
impl Launcher for FakeLauncher {
    async fn launch(&self, command: &str, args: &[String], _watch: Duration) -> Result<(), LaunchError> {
        self.calls.lock().unwrap().push((command.to_owned(), args.to_vec()));
        let mut script = self.script.lock().unwrap();
        if script.is_empty() { Ok(()) } else { script.remove(0) }
    }
}

fn roots() -> Vec<PathBuf> {
    vec![PathBuf::from("/Applications"), PathBuf::from("/Users/u/Applications")]
}

fn open_app_launch(bundle: &str) -> Launch {
    Launch::Argv {
        command: "open".into(),
        args: vec!["-a".into(), bundle.into()],
    }
}

// ── catalog ─────────────────────────────────────────────────────────

#[test]
fn catalog_ids_are_unique_and_every_entry_has_a_locator() {
    let mut ids: Vec<_> = OPEN_IN_CATALOG.iter().map(|e| e.id).collect();
    assert!(ids.len() >= 25);
    for entry in OPEN_IN_CATALOG {
        assert!(!entry.locators.is_empty(), "{} has no locator", entry.id);
    }
    ids.sort_unstable();
    ids.dedup();
    assert_eq!(ids.len(), OPEN_IN_CATALOG.len());
    assert_eq!(OPEN_IN_CATALOG[0].id, "finder");
    assert!(find_app("vscode").is_some());
    assert!(find_app("explorer").is_none(), "Windows entries are not ported");
}

// ── resolver ────────────────────────────────────────────────────────

#[tokio::test]
async fn resolves_macos_entries_from_the_known_application_directories_in_menu_order() {
    let probe = FakeProbe {
        dirs: vec![
            PathBuf::from("/Users/u/Applications/Zed.app"),
            PathBuf::from("/Applications/Visual Studio Code.app"),
            PathBuf::from("/Applications/Cursor.app"),
        ],
        ..FakeProbe::default()
    };
    let resolved = resolve_catalog(&probe, &roots(), T).await;
    let ids: Vec<_> = resolved.iter().map(|(id, _)| *id).collect();
    // Finder and Terminal ship with the OS; installed apps follow in catalog order.
    assert_eq!(ids, vec!["finder", "cursor", "vscode", "zed", "terminal"]);
    let vscode = &resolved.iter().find(|(id, _)| *id == "vscode").unwrap().1;
    assert_eq!(vscode.launch, open_app_launch("/Applications/Visual Studio Code.app"));
    assert_eq!(
        vscode.icon_bundle.as_deref(),
        Some(Path::new("/Applications/Visual Studio Code.app"))
    );
    // Bundle names are tried in declared order across every root: the first existing one wins.
    let zed = &resolved.iter().find(|(id, _)| *id == "zed").unwrap().1;
    assert_eq!(zed.launch, open_app_launch("/Users/u/Applications/Zed.app"));
}

#[tokio::test]
async fn fixed_entries_trust_their_icon_path_and_launch_through_the_os() {
    let probe = FakeProbe::default();
    let finder = resolve_launch(find_app("finder").unwrap(), &probe, &roots(), T)
        .await
        .unwrap();
    assert_eq!(finder.launch, Launch::ShellOpen);
    assert_eq!(
        finder.icon_bundle.as_deref(),
        Some(Path::new("/System/Library/CoreServices/Finder.app"))
    );
    let terminal = resolve_launch(find_app("terminal").unwrap(), &probe, &roots(), T)
        .await
        .unwrap();
    assert_eq!(
        terminal.launch,
        Launch::Argv {
            command: "open".into(),
            args: vec!["-a".into(), "Terminal".into()]
        }
    );
    assert_eq!(FixedLaunch::ShellOpen.to_launch(), Launch::ShellOpen);
    assert!(matches!(OPEN_IN_CATALOG[0].locators[0], Locator::Fixed { .. }));
}

#[tokio::test]
async fn resolves_nothing_for_an_app_that_is_not_installed() {
    let probe = FakeProbe::default();
    assert!(
        resolve_launch(find_app("cursor").unwrap(), &probe, &roots(), T)
            .await
            .is_none()
    );
}

#[tokio::test]
async fn derives_the_xcode_bundle_from_xcode_select_with_an_open_fallback() {
    let mut probe = FakeProbe {
        dirs: vec![PathBuf::from("/Applications/Xcode-beta.app")],
        ..FakeProbe::default()
    };
    probe.answers.insert(
        "xcode-select".into(),
        Some("/Applications/Xcode-beta.app/Contents/Developer\n".into()),
    );
    let xcode = resolve_launch(find_app("xcode").unwrap(), &probe, &roots(), T)
        .await
        .unwrap();
    assert_eq!(
        xcode.launch,
        Launch::Argv {
            command: "xed".into(),
            args: vec![]
        }
    );
    assert_eq!(
        xcode.fallback_launch,
        Some(open_app_launch("/Applications/Xcode-beta.app"))
    );
    assert_eq!(
        xcode.icon_bundle.as_deref(),
        Some(Path::new("/Applications/Xcode-beta.app"))
    );
}

#[tokio::test]
async fn rejects_xcode_select_answers_that_are_not_a_bundle_or_not_on_disk() {
    for answer in [
        Some("/Library/Developer/CommandLineTools\n".to_owned()),
        Some("/Applications/Xcode.app/Contents/Developer\n".to_owned()), // bundle absent on disk
        None,
    ] {
        let mut probe = FakeProbe::default();
        probe.answers.insert("xcode-select".into(), answer.clone());
        assert!(
            resolve_launch(find_app("xcode").unwrap(), &probe, &roots(), T)
                .await
                .is_none(),
            "{answer:?}"
        );
    }
}

#[test]
fn appends_the_directory_or_substitutes_the_token_in_place() {
    assert_eq!(
        launch_args(&["-a".into(), "/A.app".into()], "/work"),
        vec!["-a", "/A.app", "/work"]
    );
    assert_eq!(launch_args(&["--cd={path}".into()], "/work"), vec!["--cd=/work"]);
    assert_eq!(launch_args(&[], "/work"), vec!["/work"]);
}

#[test]
fn scrubs_only_credential_like_environment_names() {
    let names = credential_env_names([
        "PATH",
        "HOME",
        "OPENAI_API_KEY",
        "github_token",
        "DB_PASSWORD",
        "MY_SECRET",
        "LANG",
    ]);
    assert_eq!(
        names,
        vec!["OPENAI_API_KEY", "github_token", "DB_PASSWORD", "MY_SECRET"]
    );
}

// ── launching ───────────────────────────────────────────────────────

fn resolved_with_fallback() -> ResolvedLaunch {
    ResolvedLaunch {
        launch: Launch::Argv {
            command: "xed".into(),
            args: vec![],
        },
        fallback_launch: Some(open_app_launch("/Applications/Xcode.app")),
        icon_bundle: None,
    }
}

#[tokio::test]
async fn opens_a_shell_open_launch_through_the_os_opener_and_reveals_files() {
    let resolved = ResolvedLaunch {
        launch: Launch::ShellOpen,
        fallback_launch: None,
        icon_bundle: None,
    };
    let launcher = FakeLauncher::new(vec![]);
    assert_eq!(
        launch_resolved(&resolved, "/work", false, T, launcher.as_ref()).await,
        LaunchOutcome::Launched
    );
    assert_eq!(
        launch_resolved(&resolved, "/work/a.rs", true, T, launcher.as_ref()).await,
        LaunchOutcome::Launched
    );
    let calls = launcher.calls.lock().unwrap();
    assert_eq!(calls[0], ("open".to_owned(), vec!["/work".to_owned()]));
    assert_eq!(
        calls[1],
        ("open".to_owned(), vec!["-R".to_owned(), "/work/a.rs".to_owned()])
    );
}

#[tokio::test]
async fn tries_the_fallback_when_the_primary_fails_and_classifies_the_outcomes() {
    let resolved = resolved_with_fallback();
    // Primary fails, fallback launches.
    let launcher = FakeLauncher::new(vec![Err(LaunchError::Failed("exit 1".into())), Ok(())]);
    assert_eq!(
        launch_resolved(&resolved, "/w", false, T, launcher.as_ref()).await,
        LaunchOutcome::Launched
    );
    assert_eq!(launcher.calls.lock().unwrap()[1].0, "open");
    // Both fail.
    let launcher = FakeLauncher::new(vec![
        Err(LaunchError::Failed("a".into())),
        Err(LaunchError::Failed("b".into())),
    ]);
    assert_eq!(
        launch_resolved(&resolved, "/w", false, T, launcher.as_ref()).await,
        LaunchOutcome::Failed
    );
    // Either tried launcher having vanished is grounds to refresh.
    let launcher = FakeLauncher::new(vec![Err(LaunchError::Failed("a".into())), Err(LaunchError::Missing)]);
    assert_eq!(
        launch_resolved(&resolved, "/w", false, T, launcher.as_ref()).await,
        LaunchOutcome::Missing
    );
    // No fallback: the primary decides.
    let plain = ResolvedLaunch {
        fallback_launch: None,
        ..resolved
    };
    let launcher = FakeLauncher::new(vec![Err(LaunchError::Missing)]);
    assert_eq!(
        launch_resolved(&plain, "/w", false, T, launcher.as_ref()).await,
        LaunchOutcome::Missing
    );
}

// ── service ─────────────────────────────────────────────────────────

fn service_with(
    dirs: &[&str],
    script: Vec<Result<(), LaunchError>>,
) -> (OpenInService, Arc<FakeProbe>, Arc<FakeLauncher>) {
    let probe = Arc::new(FakeProbe {
        dirs: dirs.iter().map(PathBuf::from).collect(),
        ..FakeProbe::default()
    });
    let launcher = FakeLauncher::new(script);
    let service = OpenInService::with_parts(probe.clone(), launcher.clone(), roots());
    (service, probe, launcher)
}

#[cfg(target_os = "macos")]
#[tokio::test]
async fn lists_installed_apps_once_and_launches_from_the_same_resolution() {
    let (service, probe, launcher) = service_with(&["/Applications/Cursor.app"], vec![]);
    assert_eq!(service.apps().await, vec!["finder", "cursor", "terminal"]);
    assert_eq!(service.apps().await, vec!["finder", "cursor", "terminal"]);
    service.open("cursor", "/work", false).await.unwrap();
    assert_eq!(
        launcher.calls.lock().unwrap()[0],
        (
            "open".to_owned(),
            vec![
                "-a".to_owned(),
                "/Applications/Cursor.app".to_owned(),
                "/work".to_owned()
            ]
        )
    );
    // Only xcode-select was ever run as a host command during the single pass.
    assert!(probe.commands.lock().unwrap().iter().all(|(c, _)| c == "xcode-select"));
    assert_eq!(probe.commands.lock().unwrap().len(), 1);
}

#[cfg(target_os = "macos")]
#[tokio::test]
async fn rejects_unknown_and_uninstalled_apps_and_reports_a_failed_launcher() {
    let (service, _, _) = service_with(&["/Applications/Cursor.app"], vec![]);
    assert_eq!(service.open("nope", "/w", false).await, Err(OpenInError::UnknownApp));
    assert_eq!(service.open("zed", "/w", false).await, Err(OpenInError::NotInstalled));

    let (service, _, _) = service_with(
        &["/Applications/Cursor.app"],
        vec![Err(LaunchError::Failed("x".into()))],
    );
    assert_eq!(
        service.open("cursor", "/w", false).await,
        Err(OpenInError::LaunchFailed)
    );
}

#[cfg(target_os = "macos")]
#[tokio::test]
async fn refreshes_one_entry_after_a_missing_launcher_and_drops_it_when_gone() {
    let (service, _, launcher) = service_with(&["/Applications/Cursor.app"], vec![Err(LaunchError::Missing), Ok(())]);
    service.open("cursor", "/w", false).await.unwrap();
    assert_eq!(
        launcher.calls.lock().unwrap().len(),
        2,
        "the stale launch is retried once after refresh"
    );

    // The bundle vanished: the refresh resolves nothing and the entry is dropped.
    let probe = Arc::new(FakeProbe {
        dirs: vec![PathBuf::from("/Applications/Cursor.app")],
        ..FakeProbe::default()
    });
    let launcher = FakeLauncher::new(vec![Err(LaunchError::Missing)]);
    struct Vanishing(Arc<FakeProbe>, std::sync::atomic::AtomicU32);
    #[async_trait]
    impl HostProbe for Vanishing {
        async fn is_dir(&self, path: &Path) -> bool {
            let n = self.1.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1;
            n <= 40 && self.0.is_dir(path).await
        }
        async fn run(&self, c: &str, a: &[String], t: Duration) -> Option<String> {
            self.0.run(c, a, t).await
        }
    }
    let service = OpenInService::with_parts(
        Arc::new(Vanishing(probe, std::sync::atomic::AtomicU32::new(0))),
        launcher,
        roots(),
    );
    assert!(service.apps().await.contains(&"cursor"));
    assert_eq!(
        service.open("cursor", "/w", false).await,
        Err(OpenInError::NotInstalled)
    );
    assert!(!service.apps().await.contains(&"cursor"));
}

#[cfg(not(target_os = "macos"))]
#[tokio::test]
async fn offers_no_applications_off_macos() {
    let (service, _, _) = service_with(&["/Applications/Cursor.app"], vec![]);
    assert!(service.apps().await.is_empty());
    assert_eq!(
        service.open("cursor", "/w", false).await,
        Err(OpenInError::NotInstalled)
    );
}

// ── workspace restriction ───────────────────────────────────────────

#[test]
fn resolves_the_workspace_itself_and_paths_inside_it() {
    let dir = tempfile::tempdir().unwrap();
    let ws = dir.path().canonicalize().unwrap();
    std::fs::create_dir_all(ws.join("src")).unwrap();
    std::fs::write(ws.join("src/main.rs"), "fn main() {}").unwrap();

    assert_eq!(resolve_target(&ws, None).unwrap(), (ws.clone(), false));
    assert_eq!(resolve_target(&ws, Some("  ")).unwrap(), (ws.clone(), false));
    assert_eq!(resolve_target(&ws, Some("src")).unwrap(), (ws.join("src"), false));
    assert_eq!(
        resolve_target(&ws, Some("src/main.rs")).unwrap(),
        (ws.join("src/main.rs"), true)
    );
    let absolute = ws.join("src/main.rs");
    assert_eq!(
        resolve_target(&ws, Some(absolute.to_str().unwrap())).unwrap(),
        (absolute, true)
    );
}

#[test]
fn refuses_traversal_other_roots_missing_paths_and_symlinks_out_of_the_workspace() {
    let dir = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let ws = dir.path().canonicalize().unwrap();
    std::fs::write(outside.path().join("secret.txt"), "s").unwrap();

    assert_eq!(resolve_target(&ws, Some("../x")), Err(TargetError::OutsideWorkspace));
    assert_eq!(
        resolve_target(&ws, Some("a/../../x")),
        Err(TargetError::OutsideWorkspace)
    );
    let secret = outside.path().join("secret.txt");
    assert_eq!(
        resolve_target(&ws, Some(secret.to_str().unwrap())),
        Err(TargetError::OutsideWorkspace)
    );
    assert_eq!(
        resolve_target(&ws, Some("/etc/passwd")),
        Err(TargetError::OutsideWorkspace)
    );
    assert_eq!(resolve_target(&ws, Some("missing.txt")), Err(TargetError::NotFound));
    assert_eq!(resolve_target(&ws.join("gone"), None), Err(TargetError::NoWorkspace));

    #[cfg(unix)]
    {
        std::os::unix::fs::symlink(outside.path(), ws.join("link")).unwrap();
        assert_eq!(resolve_target(&ws, Some("link")), Err(TargetError::OutsideWorkspace));
        assert_eq!(
            resolve_target(&ws, Some("link/secret.txt")),
            Err(TargetError::OutsideWorkspace)
        );
    }
}

// ── icons ───────────────────────────────────────────────────────────

fn bundle(dir: &Path, plist: Option<&str>, icns: &[&str]) -> PathBuf {
    let bundle = dir.join("App.app");
    let resources = bundle.join("Contents/Resources");
    std::fs::create_dir_all(&resources).unwrap();
    for name in icns {
        std::fs::write(resources.join(name), b"icns").unwrap();
    }
    let _ = plist;
    bundle
}

fn probe_with_plist(plist: Option<&str>, sips: Option<&[u8]>) -> FakeProbe {
    let mut probe = FakeProbe {
        sips_output: sips.map(<[u8]>::to_vec),
        ..FakeProbe::default()
    };
    probe.answers.insert("plutil".into(), plist.map(str::to_owned));
    probe
}

#[tokio::test]
async fn uses_the_declared_icon_file_appending_icns_when_omitted() {
    let dir = tempfile::tempdir().unwrap();
    let bundle = bundle(dir.path(), None, &["AppIcon.icns", "Other.icns"]);
    let probe = probe_with_plist(Some(r#"{"CFBundleIconFile":"AppIcon"}"#), Some(b"PNGDATA"));
    let bytes = extract_bundle_icon_png(&bundle, T, &probe).await.unwrap();
    assert_eq!(bytes, b"PNGDATA");
    let sips = probe
        .commands
        .lock()
        .unwrap()
        .iter()
        .find(|(c, _)| c == "sips")
        .cloned()
        .unwrap();
    assert!(
        sips.1.contains(
            &bundle
                .join("Contents/Resources/AppIcon.icns")
                .to_string_lossy()
                .into_owned()
        )
    );
    assert!(sips.1.windows(2).any(|w| w == ["-Z", "128"]));
}

#[tokio::test]
async fn scans_resources_for_the_first_icns_when_the_plist_declares_none_or_is_not_json() {
    for plist in [Some(r#"{"Other":1}"#), Some("not json"), None] {
        let dir = tempfile::tempdir().unwrap();
        let bundle = bundle(dir.path(), None, &["b.icns", "a.icns"]);
        let probe = probe_with_plist(plist, Some(b"PNG"));
        assert_eq!(
            extract_bundle_icon_png(&bundle, T, &probe).await.unwrap(),
            b"PNG",
            "{plist:?}"
        );
        let sips = probe
            .commands
            .lock()
            .unwrap()
            .iter()
            .find(|(c, _)| c == "sips")
            .cloned()
            .unwrap();
        assert!(
            sips.1.iter().any(|a| a.ends_with("Resources/a.icns")),
            "first by name: {sips:?}"
        );
    }
}

#[tokio::test]
async fn yields_no_icon_for_missing_resources_no_icns_an_absent_declared_file_or_failed_conversion() {
    // Missing Resources directory.
    let dir = tempfile::tempdir().unwrap();
    let empty = dir.path().join("Empty.app");
    std::fs::create_dir_all(&empty).unwrap();
    assert!(
        extract_bundle_icon_png(&empty, T, &probe_with_plist(None, Some(b"x")))
            .await
            .is_none()
    );
    // Resources without any .icns.
    let dir = tempfile::tempdir().unwrap();
    let none = bundle(dir.path(), None, &["readme.txt"]);
    assert!(
        extract_bundle_icon_png(&none, T, &probe_with_plist(None, Some(b"x")))
            .await
            .is_none()
    );
    // Declared icon absent from disk.
    let dir = tempfile::tempdir().unwrap();
    let absent = bundle(dir.path(), None, &["Real.icns"]);
    assert!(
        extract_bundle_icon_png(
            &absent,
            T,
            &probe_with_plist(Some(r#"{"CFBundleIconFile":"Ghost"}"#), Some(b"x"))
        )
        .await
        .is_none()
    );
    // Failed conversion, and sips exiting 0 without writing.
    let dir = tempfile::tempdir().unwrap();
    let ok = bundle(dir.path(), None, &["a.icns"]);
    assert!(
        extract_bundle_icon_png(&ok, T, &probe_with_plist(None, None))
            .await
            .is_none()
    );
}

#[tokio::test]
async fn refuses_a_plist_icon_name_that_escapes_the_resources_directory() {
    let dir = tempfile::tempdir().unwrap();
    let bundle = bundle(dir.path(), None, &["a.icns"]);
    std::fs::write(dir.path().join("evil.icns"), b"x").unwrap();
    let probe = probe_with_plist(Some(r#"{"CFBundleIconFile":"../../../evil.icns"}"#), Some(b"x"));
    assert!(extract_bundle_icon_png(&bundle, T, &probe).await.is_none());
}

#[tokio::test]
async fn removes_its_temp_directory_either_way() {
    let dir = tempfile::tempdir().unwrap();
    let bundle = bundle(dir.path(), None, &["a.icns"]);
    let before = temp_dirs();
    let _ = extract_bundle_icon_png(&bundle, T, &probe_with_plist(None, Some(b"x"))).await;
    let _ = extract_bundle_icon_png(&bundle, T, &probe_with_plist(None, None)).await;
    // Other icon tests run in parallel in this process and own their own, short-lived directories:
    // what must hold is that nothing new outlives the calls, so wait for those to drain.
    let mut leaked = Vec::new();
    for _ in 0..100 {
        leaked = temp_dirs().into_iter().filter(|d| !before.contains(d)).collect();
        if leaked.is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(leaked.is_empty(), "leaked: {leaked:?}");
}

fn temp_dirs() -> Vec<String> {
    let prefix = format!("uriel-open-in-{}-", std::process::id());
    std::fs::read_dir(std::env::temp_dir())
        .map(|rd| {
            rd.flatten()
                .filter_map(|e| e.file_name().into_string().ok())
                .filter(|n| n.starts_with(&prefix))
                .collect()
        })
        .unwrap_or_default()
}

// ── the real launcher ───────────────────────────────────────────────

#[cfg(unix)]
mod real_launcher {
    use super::*;
    use crate::open_in::resolver::DetachedLauncher;

    #[tokio::test]
    async fn counts_exit_zero_as_launched_and_nonzero_or_missing_as_failures() {
        let launcher = DetachedLauncher;
        assert!(launcher.launch("true", &[], Duration::from_secs(5)).await.is_ok());
        assert!(matches!(
            launcher.launch("false", &[], Duration::from_secs(5)).await,
            Err(LaunchError::Failed(_))
        ));
        assert!(matches!(
            launcher
                .launch("/definitely/not/a/binary", &[], Duration::from_secs(5))
                .await,
            Err(LaunchError::Missing)
        ));
    }

    #[tokio::test]
    async fn counts_a_child_still_running_after_the_window_as_launched_and_does_not_kill_it() {
        let launcher = DetachedLauncher;
        let started = std::time::Instant::now();
        assert!(
            launcher
                .launch("sleep", &["1".to_owned()], Duration::from_millis(100))
                .await
                .is_ok()
        );
        assert!(started.elapsed() < Duration::from_millis(900));
    }
}
