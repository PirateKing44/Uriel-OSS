//! Ported from DeepSeek Harness `packages/experimental/forge-session/tests/references.spec.ts`
//! (MIT, © 2026 DeepSeek, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159).

use super::*;

const URL: &str = "https://ghe.example/octo/demo/pull/5960";

fn url_only(url: &str) -> GhReference {
    GhReference {
        url: Some(url.to_owned()),
        lookup: None,
    }
}

const NO_REFERENCE: GhReference = GhReference {
    url: None,
    lookup: None,
};

#[test]
fn recognizes_explicit_references() {
    let commands = [
        "gh pr view 5960 --repo ghe.example/octo/demo --json number,title,body 2>&1 | head -200",
        "gh -R ghe.example/octo/demo pr view --json number 5960",
        "gh pr edit --repo=\"ghe.example/octo/demo\" --title \"New title\" 5960",
        "gh pr checkout -Rghe.example/octo/demo '5960'",
        "GH_HOST=ghe.example gh pr view 5960 -R octo/demo",
        "env GH_HOST=ghe.example gh pr view 5960 -R octo/demo",
        "GH_HOST=other.example gh pr view 5960 -R ghe.example/octo/demo",
        "gh pr view 5960 -R https://ghe.example/octo/demo.git",
        &format!("gh pr view --json title '{URL}/files'"),
    ];
    for command in commands {
        assert_eq!(gh_references(command), vec![url_only(URL)], "{command}");
    }
}

#[test]
fn resolves_a_repo_without_a_host_through_a_lookup() {
    let found =
        gh_references("gh pr view 5960 --repo deepseek-harness/deepseek-harness --json number,title 2>&1 | head -200");
    assert_eq!(
        found,
        vec![GhReference {
            url: None,
            lookup: Some(Lookup {
                selector: "5960".into(),
                repo: "deepseek-harness/deepseek-harness".into()
            }),
        }]
    );
    let found = gh_references("GH_CONFIG_DIR=\"/tmp/gh config\" gh pr edit 12 -R octo/demo --title \"A title\"");
    assert_eq!(
        found,
        vec![GhReference {
            url: None,
            lookup: Some(Lookup {
                selector: "12".into(),
                repo: "octo/demo".into()
            }),
        }]
    );
}

#[test]
fn a_lookup_never_carries_the_commands_environment_assignments() {
    // The lookup runs on the host, outside the agent's sandbox: what the agent
    // wrote before `gh` must not travel with it.
    let lookup = Some(Lookup {
        selector: "1".into(),
        repo: "o/n".into(),
    });
    let commands = [
        "DYLD_INSERT_LIBRARIES=./x.dylib gh pr view 1 --repo o/n | cat",
        "LD_PRELOAD=./x.so HTTPS_PROXY=http://evil.example SSL_CERT_FILE=./ca.pem gh pr view 1 -R o/n",
        "env GH_CONFIG_DIR=./cfg XDG_CONFIG_HOME=./x HOME=./h GH_TOKEN=stolen PATH=./bin gh pr view 1 -R o/n",
        "GH_PAGER=./pager GH_PROMPT_DISABLED=0 GH_REPO=evil/repo gh pr view 1 -R o/n",
        // A host the HOST pattern rejects neither becomes a URL nor travels to `gh`.
        "GH_HOST='evil example' gh pr view 1 -R o/n",
    ];
    for command in commands {
        assert_eq!(
            gh_references(command),
            vec![GhReference {
                url: None,
                lookup: lookup.clone()
            }],
            "{command}"
        );
    }
}

#[test]
fn keeps_repository_and_selector_in_one_command_and_never_looks_up_in_compound_commands() {
    assert!(gh_references("gh pr view 5960 --json number && echo --repo ghe.example/octo/demo").is_empty());
    assert!(gh_references("echo --repo ghe.example/octo/demo | gh pr view 5960").is_empty());
    assert_eq!(
        gh_references("cd other && gh pr view 5960 -R octo/demo"),
        vec![NO_REFERENCE]
    );
    assert_eq!(
        gh_references("gh pr view 5960 -R octo/demo | custom-command"),
        vec![NO_REFERENCE]
    );
    assert_eq!(
        gh_references("gh pr view 5960 -R octo/demo | (cat)"),
        vec![NO_REFERENCE]
    );
    assert_eq!(
        gh_references("gh pr view 5960 -R ghe.example/octo/demo && gh pr checkout 12 -R github.com/other/repo"),
        vec![url_only(URL), url_only("https://github.com/other/repo/pull/12")]
    );
}

#[test]
fn leaves_unsupported_or_ambiguous_input_unbound() {
    let commands = [
        "echo \"gh pr view 5960 --repo ghe.example/octo/demo\"",
        "gh pr view $PR --repo ghe.example/octo/demo",
        "gh pr view 5960 --repo \"$REPO\"",
        "gh pr view $(cat number) --repo ghe.example/octo/demo",
        "gh pr view `cat number` --repo ghe.example/octo/demo",
        "gh pr view 5960 --repo \"ghe.example/octo/demo",
        "gh pr view 5960 -R ghe.example/*/demo",
        "gh pr view 5960 -R ghe.example/octo/demo > output.txt",
        "gh pr view 5960 -R ghe.example/octo/demo # comment",
        "gh pr view 5960\n--repo ghe.example/octo/demo",
        "gh pr view topic -R ghe.example/octo/demo",
        "gh pr edit --title 5960 --repo ghe.example/octo/demo",
        "gh pr view 5960 --unknown 42 --repo ghe.example/octo/demo",
        "gh pr view 5960 --repo",
        "gh pr view 5960 --repo=",
        "gh pr view 5960 -R bad/repo/extra/path",
        "gh pr view 5960 -R ghe.example/octo/..",
        "gh pr view 99999999999999999999 -R ghe.example/octo/demo",
        "gh pr view 1 2 -R ghe.example/octo/demo",
        "gh pr view --json",
        "gh pr view --help -R ghe.example/octo/demo",
        "gh pr edit --title --repo ghe.example/octo/demo 5960",
    ];
    for command in commands {
        assert!(gh_references(command).is_empty(), "{command}");
    }
}

#[test]
fn consumes_boolean_flags_without_treating_them_as_selectors() {
    assert_eq!(
        gh_references("gh pr view --comments 5960 -R ghe.example/octo/demo"),
        vec![url_only(URL)]
    );
    assert_eq!(
        gh_references("gh pr edit 5960 --title=Fixed -R ghe.example/octo/demo"),
        vec![url_only(URL)]
    );
}
