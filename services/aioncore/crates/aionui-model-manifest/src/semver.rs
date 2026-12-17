//! Loose semantic-version parsing, comparison and range matching.
//!
//! Ported from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
//! `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `packages/shared/src/semver.ts`
//! (`normalizeSemverVersion`, `parseSemver`, `compareSemverVersions`, `satisfiesSemverRange`)
//! with `semver.test.ts` as the test spec.

use std::cmp::Ordering;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedSemver {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub prerelease: Vec<String>,
}

/// Fills missing minor/patch with zeros and drops build metadata.
pub fn normalize_semver_version(version: &str) -> String {
    let trimmed = version.trim();
    let without_build = trimmed.split('+').next().unwrap_or("");
    let mut parts = without_build.splitn(2, '-');
    let main = parts.next().unwrap_or("");
    let prerelease = parts.next().unwrap_or("");
    let mut segments: Vec<&str> = main.split('.').map(str::trim).filter(|s| !s.is_empty()).collect();
    while !segments.is_empty() && segments.len() < 3 {
        segments.push("0");
    }
    let joined = segments.join(".");
    if prerelease.is_empty() {
        joined
    } else {
        format!("{joined}-{prerelease}")
    }
}

fn is_numeric(segment: &str) -> bool {
    !segment.is_empty() && segment.bytes().all(|b| b.is_ascii_digit())
}

pub fn parse_semver(value: &str) -> Option<ParsedSemver> {
    let normalized = normalize_semver_version(value);
    let normalized = normalized.strip_prefix('v').unwrap_or(&normalized);
    let mut parts = normalized.splitn(2, '-');
    let main = parts.next().unwrap_or("");
    let prerelease = parts.next().unwrap_or("");
    let segments: Vec<&str> = main.split('.').collect();
    if segments.len() != 3 || !segments.iter().all(|s| is_numeric(s)) {
        return None;
    }
    let number = |s: &str| s.parse::<u64>().ok();
    Some(ParsedSemver {
        major: number(segments[0])?,
        minor: number(segments[1])?,
        patch: number(segments[2])?,
        prerelease: prerelease
            .split('.')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .collect(),
    })
}

fn compare_prerelease_identifier(left: &str, right: &str) -> Ordering {
    match (is_numeric(left), is_numeric(right)) {
        (true, true) => left.parse::<u64>().unwrap_or(0).cmp(&right.parse::<u64>().unwrap_or(0)),
        (true, false) => Ordering::Less,
        (false, true) => Ordering::Greater,
        (false, false) => left.cmp(right),
    }
}

/// Unparseable versions fall back to string order, as upstream does.
pub fn compare_semver_versions(left: &str, right: &str) -> Ordering {
    let (Some(l), Some(r)) = (parse_semver(left), parse_semver(right)) else {
        return left.cmp(right);
    };
    let core = (l.major, l.minor, l.patch).cmp(&(r.major, r.minor, r.patch));
    if core != Ordering::Equal {
        return core;
    }
    match (l.prerelease.is_empty(), r.prerelease.is_empty()) {
        (true, true) => return Ordering::Equal,
        (true, false) => return Ordering::Greater,
        (false, true) => return Ordering::Less,
        (false, false) => {}
    }
    for index in 0..l.prerelease.len().max(r.prerelease.len()) {
        match (l.prerelease.get(index), r.prerelease.get(index)) {
            (None, _) => return Ordering::Less,
            (_, None) => return Ordering::Greater,
            (Some(a), Some(b)) => {
                let ordering = compare_prerelease_identifier(a, b);
                if ordering != Ordering::Equal {
                    return ordering;
                }
            }
        }
    }
    Ordering::Equal
}

fn parse_loose_version(text: &str) -> Option<(u64, u64, u64, bool, bool)> {
    // Returns (major, minor, patch, minor_present, patch_present) for `N[.N[.N]]`.
    let mut it = text.split('.');
    let major = it.next()?.parse::<u64>().ok()?;
    let minor = it.next().map(|s| s.parse::<u64>().ok());
    let patch = it.next().map(|s| s.parse::<u64>().ok());
    if it.next().is_some() || minor == Some(None) || patch == Some(None) {
        return None;
    }
    Some((
        major,
        minor.flatten().unwrap_or(0),
        patch.flatten().unwrap_or(0),
        minor.is_some(),
        patch.is_some(),
    ))
}

/// Supports `^ >= > <= < =` comparators, space-separated AND groups and `||` OR groups.
pub fn satisfies_semver_range(raw_version: &str, range: &str) -> bool {
    let version_text = raw_version.trim();
    let version_text = version_text.strip_prefix('v').unwrap_or(version_text);
    // Pre-release suffix is accepted and ignored, as upstream's regex does.
    let core = version_text.split('-').next().unwrap_or("");
    if version_text.is_empty() || version_text.starts_with('-') {
        return false;
    }
    let Some((vmaj, vmin, vpat, _, _)) = parse_loose_version(core) else {
        return false;
    };
    let version = (vmaj, vmin, vpat);

    range.split("||").any(|group| {
        let mut normalized = String::new();
        // Join an operator with the version that follows it after whitespace.
        let tokens: Vec<&str> = group.split_whitespace().collect();
        let mut i = 0;
        while i < tokens.len() {
            let token = tokens[i];
            let is_bare_op = matches!(token, "^" | ">=" | ">" | "<=" | "<" | "=");
            normalized.push_str(token);
            if is_bare_op && i + 1 < tokens.len() {
                normalized.push_str(tokens[i + 1]);
                i += 1;
            }
            normalized.push(' ');
            i += 1;
        }
        let comparators: Vec<&str> = normalized.split_whitespace().collect();
        if comparators.is_empty() {
            return false;
        }
        comparators.iter().all(|comparator| {
            let (operator, rest) = ["^", ">=", ">", "<=", "<", "="]
                .iter()
                .find_map(|op| comparator.strip_prefix(op).map(|rest| (*op, rest)))
                .unwrap_or(("=", comparator));
            let rest = rest.trim_start_matches('v');
            let Some((tmaj, tmin, tpat, minor_present, patch_present)) = parse_loose_version(rest) else {
                return false;
            };
            let target = (tmaj, tmin, tpat);
            let compared = version.cmp(&target);
            match operator {
                "^" => {
                    if compared == Ordering::Less {
                        return false;
                    }
                    if tmaj > 0 || !minor_present {
                        return vmaj == tmaj;
                    }
                    if tmin > 0 || !patch_present {
                        return vmaj == 0 && vmin == tmin;
                    }
                    vmaj == 0 && vmin == 0 && vpat == tpat
                }
                ">=" => compared != Ordering::Less,
                ">" => compared == Ordering::Greater,
                "<=" => compared != Ordering::Greater,
                "<" => compared == Ordering::Less,
                _ => compared == Ordering::Equal,
            }
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_supported_range_groups() {
        let range = "^22.16 || ^23.11 || >=24.10";
        for v in ["22.16.0", "23.11.1", "24.10.0"] {
            assert!(satisfies_semver_range(v, range), "{v}");
        }
        for v in ["22.15.9", "23.10.9", "24.9.9"] {
            assert!(!satisfies_semver_range(v, range), "{v}");
        }
    }

    #[test]
    fn normalizes_and_parses_shorthand_versions() {
        assert_eq!(normalize_semver_version("20"), "20.0.0");
        assert_eq!(normalize_semver_version("v18"), "v18.0.0");
        assert_eq!(normalize_semver_version("20-rc.1"), "20.0.0-rc.1");
        assert_eq!(
            parse_semver("20"),
            Some(ParsedSemver {
                major: 20,
                minor: 0,
                patch: 0,
                prerelease: vec![]
            })
        );
        assert_eq!(parse_semver("not.a.version"), None);
    }

    #[test]
    fn compares_numerically_and_prereleases_before_stable() {
        assert_eq!(compare_semver_versions("20", "9"), Ordering::Greater);
        assert_eq!(compare_semver_versions("18", "18.0.0"), Ordering::Equal);
        assert_eq!(compare_semver_versions("2.1.111-beta.1", "2.1.111"), Ordering::Less);
    }

    #[test]
    fn preserves_hyphens_within_prerelease_identifiers() {
        assert_eq!(normalize_semver_version("20-alpha-1"), "20.0.0-alpha-1");
        assert_eq!(
            parse_semver("1.2.3-alpha-1.2").unwrap().prerelease,
            vec!["alpha-1", "2"]
        );
        assert_eq!(
            compare_semver_versions("1.2.3-alpha-1", "1.2.3-alpha-2"),
            Ordering::Less
        );
        assert_eq!(
            compare_semver_versions("1.2.3-alpha-1.2", "1.2.3-alpha-1.10"),
            Ordering::Less
        );
        assert_eq!(
            compare_semver_versions("1.2.3-alpha.1+build-2", "1.2.3-alpha.1+build-3"),
            Ordering::Equal
        );
    }

    #[test]
    fn supports_comparison_comparators_with_whitespace_after_the_operator() {
        assert!(satisfies_semver_range("24.9.0", ">=24.0 <24.10"));
        assert!(!satisfies_semver_range("24.10.0", ">=24.0 <24.10"));
        for gap in [" ", "\t", "\n"] {
            let range = format!(">={gap}24.0 <{gap}24.10");
            assert!(satisfies_semver_range("24.9.0", &range));
            assert!(!satisfies_semver_range("24.10.0", &range));
            assert!(satisfies_semver_range(
                "22.16.0",
                &format!("^{gap}22.16 || >={gap}24.10")
            ));
        }
    }

    #[test]
    fn honors_caret_upper_bounds_for_zero_major_versions() {
        let cases = [
            ("0.5.0", "^0", true),
            ("0.0.4", "^0.0", true),
            ("1.0.0", "^0", false),
            ("0.1.0", "^0.0", false),
            ("0.2.3", "^0.2.3", true),
            ("0.2.9", "^0.2.3", true),
            ("0.3.0", "^0.2.3", false),
            ("0.5.0", "^0.2.3", false),
            ("0.0.3", "^0.0.3", true),
            ("0.0.4", "^0.0.3", false),
            ("0.0.0", "^0.0.0", true),
            ("0.0.1", "^0.0.0", false),
        ];
        for (v, r, expected) in cases {
            assert_eq!(satisfies_semver_range(v, r), expected, "{v} {r}");
        }
    }

    #[test]
    fn rejects_unparseable_versions_and_ranges() {
        assert!(!satisfies_semver_range("garbage", ">=1.0.0"));
        assert!(!satisfies_semver_range("1.0.0", ""));
        assert!(!satisfies_semver_range("1.0.0", ">=x.y"));
    }
}
