================================================================================
 B360TachView -- the console application and its capture tools
================================================================================

Everything here runs on a PC, not on the board: a terminal plus a waveform
viewer that share one connection to the board, shipped as a single Windows
executable that needs nothing installed, and the capture code behind it as
plain source.

Self-contained -- nothing outside this folder is imported, and nothing outside
it imports these. The rest of tools/ is unrelated characterisation and test
scripts.

Documentation lives in the B960-firmware repository, not here:
  docs/B360TachView_Quickstart_A1.md  how to use it; goes with a release
  docs/b360_console_draftOrig.md      how it works and why


--------------------------------------------------------------------------------
 B360TachView
--------------------------------------------------------------------------------

Build with:   build_console_exe.bat [PRODUCT]  ->  dist/<exe>.exe
              no argument builds B360 as dist/B360TachView.exe;
              "build_console_exe.bat B960" builds the terminal-only
              dist/b960_console.exe. See PRODUCTS below.

     Linux:   ./build_console_appimage.sh [PRODUCT]
                                  ->  dist/<exe>.AppImage
              Same products, same generator. See LINUX below.

Source, in dependency order (lower items depend on higher ones):

  b360_link.py
      Transport and reply framing. TCP (standard library only) and USB serial
      (pyserial, imported lazily so its absence cannot break the TCP path).
      Owns one `Board` object with a lock, because the firmware cannot cope with
      two conversations at once. This is where the framing rules live: TCP has
      no line framing, every reply ends "; \r\n", and a WR dump is thousands of
      CRLF-separated rows inside a single reply token.

  b360_capture.py
      The capture sequence -- MO, WC, WG, poll WS to DONE, then WR. Importable
      and also a command-line tool for scripted runs. Reads in 512-sample
      windows and validates each one: the firmware's reply path is deliberately
      non-blocking and does not retry, so a full TX FIFO means a chunk is not
      sent and recovery is the host's job (B960-firmware:
      docs/b360_console_draftOrig.md).

  b360_console_app.py
      The application. Owns the Board session, creates the two windows, and
      exposes the js_api bridge the pages call. Contains no plotting and no
      protocol code of its own.

  b360_console.html
      The terminal page. Line-oriented on purpose: the device never sends an
      escape sequence and does not echo.

      Not usable on its own. It talks to the board only through
      window.pywebview.api, and no browser can open a TCP or serial socket from
      a file:// page anyway. Opened in a browser it waits 1.5 s for the bridge,
      then says so and disables the controls -- it used to hang on Connect
      instead. api() returns a rejecting stand-in rather than null, so any call
      that slips through reports an error instead of throwing part-way through.

  b360_wave_viewer.html
      The plot, traces, statistics and capture panel. Also works on its own in
      a browser for looking at CSV files -- it just cannot capture there, since
      a browser cannot open a socket. Plot is hand-written canvas; no charting
      library, so the file stays self-contained and auditable.

  console.ico
  version.txt.in
      Icon and Windows version resource. The version resource is not cosmetic:
      a binary with blank Properties -> Details is what an unidentified file
      looks like.

      console.ico is generated from logo.png by tools/make_icon.py (needs
      Pillow): the logo's hills and sun, no lettering, stretched to fill the
      square. Rerun it rather than editing the .ico; --help has the knobs.

  build_console_exe.bat
      Creates a throwaway venv in %TEMP% (your system Python is untouched),
      builds the one-file executable, runs its self-test, and writes the
      SHA-256 sidecar. Uses pushd, not cd, so it works from a \\wsl.localhost
      path. Needs Python only on the build machine.

  requirements.txt
      For running the console from source instead of the executable. Lists the
      two direct dependencies (pywebview, pyserial) unpinned, so pip installs
      the latest versions, as the build scripts do; pip resolves the rest.
      Python 3.8 or newer.

          python -m venv .venv
          .venv\Scripts\activate
          pip install -r requirements.txt
          python b360_console_app.py

      b360_console_app.py falls back to its own directory when sys._MEIPASS is
      absent, so the .py and .html files just need to sit together.

      For a site that will not run an outside .exe, the preferred answer is
      b360_capture.py over TCP, not this file: it imports only the standard
      library, with serial imported lazily inside the serial transport, so it
      needs no packages at all. Two files -- b360_capture.py and b360_link.py --
      and the CSV opens in b360_wave_viewer.html in a browser. Verified in a
      venv built with --without-pip and in a folder holding only those two
      files.

Diagnostics that need no board:
  dist\B360TachView.exe --selftest     assemble and exit; reports both pages,
                                       the modules, pywebview and pyserial
  dist\B360TachView.exe --smoke 5      open both windows, then close them
  dist\b960_console.exe --contrast-sweep
                                       check the colour wheel's palette over
                                       ~2600 colours (needs a display)

  The same two flags work on b360_console_app.py when running from source.


--------------------------------------------------------------------------------
 CAPTURE FILE FORMAT
--------------------------------------------------------------------------------

Plain CSV, "time,voltage,comparator", with "#" metadata comment lines above the
header. The first line names what took it: "# B360TachView waveform capture"
from the B360 application, "# B360 waveform capture" from b360_capture.py run
on its own:

  # B360TachView waveform capture
  # source: tcp://B360-0004.local:5007 (192.168.0.123)
  # sample_rate_hz: 10000
  # samples: 4096 (from address 0)
  # retried_windows: 0
  # captured_utc: 2026-09-18T22:08:14Z
  # voltage is at the ADC pin; the 1k/4.53k divider is not undone
  time,voltage,comparator
  0.000000000,1.1507,0

  time        seconds since the WG that started the capture
  voltage     volts AT THE ADC PIN; the 1k/4.53k divider ahead of it (0.819168)
              is NOT undone
  comparator  0/1 level latched with that sample, for the channel MO selected

The "source" line records the address that answered as well as what was typed.
A <model>-<serial>.local name always means the same board, but its address is a
DHCP lease, and more than one B960 is usually on the network. A "monitor_mux
(MO)" line appears too when --channel was given.

The viewer skips "#" lines, so the metadata costs nothing to anything reading
these files.


--------------------------------------------------------------------------------
 THINGS THAT WILL BITE YOU
--------------------------------------------------------------------------------

The CLI port is 5007, not 5008. 5008 is PORT_UDP6 and has no TCP listener.

The board has one TCP socket. While PuTTY or TeraTerm holds it, nothing else
can connect -- which is why the console is a terminal rather than a capture
button you would run beside one.

Do not use USB and TCP at the same time. cmd_src is a single global set per
command, so traffic on one transport part-way through a reply on the other
reroutes the rest of that reply.

Over USB, send CR alone. read_to_process() terminates on '\r' OR '\n' with no
pair suppression, so a CRLF ends the line twice and draws an extra reply.

A page script must not declare a global named `history`. That is
window.history, a getter-only property; assigning to it under 'use strict'
throws and silently kills the rest of the script.


--------------------------------------------------------------------------------
 ELSEWHERE IN tools/
--------------------------------------------------------------------------------

Not part of the console, and not maintained alongside it:

  ../r360_period_probe.py   Polls the B360 tachometer registers hunting the
                            spurious 2x period. TCP or serial, optional CSV.
                            Standing regression for the chan_in synchroniser.
  ../floor_code_solver.py   Vernier floor-code maths. No board I/O.
  ../old/                   Older characterisation and logging scripts,
                            gitignored and unmaintained. They carry their own
                            pyserial-based connection class rather than using
                            b360_link.py.

House style for anything new here: '#!/usr/bin/env python3', a prose module
docstring reused as the argparse epilog, long-form flags only, no logging
module, sys.exit(2) for usage and connection errors.


 PRODUCTS
==========

One source tree builds a console for several products. The product name is a
build argument, and everything the operator can see is derived from it:

    build_console_exe.bat          ->  dist\B360TachView.exe  (terminal + viewer)
    build_console_exe.bat B960     ->  dist\b960_console.exe   (terminal only,
                                                               colour wheel)

  products\<name>.json  "name", "blurb" (the exe's Properties -> Details
                        description), "panels" and, optionally, "appearance"
                        and "app". Copy TEMPLATE.json to add one. An unknown
                        name fails the build rather than quietly producing the
                        default.

  product.py            resolves the active product and derives the rest: the
                        exe name, window titles, the Documents\... captures
                        folder, the capture file prefix and the PNG fallback
                        name. Stdlib only, so b360_capture.py can stay a
                        standalone CLI with no dependency on the application.

Identifiers are NOT derived. Module names, page filenames and the JS bridge
names (b360_event, b360_link_state, window.B360_PRELOAD) are a Python<->HTML
contract, not branding, and keep their b360_ prefix whatever the product.

  APP NAME -- by default the application is "<name> Console", built as
  <lowercase>_console.exe. A profile may name it instead with "app": B360's
  is "B360TachView", so the B360 build is B360TachView.exe and its windows
  are "B360TachView [Highland Technology]" and "B360TachView Waveform
  [Highland Technology]". Its captures go to Documents\B360TachView captures
  as B360TachView_capture_<stamp>.csv, and an untitled plot saves as
  B360TachView_waveform_<stamp>.png. Every capture starts "# B360TachView
  waveform capture", and the viewer's heading is "B360TachView Waveform
  Viewer". Without "app" these are Documents\<name> captures,
  <lowercase>_capture_<stamp>.csv, "# <name> waveform capture",
  <name>_waveform_<stamp>.png and "<name> Waveform Viewer".

  "app" renames the application, not the device: the B360-1234.local host
  hint keeps the product name, as does b360_capture.py run on its own. Nor
  does it rename the settings file
  (<config>\b360_console\settings.json): that is one file shared by every
  product, with a section per product, so two consoles open at once do not
  overwrite each other.

The pages carry {{PRODUCT}}, {{TITLE}}, {{BRAND}}, {{EXE}} and {{BINARY}}
tokens, substituted in read_asset() -- the one place a page is loaded.
{{PRODUCT}} is the device ("B360"), {{TITLE}} the application ("B360TachView",
"B960 Console"), {{BRAND}} the same without a generic " Console" ("B960"), and
{{BINARY}} the file the operator runs: <exe>.exe on Windows, <exe>.AppImage
elsewhere. --selftest fails if any token survives.

  PANELS -- optional GUI windows beyond the terminal, listed in PANELS in
  b360_console_app.py and selected per product. "waveform" is the only one
  today; a product without it gets no Waveform button, no Captures row, no
  plot offer on a WR reply, and the viewer page is left out of the bundle.
  Its Api methods refuse instead of half-working.

  A future panel that SETS things on the device rather than showing the result
  of a query must declare writes:true in PANELS and echo every command it sends
  into the activity log, the way Api.capture()'s echo()/flush() pair does. The
  board's front panel indicates received commands, so a command the operator
  did not type must still be visible to them.

  APPEARANCE -- "lightdark" (the default) is the Light/Dark select. "wheel"
  replaces it with a colour wheel: the operator picks the window colour and
  paletteFrom() in b360_console.html derives every other colour from it, each
  solved to a minimum contrast against what it sits on -- 7:1 for terminal
  text, 4.5:1 for all other text, 3:1 for borders, the status dot and the
  Connect button. The header and footer take the pick exactly; the terminal
  pane takes the same hue moved lighter or darker only as far as 7:1 needs,
  because on a mid-tone (around #777) no text colour can reach 7:1 at all.
  --contrast-sweep runs that check in the real webview and fails on any miss;
  run it after touching the palette code.

  The wheel styles the terminal page only, so a profile combining it with the
  waveform panel is refused. The pick is saved as "window_color" in the shared
  settings; products without the wheel never read it and do not remove it.

Run from source with a product:  python b360_console_app.py --product B960


--------------------------------------------------------------------------------
 LINUX
--------------------------------------------------------------------------------

    ./build_console_appimage.sh          ->  dist/B360TachView.AppImage
    ./build_console_appimage.sh B960     ->  dist/b960_console.AppImage

The AppImage is the Linux counterpart of the .exe: one file, nothing to
install. Copy it over, chmod +x, run it. The same --selftest and --smoke flags
work on it.

  Build machine:  Python 3.9+ with venv (sudo apt install python3-venv) and
                  curl. The venv and appimagetool are cached in
                  ~/.cache/b360_console_build. Works under WSL; FUSE is not
                  needed to build.

  Build on the OLDEST distribution it must run on. An AppImage needs a glibc
  at least as new as the build machine's: built on Ubuntu 24.04 it runs on
  24.04 and later, not on 22.04.

  The window is Qt WebEngine (pywebview's "qt" backend), not GTK/WebKit:
  WebKitGTK comes from the distribution and cannot be bundled reliably, while
  Qt WebEngine comes from pip and bundles whole. That is why the AppImage is
  ~160 MB against the .exe's 15 MB -- Windows supplies WebView2, Linux supplies
  nothing. Too large for a normal git file (GitHub refuses >100 MB), so
  dist/*.AppImage is ignored; distribute it with its .sha256 instead.

  AppRun sets QTWEBENGINE_DISABLE_SANDBOX=1. Ubuntu 23.10+ denies the user
  namespaces Chromium's sandbox needs to any program without an AppArmor
  profile, which includes every AppImage, and the window would come up blank.
  The only pages loaded are the application's own, from inside the bundle.

  Target machine:
    - The AppImage mounts itself with FUSE. appimagetool's current runtime is
      static and needs only fusermount (the fuse3 package, present on a stock
      Ubuntu desktop) -- not libfuse2. Without FUSE at all (some containers),
      run it with --appimage-extract-and-run.
    - USB serial ports are /dev/ttyACM* or /dev/ttyUSB*, and opening them needs
      the dialout group: sudo usermod -aG dialout $USER, then log out and in.
