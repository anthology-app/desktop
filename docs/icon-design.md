# Anthology icon

The icon depicts a collection of media sleeves with a play symbol. The layered covers connect the name Anthology to a collection of videos and music. The artwork is original SVG geometry, with a matching monochrome symbolic variant.

The full-color design follows the [GNOME app icon guidelines](https://developer.gnome.org/hig/guidelines/app-icons.html): a 128×128 canvas, simple geometry aligned to the 2-pixel grid, a baseline at y=116, a 4-pixel darker front profile, flat surface colors from the [GNOME palette](https://developer.gnome.org/hig/reference/palette.html), and no shadow outside the silhouette. It uses red, cream, and purple covers with a white play symbol. The symbolic version uses a 16×16 canvas, monochrome shapes, and a transparent play cutout for theme recoloring, following the [symbolic icon guidance](https://developer.gnome.org/hig/guidelines/ui-icons.html).

Sources:

- `data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg`
- `data/icons/hicolor/symbolic/apps/com.vysp3r.Anthology-symbolic.svg`

The 32-pixel tray PNG is generated from the full-color SVG with librsvg:

```bash
rsvg-convert --width=32 --height=32 \
  data/icons/hicolor/scalable/apps/com.vysp3r.Anthology.svg \
  --output=data/icons/hicolor/32x32/apps/com.vysp3r.Anthology.png
```

Meson installs all three assets. GResources embeds the full-color/symbolic SVGs and the tray PNG for checkout and installed builds. The README displays the scalable source directly. Review the artwork at 16/32/64/128 pixels against light and dark backgrounds after changing it, and regenerate the tray PNG to keep the desktop identity consistent.
