//! Minimal shell tokenizer used by [`crate::references`].
//!
//! Stands in for the `shell-quote` `parse` the DeepSeek Harness source calls
//! (`packages/experimental/forge-session/src/references.ts`): words, control
//! operators, globs and comments, with any variable expansion refused. Only
//! the distinctions `ghReferences` relies on are reproduced.
//!
//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`.

/// One lexical element of a command line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Token {
    Word(String),
    /// A control or redirection operator such as `&&`, `|`, `;`, `>&`, `(`.
    Op(&'static str),
    /// A word containing an unquoted `*` or `?`.
    Glob,
    /// `# ...` to the end of the line.
    Comment,
}

/// Operators, longest first.
const OPERATORS: &[&str] = &[
    "&&", "||", "|&", ";;", ";&", ">>", ">&", "<&", "<(", "&", ";", "(", ")", "|", "<", ">",
];

/// Split `command` into tokens.
///
/// Returns `None` for input the Harness treats as unresolvable: a dynamic word
/// (`$NAME`, `${...}`), or an unterminated quote.
pub fn tokenize(command: &str) -> Option<Vec<Token>> {
    let chars: Vec<char> = command.chars().collect();
    let mut tokens = Vec::new();
    let mut word = String::new();
    let mut in_word = false;
    let mut glob = false;
    let mut i = 0;

    macro_rules! end_word {
        () => {
            if in_word {
                let finished = std::mem::take(&mut word);
                tokens.push(if glob { Token::Glob } else { Token::Word(finished) });
                in_word = false;
                glob = false;
            }
        };
    }

    while i < chars.len() {
        let c = chars[i];
        match c {
            ' ' | '\t' | '\n' | '\r' => {
                end_word!();
                i += 1;
            }
            '\'' => {
                in_word = true;
                i += 1;
                loop {
                    let ch = *chars.get(i)?;
                    i += 1;
                    if ch == '\'' {
                        break;
                    }
                    word.push(ch);
                }
            }
            '"' => {
                in_word = true;
                i += 1;
                loop {
                    let ch = *chars.get(i)?;
                    i += 1;
                    match ch {
                        '"' => break,
                        '\\' => {
                            let next = *chars.get(i)?;
                            i += 1;
                            if matches!(next, '"' | '\\' | '$' | '`') {
                                word.push(next);
                            } else {
                                word.push('\\');
                                word.push(next);
                            }
                        }
                        '$' if is_expansion(chars.get(i).copied()) => return None,
                        _ => word.push(ch),
                    }
                }
            }
            '\\' => {
                in_word = true;
                word.push(*chars.get(i + 1)?);
                i += 2;
            }
            '$' if is_expansion(chars.get(i + 1).copied()) => return None,
            '#' if !in_word => {
                tokens.push(Token::Comment);
                break;
            }
            '*' | '?' => {
                in_word = true;
                glob = true;
                word.push(c);
                i += 1;
            }
            _ => {
                if let Some(op) = operator_at(&chars, i) {
                    end_word!();
                    tokens.push(Token::Op(op));
                    i += op.chars().count();
                } else {
                    in_word = true;
                    word.push(c);
                    i += 1;
                }
            }
        }
    }
    if in_word {
        tokens.push(if glob { Token::Glob } else { Token::Word(word) });
    }
    Some(tokens)
}

fn is_expansion(next: Option<char>) -> bool {
    next.is_some_and(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '{' | '(' | '?' | '!' | '@' | '#' | '*' | '$'))
}

fn operator_at(chars: &[char], i: usize) -> Option<&'static str> {
    OPERATORS
        .iter()
        .copied()
        .find(|op| op.chars().enumerate().all(|(k, oc)| chars.get(i + k) == Some(&oc)))
}

/// Quote one word the way a POSIX shell reads it back unchanged.
pub fn quote(word: &str) -> String {
    if !word.is_empty()
        && word
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "_-./:=@%+,".contains(c))
    {
        return word.to_owned();
    }
    format!("'{}'", word.replace('\'', "'\\''"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(command: &str) -> Vec<String> {
        tokenize(command)
            .unwrap()
            .into_iter()
            .map(|t| match t {
                Token::Word(w) => w,
                Token::Op(o) => format!("<{o}>"),
                Token::Glob => "<glob>".into(),
                Token::Comment => "<#>".into(),
            })
            .collect()
    }

    #[test]
    fn splits_words_quotes_and_operators() {
        assert_eq!(
            words("gh pr view 12 && echo 'a b' \"c d\""),
            ["gh", "pr", "view", "12", "<&&>", "echo", "a b", "c d"]
        );
        assert_eq!(words("a 2>&1 | head"), ["a", "2", "<>&>", "1", "<|>", "head"]);
        assert_eq!(words("--repo=\"x/y\" ''"), ["--repo=x/y", ""]);
    }

    #[test]
    fn flags_globs_comments_and_expansions() {
        assert_eq!(words("a x/*/y # note"), ["a", "<glob>", "<#>"]);
        assert!(tokenize("gh pr view $PR").is_none());
        assert!(tokenize("gh pr view \"$REPO\"").is_none());
        assert!(tokenize("gh \"unterminated").is_none());
        assert_eq!(words("echo 'a $b'"), ["echo", "a $b"]);
    }

    #[test]
    fn quotes_only_when_needed() {
        assert_eq!(quote("octo/demo"), "octo/demo");
        assert_eq!(quote("GH_CONFIG_DIR=/tmp/gh config"), "'GH_CONFIG_DIR=/tmp/gh config'");
        assert_eq!(quote("it's"), "'it'\\''s'");
    }
}
