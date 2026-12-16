//! glob patterns over keys and event types: `*` matches any run of
//! characters, `/` included, and `?` any one character

/// whether `pattern` matches the whole of `text`
#[must_use]
pub fn matches(pattern: &str, text: &str) -> bool {
    let (p, t): (Vec<char>, Vec<char>) = (pattern.chars().collect(), text.chars().collect());
    let (mut pi, mut ti) = (0, 0);
    // the last `*`, and where in the text its match ends for now
    let mut star: Option<(usize, usize)> = None;
    while ti < t.len() {
        if pi < p.len() && (p[pi] == '?' || p[pi] == t[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < p.len() && p[pi] == '*' {
            star = Some((pi, ti));
            pi += 1;
        } else if let Some((sp, st)) = star {
            pi = sp + 1;
            ti = st + 1;
            star = Some((sp, st + 1));
        } else {
            return false;
        }
    }
    p[pi..].iter().all(|&c| c == '*')
}

/// whether the optional pattern matches: no pattern matches everything
#[must_use]
pub fn matches_opt(pattern: Option<&str>, text: &str) -> bool {
    pattern.is_none_or(|p| matches(p, text))
}

#[cfg(test)]
mod tests {
    use super::matches;

    #[test]
    fn globs() {
        let cases = [
            ("*", "", true),
            ("*", "a/b", true),
            ("a/*", "a/b/c", true),
            ("*/sessions", "bgm5/sessions", true),
            ("*/sessions", "bgm5/sessions2", false),
            ("job.*", "job.finished", true),
            ("job.*", "uc3.finished", false),
            ("a?c", "abc", true),
            ("a?c", "ac", false),
            ("a*b*c", "aXbYbZc", true),
            ("a*b*c", "aXbYbZ", false),
            ("exact", "exact", true),
            ("exact", "exactly", false),
            ("", "", true),
            ("", "a", false),
            ("**", "x", true),
        ];
        let wrong: Vec<_> = cases
            .iter()
            .filter(|(p, t, want)| matches(p, t) != *want)
            .collect();
        similar_asserts::assert_eq!(wrong, Vec::<&(&str, &str, bool)>::new());
    }
}
