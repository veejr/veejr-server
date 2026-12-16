// The public homepage is a controller-rendered document, outside LiveView.
const page = document.getElementById("landing-page")
if (page) {
  const menu = page.querySelector("#postcard-menu")
  const nav = page.querySelector("#postcard-links")
  const dialog = page.querySelector("#postcard-tour")
  const video = dialog.querySelector("video")

  function toggle(open) {
    menu.setAttribute("aria-expanded", String(open))
    nav.classList.toggle("expanded", open)
    if (open) nav.querySelector("a").focus({preventScroll: true})
  }

  menu.addEventListener("click", () => toggle(!nav.classList.contains("expanded")))
  page.addEventListener("keydown", event => {
    if (event.key === "Escape" && nav.classList.contains("expanded")) {
      toggle(false)
      menu.focus()
    }
  })
  page.addEventListener("focusin", event => {
    if (event.target !== menu && !nav.contains(event.target)) toggle(false)
  })
  page.addEventListener("click", event => {
    if (menu.contains(event.target)) return
    const tour = event.target.closest("[data-tour]")
    if (tour && nav.contains(tour) && nav.classList.contains("expanded")) menu.focus()
    toggle(false)
    if (tour) {
      dialog.showModal()
      video.play().catch(() => {}) // Native controls remain available if playback is blocked.
    }
  })
  dialog.querySelector("button").addEventListener("click", () => dialog.close())
  dialog.addEventListener("click", event => {
    if (event.target === dialog) dialog.close()
  })
  dialog.addEventListener("close", () => video.pause())
  video.addEventListener("error", () => {
    video.hidden = true
    dialog.querySelector(".videofail").hidden = false
  })
}
