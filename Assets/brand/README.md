# MacBay brand assets

The four project READMEs use the official MacBay Interlock symbol at 140 × 140 pixels:

- `macbay-symbol-color.svg`: light theme and fallback.
- `macbay-symbol-dark.svg`: dark theme, selected through a `<picture>` element.

Keep both variants in sync when updating the branding. The artwork comes from the Mildbit Studio brand system v0.6: two linked rings for the Mac's internal storage and an external SSD. The light variant is the unmodified master (`#262626`); the dark variant changes only the symbol color to `#FFFFFF`.

`macbay-social-preview.png` (1280 × 640) is the GitHub social preview image. GitHub does not read it from the repository; upload it under **Settings → General → Social preview** whenever it changes.

Keep only assets used by the project in this directory. The previous storage-bridge source kit and retired icon concept are archived outside the repository, in the sibling `../MacBay-Brand-Assets/` directory (relative to the repository root). That local archive is not required to build the CLI or render the documentation.

The macOS app uses the same symbol in `Sources/MacBayGUI/Resources/AppIcon.png` (1024 × 1024)
and `MacBay.icns`. Both show the brand icon on a white 824 × 824 rounded tile, following the
macOS icon grid, and each icon size is drawn from the vector geometry. The app packaging script
includes them in `MacBay.app`; the CLI does not bundle GUI assets.
