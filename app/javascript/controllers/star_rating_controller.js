import { Controller } from "@hotwired/stimulus"

// Rate Route modal (technote.CLIMBS-RATING.md §2): three required 1–5 star
// groups (scenery / traffic / surface) and a live overall rating that is
// always CALCULATED from them — mean of the three, one decimal, never
// directly editable (server recomputes and validates; the client value is
// only a preview). Star buttons carry data-value; each group's hidden
// input is the form field, so the paint state and the payload can never
// drift apart. Groups arrive prefilled from the user's existing review
// (edit mode) via the hidden inputs' values.
export default class extends Controller {
  static targets = [ "group", "score", "overallStars", "overallValue" ]

  connect() {
    this.groupTargets.forEach((group) => this.paint(group, this.value(group)))
    this.paintOverall()
  }

  // data-action="star-rating#pick" on every star button
  pick(event) {
    const button = event.currentTarget
    const group = button.closest("[data-star-rating-target~=group]")
    if (!group) return

    const input = group.querySelector("input[type=hidden]")
    if (!input) return

    input.value = button.dataset.value
    this.paint(group, this.value(group))
    this.paintOverall()
  }

  value(group) {
    const input = group.querySelector("input[type=hidden]")
    return Number(input?.value) || 0
  }

  paint(group, value) {
    group.querySelectorAll("button[data-value]").forEach((button) => {
      const star = button.querySelector(".material-symbols-outlined")
      const active = Number(button.dataset.value) <= value
      button.classList.toggle("is-active", active)
      if (star) star.style.fontVariationSettings = `'FILL' ${active ? 1 : 0}`
    })

    const score = group.querySelector("[data-star-rating-target~=score]")
    if (score) score.textContent = value > 0 ? `${value}.0 / 5.0` : "Not rated"
  }

  paintOverall() {
    const values = this.groupTargets.map((group) => this.value(group))
    const complete = values.length > 0 && values.every((value) => value > 0)
    const overall = complete ? values.reduce((sum, value) => sum + value, 0) / values.length : 0

    if (this.hasOverallStarsTarget) {
      this.overallStarsTarget.querySelectorAll(".material-symbols-outlined").forEach((star, index) => {
        const fill = overall >= index + 1 ? 1 : overall >= index + 0.5 ? 0.5 : 0
        star.style.fontVariationSettings = `'FILL' ${fill}`
      })
    }

    if (this.hasOverallValueTarget) {
      this.overallValueTarget.textContent = overall > 0 ? overall.toFixed(1) : "—"
    }
  }
}