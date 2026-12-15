mod auth;
mod pages;
mod photo;
mod tests;

use axum::{
    Router,
    extract::{FromRef, Path, Request},
    http::{
        HeaderMap, HeaderValue, StatusCode, Uri,
        header::{CACHE_CONTROL, CONTENT_TYPE, ETAG, IF_NONE_MATCH},
    },
    middleware::{self, Next},
    response::{IntoResponse, Redirect, Response},
    routing::{get, post},
};
use axum_extra::extract::cookie::Key;
use rust_embed::RustEmbed;
use std::{env, fmt::Write, path::PathBuf};
use tower_http::services::ServeDir;

#[derive(Clone)]
struct AppState {
    key: Key,
    pass: String,
    // contains fullsize/, medium/ and preview/, each with a subdirectory per
    // album, and in it one per subalbum
    photos: PathBuf,
}

impl FromRef<AppState> for Key {
    fn from_ref(s: &AppState) -> Self {
        s.key.clone()
    }
}

#[derive(RustEmbed)]
#[folder = "static"]
struct Static;

// third-party assets from the flake inputs
#[derive(RustEmbed)]
#[folder = "$CTRLSN_VENDOR"]
struct Vendor;

// revalidated with a content hash: nix builds set every mtime to 1970, so
// Last-Modified would never change
async fn asset(Path(path): Path<String>, headers: HeaderMap) -> Response {
    let Some(f) = Static::get(&path).or_else(|| Vendor::get(&path)) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let hash = f
        .metadata
        .sha256_hash()
        .iter()
        .fold(String::new(), |mut s, b| {
            write!(s, "{b:02x}").unwrap();
            s
        });
    let etag = format!("\"{hash}\"");
    let cached = headers.get(IF_NONE_MATCH).and_then(|v| v.to_str().ok());
    if cached.is_some_and(|v| v.trim_start_matches("W/") == etag) {
        return (StatusCode::NOT_MODIFIED, [(ETAG, etag)]).into_response();
    }
    let mime = f.metadata.mimetype().to_owned();
    ([(CONTENT_TYPE, mime), (ETAG, etag)], f.data).into_response()
}

// `/photo/` -> `/photo`; leading slashes are collapsed too, so that `//host/`
// can't become a protocol-relative redirect
async fn trailing_slash(uri: Uri) -> Response {
    if !uri.path().ends_with('/') {
        return StatusCode::NOT_FOUND.into_response();
    }
    let path = uri.path().trim_matches(['/', '\\']);
    let query = uri.query().map_or_else(String::new, |q| format!("?{q}"));
    Redirect::permanent(&format!("/{path}{query}")).into_response()
}

// every 404 gets the same page, whichever handler or service returned it
async fn not_found(r: Response) -> Response {
    if r.status() == StatusCode::NOT_FOUND {
        (StatusCode::NOT_FOUND, pages::not_found()).into_response()
    } else {
        r
    }
}

// a browser's copy must not outlive the session: pages are never stored, and
// everything else is revalidated, which goes through the session check
async fn cache_control(mut r: Response) -> Response {
    let html = r
        .headers()
        .get(CONTENT_TYPE)
        .is_some_and(|v| v.as_bytes().starts_with(b"text/html"));
    let policy = HeaderValue::from_static(if html { "no-store" } else { "no-cache" });
    r.headers_mut().insert(CACHE_CONTROL, policy);
    r
}

// the photo directories are served as they are, and can hold other files
async fn images_only(req: Request, next: Next) -> Response {
    if photo::is_image(req.uri().path()) {
        next.run(req).await
    } else {
        StatusCode::NOT_FOUND.into_response()
    }
}

fn app(state: AppState) -> Router {
    Router::new()
        .nest_service(
            "/photo/fullsize",
            ServeDir::new(state.photos.join("fullsize")),
        )
        .nest_service("/photo/medium", ServeDir::new(state.photos.join("medium")))
        .nest_service(
            "/photo/preview",
            ServeDir::new(state.photos.join("preview")),
        )
        // only applies to the directories above
        .route_layer(middleware::from_fn(images_only))
        .route("/photo", get(photo::albums))
        .route("/photo/{album}", get(photo::album))
        .route("/photo/{album}/{sub}", get(photo::album))
        .route("/photo/{album}/zip", get(photo::zip))
        .route("/photo/{album}/{sub}/zip", get(photo::zip))
        // only applies to the routes above
        .route_layer(middleware::from_fn_with_state(state.clone(), auth::require))
        .route_layer(middleware::map_response(cache_control))
        .route("/", get(pages::index))
        .route("/about", get(pages::about))
        .route("/static/{*path}", get(asset))
        .route("/login", post(auth::login))
        .route("/logout", post(auth::logout))
        .fallback(trailing_slash)
        .layer(middleware::map_response(not_found))
        .with_state(state)
}

#[tokio::main]
async fn main() {
    let var = |k| env::var(k).unwrap_or_else(|_| panic!("{k} is not set"));
    let state = AppState {
        key: Key::from(var("SESSION_KEY").as_bytes()),
        pass: var("PHOTO_PASS"),
        photos: var("PHOTO_DIR").into(),
    };
    let listener = tokio::net::TcpListener::bind(format!("127.0.0.1:{}", var("PORT")))
        .await
        .unwrap();
    axum::serve(listener, app(state)).await.unwrap();
}
