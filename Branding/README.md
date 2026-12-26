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
