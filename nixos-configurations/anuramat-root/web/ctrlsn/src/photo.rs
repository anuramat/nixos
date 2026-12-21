use crate::{
    AppState,
    pages::{page, page_under, sep},
};
use async_zip::{Compression, ZipEntryBuilder, base::write::ZipFileWriter};
use axum::{
    body::Body,
    extract::{Path, State},
    http::{StatusCode, header::CONTENT_LENGTH},
    response::IntoResponse,
};
use axum_extra::response::Attachment;
use maud::{Markup, html};
use std::{fs, io, path::Path as FsPath, time::SystemTime};
use tokio_util::io::{InspectWriter, ReaderStream};

// sorted names of subdirectories (or files) of dir
fn ls(dir: &FsPath, dirs: bool) -> Vec<String> {
    let mut names: Vec<_> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir() == dirs))
        .filter_map(|e| e.file_name().into_string().ok())
        .collect();
    names.sort();
    names
}

// whether previews.mk makes smaller sizes of the file: nothing else is listed
// or served, e.g. what an interrupted upload leaves behind
pub fn is_image(path: &str) -> bool {
    FsPath::new(path).extension().is_some_and(|e| {
        ["jpg", "png", "jxl"]
            .iter()
            .any(|i| e.eq_ignore_ascii_case(i))
    })
}

// when the newest photo under dir was uploaded: its birth time, since the
// upload (rsync -a) keeps the mtime
pub fn uploaded(dir: &FsPath) -> Option<SystemTime> {
    fs::read_dir(dir)
        .ok()?
        .flatten()
        .filter_map(|e| {
            let m = e.metadata().ok()?;
            if m.is_dir() {
                uploaded(&e.path())
            } else if is_image(e.path().to_str()?) {
                m.created().ok()
            } else {
                None
            }
        })
        .max()
}

// photos of the album (path[0]) or its subalbum (path[1]), if it exists; also
// validates the names
fn album_photos(s: &AppState, path: &[String]) -> Result<Vec<String>, StatusCode> {
    let mut dir = s.photos.join("fullsize");
    for name in path {
        if !ls(&dir, true).contains(name) {
            return Err(StatusCode::NOT_FOUND);
        }
        dir.push(name);
    }
    let mut photos = ls(&dir, false);
    photos.retain(|p| is_image(p));
    Ok(photos)
}

// `album{sub,...}`: the album and its subalbums, each a link to its page,
// except for the one at /photo/{here}
fn album_links(s: &AppState, album: &str, here: &str) -> Markup {
    let link = |path: &str, name: &str| {
        html! {
            @if path == here { (name) } @else { a href={ "/photo/" (path) } { (name) } }
        }
    };
    let subalbums = ls(&s.photos.join("fullsize").join(album), true);
    html! {
        (link(album, album))
        @if !subalbums.is_empty() {
            "{"
            @for (i, sub) in subalbums.iter().enumerate() {
                @if i > 0 { "," }
                (link(&format!("{album}/{sub}"), sub))
            }
            "}"
        }
    }
}

pub async fn albums(State(s): State<AppState>) -> Markup {
    let mut names = ls(&s.photos.join("fullsize"), true);
    // newest first: names start with YYYY-MM-DD_
    names.reverse();
    page(
        &["photo"],
        &html! {
            (sep())
            script src="/static/js/session.js" {}
            form .inline method="post" action="/logout" { button .link { "logout" } }
            ul {
                @for a in &names { li { (album_links(&s, a, "")) } }
            }
        },
    )
}

pub async fn album(
    State(s): State<AppState>,
    Path(path): Path<Vec<String>>,
) -> Result<Markup, StatusCode> {
    let photos = album_photos(&s, &path)?;
    // album or album/subalbum
    let album = path.join("/");
    let dir = s.photos.join("medium").join(&album);
    Ok(page_under(
        &["photo"],
        &path.concat(),
        &album_links(&s, &path[0], &album),
        &html! {
            (sep())
            link rel="stylesheet" href="/static/css/photoswipe.css";
            // before the images, whose onerror uses it
            script src="/static/js/session.js" {}
            a href={ "/photo/" (album) "/zip" } { "zip" }
            #album {
                @for p in &photos {
                    @let size = imagesize::size(dir.join(p)).ok();
                    a href={ "/photo/fullsize/" (album) "/" (p) }
                        data-pswp-src={ "/photo/medium/" (album) "/" (p) }
                        data-pswp-width=[size.map(|s| s.width)]
                        data-pswp-height=[size.map(|s| s.height)]
                        style=[size.map(|s| format!("--r:{}/{}", s.width, s.height))] {
                        img src={ "/photo/preview/" (album) "/" (p) } loading="lazy"
                            onerror="this.onerror=null; this.src='/static/assets/pfp.gif'; checkSession();";
                    }
                }
            }
            script type="module" src="/static/js/album.js" {}
        },
    ))
}

// exact size of the archive of files (name, size): the same zip written to a
// counter, with placeholder data that is never read
pub async fn zip_len(files: &[(String, u64)]) -> u64 {
    let mut len = 0;
    let counter = InspectWriter::new(tokio::io::sink(), |b: &[u8]| len += b.len() as u64);
    let mut zip = ZipFileWriter::with_tokio(counter);
    let zeros = vec![0; usize::try_from(files.iter().map(|f| f.1).max().unwrap_or(0)).unwrap()];
    for (name, size) in files {
        let entry = ZipEntryBuilder::new(name.clone().into(), Compression::Stored)
            .uncompressed_size(*size)
            .crc32(0u32);
        zip.write_entry_whole_precompressed(entry, &zeros[..usize::try_from(*size).unwrap()])
            .await
            .unwrap();
    }
    zip.close().await.unwrap();
    len
}

pub async fn zip(
    State(s): State<AppState>,
    Path(path): Path<Vec<String>>,
) -> Result<impl IntoResponse, StatusCode> {
    let dir = s.photos.join("fullsize").join(path.join("/"));
    let files = album_photos(&s, &path)?
        .into_iter()
        .map(|p| fs::metadata(dir.join(&p)).map(|m| (p, m.len())))
        .collect::<io::Result<Vec<_>>>()
        .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    let len = zip_len(&files).await;
    let (w, r) = tokio::io::duplex(1 << 16);
    // photos are already compressed; on error the body ends short of
    // Content-Length, and the download fails
    tokio::spawn(async move {
        let mut zip = ZipFileWriter::with_tokio(w);
        for (p, _) in files {
            let data = tokio::fs::read(dir.join(&p)).await?;
            zip.write_entry_whole(ZipEntryBuilder::new(p.into(), Compression::Stored), &data)
                .await?;
        }
        zip.close().await
    });
    Ok((
        [(CONTENT_LENGTH, len)],
        Attachment::new(Body::from_stream(ReaderStream::new(r)))
            .filename(format!("{}.zip", path.concat()))
            .content_type("application/zip"),
    ))
}
