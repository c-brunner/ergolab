# Branding sources

Copyright (c) 2026 Christian Brunner, all rights reserved. The icon, the logo and their PNG exports are **not** under the MIT licence of the code (`NOTICE.md`).

`AppIcon.svg` is the app icon (1024 x 1024, blue gradient) and `LaunchLogo.svg` the same drawing on a transparent
background for the launch screen. Both are original artwork: a runner holding up a lightning bolt (power) inside a bicycle wheel: running, cycling and power.

Export with `rsvg-convert` (or any SVG tool):

```bash
rsvg-convert -w 1024 -h 1024 AppIcon.svg -o icon.png       # flatten onto the gradient colour, no alpha, then
                                                           # copy to App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
rsvg-convert -w 160 -h 160 LaunchLogo.svg -o ../App/Assets.xcassets/AppLaunchLogo.imageset/LaunchLogo@1x.png   # also 320 (@2x), 480 (@3x)
```

`AppStoreHeader.svg` (3840 x 1646, the product page header) and `AppStoreSearch.svg` (3840 x 2560, the search results image) are the App Store
creative assets: the icon's drawing with an interval workout. They carry no text, because the store shows the name and icon itself. The key art stays in
Apple's safe area (header: 1646 x 661 at 1097, 493; search: 2168 x 1030 at 836, 765). Apple accepts no transparency; the PNGs are not committed:

```bash
swift ../Tools/render-svg.swift AppStoreHeader.svg header.png 3840 1646
swift ../Tools/render-svg.swift AppStoreSearch.svg search.png 3840 2560
```
