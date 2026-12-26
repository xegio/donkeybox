# DonkeyBox ideas backlog

Brainstormed additions, fixes and features to revisit later. Not a promise or a roadmap.

How to add one: a bullet in this shape, newest at the bottom:
`- **Short name** (YYYY-MM-DD, status): one-line why.`
Status is one of **idea**, **planned** or **done**.

## Ideas

- **"bigsad" theme switch** (2026-12-08, done 2026-12-22: frown first, then the full Pac-Man theme): a command-line argument `bigsad` (or an in-install trigger) swaps the whole Donkey Kong theme for Pac-Man: MAME game, banners and sounds. The Easter egg that is really a feature.
- **ASCII art splash** (2026-12-21, first version 2026-12-23, waiting for review): shrink the terminal font for a big ASCII art splash, then restore it. New art: DONKEYBOX over a girder stage, and BIG SAD over a maze for bigsad (docs/media/splash-*.png).
- **All-in-one window polish** (2026-12-09, idea): MAME, slide-up terminal and web view in one window; make it feel finished.
- **Modular laptop setter-upper** (2026-12-19, idea, future release): OS modules (Windows 11 Pro and latest Intel macOS first, others pluggable), package profiles picked from a menu (dev tools, media, gaming) and a core (partitioning, bootloader, recovery). Spares people the tedious triple-boot work; the Donkey Kong theme is fun, not core.
- **AI plays Donkey Kong attract mode** (2026-12-09, idea): reinforcement learning through MAME's Lua scripting, shown as an attract mode while installs run.
- **High-score leaderboard and install counter on GitHub** (2026-12-21, idea): a public scoreboard of Donkey Kong high scores and a count of DonkeyBox installs.
- **Master log dashboard** (2026-12-09, planned): Loki and Grafana dashboard with lots of status meters, viewable from a phone during installs.
- **macOS in one plain VM** (2026-12-21, planned): test the macOS install in a single non-nested VM.
- **Secure Boot signing** (2026-12-21, idea; groundwork 2026-12-22, see docs/secure-boot.md): sign the boot chain so Secure Boot can stay on. The Windows/macOS entries now pass; rEFInd and the TPM re-seal are left.
- **Wi-Fi in the launcher** (2026-12-21, idea): the no-login launcher gets network without booting Ubuntu.
- **Sound in the boot menu** (2026-12-21, idea): a sound when a boot menu entry is picked.
- **Real hardware checks after the real install** (2026-12-21, planned; checker script built 2026-12-22): Wi-Fi, graphics, sleep and battery on the actual laptop. `donkeybox-hwcheck` does the checking; still to run on the real laptop.
- **VirtualBox with the HDA patch** (2026-12-18, planned): after DonkeyBox is installed for real, compile VirtualBox on Ubuntu with the issue 1057 fix and test it inside a VM.
- **Write up the VirtualBox findings** (2026-12-18, idea): a clear blog-style post plus the VirtualBox bug tracker; any host-crash bug goes privately to Oracle first.
