import { Controller } from "@hotwired/stimulus"

// Climbs section carousel (technote.CLIMBS-RATING.md §3.4): a scroll-snap
// track with previous/next buttons and a "1–3 of 5" visible-range counter.
// Horizontal swiping on mobile is the track's native touch scrolling — the
// controller only mirrors it into the counter and button states.
export default class extends Controller {
  static targets = [ "track", "counter", "prev", "next" ]

  connect() {
    if (!this.hasTrackTarget) return

    this.boundUpdate = () => this.update()
    this.trackTarget.addEventListener("scroll", this.boundUpdate, { passive: true })
    window.addEventListener("resize", this.boundUpdate)
    this.update()
  }

  disconnect() {
    if (!this.hasTrackTarget) return

    this.trackTarget.removeEventListener("scroll", this.boundUpdate)
    window.removeEventListener("resize", this.boundUpdate)
  }

  prev() {
    this.scrollByCard(-1)
  }

  next() {
    this.scrollByCard(1)
  }

  scrollByCard(direction) {
    const track = this.trackTarget
    const step = this.cardStep()
    if (!step) return

    track.scrollBy({ left: direction * step, behavior: "smooth" })
  }

  // One step = one card's full slot (card + gap), derived from the first
  // two cards so a CSS breakpoint change never desyncs the buttons.
  cardStep() {
    const cards = Array.from(this.trackTarget.children)
    if (cards.length < 2) return null

    return cards[1].offsetLeft - cards[0].offsetLeft
  }

  update() {
    const track = this.trackTarget
    const cards = Array.from(track.children)
    if (cards.length === 0) return

    const trackLeft = track.getBoundingClientRect().left
    const viewRight = trackLeft + track.clientWidth
    let first = 0
    let last = cards.length - 1
    cards.forEach((card, index) => {
      const rect = card.getBoundingClientRect()
      const visible = rect.right > trackLeft + 1 && rect.left < viewRight - 1
      if (visible) {
        first = first === 0 ? index : first
        last = index
      }
    })

    if (this.hasCounterTarget) {
      this.counterTarget.textContent = `${first + 1}–${last + 1} of ${cards.length}`
    }
    if (this.hasPrevTarget) {
      this.prevTarget.disabled = track.scrollLeft <= 1
    }
    if (this.hasNextTarget) {
      this.nextTarget.disabled = track.scrollLeft >= track.scrollWidth - track.clientWidth - 1
    }
  }
}