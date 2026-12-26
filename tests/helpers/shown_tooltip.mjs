/** Reads the editor's tooltip the way a person does: with the pointer on a control. */

/** How long to wait for the tooltip. It shows after a short delay; the rest is
 * for a slow machine. */
const LIMIT_MS = 30000;

/** Puts the pointer on `control` and returns the text of the tooltip that then
 * shows for it. Throws when none appears within the limit.
 *
 * Use this rather than the control's `title`. While the pointer or the focus is
 * on a control, the editor's tooltip (`src/isonim/editor/index.html`) takes the
 * `title` away, so that the browser does not show a second one, and gives it
 * back afterwards. The pointer stays on the control. */
export async function shownTooltip(page, control) {
  await page.mouse.move(0, 0);
  await control.hover();
  // The control may be drawn anew at any time, so find it again at each look.
  for (const limit = Date.now() + LIMIT_MS; ;) {
    const text = await control.evaluate(el => {
      const tip = document.querySelector('.isonim-tooltip--shown');
      return tip && el.getAttribute('aria-describedby') === tip.id ? tip.textContent : null;
    });
    if (text !== null) return text;
    if (Date.now() > limit) throw Error('The editor showed no tooltip for ' + control);
    await page.waitForTimeout(50);
  }
}
