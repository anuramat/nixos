import PhotoSwipeLightbox from "/static/js/photoswipe-lightbox.esm.min.js";

const lightbox = new PhotoSwipeLightbox({
  gallery: "#album",
  children: "a",
  preloaderDelay: 0,
  zoom: false,
  // by default capped at 100%, so photos that fit the screen can't zoom
  secondaryZoomLevel: ({ fit }) => fit * 2,
  pswpModule: () => import("/static/js/photoswipe.esm.min.js"),
});
// by default only the slide opened from the album gets its preview
lightbox.addFilter("placeholderSrc", (_, content) => content.data.msrc);
lightbox.on("uiRegister", () => {
  lightbox.pswp.ui.registerElement({
    name: "download",
    title: "Download",
    order: 8,
    isButton: true,
    tagName: "a",
    html: {
      isCustomSVG: true,
      inner:
        '<path d="M20.5 14.3 17.1 18V10h-2.2v7.9l-3.4-3.6L10 16l6 6.1 6-6.1ZM23 23H9v2h14Z" id="pswp__icn-download"/>',
      outlineID: "pswp__icn-download",
    },
    onInit: (el, pswp) => {
      el.setAttribute("download", "");
      // the album link, which goes to the full size
      pswp.on("change", () => (el.href = pswp.currSlide.data.element.href));
    },
  });
  lightbox.pswp.ui.registerElement({
    name: "fullsize",
    title: "Full size",
    order: 9,
    isButton: true,
    html: {
      isCustomSVG: true,
      inner:
        '<path d="M8 11h2v4h3v-4h2v10h-2v-4h-3v4H8Zm9 0h3.5a4.5 5 0 0 1 0 10H17Zm2 2v6h1.5a2.5 3 0 0 0 0-6Z" id="pswp__icn-fullsize"/>',
      outlineID: "pswp__icn-fullsize",
    },
    onInit: (el, pswp) => {
      // dark until the slide is switched to the full size
      pswp.on("change", () => {
        const a = pswp.currSlide.data.element;
        el.style.setProperty(
          "--pswp-icon-color",
          a.dataset.pswpSrc == a.href ? "" : "#777",
        );
      });
    },
    onClick: (_, el, pswp) => {
      const { content } = pswp.currSlide;
      const a = content.data.element;
      // in place, keeping the zoom; the attribute is for the slides created
      // later
      a.dataset.pswpSrc = content.data.src = a.href;
      content.loadImage();
      // for the spinner and this button
      pswp.dispatch("change");
    },
  });
});
lightbox.init();
