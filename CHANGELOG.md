# COSMIC CE changelog

This changelog covers user-facing differences from upstream COSMIC.

## Unreleased

- **Fedora Stable RPMs** build optimized binaries without Rust debug information or a separate package test compilation.

## 1.12.1

- **Upstream base** is COSMIC Epoch 1.12.0. Stable COSMIC CE releases use the same major and minor numbers and add one to the upstream patch number.
- **Stable APT** delivers signed updates to Pop!_OS. The repository installers prioritize the selected CE channel and also support per-package selection or a low-priority opt-in.
- **Lock screen** can unlock an existing session with a fingerprint confirmation on an enrolled phone using NectarLink.
- **Screenshots** show open windows in a grid. The active window is placed in the cell nearest the pointer on its display, even if the pointer is stationary. Previews load progressively, and the selected window is captured at full resolution.
- **Screenshots** copy the PNG to the clipboard even after the picker closes and returns focus to the desktop.
- **Desktop portal** handles a lost Wayland connection without panicking or flooding the journal with repeated errors.
- **Compositor** releases window capture sessions when an app window closes and ignores commands for closed windows.
- **Files** shows readable file types and can sort by type. It offers optional binary size units (KiB, MiB, GiB) and opt-in glob search from the View menu.
- **Panel** reserves a fixed width for the input source indicator so switching keyboard layouts keeps nearby applets in place.
- **Viewer** raises the raster texture limit from 2048 to 8192 pixels for sharper viewing of large images.
- **Packaging** provides Pop!_OS DEBs and Fedora RPMs for individual components or the full desktop, with Canary and Stable channels.
- **Local DEB builds** reuse the Cargo cache. `just clean` also removes generated Cargo vendor copies from component checkouts.
- **Canary** publishes each successful DEB and RPM to GitHub Releases as soon as its build finishes, including single-component runs on `master`. Each result replaces the previous file at the same download URL. The signed installer list and the Pop!_OS APT archive retain the last successful version of each package when a build fails or skips it.
- **Fedora packaging** builds Workspaces with its current Just recipes and reduces peak compiler memory for Canary Settings builds.
