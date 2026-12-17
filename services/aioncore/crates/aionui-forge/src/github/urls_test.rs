//! Ported from DeepSeek Harness `packages/experimental/forge-github/tests/urls.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).

use super::*;

fn location(host: &str, owner: &str, name: &str) -> GitHubLocation {
    GitHubLocation {
        host: host.into(),
        owner: owner.into(),
        name: name.into(),
    }
}

#[test]
fn parses_remote_urls() {
    let demo = location("github.com", "octo", "demo");
    let cases = [
        ("https://github.com/octo/demo.git", demo.clone()),
        ("https://user:secret@GitHub.com/octo/demo", demo.clone()),
        ("http://github.com/octo/demo/", demo.clone()),
        ("ssh://git@github.com:22/octo/demo.git", demo.clone()),
        (
            "https://ghe.example.com:8443/team/repo.git",
            location("ghe.example.com:8443", "team", "repo"),
        ),
        (
            "http://ghe.example.com:8080/team/repo",
            location("ghe.example.com:8080", "team", "repo"),
        ),
        (
            "SSH://git@ghe.example.com:7999/team/repo.git",
            location("ghe.example.com", "team", "repo"),
        ),
        ("git://github.com/octo/demo", demo.clone()),
        ("git@github.com:octo/demo.git", demo.clone()),
        ("github.com:octo/demo.git", demo),
        (
            "  git@ghe.corp.example:team/svc.GIT  ",
            location("ghe.corp.example", "team", "svc"),
        ),
        (
            "https://github.com/octo/my.repo-name_1.git",
            location("github.com", "octo", "my.repo-name_1"),
        ),
    ];
    for (url, expected) in cases {
        assert_eq!(parse_remote_url(url), Some(expected), "{url}");
    }
}

#[test]
fn rejects_other_remote_shapes() {
    for url in [
        "https://github.com/octo",
        "https://github.com/octo/demo/extra",
        "/local/path/repo.git",
        "file:///tmp/repo.git",
        "C:/repo",
        "git@github.com:octo/../demo",
        "git@github.com:../demo",
        "https://github.com/oc to/demo",
        "not a url",
    ] {
        assert_eq!(parse_remote_url(url), None, "{url}");
    }
}

#[test]
fn rejects_dot_segments() {
    assert!(!is_segment("."));
    assert!(!is_segment(".."));
    assert!(is_segment("demo.js"));
}

#[test]
fn pull_request_urls_share_host_identity_with_http_remotes() {
    let remote = parse_remote_url("https://ghe.example.com:8443/team/repo.git").unwrap();
    let parsed = parse_pull_request_url("https://ghe.example.com:8443/team/repo/pull/1").unwrap();
    assert_eq!(
        parsed,
        ParsedPullRequestUrl {
            location: remote,
            number: 1
        }
    );
}

#[test]
fn parses_pull_request_urls() {
    let demo = location("github.com", "octo", "demo");
    let cases = [
        ("https://github.com/octo/demo/pull/12", demo.clone(), 12),
        ("https://GITHUB.com/octo/demo/pull/12/files?diff=split#top", demo, 12),
        (
            "http://ghe.corp.example/team/svc/pull/3",
            location("ghe.corp.example", "team", "svc"),
            3,
        ),
    ];
    for (url, location, number) in cases {
        assert_eq!(
            parse_pull_request_url(url),
            Some(ParsedPullRequestUrl { location, number }),
            "{url}"
        );
    }
    for url in [
        "https://github.com/octo/demo/issues/12",
        "https://github.com/octo/demo/pull/0",
        "https://github.com/octo/demo/pull/99999999999999999999",
        "https://github.com/o o/demo/pull/1",
        "https://github.com/octo/demo/pulls/1",
    ] {
        assert_eq!(parse_pull_request_url(url), None, "{url}");
    }
}
