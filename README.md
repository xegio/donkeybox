# Genesis

Laptop bootstrap for the multi-boot virtualization architecture.

Bootstrap and disaster-recovery kit for the ThinkPad P14s Gen 6 AMD (4 TB Crucial P310).
One interactive script, run from the Ubuntu live stick, takes a blank SSD to:
Ubuntu installed, Windows 11 VM (OEM key from firmware), optional macOS VM.
The same script on the recovery stick is the disaster-recovery path.

> **Status: skeleton / untested.** Nothing here has booted on the real ThinkPad yet.
> Untested paths: real ThinkPad boot, SSD partitioning, Ubuntu install to SSD,
> Windows VM install, MSDM key injection, macOS VM. Each is marked UNTESTED until verified.

## Layout
- `scripts/genesis.sh` – the interactive bootstrap (not written yet, see `docs/PLAN.md`)
- `windows/autounattend.sample.xml` – sample unattended answer file (**VM ONLY: wipes disk 0**). No key, no password; the comment at the top holds the generator link with your options.
- `docs/PLAN.md` – the step-by-step plan
- `RELEASE-NOTES.md`

## Never committed
The MSDM table, product keys, ISOs and WIMs are blocked by `.gitignore`. Keep it that way.
