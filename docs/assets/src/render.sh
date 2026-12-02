#!/bin/zsh
# Renders the repo artwork in docs/assets from the HTML in docs/assets/src (needs Google Chrome).
set -e
cd "${0:A:h}/.."
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
shot() { # page theme width height out
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=$5 \
    --window-size=$3,$4 --screenshot="$PWD/$6" "file://$PWD/src/$1?theme=$2" >/dev/null 2>&1
}
shot hero.html light 1600 640 2 hero-light.png
shot hero.html dark 1600 640 2 hero-dark.png
shot how-it-works.html light 1600 600 2 how-it-works-light.png
shot how-it-works.html dark 1600 600 2 how-it-works-dark.png
shot social.html dark 1280 640 1 social-preview.png
shot iphone.html light 1600 860 2 iphone-light.png
shot iphone.html dark 1600 860 2 iphone-dark.png
shot ipa.html dark 1280 640 1 ipa-release.png
