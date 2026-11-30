// Shared direction-chevron glyph for route lines (the My Map selection
// highlight and the Route Planner draft): a white chevron pointing RIGHT in
// image space. MapLibre's symbol-placement: line rotates each placed symbol
// so the glyph's local +x axis follows the path direction (the coordinate /
// travel order), so a right-pointing chevron rides the line correctly — an
// up-pointing glyph would render 90° counterclockwise off the path, i.e.
// "random" perpendicular arrows. A wider under-stroke in the host line's
// color keeps the white chevron readable where it overhangs the line onto
// its casing. Rendered at 2x and handed to MapLibre with pixelRatio: 2 so it
// stays crisp on HiDPI screens. Canvas-generated: no sprite dependency on
// the base-map provider (route rendering stays provider-independent, §7).
export function routeArrowImage(underColor) {
  const scale = 2;
  const size = 18 * scale;
  const canvas = document.createElement("canvas");
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext("2d");
  ctx.scale(scale, scale);
  ctx.lineJoin = "round";
  ctx.lineCap = "round";
  const chevron = () => {
    ctx.beginPath();
    ctx.moveTo(5.5, 3.5);
    ctx.lineTo(12.5, 9);
    ctx.lineTo(5.5, 14.5);
    ctx.stroke();
  };
  ctx.lineWidth = 6;
  ctx.strokeStyle = underColor;
  chevron();
  ctx.lineWidth = 3;
  ctx.strokeStyle = "#ffffff";
  chevron();
  return ctx.getImageData(0, 0, size, size);
}
