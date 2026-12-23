{ pkgs, ... }:
{
  # TODO euporie (tui jupyter notebooks)
  home.packages = with pkgs; [
    # development
    gcc
    gomodifytags
    ast-grep # structural regex
    bats # bash testing
    bear # compilation database generator for clangd
    lspmux
    makefile2graph

    # kubernetes
    kubectl
    kubectx

    # network
    aircrack-ng
    ddgr # ddg search
    grpcui
    grpcurl
    mitmproxy
    nmap
    openconnect_openssl

    # cloud/sync
    firefox-sync-client

    # terminal recording
    asciinema
    vhs # terminal gif generator

    # misc
    exercism # cli for exercism.org
    libqalculate # `qalc` - advanced calculator
    qrrs # generate/read QR codes
    xdg-ninja # checks $HOME for junk
    yt-dlp # download youtube videos

    # img
    imagemagickBig # CLI image manipulation
    libwebp # tools for WebP image format

    # terminal image viewers
    chafa
    timg
    viu

    # video
    ffmpeg

    # audio
    lame # mp3
    sox # cli audio processing

    # documents
    djvulibre # djvu tools
    ghostscript # postscript/pdf utils
    glow # markdown tui viewer
    markdown-link-check # find dead md links
    mermaid-cli
    pandoc # document converter
    pdftk # more pdf tools
    poppler-utils # pdf utils
    readability-cli # extracts main content from pages
    slides # markdown presentation in terminal
    # lookatme -- slides with images; not in nixpkgs yet
    # texliveFull

    # visualization/graphics
    gnuplot
    graph-easy
    graphviz

    # fun
    banner
    cowsay
    fastfetch
    figlet # fancy banners
    fortune # random quotes
  ];

  navi.cheats.video = ''
    # compress a video; a higher crf is smaller and worse
    ffmpeg -i "<video>" -c:v libx264 -crf 23 -preset slow -c:a aac -b:a 128k "<out>.mp4"

    # compress a video to a target size, in two passes; kbps = MB * 8000 / seconds - 128 of the audio
    ffmpeg -y -i "<video>" -c:v libx264 -b:v <kbps>k -pass 1 -an -f null /dev/null && ffmpeg -i "<video>" -c:v libx264 -b:v <kbps>k -pass 2 -c:a aac -b:a 128k "<out>.mp4"; rm -f ffmpeg2pass-0.log*

    $ video: find . -maxdepth 3 -type f -regextype posix-extended -iregex '.*\.(mp4|mkv|mov|webm|avi|m4v|mts)' -printf '%P\n'
  '';
}
