const { test, expect } = require('@playwright/test');

// Issue #49: the registered Perl trademark must show beside "Download Perl"
// unaltered: undistorted, and free of any filter, opacity, blending, mask,
// clipping or transform. Checked at desktop width and at a phone width, where
// the heading wraps and the mark may shrink to fit.
for (const width of [1280, 320]) {
  test(`Perl trademark renders unaltered beside the Download Perl heading at ${width}px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 });
    await page.goto('/download.html');
    const heading = page.getByRole('heading', { name: 'Download Perl', exact: true });
    await expect(heading).toBeVisible();
    // Scoped to the heading's own wrapper, so the mark can't drift elsewhere.
    const mark = page
      .locator('.download-heading', { has: heading })
      .getByRole('img', { name: /Perl trademark/ });
    await expect(mark).toBeVisible();
    const natural = await mark.evaluate((img) => ({ w: img.naturalWidth, h: img.naturalHeight }));
    expect(natural.w).toBeGreaterThan(0);
    expect(natural.h).toBeGreaterThan(0);
    // Scaling to fit is fine; stretching or squashing the mark is not.
    const box = await mark.boundingBox();
    expect(box.width / box.height).toBeCloseTo(natural.w / natural.h, 1);
    expect(box.x).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width).toBeLessThanOrEqual(width);

    const altered = await mark.evaluate((img) => {
      const found = [];
      for (let el = img; el; el = el.parentElement) {
        const s = getComputedStyle(el);
        const props = {
          filter: s.filter, opacity: s.opacity, mixBlendMode: s.mixBlendMode,
          backdropFilter: s.backdropFilter, maskImage: s.maskImage, clipPath: s.clipPath,
          transform: s.transform, scale: s.scale, rotate: s.rotate, translate: s.translate,
        };
        const ok = { opacity: '1', mixBlendMode: 'normal' };
        const bad = Object.entries(props).filter(([k, v]) => v !== (ok[k] ?? 'none'));
        if (bad.length) found.push(`${el.tagName}.${el.className}: ${bad.map(([k, v]) => `${k}=${v}`).join(' ')}`);
      }
      return found;
    });
    expect(altered).toEqual([]);
  });
}
