import { Controller } from "@hotwired/stimulus"

// Climbs section carousel (technote.CLIMBS-RATING.md §3.4): a scroll-snap
// track with previous/next buttons and a "1–3 of 5" visible-range counter.
// A card joins the counter's range only when more than 80% of its width is
// inside the visible track — a peeking sliver of the next card is ignored.
// Horizontal swiping on mobile is the track's native touch scrolling — the
// controller only mirrors it into the counter and button states.
const MIN_VISIBLE_SHARE = 0.8

// Mouse drag-to-swipe: horizontal movement beyond this many pixels while the
// button is down turns the press into a drag — below it a click stays a click.
const DRAG_THRESHOLD_PX = 6

export default class extends Controller {
  static targets = [ "track", "counter", "prev", "next" ]

  connect() {
    if (!this.hasTrackTarget) return

    this.boundUpdate = () => this.update()
    this.trackTarget.addEventListener("scroll", this.boundUpdate, { passive: true })
    window.addEventListener("resize", this.boundUpdate)
    this.boundDragStart = (event) => this.dragStart(event)
    this.boundDragMove = (event) => this.dragMove(event)
    this.boundDragEnd = (event) => this.dragEnd(event)
    this.boundDragSuppress = (event) => {
      // A live drag must not start the browser's native drag of selected text.
      if (this.dragActive) event.preventDefault()
    }
    this.trackTarget.addEventListener("pointerdown", this.boundDragStart)
    this.trackTarget.addEventListener("pointermove", this.boundDragMove)
    this.trackTarget.addEventListener("pointerup", this.boundDragEnd)
    this.trackTarget.addEventListener("pointercancel", this.boundDragEnd)
    this.trackTarget.addEventListener("dragstart", this.boundDragSuppress)
    this.dragPointerId = null
    this.dragActive = false
    this.update()
  }

  disconnect() {
    if (!this.hasTrackTarget) return

    this.trackTarget.removeEventListener("scroll", this.boundUpdate)
    window.removeEventListener("resize", this.boundUpdate)
    this.trackTarget.removeEventListener("pointerdown", this.boundDragStart)
    this.trackTarget.removeEventListener("pointermove", this.boundDragMove)
    this.trackTarget.removeEventListener("pointerup", this.boundDragEnd)
    this.trackTarget.removeEventListener("pointercancel", this.boundDragEnd)
    this.trackTarget.removeEventListener("dragstart", this.boundDragSuppress)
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

  // ---- Mouse drag-to-swipe (desktop) ---------------------------------------
  // Touch and pen pan the overflow track natively; the mouse has no native
  // drag for it, so pointer events drive scrollLeft here. Mandatory scroll
  // snap is suspended by CSS for the drag (the --dragging class) and the
  // release re-snaps to the nearest card slot.

  dragStart(event) {
    if (event.pointerType !== "mouse" || event.button !== 0) return
    const track = this.trackTarget
    // Nothing overflows — keep normal click/selection behavior.
    if (track.scrollWidth <= track.clientWidth + 1) return

    // From this press on, the surface is a drag handle — no text selection
    // (canceling pointerdown stops selection before it starts, which a
    // pointermove preventDefault cannot do once the button is already down).
    event.preventDefault()

    this.dragPointerId = event.pointerId
    this.dragActive = false
    this.dragStartX = event.clientX
    this.dragStartScroll = track.scrollLeft
    track.setPointerCapture(event.pointerId)
  }

  dragMove(event) {
    if (this.dragPointerId !== event.pointerId) return

    const delta = event.clientX - this.dragStartX
    if (!this.dragActive) {
      if (Math.abs(delta) <= DRAG_THRESHOLD_PX) return
      this.dragActive = true
      this.trackTarget.classList.add("climbs__track--dragging")
    }

    // The drag owns the gesture now — stop the browser selecting text.
    event.preventDefault()
    this.trackTarget.scrollLeft = this.dragStartScroll - delta
  }

  dragEnd(event) {
    if (this.dragPointerId !== event.pointerId) return
    this.dragPointerId = null

    const track = this.trackTarget
    if (!this.dragActive) return
    this.dragActive = false

    // Re-snap while snap is still suspended: glide to the nearest card slot,
    // then hand mandatory snapping back to the CSS.
    const step = this.cardStep()
    if (step) {
      const maxScroll = track.scrollWidth - track.clientWidth
      const nearest = Math.min(maxScroll, Math.max(0, Math.round(track.scrollLeft / step) * step))
      track.scrollTo({ left: nearest, behavior: "smooth" })
    }
    track.classList.remove("climbs__track--dragging")
    this.update()
  }

  update() {
    const track = this.trackTarget
    const cards = Array.from(track.children)
    if (cards.length === 0) return

    // The grab cursor only makes sense where a mouse drag actually works.
    track.classList.toggle("climbs__track--draggable", track.scrollWidth > track.clientWidth + 1)

    const trackLeft = track.getBoundingClientRect().left
    const viewRight = trackLeft + track.clientWidth
    let first = null
    let last = null
    let biggestShare = 0
    let biggestIndex = 0
    cards.forEach((card, index) => {
      const rect = card.getBoundingClientRect()
      // Share of the card's width sitting inside the visible track.
      const share = (Math.min(rect.right, viewRight) - Math.max(rect.left, trackLeft)) / rect.width
      if (share > biggestShare) {
        biggestShare = share
        biggestIndex = index
      }
      if (share > MIN_VISIBLE_SHARE) {
        if (first === null) first = index
        last = index
      }
    })

    // Mid-swipe frames (or a card wider than the viewport) can leave every
    // card under the bar: fall back to the card filling most of the view.
    if (first === null) {
      first = biggestIndex
      last = biggestIndex
    }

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