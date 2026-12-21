use crate::{AppState, photo};
use axum::extract::State;
use maud::{DOCTYPE, Markup, html};
use time::OffsetDateTime;

pub fn sep() -> Markup {
    html! { " " span.sep { "\u{2022}" } " " }
}

fn layout(title: &str, body: &Markup) -> Markup {
    html! {
        (DOCTYPE)
        html lang="en" {
            head {
                meta charset="utf-8";
                meta name="viewport" content="width=device-width, initial-scale=1";
                link rel="icon" type="image/png" href="/static/favicons/xott.png";
                link rel="stylesheet" href="/static/css/modern-normalize.css";
                link rel="stylesheet" href="/static/css/main.css";
                title { (title) }
            }
            body { (body) }
        }
    }
}

// a page at /path[0]/path[1]/..., titled with the first and the last crumb,
// with the crumbs above the body
pub fn page(path: &[&str], body: &Markup) -> Markup {
    match path.split_last() {
        Some((name, parents)) => page_under(parents, name, &html! { (name) }, body),
        None => layout("ctrl.sn", &html! { "ctrl.sn" (body) }),
    }
}

// a page under /parents[0]/parents[1]/..., titled with the first crumb and
// `title`; above the body, links to every ancestor of the page, then `crumb`
pub fn page_under(parents: &[&str], title: &str, crumb: &Markup, body: &Markup) -> Markup {
    layout(
        &format!("ctrl.sn \u{2022} {title}"),
        &html! {
            a href="/" { "ctrl.sn" }
            (sep())
            @for (i, p) in parents.iter().enumerate() {
                a href={ "/" (parents[..=i].join("/")) } { (p) }
                (sep())
            }
            (crumb)
            (body)
        },
    )
}

pub async fn index(State(s): State<AppState>) -> Markup {
    let updated =
        photo::uploaded(&s.photos.join("fullsize")).map(|t| OffsetDateTime::from(t).date());
    page(
        &[],
        &html! {
            ul {
                li { a href="/about" { "about" } }
                li { a href="/photo" { "photo" } }
            }
            @if let Some(d) = updated { p { "last updated: " (d) } }
        },
    )
}

pub async fn about() -> Markup {
    page(
        &["about"],
        &html! {
            br;
            img #pfp src="/static/assets/pfp.gif";
            ul {
                li { a href="mailto:x@ctrl.sn" { "email" } }
                li { a href="https://t.me/anuramat" { "tg" } }
                li { a href="https://github.com/anuramat" { "github" } }
                li { a href="https://instagram.com/anuramat" { "ig" } }
            }
        },
    )
}

pub fn not_found() -> Markup {
    page(&["404"], &html! {})
}

pub fn login(next: &str, wrong: bool) -> Markup {
    layout(
        "ctrl.sn",
        &html! {
            #login {
                @if wrong { #error .pill { "wrong" } }
                form #auth .pill method="post" action="/login" {
                    input type="hidden" name="next" value=(next);
                    input .pill type="password" name="password" placeholder="password" required autofocus;
                    button .pill type="submit" { "login" }
                }
            }
        },
    )
}
