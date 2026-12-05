# Greeter

[![Translation status](https://l10n.elementary.io/widgets/desktop/-/greeter/svg-badge.svg)](https://l10n.elementary.io/engage/desktop/?utm_source=widget)

![Screenshot](data/screenshot.png?raw=true)

## Building and Installation

You'll need the following dependencies:

* gettext (provides `msgfmt`)
* gnome-settings-daemon >= 3.27
* libgdk-pixbuf2.0-dev
* libgnome-desktop-3-dev
* libgranite-dev >= 5.5.0
* libgtk-3-dev
* libhandy-1-dev >= 0.90.0
* libjson-glib-dev
* libmutter-13-dev
* libx11-dev
* meson
* valac

Run `meson` to configure the build environment and then `ninja` to build

    meson build --prefix=/usr
    cd build
    ninja

To install, use `ninja install`

    sudo ninja install

## Testing & Debugging

This fork talks to greetd (`$GREETD_SOCK`). To test, run it under greetd on a spare VT with the
example config in `data/greetd-config.toml`; sessions are read from `/usr/share/wayland-sessions`
(override with `GREETD_SESSION_DIRS`). Greeter policy lives in `com.oculusdesktop.greeter.conf`
(`show-manual-login`, `hide-users`, `activate-numlock`).
