const menuButton = document.querySelector(".menu-toggle");
const primaryNav = document.querySelector("#primary-nav");
const siteHeader = document.querySelector(".site-header");

if (menuButton && primaryNav) {
  const mobileMenu = window.matchMedia("(max-width: 720px)");
  const menuIsOpen = () => menuButton.getAttribute("aria-expanded") === "true";

  const closeMenu = (returnFocus = false) => {
    if (!menuIsOpen()) return;
    menuButton.setAttribute("aria-expanded", "false");
    menuButton.setAttribute("aria-label", "Open navigation");
    primaryNav.classList.remove("is-open");
    if (returnFocus) menuButton.focus();
  };

  menuButton.addEventListener("click", () => {
    const isOpen = menuIsOpen();
    menuButton.setAttribute("aria-expanded", String(!isOpen));
    menuButton.setAttribute("aria-label", isOpen ? "Open navigation" : "Close navigation");
    primaryNav.classList.toggle("is-open", !isOpen);
  });

  primaryNav.querySelectorAll("a").forEach((link) => link.addEventListener("click", closeMenu));
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && menuIsOpen()) closeMenu(true);
  });
  document.addEventListener("click", (event) => {
    if (menuIsOpen() && siteHeader && !siteHeader.contains(event.target)) closeMenu();
  });
  mobileMenu.addEventListener("change", (event) => {
    if (!event.matches) closeMenu();
  });
}

const demoFrame = document.querySelector("#keyward-demo-frame");
const demoAnnouncement = document.querySelector("#app-demo-announcement");
const demoPresets = new Map([
  ["home", "Vault"],
  ["ssh", "SSH host"],
  ["kube", "Kubernetes"],
  ["plugins", "Plugin settings"],
  ["rotate", "Action preview"],
]);

if (demoFrame instanceof HTMLIFrameElement) {
  let activePreset = "home";
  let transitionId = 0;
  let navigationTimer = 0;
  let loadingTimer = 0;
  let pendingPreset = null;

  demoFrame.addEventListener("load", () => {
    if (!pendingPreset) return;

    let loadedPreset;
    try {
      loadedPreset = new URL(demoFrame.contentWindow.location.href).searchParams.get("p");
    } catch {
      return;
    }
    if (loadedPreset !== pendingPreset) return;

    const loaded = pendingPreset;
    const currentTransition = transitionId;
    pendingPreset = null;
    window.clearTimeout(loadingTimer);
    window.requestAnimationFrame(() => {
      if (currentTransition !== transitionId) return;
      demoFrame.classList.remove("is-switching");
      demoFrame.removeAttribute("aria-busy");
      if (demoAnnouncement) {
        demoAnnouncement.textContent = `${demoPresets.get(loaded)} screen loaded. All data is fictional; no external services are connected.`;
      }
    });
  });

  document.querySelectorAll("[data-demo-preset]").forEach((button) => {
    button.addEventListener("click", () => {
      const preset = button.dataset.demoPreset;
      const label = demoPresets.get(preset);
      if (!label) return;
      if (preset === activePreset && !demoFrame.classList.contains("is-switching")) return;

      activePreset = preset;
      const currentTransition = ++transitionId;
      pendingPreset = null;
      window.clearTimeout(navigationTimer);
      window.clearTimeout(loadingTimer);

      document.querySelectorAll("[data-demo-preset]").forEach((tab) => {
        const active = tab === button;
        tab.classList.toggle("is-active", active);
        tab.setAttribute("aria-pressed", String(active));
      });

      demoFrame.classList.add("is-switching");
      demoFrame.setAttribute("aria-busy", "true");
      if (demoAnnouncement) demoAnnouncement.textContent = `Loading ${label} screen. All data is fictional.`;

      const exitDelay = window.matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 120;
      navigationTimer = window.setTimeout(() => {
        if (currentTransition !== transitionId) return;
        pendingPreset = preset;
        demoFrame.src = `prototype/index.html?p=${encodeURIComponent(preset)}&lang=en`;
        loadingTimer = window.setTimeout(() => {
          if (currentTransition !== transitionId) return;
          pendingPreset = null;
          demoFrame.classList.remove("is-switching");
          demoFrame.removeAttribute("aria-busy");
          if (demoAnnouncement) {
            demoAnnouncement.textContent = `${label} is taking longer to load. The preview remains limited to fictional data.`;
          }
        }, 8000);
      }, exitDelay);
    });
  });
}

const lightbox = document.querySelector(".lightbox");
const lightboxImage = document.querySelector("#lightbox-image");
const lightboxTitle = document.querySelector("#lightbox-title");
const lightboxCaption = document.querySelector("#lightbox-caption");
const closeButton = document.querySelector(".lightbox-close");

if (lightbox && lightboxImage && lightboxTitle && lightboxCaption) {
  document.querySelectorAll(".shot-trigger").forEach((trigger) => {
    trigger.addEventListener("click", () => {
      const title = trigger.dataset.title || "Keyward screenshot";
      lightboxImage.src = trigger.dataset.image || trigger.querySelector("img")?.src || "";
      lightboxImage.alt = title;
      lightboxTitle.textContent = title;
      lightboxCaption.textContent = trigger.dataset.description || "Local screenshot with fictional demonstration data.";
      lightbox.showModal();
    });
  });

  closeButton?.addEventListener("click", () => lightbox.close());
  lightbox.addEventListener("click", (event) => {
    if (event.target === lightbox) lightbox.close();
  });
  lightbox.addEventListener("close", () => {
    lightboxImage.removeAttribute("src");
    lightboxImage.alt = "";
  });
}

const year = document.querySelector("#year");
if (year) year.textContent = String(new Date().getFullYear());
